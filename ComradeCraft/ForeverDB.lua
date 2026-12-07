-- ForeverDB: peer-to-peer crowd-calibrated WoW Forever 1.60.1 database (100% in-game, zero servers).
-- Automatically observes and shares verified Forever recipe skill bounds, live mob/rare drop rates,
-- and vendor recipe locations across group peers & guildmates.
local _, ns = ...
local L = ns.L

local FDB = {}
ns.ForeverDB = FDB

local MAX_BOUNDS, MAX_DROPS, MAX_VENDORS, MAX_CUSTOM, MAX_DE = 60, 40, 40, 40, 30
local MAX_STATION_SPOTS, MAX_NPCS = 60, 80
local MAX_PRICE_SKETCH = 150
local MAX_SKILL = 450 -- highest valid yellow/grey skill bound
local PEER_COOLDOWN = 300 -- seconds between P2P ForeverDB syncs to the same peer
local PARTY_COOLDOWN = 300 -- 5m cooldown between PARTY/INSTANCE_CHAT quorum gossip broadcasts
local MAX_STORES, STORE_TTL = 200, 60 * 86400 -- peer stores kept (least recently seen dropped first)
local QUORUM = 2          -- distinct senders that must agree before a peer recipe, bound, or vendor is used
local PRICE_QUORUM = 3    -- distinct senders required for trimmed-median P2P price/velocity sketch
local MIN_SENDER_LEVEL = 15 -- minimum character level to vote in ForeverDB (blocks L1 alt Sybils)
local OUTLIER_SIGMA = 4.0 -- Beta-Binomial 4-sigma outlier isolation threshold
local SKETCH_LOCAL_TTL = 6 * 3600  -- only export local AH scans fresher than 6h
local SKETCH_PEER_TTL = 24 * 3600  -- peer sketch consensus expires after 24h
local PEER_KILLS = 100    -- most kills one peer adds to a drop rate
local lastSentPeer, lastSentParty, guildSent = {}, 0, false

function FDB.PartySyncOn()
  return not (ComradeCraftDB and ComradeCraftDB.settings and ComradeCraftDB.settings.partySync == false)
end

function FDB.SetPartySync(on)
  ComradeCraftDB.settings = ComradeCraftDB.settings or {}
  ComradeCraftDB.settings.partySync = on and true or false
end

local function DB()
  ComradeCraftDB.foreverDrops = ComradeCraftDB.foreverDrops or {}
  ComradeCraftDB.foreverVendors = ComradeCraftDB.foreverVendors or {}
  ComradeCraftDB.foreverPeers = ComradeCraftDB.foreverPeers or {}
  ComradeCraftDB.foreverHints = ComradeCraftDB.foreverHints or { cr = {}, bounds = {} }
  ComradeCraftDB.foreverPriceSketch = ComradeCraftDB.foreverPriceSketch or {}
  ComradeCraftDB.recipeBounds = ComradeCraftDB.recipeBounds or {}
  ComradeCraftDB.customRecipes = ComradeCraftDB.customRecipes or {}
  return ComradeCraftDB
end

-- Resolves sender character level from Guild roster, Party/Raid unit, or stored peer meta.
-- Returns nil if no level source is available (e.g. headless unit test without guild roster).
function FDB.ResolveSenderLevel(peerID, sender, msg)
  if sender and IsInGuild and IsInGuild() and GetNumGuildMembers and GetGuildRosterInfo then
    for i = 1, (GetNumGuildMembers() or 0) do
      local gname, _, _, glevel = GetGuildRosterInfo(i)
      if gname and ((ns.IsSameChar and ns.IsSameChar(sender, gname)) or gname == sender) then
        local lv = tonumber(glevel)
        if lv and lv > 0 then return math.floor(lv) end
      end
    end
  end
  if sender and IsInGroup and IsInGroup() and GetNumGroupMembers and UnitLevel then
    local n = GetNumGroupMembers() or 0
    local prefix = (IsInRaid and IsInRaid()) and "raid" or "party"
    for i = 1, math.min(n, 40) do
      local u = prefix .. i
      local uname = (ns.UnitFullName and ns.UnitFullName(u)) or (UnitName and UnitName(u))
      if uname and ((ns.IsSameChar and ns.IsSameChar(sender, uname)) or uname == sender) then
        local lv = tonumber(UnitLevel(u))
        if lv and lv > 0 then return math.floor(lv) end
      end
    end
  end
  local peers = ComradeCraftDB and ComradeCraftDB.peers
  local peer = peerID and type(peers) == "table" and peers[peerID] or nil
  if type(peer) == "table" then
    if type(peer.chars) == "table" and sender then
      for k, s in pairs(peer.chars) do
        if type(s) == "table" and tonumber(s.lv) and ((ns.IsSameChar and ns.IsSameChar(sender, k)) or k == sender) then
          return math.floor(tonumber(s.lv))
        end
      end
    end
    if tonumber(peer.level) then return math.floor(tonumber(peer.level)) end
  end
  if sender and ComradeCraftDB and type(ComradeCraftDB.remote) == "table" then
    for k, rec in pairs(ComradeCraftDB.remote) do
      if type(rec) == "table" and tonumber(rec.level) and ((ns.IsSameChar and ns.IsSameChar(sender, k)) or k == sender) then
        return math.floor(tonumber(rec.level))
      end
    end
  end
  if type(msg) == "table" and tonumber(msg.lv) then
    return math.floor(tonumber(msg.lv))
  end
  return nil
end

-- Beta-Binomial 4-sigma outlier detector (329 C7): isolates poisoned drop-rate contributors.
function FDB.IsBetaBinomialOutlier(d, k, refP, refN)
  if not (type(d) == "number" and type(k) == "number" and k > 0 and type(refP) == "number") then return false end
  local p0 = math.max(0.005, math.min(0.995, refP))
  local pObs = d / k
  local nEff = math.max(10, tonumber(refN) or 100)
  local rho = 0.02
  local sigma = math.sqrt(p0 * (1 - p0) * ((1 / k) + (1 / nEff) + rho))
  return math.abs(pObs - p0) > (OUTLIER_SIGMA * sigma)
end

function FDB.Hints()
  local db = DB()
  return db.foreverHints
end

local function PlayerPos()
  local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
  local pos = map and C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(map, "player")
  local x, y
  if pos then
    if pos.GetXY then x, y = pos:GetXY() else x, y = pos.x, pos.y end
  end
  return map, x and math.floor(x * 100 + 0.5), y and math.floor(y * 100 + 0.5)
end

local function Safe(v)
  if v == nil or (issecretvalue and issecretvalue(v)) then return nil end
  return v
end

local function NpcIDFromGUID(guid)
  guid = Safe(guid)
  if type(guid) ~= "string" then return nil end
  local kind, _, _, _, _, id = strsplit("-", guid)
  if kind == "Creature" or kind == "Vehicle" then return tonumber(id) end
end

-- Teaching item -> craft spell (LibProfessionDB only maps spell -> item), built once.
local recipeSpellOf
local function RecipeItemSet()
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  if lib and not recipeSpellOf and lib.GetRecipeItems then
    recipeSpellOf = {}
    for spell, item in pairs(lib:GetRecipeItems() or {}) do
      if type(item) == "number" then recipeSpellOf[item] = spell end
    end
  end
  return lib
end
function FDB.RecipeSpellForItem(itemID)
  RecipeItemSet()
  return recipeSpellOf and recipeSpellOf[itemID]
end

-- Faction of an npc as seen in game: "A", "H" or "N" (both). Recorded when you talk to one.
local function UnitFactionLetter(unit)
  local f = Safe(UnitFactionGroup and UnitFactionGroup(unit))
  return f == "Alliance" and "A" or f == "Horde" and "H" or "N"
end
function FDB.ObserveNpcFaction()
  local npcID = NpcIDFromGUID(UnitGUID and UnitGUID("npc"))
  if not (ComradeCraftDB and npcID) then return end
  ComradeCraftDB.npcFaction = ComradeCraftDB.npcFaction or {}
  ComradeCraftDB.npcFaction[npcID] = UnitFactionLetter("npc")
  local map, x, y = PlayerPos() -- you stand next to the npc you talk to
  if map and x and y then
    ComradeCraftDB.npcSpots = ComradeCraftDB.npcSpots or {}
    ComradeCraftDB.npcSpots[npcID] = { map, x, y }
  end
  if ns.InvalidateSourceCaches then ns.InvalidateSourceCaches() end
end

-- Local observation: merchant selling a recipe scroll or skill rank book on WoW Forever.
function FDB.ObserveMerchant()
  if not (ComradeCraftDB and GetMerchantNumItems and GetMerchantItemLink) then return end
  local guid = Safe(UnitGUID and UnitGUID("npc"))
  local npcID = NpcIDFromGUID(guid)
  local npcName = Safe(UnitName and UnitName("npc"))
  local map, x, y = PlayerPos()
  if not (npcID and npcName and map and x and y) then return end
  local db = DB()
  local lib = RecipeItemSet()
  local changed = false
  for i = 1, (GetMerchantNumItems() or 0) do
    local link = Safe(GetMerchantItemLink(i))
    local itemID = type(link) == "string" and tonumber(link:match("item:(%d+)"))
    if itemID then
      local isRec = FDB.RecipeSpellForItem(itemID)
        or (ns.Loot and ns.Loot.RankBookInfo and ns.Loot.RankBookInfo(itemID))
      if isRec then
        local price, avail -- Forever has C_MerchantFrame only; GetMerchantItemInfo on older clients
        if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
          local info = C_MerchantFrame.GetItemInfo(i)
          price = info and info.price
          avail = info and info.numAvailable
        elseif GetMerchantItemInfo then
          local _, _, p, _, av = GetMerchantItemInfo(i)
          price, avail = p, av
        end
        local avNum = tonumber(Safe(avail))
        db.foreverVendors[itemID] = {
          npc = npcID, name = npcName, map = map, x = x, y = y,
          cost = tonumber(Safe(price)) or 0, t = time(), fac = UnitFactionLetter("npc"),
          limited = (avNum ~= nil and avNum >= 0) and true or nil,
        }
        changed = true
      end
    end
  end
  if changed then
    if ns.InvalidateSourceCaches then ns.InvalidateSourceCaches() end
    ns.Log(("foreverdb: recorded vendor %s (%d)"):format(npcName, npcID))
  end
end

-- Local observation: loot from a mob (records recipe/rare drops + per-NPC kill counts for drop rates).
local seenLootGUID, seenLootN = {}, 0
function FDB.ObserveLoot()
  if not (ComradeCraftDB and GetNumLootItems and GetLootSlotLink) then return end
  local nSlots = Safe(GetNumLootItems()) or 0
  if nSlots <= 0 then return end
  local targetGuid = Safe(UnitGUID and UnitGUID("target"))
  local targetName = type(targetGuid) == "string" and Safe(UnitName and UnitName("target")) or nil
  local cls = type(targetGuid) == "string" and Safe(UnitClassification and UnitClassification("target")) or nil
  local targetIsRare = (cls == "rare" or cls == "rareelite") and true or nil

  local hasAnySource = false
  local slotNpc, slotGuids, slotHasUnseen, unseenGuids = {}, {}, {}, {}
  local function ProcessSources(slot, ...)
    local n = select("#", ...)
    for i = 1, n, 2 do
      local raw = select(i, ...)
      local g = Safe(raw)
      if type(g) == "string" and g ~= "" then
        hasAnySource = true
        local nid = NpcIDFromGUID(g)
        if nid then
          slotGuids[slot][g] = true
          if slotNpc[slot] == nil then slotNpc[slot] = nid
          elseif slotNpc[slot] ~= nid then slotNpc[slot] = false end
          if not seenLootGUID[g] then
            unseenGuids[g] = nid
            slotHasUnseen[slot] = true
          end
        end
      elseif raw ~= nil then
        hasAnySource = true
      end
    end
  end
  for slot = 1, nSlots do
    slotGuids[slot] = {}
    if GetLootSourceInfo then
      ProcessSources(slot, GetLootSourceInfo(slot))
    end
  end
  if not hasAnySource and type(targetGuid) == "string" then
    local nid = NpcIDFromGUID(targetGuid)
    if nid then
      local isNew = not seenLootGUID[targetGuid]
      if isNew then unseenGuids[targetGuid] = nid end
      for slot = 1, nSlots do
        slotNpc[slot] = nid
        slotGuids[slot][targetGuid] = true
        slotHasUnseen[slot] = isNew
      end
    end
  end
  if not next(unseenGuids) then return end

  local db = DB()
  for g, nid in pairs(unseenGuids) do
    if seenLootN >= 500 then seenLootGUID, seenLootN = {}, 0 end
    seenLootGUID[g] = true
    seenLootN = seenLootN + 1
    -- Increment kill count for any tracked recipe item known to come from this NPC.
    for _, d in pairs(db.foreverDrops) do
      if d.npc == nid then d.k = (d.k or 0) + 1 end
    end
  end

  local map, x, y = PlayerPos()
  RecipeItemSet()
  for slot = 1, nSlots do
    local npcID = slotNpc[slot]
    if type(npcID) == "number" and slotHasUnseen[slot] then
      local link = Safe(GetLootSlotLink(slot))
      local itemID = type(link) == "string" and tonumber(link:match("item:(%d+)"))
      if itemID then
        local matchesTarget = type(targetGuid) == "string" and slotGuids[slot][targetGuid] == true
        local npcName = matchesTarget and targetName or nil
        local isRare = matchesTarget and targetIsRare or nil
        local isRec = FDB.RecipeSpellForItem(itemID) ~= nil
        local qual = (C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(itemID)) or 0
        if isRec or (isRare and qual >= 2) then
          local d = db.foreverDrops[itemID]
          if not d then
            d = { d = 0, k = 0, npc = npcID, name = npcName, map = map, x = x, y = y, rare = isRare }
            db.foreverDrops[itemID] = d
          end
          d.d = (d.d or 0) + 1
          d.k = math.max(d.d, (d.k or 0) + (d.npc == npcID and 0 or 1))
          d.npc, d.name = npcID, npcName or d.name
          if map and x and y then d.map, d.x, d.y = map, x, y end
          if isRare then d.rare = true end
        end
      end
    end
  end
end

-- Merged peer + local Forever drop rate for `itemID`. Each tally starts at its first drop, so that
-- kill is dropped per contributor: sum(d-1)/sum(k-1), needing >= 10 such kills and >= 1 drop.
-- A peer weighs at most PEER_KILLS kills; with >= 3 contributors, Beta-Binomial 4-sigma outliers are isolated.
function FDB.DropRate(itemID)
  if not (ComradeCraftDB and itemID and itemID > 0) then return nil end
  local contribs = {}
  local function Collect(e, cap, isLocal)
    if e and (e.d or 0) >= 1 and (e.k or 0) >= 2 then
      local k = math.min(e.k - 1, cap or math.huge)
      local d = (e.d - 1) * k / (e.k - 1)
      contribs[#contribs + 1] = { d = d, k = k, seen = e.d - 1, p = d / k, isLocal = isLocal == true }
    end
  end
  Collect(ComradeCraftDB.foreverDrops and ComradeCraftDB.foreverDrops[itemID], nil, true)
  for _, p in pairs(ComradeCraftDB.foreverPeers or {}) do
    if type(p) == "table" and (p.level == nil or p.level >= MIN_SENDER_LEVEL) then
      Collect(p.drops and p.drops[itemID], PEER_KILLS, false)
    end
  end
  local drops, kills, seen = 0, 0, 0
  local nC = #contribs
  for i = 1, nC do
    local c = contribs[i]
    local isolated = false
    if not c.isLocal and nC >= 3 then
      local otherP, otherK = {}, 0
      for j = 1, nC do
        if j ~= i then
          otherP[#otherP + 1] = contribs[j].p
          otherK = otherK + contribs[j].k
        end
      end
      table.sort(otherP)
      local mid = math.floor((#otherP + 1) / 2)
      local medP = (#otherP % 2 == 1) and otherP[mid] or ((otherP[mid] + otherP[mid + 1]) / 2)
      if FDB.IsBetaBinomialOutlier(c.d, c.k, medP, otherK) then isolated = true end
    end
    if not isolated then
      drops, kills, seen = drops + c.d, kills + c.k, seen + c.seen
    end
  end
  if kills >= 10 and seen >= 1 then
    return math.min(100, (drops / kills) * 100), kills
  end
end

local function VendorSig(v)
  return tostring(v.npc or 0) .. ":" .. tostring(v.map or 0)
end

-- Merged verified Forever vendor location for `itemID`: local first, else QUORUM (>= 2 distinct peers).
function FDB.Vendor(itemID)
  if not (ComradeCraftDB and itemID and itemID > 0) then return nil end
  local mine = ComradeCraftDB.foreverVendors and ComradeCraftDB.foreverVendors[itemID]
  if mine and mine.map then return mine end
  local votes, seenSender = {}, {}
  for pid, p in pairs(ComradeCraftDB.foreverPeers or {}) do
    if type(p) == "table" and (p.level == nil or p.level >= MIN_SENDER_LEVEL) then
      local pv = p.vendors and p.vendors[itemID]
      if pv and pv.map then
        local senderKey = p.from or pid
        if not seenSender[senderKey] then
          seenSender[senderKey] = true
          local sig = VendorSig(pv)
          local e = votes[sig] or { n = 0, v = pv }
          e.n = e.n + 1
          votes[sig] = e
        end
      end
    end
  end
  local best, bestN, bestSig = nil, 0, nil
  for sig, e in pairs(votes) do
    if e.n >= QUORUM and (e.n > bestN or (e.n == bestN and sig < (bestSig or ""))) then
      best, bestN, bestSig = e.v, e.n, sig
    end
  end
  return best
end

-- All verified Forever vendors merged (local + QUORUM >= 2 peer vendors).
function FDB.AllVendors()
  local out = {}
  if not ComradeCraftDB then return out end
  local itemIds = {}
  for _, p in pairs(ComradeCraftDB.foreverPeers or {}) do
    if type(p) == "table" and (p.level == nil or p.level >= MIN_SENDER_LEVEL) then
      for itemID, pv in pairs(p.vendors or {}) do
        if pv and pv.map then itemIds[itemID] = true end
      end
    end
  end
  for itemID in pairs(itemIds) do
    local v = FDB.Vendor(itemID)
    if v then out[itemID] = v end
  end
  for itemID, mv in pairs(ComradeCraftDB.foreverVendors or {}) do
    if mv and mv.map then out[itemID] = mv end
  end
  return out
end

-- All peer/local observed rare drops in `uiMap`.
function FDB.ObservedDropsInMap(uiMap)
  local out, seen = {}, {}
  if not (ComradeCraftDB and uiMap) then return out end
  local function Push(itemID, d)
    if not (d and d.map == uiMap and d.d and d.d > 0) then return end
    local cur = seen[itemID]
    if not cur then
      cur = { item = itemID, npc = d.npc, name = d.name, map = d.map, x = d.x, y = d.y, rare = d.rare, d = 0, k = 0 }
      seen[itemID] = cur
      out[#out + 1] = cur
    end
    cur.d = cur.d + (d.d or 0)
    cur.k = cur.k + (d.k or 0)
    if d.rare then cur.rare = true end
  end
  for itemID, d in pairs(ComradeCraftDB.foreverDrops or {}) do Push(itemID, d) end
  for _, p in pairs(ComradeCraftDB.foreverPeers or {}) do
    for itemID, d in pairs(p.drops or {}) do Push(itemID, d) end
  end
  return out
end

local function Pos(v)
  return type(v) == "number" and v > 0 and v or nil
end

local reagentSet
local function IsCraftReagent(itemID)
  if not reagentSet and ns.Recipes then
    reagentSet = {}
    for _, r in pairs(ns.Recipes) do
      if type(r) == "table" then
        if type(r[5]) == "number" and r[5] > 0 then reagentSet[r[5]] = true end
        local reag = r[7]
        if type(reag) == "table" then
          for i = 1, #reag, 2 do
            if type(reag[i]) == "number" and reag[i] > 0 then reagentSet[reag[i]] = true end
          end
        end
      end
    end
  end
  return reagentSet and reagentSet[itemID] or false
end

-- Compact Top-150 crafting reagent price + Demand.lua loRate sketch: { [itemID] = { unitPrice, loRateX10 } }.
function FDB.BuildPriceSketch(nowOverride)
  local db = ComradeCraftDB
  if not (db and type(db.ahPrices) == "table") then return nil, 0 end
  local now = tonumber(nowOverride) or time()
  local lots = type(db.ahLots) == "table" and db.ahLots or {}
  local cand = {}
  for id, e in pairs(db.ahPrices) do
    if type(id) == "number" and id > 0 and type(e) == "table"
      and type(e.price) == "number" and e.price >= 1 and e.price <= 1e9
      and type(e.t) == "number" and (now - e.t) <= SKETCH_LOCAL_TTL then
      local le = lots[id]
      local loR = (type(le) == "table" and (le.n or 0) >= 1 and (le.loRate or le.rate)) or 0
      if type(loR) ~= "number" or loR < 0 then loR = 0 end
      local r10 = math.min(1000000, math.floor(loR * 10 + 0.5))
      cand[#cand + 1] = { id = id, p = math.floor(e.price), r10 = r10, t = e.t, reag = IsCraftReagent(id) and 1 or 0 }
    end
  end
  if #cand == 0 then return nil, 0 end
  table.sort(cand, function(a, b)
    if a.reag ~= b.reag then return a.reag > b.reag end
    if a.t ~= b.t then return a.t > b.t end
    return a.id < b.id
  end)
  local out, n = {}, 0
  for i = 1, math.min(#cand, MAX_PRICE_SKETCH) do
    local c = cand[i]
    out[c.id] = { c.p, c.r10 }
    n = n + 1
  end
  return out, n
end

-- Compact validated payload for P2P ForeverDB sync (`t = "F"`).
-- When `includeQuorum` is true (2-hop gossip on GUILD/PARTY/INSTANCE_CHAT), also relays
-- quorum-verified (`QUORUM >= 2` witnesses) recipe bounds (`qb`) and custom recipes (`qcr`).
function FDB.Payload(includeQuorum)
  local db = DB()
  local b, d, v, cr, de = {}, {}, {}, {}, {}
  local nb, nd, nv, ncr, nde = 0, 0, 0, 0, 0
  for spell, rec in pairs(db.recipeBounds or {}) do
    if nb < MAX_BOUNDS and type(rec) == "table" and not rec.peer and ns.BoundIsCurrent(rec) then
      local yv = not rec.py and not rec.legacyY and (Pos(rec.y) or Pos(rec[1])) or nil
      local gv = not rec.pg and not rec.legacyG and (Pos(rec.g) or Pos(rec[2])) or nil -- own halves only
      if (yv or gv) and Pos(rec.b) then
        b[spell] = { yv or 0, gv or 0, rec.b }
        nb = nb + 1
      end
    end
  end
  for itemID, rec in pairs(db.foreverDrops or {}) do
    if nd < MAX_DROPS and type(rec) == "table" and (rec.d or 0) > 0 then
      d[itemID] = { rec.d, rec.k or rec.d, rec.npc or 0, rec.name or "", rec.map or 0, rec.x or 0, rec.y or 0, rec.rare and 1 or 0 }
      nd = nd + 1
    end
  end
  for itemID, rec in pairs(db.foreverVendors or {}) do
    if nv < MAX_VENDORS and type(rec) == "table" and rec.map then
      v[itemID] = { rec.npc or 0, rec.name or "", rec.map, rec.x or 0, rec.y or 0, rec.cost or 0, rec.fac }
      nv = nv + 1
    end
  end
  for spell, r in pairs(db.customRecipes or {}) do
    if ncr < MAX_CUSTOM and type(r) == "table" and not r.peer and r[1] and type(r[7]) == "table"
      and #r[7] >= 2 and #r[7] <= 16 then
      cr[spell] = { r[1], r[2] or 1, r[3] or 1, r[4] or 1, r[5] or 0, r[6] or 1, r[7] }
      ncr = ncr + 1
    end
  end
  if ns.DisenchantBucketStats then
    for bkey, st in pairs(ns.DisenchantBucketStats(true) or {}) do
      if nde < MAX_DE and st.n and st.n > 0 then
        de[bkey] = { st.n, st.mats }
        nde = nde + 1
      end
    end
  end
  -- Station spots and npc faction/spot seen in game.
  local st, nst, np, nnp = {}, 0, {}, 0
  for focus, list in pairs(db.stations or {}) do
    if focus ~= 4 then
      for _, s in ipairs(type(list) == "table" and list or {}) do
        if nst < MAX_STATION_SPOTS then
          st[focus] = st[focus] or {}
          st[focus][#st[focus] + 1] = { s[1], s[2], s[3] }
          nst = nst + 1
        end
      end
    end
  end
  for npc, fac in pairs(db.npcFaction or {}) do
    if nnp < MAX_NPCS then
      local s = db.npcSpots and db.npcSpots[npc] or {}
      np[npc] = { fac, s[1] or 0, s[2] or 0, s[3] or 0 }
      nnp = nnp + 1
    end
  end
  -- 2-hop witnessed quorum-verified facts (QUORUM >= 2 distinct witnesses).
  local qb, nqb, qcr, nqcr = {}, 0, {}, 0
  if includeQuorum then
    for spell, rec in pairs(db.recipeBounds or {}) do
      if nqb < MAX_BOUNDS and not b[spell] and type(rec) == "table" and rec.quorum and ns.BoundIsCurrent(rec) then
        local yv, gv = Pos(rec.y) or Pos(rec[1]), Pos(rec.g) or Pos(rec[2])
        if (yv or gv) and Pos(rec.b) then
          qb[spell] = { yv or 0, gv or 0, rec.b }
          nqb = nqb + 1
        end
      end
    end
    for spell, r in pairs(db.customRecipes or {}) do
      if nqcr < MAX_CUSTOM and not cr[spell] and type(r) == "table" and r.quorum and r[1] and type(r[7]) == "table"
        and #r[7] >= 2 and #r[7] <= 16 then
        qcr[spell] = { r[1], r[2] or 1, r[3] or 1, r[4] or 1, r[5] or 0, r[6] or 1, r[7] }
        nqcr = nqcr + 1
      end
    end
  end
  local ps, nps = FDB.BuildPriceSketch()
  if nb == 0 and nd == 0 and nv == 0 and ncr == 0 and nde == 0 and nst == 0 and nnp == 0
    and nqb == 0 and nqcr == 0 and nps == 0 then return nil end
  return { t = "F", v = ns.Sync and ns.Sync.PROTO or 1, id = db.accountId,
    b = nb > 0 and b or nil, d = nd > 0 and d or nil, ve = nv > 0 and v or nil,
    cr = ncr > 0 and cr or nil, de = nde > 0 and de or nil, dv = nde > 0 and ns.DE_KEY_VERSION or nil,
    st = nst > 0 and st or nil, np = nnp > 0 and np or nil,
    qb = nqb > 0 and qb or nil, qcr = nqcr > 0 and qcr or nil,
    ps = nps > 0 and ps or nil }
end

-- Newest build a peer bound may claim: ours or our data's, plus slack for a patch rollout.
local function MaxBuild()
  local top = math.max(ns.ClientBuild and ns.ClientBuild() or 0, ns.DataBuild and ns.DataBuild() or 0)
  return top > 0 and top + 2000 or 2 ^ 31
end

-- Peer stores: at most MAX_STORES, none unseen for STORE_TTL (least recently seen dropped first).
function FDB.Prune()
  local db, now, ids = DB(), time(), {}
  for id, p in pairs(db.foreverPeers) do
    if type(p) ~= "table" or now - (p.seen or 0) > STORE_TTL then db.foreverPeers[id] = nil else ids[#ids + 1] = id end
  end
  if #ids <= MAX_STORES then return end
  table.sort(ids, function(a, b) return (db.foreverPeers[a].seen or 0) < (db.foreverPeers[b].seen or 0) end)
  for i = 1, #ids - MAX_STORES do db.foreverPeers[ids[i]] = nil end
end

-- What two senders must agree on for a custom recipe: profession, product, yield, reagents
-- (yellow/grey come from each discoverer's rank, so they may differ).
local function RecipeSig(r)
  return table.concat({ r[1], r[5] or 0, r[6] or 1, table.concat(r[7] or {}, ",") }, "|")
end

-- The value most senders report, if at least QUORUM report it: (value, row/build).
local function Winner(votes)
  local best, bestN, bestX
  for v, e in pairs(votes or {}) do
    if e.n >= QUORUM and (not bestN or e.n > bestN or (e.n == bestN and tostring(v) < tostring(best))) then
      best, bestN, bestX = v, e.n, e.x
    end
  end
  return best, bestX
end

-- Keep only the peer bounds present at migration. A v1 legacy row did not
-- record when each half arrived, so preserve both existing halves on upgrade.
function FDB.MarkLegacy()
  local db = DB()
  if db.consensusV and db.consensusV ~= 1 then return end
  if not db.consensusV then
    for _, row in pairs(db.customRecipes) do if type(row) == "table" and row.peer then row.legacy = true end end
  end
  for _, b in pairs(db.recipeBounds) do
    if type(b) == "table" and (not db.consensusV or b.legacy) then
      b.legacyY = (b.peer or b.py) and (Pos(b.y) or Pos(b[1])) and true or nil
      b.legacyG = (b.peer or b.pg) and (Pos(b.g) or Pos(b[2])) and true or nil
      b.legacy = nil
    end
  end
  db.consensusV = 2
end

-- Trimmed interquartile median requiring >= PRICE_QUORUM (3) distinct senders,
-- so 1-2 Sybil spoofers move the merged median by 0c.
local function TrimmedMedian(vals)
  local n = #vals
  if n < PRICE_QUORUM then return nil end
  table.sort(vals)
  local trim = math.floor(n / 4)
  local lo, hi = 1 + trim, n - trim
  local m = hi - lo + 1
  if m <= 0 then lo, hi, m = 1, n, n end
  local mid = lo + math.floor((m - 1) / 2)
  if m % 2 == 1 then
    return math.floor(vals[mid] + 0.5)
  else
    return math.floor((vals[mid] + vals[mid + 1]) / 2 + 0.5)
  end
end

function FDB.SketchPrice(itemID, nowOverride)
  local e = ComradeCraftDB and ComradeCraftDB.foreverPriceSketch and ComradeCraftDB.foreverPriceSketch[itemID]
  if type(e) ~= "table" or not (e.p and e.p > 0) then return nil end
  local now = tonumber(nowOverride) or time()
  if (now - (e.t or 0)) > SKETCH_PEER_TTL then return nil end
  return e.p, e.n
end

function FDB.SketchRate(itemID, nowOverride)
  local e = ComradeCraftDB and ComradeCraftDB.foreverPriceSketch and ComradeCraftDB.foreverPriceSketch[itemID]
  if type(e) ~= "table" or not (e.r and e.r > 0) then return nil end
  local now = tonumber(nowOverride) or time()
  if (now - (e.t or 0)) > SKETCH_PEER_TTL then return nil end
  return e.r, e.n
end

function FDB.HasPriceSketch(nowOverride)
  local sk = ComradeCraftDB and ComradeCraftDB.foreverPriceSketch
  if type(sk) ~= "table" then return false end
  local now = tonumber(nowOverride) or time()
  for _, e in pairs(sk) do
    if type(e) == "table" and e.p and e.p > 0 and (now - (e.t or 0)) <= SKETCH_PEER_TTL then return true end
  end
  return false
end

-- Rebuilds the peer-learned rows of customRecipes, recipeBounds, and foreverPriceSketch from the stores:
-- recipes/bounds require QUORUM (2) distinct senders; price/velocity sketches require PRICE_QUORUM (3)
-- distinct senders via trimmed interquartile median. Own observations are never touched.
function FDB.ApplyConsensus()
  local db = DB()
  FDB.MarkLegacy() -- a sync may arrive before PLAYER_LOGIN
  FDB.Prune() -- expired stores must not vote, including on updates from known players
  local now = time()
  local crVotes, yVotes, gVotes, recipesChanged = {}, {}, {}, false
  local psPrices, psRates, psSeen, seenSenders = {}, {}, {}, {}
  local function Vote(t, spell, v, x)
    t[spell] = t[spell] or {}
    local e = t[spell][v] or { n = 0, x = x }
    e.n = e.n + 1
    if type(x) == "number" and x > (e.x or 0) then e.x = x end
    t[spell][v] = e
  end
  local hintsCr, hintsBounds = {}, {}
  for _, p in pairs(db.foreverPeers) do
    if type(p) == "table" and p.from and (p.level == nil or p.level >= MIN_SENDER_LEVEL) then
      -- ONLY direct 1-hop `p.cr` and `p.bounds` cast independent quorum votes!
      -- 2-hop `p.qcrHints` and `p.qbHints` are strictly unvoted hints (0 votes).
      for spell, row in pairs(type(p.cr) == "table" and p.cr or {}) do Vote(crVotes, spell, RecipeSig(row), row) end
      for spell, b in pairs(type(p.bounds) == "table" and p.bounds or {}) do
        if Pos(b.y) then Vote(yVotes, spell, b.y, b.b) end
        if Pos(b.g) then Vote(gVotes, spell, b.g, b.b) end
      end
      for spell, row in pairs(type(p.qcrHints) == "table" and p.qcrHints or {}) do
        if not hintsCr[spell] then hintsCr[spell] = row end
      end
      for spell, b in pairs(type(p.qbHints) == "table" and p.qbHints or {}) do
        if not hintsBounds[spell] then hintsBounds[spell] = b end
      end
      if type(p.ps) == "table" and not seenSenders[p.from] and (now - (p.seen or 0)) <= SKETCH_PEER_TTL then
        seenSenders[p.from] = true
        for itemID, entry in pairs(p.ps) do
          if type(entry) == "table" and type(entry.p) == "number" and entry.p >= 1 then
            psPrices[itemID] = psPrices[itemID] or {}
            psPrices[itemID][#psPrices[itemID] + 1] = entry.p
            if type(entry.r10) == "number" and entry.r10 > 0 then
              psRates[itemID] = psRates[itemID] or {}
              psRates[itemID][#psRates[itemID] + 1] = entry.r10
            end
            if (p.seen or 0) > (psSeen[itemID] or 0) then psSeen[itemID] = p.seen or now end
          end
        end
      end
    end
  end
  db.foreverHints = { cr = hintsCr, bounds = hintsBounds }
  -- Custom recipes: drop peer rows that lost agreement, add the agreed ones.
  for spell, row in pairs(db.customRecipes) do
    if type(row) == "table" and row.peer and not row.legacy and Winner(crVotes[spell]) ~= RecipeSig(row) then
      db.customRecipes[spell] = nil
      local live = ns.Recipes and ns.Recipes[spell]
      if live and (live == row or live.baseRecipe == row) then ns.Recipes[spell], recipesChanged = nil, true end
    end
  end
  for spell, votes in pairs(crVotes) do
    local _, src = Winner(votes)
    if src and not db.customRecipes[spell] and not (ns.Recipes and ns.Recipes[spell]) then
      local row = { src[1], src[2], src[3], src[4], src[5], src[6], src[7], peer = true, quorum = true }
      db.customRecipes[spell] = row
      if ns.Recipes then ns.Recipes[spell], recipesChanged = row, true end
    end
  end
  -- Bounds: strip peer-filled values, then fill again from agreed values only.
  for spell, b in pairs(db.recipeBounds) do
    if type(b) == "table" then
      if (b.peer or b.py) and not b.legacyY then b.y, b[1], b.py = nil, nil, nil end
      if (b.peer or b.pg) and not b.legacyG then b.g, b[2], b.pg = nil, nil, nil end
      b.quorum = nil
      if not (Pos(b.y) or Pos(b[1]) or Pos(b.g) or Pos(b[2])) then db.recipeBounds[spell] = nil end
    end
  end
  local spells = {}
  for spell in pairs(yVotes) do spells[spell] = true end
  for spell in pairs(gVotes) do spells[spell] = true end
  for spell in pairs(spells) do
    local py, by = Winner(yVotes[spell])
    local pg, bg = Winner(gVotes[spell])
    if ns.Recipes and ns.Recipes[spell] and (py or pg) and not (py and pg and py > pg) then
      local loc = db.recipeBounds[spell]
      if loc and not ns.BoundIsCurrent(loc) then loc = nil end -- an outdated local bound gives way
      if not loc then
        db.recipeBounds[spell] = { y = py, g = pg, b = math.max(by or 0, bg or 0), peer = true, quorum = true }
      else
        local ly, lg = Pos(loc.y) or Pos(loc[1]), Pos(loc.g) or Pos(loc[2])
        if not ly and py and (not lg or py <= lg) then loc.y, loc.py, loc.quorum = py, true, true end
        if not lg and pg and (not ly or pg >= ly) then loc.g, loc.pg, loc.quorum = pg, true, true end
      end
    end
  end
  -- Compact P2P price/velocity sketch consensus (trimmed interquartile median, >= 3 distinct senders).
  local sketch = {}
  local hadSketch = next(db.foreverPriceSketch) ~= nil
  for itemID, vals in pairs(psPrices) do
    local medP = TrimmedMedian(vals)
    if medP and medP >= 1 then
      local rVals = psRates[itemID]
      local medR10 = rVals and TrimmedMedian(rVals) or nil
      sketch[itemID] = { p = medP, r = medR10 and (medR10 / 10) or nil, n = #vals, t = psSeen[itemID] or now }
    end
  end
  db.foreverPriceSketch = sketch
  local hasSketchNow = next(sketch) ~= nil
  if ns.ClearPriceMemo then ns.ClearPriceMemo() end
  if (hasSketchNow or hadSketch) and ns.DetectPriceSource then ns.DetectPriceSource() end
  if ns.LoadCustomRecipes then ns.LoadCustomRecipes() end
  if recipesChanged and ns.InvalidateProducers then ns.InvalidateProducers() end
  if ns.ApplyRecipeBounds then ns.ApplyRecipeBounds() end
end

-- Forget a player's shared game data too (Manage group > Forget).
function FDB.ForgetPeer(peerID)
  local db = DB()
  if not db.foreverPeers[peerID] then return end
  db.foreverPeers[peerID] = nil
  FDB.ApplyConsensus()
  if ns.InvalidateDECache then ns.InvalidateDECache() end
end

-- Strict validation of an incoming P2P ForeverDB packet into the sender's store (one per sender
-- name: a new account id from the same character replaces the old store).
-- Blocks L1..<15 alt Sybils (`MIN_SENDER_LEVEL = 15`) and strips 2-hop `msg.qcr`/`msg.qb` from voting.
function FDB.OnRemote(peerID, msg, sender, senderLevel, dist)
  if not (ComradeCraftDB and peerID and type(msg) == "table" and ns.Sync) then return false end
  local lvl = tonumber(senderLevel) or FDB.ResolveSenderLevel(peerID, sender, msg)
  if lvl ~= nil and lvl < MIN_SENDER_LEVEL then
    return false
  end
  local Num, Str = ns.Sync.Num, ns.Sync.Str
  local db = DB()
  for id, p in pairs(db.foreverPeers) do
    if sender and id ~= peerID and type(p) == "table" and p.from == sender then db.foreverPeers[id] = nil end
  end
  local store = {
    bounds = {}, qbHints = {}, drops = {}, vendors = {}, de = {}, cr = {}, qcrHints = {}, ps = {},
    seen = time(), from = sender, level = lvl, dist = dist,
  }
  local added = 0
  -- 0. Custom WoW Forever recipes: ONLY direct 1-hop `msg.cr` votes; 2-hop `msg.qcr` stored strictly as unvoted hint!
  local function ParseCustomMap(tbl, dst)
    local cnt = 0
    for spell, x in pairs(type(tbl) == "table" and tbl or {}) do
      spell = Num(spell, 1, 2 ^ 24)
      if spell and not dst[spell] and type(x) == "table" and cnt < MAX_CUSTOM then
        local line = Num(x[1], 1, 2 ^ 24)
        local yv = Num(x[2], 1, MAX_SKILL)
        local gv = Num(x[3], yv or 1, MAX_SKILL)
        local gain = Num(x[4], 1, 10) or 1
        local outItem = Num(x[5], 0, 2 ^ 24) or 0
        local yield = Num(x[6], 1, 100) or 1
        local rawR = type(x[7]) == "table" and x[7] or nil
        if line and yv and gv and rawR and #rawR >= 2 and #rawR <= 16 and (#rawR % 2 == 0) then
          local reag, okR = {}, true
          for i = 1, #rawR, 2 do
            local rid, rq = Num(rawR[i], 1, 2 ^ 24), Num(rawR[i + 1], 1, 1000)
            if not (rid and rq) then okR = false break end
            reag[#reag + 1] = rid
            reag[#reag + 1] = rq
          end
          if okR and #reag >= 2 then
            dst[spell] = { line, yv, gv, gain, outItem, yield, reag }
            cnt = cnt + 1
            added = added + 1
          end
        end
      end
    end
  end
  ParseCustomMap(msg.cr, store.cr)
  ParseCustomMap(msg.qcr, store.qcrHints)
  -- 1. Verified Forever skill bounds: ONLY direct 1-hop `msg.b` votes; 2-hop `msg.qb` stored strictly as unvoted hint!
  local function ParseBoundsMap(tbl, dst, allowHintSpell)
    local cnt = 0
    for spell, x in pairs(type(tbl) == "table" and tbl or {}) do
      spell = Num(spell, 1, 2 ^ 24)
      local knownSpell = spell and ((ns.Recipes and ns.Recipes[spell]) or store.cr[spell] or (allowHintSpell and store.qcrHints[spell]))
      if spell and not dst[spell] and knownSpell and type(x) == "table" and cnt < MAX_BOUNDS then
        local yv, gv = Num(x[1], 0, MAX_SKILL), Num(x[2], 0, MAX_SKILL) -- 0 = half not observed
        local bv = Num(x[3], 1, MaxBuild()) -- a far-future build would never go stale
        if bv and yv and gv and (yv > 0 or gv > 0) and not (gv > 0 and yv > gv) then
          dst[spell] = { y = yv > 0 and yv or nil, g = gv > 0 and gv or nil, b = bv }
          cnt = cnt + 1
          added = added + 1
        end
      end
    end
  end
  ParseBoundsMap(msg.b, store.bounds, false)
  ParseBoundsMap(msg.qb, store.qbHints, true)
  -- 2. Observed Forever mob/rare drops.
  local nd = 0
  for itemID, x in pairs(type(msg.d) == "table" and msg.d or {}) do
    itemID = Num(itemID, 1, 2 ^ 24)
    if itemID and type(x) == "table" and nd < MAX_DROPS then
      local dc = Num(x[1], 1, 10000)
      local kc = Num(x[2], 1, 1000000)
      if dc and kc and kc >= dc then
        store.drops[itemID] = {
          d = dc, k = kc, npc = Num(x[3], 0, 2 ^ 24) or 0,
          name = Str(x[4], 64) or nil, map = Num(x[5], 0, 10000) or 0,
          x = Num(x[6], 0, 100) or 0, y = Num(x[7], 0, 100) or 0,
          rare = x[8] == 1 and true or nil,
        }
        nd = nd + 1
        added = added + 1
      end
    end
  end
  -- 3. Verified Forever vendor recipe spots.
  local nv = 0
  for itemID, x in pairs(type(msg.ve) == "table" and msg.ve or {}) do
    itemID = Num(itemID, 1, 2 ^ 24)
    if itemID and type(x) == "table" and nv < MAX_VENDORS then
      local map = Num(x[3], 1, 10000)
      local name = Str(x[2], 64)
      if map and name then
        store.vendors[itemID] = {
          npc = Num(x[1], 0, 2 ^ 24) or 0, name = name, map = map,
          x = Num(x[4], 0, 100) or 0, y = Num(x[5], 0, 100) or 0,
          cost = Num(x[6], 0, 1e9) or 0,
          fac = (x[7] == "A" or x[7] == "H" or x[7] == "N") and x[7] or nil,
        }
        nv = nv + 1
        added = added + 1
      end
    end
  end
  -- 4. Calibrated Forever disenchant bucket aggregates ({ [bucketKey] = { count, { [matID] = totalQty } } }).
  local nde = 0
  -- (buckets from older peers, without dv, put reqLevel 0 items at level 1: ignored)
  store.dv = ns.DE_KEY_VERSION
  for bkey, x in pairs(msg.dv == ns.DE_KEY_VERSION and type(msg.de) == "table" and msg.de or {}) do
    bkey = Str(bkey, 24)
    if bkey and bkey:match("^%d+:%d+:%d+$") and type(x) == "table" and nde < MAX_DE then
      local cnt = Num(x[1], 1, 100000)
      if cnt and type(x[2]) == "table" then
        local mats, nm = {}, 0
        for mid, mq in pairs(x[2]) do
          mid, mq = Num(mid, 1, 2 ^ 24), Num(mq, 1, 1000000)
          if mid and mq and nm < 10 then mats[mid] = mq nm = nm + 1 end
        end
        if nm > 0 then
          store.de[bkey] = { n = cnt, mats = mats }
          nde = nde + 1
          added = added + 1
        end
      end
    end
  end
  -- 5. Station spots ({ [focus] = { { uiMap, x, y } } }) and npcs ({ [npc] = { fac, uiMap, x, y } }).
  local nst = 0
  store.stations = {}
  for focus, list in pairs(type(msg.st) == "table" and msg.st or {}) do
    focus = Num(focus, 1, 2 ^ 24)
    if focus and focus ~= 4 then
      for _, s in ipairs(type(list) == "table" and list or {}) do
        local m = type(s) == "table" and Num(s[1], 1, 100000)
        local x, y = m and Num(s[2], 0, 100), m and Num(s[3], 0, 100)
        if m and x and y and nst < MAX_STATION_SPOTS then
          store.stations[focus] = store.stations[focus] or {}
          table.insert(store.stations[focus], { m, x, y })
          nst = nst + 1
          added = added + 1
        end
      end
    end
  end
  local nnp = 0
  store.npcs = {}
  for npc, x in pairs(type(msg.np) == "table" and msg.np or {}) do
    npc = Num(npc, 1, 2 ^ 24)
    local fac = type(x) == "table" and (x[1] == "A" or x[1] == "H" or x[1] == "N") and x[1]
    if npc and fac and nnp < MAX_NPCS then
      local m = Num(x[2], 1, 100000)
      store.npcs[npc] = { fac = fac, map = m, x = m and Num(x[3], 0, 100), y = m and Num(x[4], 0, 100) }
      nnp = nnp + 1
      added = added + 1
    end
  end
  -- 6. Compact Top-150 crafting reagent price + Demand.lua loRate sketch ({ [itemID] = { unitPrice, loRateX10 } }).
  local nps = 0
  for itemID, x in pairs(type(msg.ps) == "table" and msg.ps or {}) do
    itemID = Num(itemID, 1, 2 ^ 24)
    if itemID and type(x) == "table" and nps < MAX_PRICE_SKETCH then
      local up = Num(x[1], 1, 1e9)
      local r10 = Num(x[2], 0, 1000000) or 0
      if up then
        store.ps[itemID] = { p = up, r10 = r10 }
        nps = nps + 1
        added = added + 1
      end
    end
  end
  db.foreverPeers[peerID] = store
  FDB.ApplyConsensus()
  if ns.InvalidateDECache then ns.InvalidateDECache() end
  if ns.InvalidateSourceCaches then ns.InvalidateSourceCaches() end
  return added > 0
end

-- Sends local Forever observations to one peer (cooldown-gated), to GUILD once per session,
-- or to PARTY/INSTANCE_CHAT (5m cooldown, gated by settings.partySync).
function FDB.SendToPeer(peerID, targetName)
  if not (ns.Sync and peerID and targetName) then return end
  local now = time()
  if now - (lastSentPeer[peerID] or 0) < PEER_COOLDOWN then return end
  local payload = FDB.Payload(true)
  if not payload then return end
  lastSentPeer[peerID] = now
  ns.Sync.Send(payload, "WHISPER", targetName)
  return true
end

function FDB.BroadcastGuild()
  if guildSent or not (ns.Sync and IsInGuild and IsInGuild()) then return end
  if ComradeCraftDB and ComradeCraftDB.settings and ComradeCraftDB.settings.guildPing == false then return end
  if not FDB.PartySyncOn() then return end
  local payload = FDB.Payload(true)
  if not payload then return end
  guildSent = true
  ns.Sync.Send(payload, "GUILD")
  return true
end

function FDB.BroadcastParty(nowOverride)
  if not (ns.Sync and FDB.PartySyncOn()) then return nil end
  local now = tonumber(nowOverride) or time()
  if (now - lastSentParty) < PARTY_COOLDOWN then return nil end
  local chan
  if IsInGroup and LE_PARTY_CATEGORY_INSTANCE and IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then
    chan = "INSTANCE_CHAT"
  elseif IsInGroup and IsInGroup() then
    chan = "PARTY"
  end
  if not chan then return nil end
  local payload = FDB.Payload(true)
  if not payload then return nil end
  lastSentParty = now
  ns.Sync.Send(payload, chan)
  return true, chan
end

-- "Share now" (Manage group): guild once per session, party/instance once per 5 min, each group member once per 5 min.
-- Returns how many messages went out, and says so when none did.
function FDB.ShareNow()
  local n = (FDB.BroadcastGuild() and 1 or 0) + (FDB.BroadcastParty() and 1 or 0)
  for id, p in pairs(ComradeCraftDB and ComradeCraftDB.peers or {}) do
    if p.included and p.name and FDB.SendToPeer(id, p.name) then n = n + 1 end
  end
  ns.Print(n > 0 and L["sync: sent to the players in your group"]
    or L["Nothing sent: already shared recently, or nothing to share yet."])
  return n
end

-- Summary counts for UI (Manage group) and /comrade forever.
function FDB.Stats()
  local nb, nd, nv, np, ncr, nde = 0, 0, 0, 0, 0, 0
  if not ComradeCraftDB then return 0, 0, 0, 0, 0, 0 end
  for _ in pairs(ComradeCraftDB.recipeBounds or {}) do nb = nb + 1 end
  for _ in pairs(ComradeCraftDB.customRecipes or {}) do ncr = ncr + 1 end
  local dSeen, vSeen = {}, {}
  for id in pairs(ComradeCraftDB.foreverDrops or {}) do dSeen[id] = true end
  for id in pairs(ComradeCraftDB.foreverVendors or {}) do vSeen[id] = true end
  if ComradeCraftDB.disenchants and ComradeCraftDB.disenchants.raw then
    nde = #ComradeCraftDB.disenchants.raw
  end
  for _, p in pairs(ComradeCraftDB.foreverPeers or {}) do
    np = np + 1
    for id in pairs(p.drops or {}) do dSeen[id] = true end
    for id in pairs(p.vendors or {}) do vSeen[id] = true end
    for _, st in pairs(p.de or {}) do nde = nde + (st.n or 0) end
  end
  for _ in pairs(dSeen) do nd = nd + 1 end
  for _ in pairs(vSeen) do nv = nv + 1 end
  return nb, nv, nd, np, ncr, nde
end

ns.On("MERCHANT_SHOW", function() FDB.ObserveNpcFaction() FDB.ObserveMerchant() end)
ns.On("TRAINER_SHOW", function() FDB.ObserveNpcFaction() end)
ns.On("GOSSIP_SHOW", function() FDB.ObserveNpcFaction() end)
ns.On("LOOT_READY", function() FDB.ObserveLoot() end)
ns.On("GROUP_ROSTER_UPDATE", function()
  if not ComradeCraftDB then return end
  if C_Timer and C_Timer.After then C_Timer.After(5, FDB.BroadcastParty) else FDB.BroadcastParty() end
end)
ns.On("PLAYER_LOGIN", function()
  if not ComradeCraftDB then return end
  FDB.ApplyConsensus()
  if C_Timer and C_Timer.After then C_Timer.After(25, FDB.BroadcastGuild) end
end)

ns.commands.forever = function()
  local nb, nv, nd, np = FDB.Stats()
  ns.Print(L["Forever P2P DB: %d recipe bounds, %d vendors, %d drops (from %d peers)."]:format(nb, nv, nd, np))
end
