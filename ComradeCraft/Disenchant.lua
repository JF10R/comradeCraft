-- Disenchant: records what each disenchant really yields on Forever (item level, quality,
-- armor/weapon -> mats), to replace the Classic yield table with measurements over time.
-- The source item is found by diffing the bags around the cast (no API names it reliably).
local _, ns = ...

local DISENCHANT = 13262
local MAX_RAW = 1000
local WINDOW = 15 -- seconds from the cast to the loot
local SELL_RATIO = 1.5 -- suggest selling when the AH value beats the disenchant value by this much

-- Expected yields by REQUIRED level (Forever is keyed that way; source: wow-professions.com
-- Forever disenchanting guide, cross-checked with warcraft.wiki.gg Disenchanting_tables).
-- Uncommon armor ~75% dust / 20% essence, weapons the reverse, plus a small shard chance;
-- rare = 1 shard; epic = shards (or a Nexus Crystal from level 51). Unverified on Forever:
-- the logged disenchants above are there to check it.
-- { maxReqLevel, dust, dustMin, dustMax, essence, essMin, essMax, shard, uncommonShardChance }
local BANDS = {
  { 10, 10940, 1, 2, 10938, 1, 2, 10978, 0 },
  { 15, 10940, 2, 3, 10939, 1, 2, 10978, 0.05 },
  { 20, 10940, 4, 6, 10998, 1, 2, 10978, 0.10 },
  { 25, 11083, 1, 2, 11082, 1, 2, 11084, 0.05 },
  { 30, 11083, 2, 5, 11134, 1, 2, 11138, 0.05 },
  { 35, 11137, 1, 2, 11135, 1, 2, 11139, 0.05 },
  { 40, 11137, 2, 5, 11174, 1, 2, 11177, 0.05 },
  { 45, 11176, 1, 2, 11175, 1, 2, 11178, 0.05 },
  { 50, 11176, 2, 5, 16202, 1, 2, 14343, 0.05 },
  { 55, 16204, 1, 2, 16203, 1, 2, 14344, 0.05 },
  { 60, 16204, 2, 5, 16203, 1, 3, 14344, 0.05 },
}
local NEXUS = 20725
ns.ENCHANTING = 333

-- Facts needed to judge an item; nil until the client has it cached.
local function Facts(item)
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local name, _, quality, ilvl, reqLevel, _, _, _, equipLoc, _, sellPrice, classID, subclassID
  if get then
    name, _, quality, ilvl, reqLevel, _, _, _, equipLoc, _, sellPrice, classID, subclassID = get(item)
  end
  local m = not name and ns.ItemMeta and ns.ItemMeta[item]
  local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
  if m and instant then -- cold cache: class/slot are instant, levels from ItemSparse
    local _, _, _, eq, _, cls, sub = instant(item)
    local p = ns.ItemPrices and ns.ItemPrices[item]
    if cls then
      name, quality, ilvl, reqLevel, equipLoc, classID, subclassID = "", m[2], m[3], m[4], eq, cls, sub
      sellPrice = p and p[1] or 0
    end
  end
  if not name then return nil end
  return { name = name, quality = quality or 0, reqLevel = reqLevel or 0, equipLoc = equipLoc or "",
    sellPrice = sellPrice or 0, classID = classID, subclassID = subclassID, level = ns.DELevel(reqLevel, ilvl) }
end

-- Level that picks the DE band: required level, or item level when it has none (reqLevel 0).
function ns.DELevel(reqLevel, ilvl)
  if (tonumber(reqLevel) or 0) > 0 then return reqLevel end
  return tonumber(ilvl) or 0
end

-- Bucket key "quality:maxReqLevel:isWeapon" for empirical Forever DE calibration.
ns.DE_KEY_VERSION = 2 -- sent as "dv" in ForeverDB; peer buckets without it are ignored
local DE_MIN_SAMPLES = 5
local deCache, deCacheLocalOnly

function ns.InvalidateDECache()
  deCache, deCacheLocalOnly = nil, nil
end

local function BandMax(reqLevel)
  for _, b in ipairs(BANDS) do
    if (reqLevel or 0) <= b[1] then return b[1], b end
  end
  local last = BANDS[#BANDS]
  return last[1], last
end

-- Aggregates logged local (and optionally peer ForeverDB) disenchant outcomes per bucket.
function ns.DisenchantBucketStats(localOnly)
  if localOnly and deCacheLocalOnly then return deCacheLocalOnly end
  if not localOnly and deCache then return deCache end
  local acc = {}
  local function Push(bkey, n, mats)
    local a = acc[bkey]
    if not a then a = { n = 0, mats = {} } acc[bkey] = a end
    a.n = a.n + n
    for mid, q in pairs(mats or {}) do a.mats[mid] = (a.mats[mid] or 0) + q end
  end
  local raw = ComradeCraftDB and ComradeCraftDB.disenchants and ComradeCraftDB.disenchants.raw
  for _, e in ipairs(raw or {}) do
    if type(e) == "table" and e.quality and e.loot then
      local bmax = BandMax(ns.DELevel(e.reqLevel, e.ilvl))
      local isWep = e.classID == 2 and 1 or 0
      local bkey = ("%d:%d:%d"):format(e.quality, bmax, isWep)
      Push(bkey, 1, e.loot)
    end
  end
  if not localOnly and ComradeCraftDB and ComradeCraftDB.foreverPeers then
    for _, p in pairs(ComradeCraftDB.foreverPeers) do
      if type(p) == "table" and p.dv == ns.DE_KEY_VERSION and type(p.de) == "table" then
        for bkey, st in pairs(p.de) do -- older keys mis-bucket reqLevel 0
          if type(st) == "table" and (st.n or 0) > 0 then Push(bkey, st.n, st.mats) end
        end
      end
    end
  end
  if localOnly then deCacheLocalOnly = acc else deCache = acc end
  return acc
end

-- Expected mats of one disenchant: { [itemID] = expected count }, or nil if not disenchantable.
-- Uses empirical Forever averages (local + peer ForeverDB) once a bucket reaches DE_MIN_SAMPLES.
function ns.DisenchantYield(item)
  local f = Facts(item)
  if not (f and (f.classID == 2 or f.classID == 4) and f.quality >= 2 and f.quality <= 4) then return nil end
  local bmax, band = BandMax(f.level)
  local isWep = f.classID == 2 and 1 or 0
  local bkey = ("%d:%d:%d"):format(f.quality, bmax, isWep)
  local stats = ns.DisenchantBucketStats(false)
  local st = stats and stats[bkey]
  if st and st.n >= DE_MIN_SAMPLES and next(st.mats) then
    local out = {}
    for mid, total in pairs(st.mats) do out[mid] = total / st.n end
    return out, true, st.n
  end
  local out = {}
  if f.quality == 2 then
    local weapon = f.classID == 2
    local pDust, pEss = weapon and 0.20 or 0.75, weapon and 0.75 or 0.20
    out[band[2]] = pDust * (band[3] + band[4]) / 2
    out[band[5]] = pEss * (band[6] + band[7]) / 2
    if band[9] > 0 then out[band[8]] = band[9] end
  elseif f.quality == 3 then
    out[band[8]] = 1
  else
    if band[1] > 50 then out[NEXUS] = 1 else out[band[8]] = 3 end
  end
  return out, false, st and st.n or 0
end

-- Enchanting skill needed to disenchant an item (Classic table, keyed by required level as on
-- Forever; approximate). nil until the client has the item cached.
local DE_SKILL = { { 15, 1 }, { 20, 25 }, { 25, 50 }, { 30, 75 }, { 35, 100 }, { 40, 125 },
  { 45, 150 }, { 50, 175 }, { 55, 200 } }
function ns.DisenchantSkill(item)
  local f = Facts(item)
  if not f then return nil end
  for _, b in ipairs(DE_SKILL) do
    if f.level <= b[1] then return b[2] end
  end
  return 225
end

-- AH value of an item's expected disenchant mats (our yield table), or nil without prices
-- or when the item cannot be disenchanted.
function ns.DisenchantEstimate(item)
  local y = ns.DisenchantYield(item)
  if not y then return nil end
  local v = 0
  for mat, n in pairs(y) do
    local cost = ns.BuyCost(mat, n)
    if not cost then return nil end
    v = v + cost
  end
  return v
end

-- Inventory type number of an item (9 = wrist, 5 = chest, ...), for enchant targets.
local INVTYPE = { INVTYPE_HEAD = 1, INVTYPE_NECK = 2, INVTYPE_SHOULDER = 3, INVTYPE_BODY = 4, INVTYPE_CHEST = 5,
  INVTYPE_WAIST = 6, INVTYPE_LEGS = 7, INVTYPE_FEET = 8, INVTYPE_WRIST = 9, INVTYPE_HAND = 10, INVTYPE_FINGER = 11,
  INVTYPE_TRINKET = 12, INVTYPE_WEAPON = 13, INVTYPE_SHIELD = 14, INVTYPE_RANGED = 15, INVTYPE_CLOAK = 16,
  INVTYPE_2HWEAPON = 17, INVTYPE_ROBE = 20, INVTYPE_WEAPONMAINHAND = 21, INVTYPE_WEAPONOFFHAND = 22,
  INVTYPE_HOLDABLE = 23, INVTYPE_THROWN = 25, INVTYPE_RANGEDRIGHT = 26 }

local function Bit(mask, n) return math.floor(mask / 2 ^ n) % 2 == 1 end

-- Advice for each disenchantable item in a character's bags:
-- { item, verdict = "target"|"gear"|"sell"|"disenchant", to = key, yield = {..}, useful = bool,
--   enchanter = key }. A recipe can be cast on the same item again and again, so ONE item per
-- slot the remaining enchanting plan needs is kept, the cheapest.
function ns.BagAdvice(key)
  local chars = ns.AllChars()
  local c = chars[key]
  if not c then return {} end
  local out, candidates = {}, {}
  for item in pairs(c.bags or {}) do
    local y = ns.DisenchantYield(item)
    if y then candidates[#candidates + 1] = { item = item, yield = y, facts = Facts(item) } end
  end
  table.sort(candidates, function(a, b) return a.facts.sellPrice < b.facts.sellPrice end)

  -- Slots the enchanting plan still targets: { { class, mask } }.
  local slots = {}
  local need = c.needs and c.needs[ns.ENCHANTING]
  for _, step in ipairs(need and need.plan or {}) do
    local s = ns.EnchantSlots and ns.EnchantSlots[step.spell]
    if s then slots[#slots + 1] = { class = s[1], mask = s[2], spell = step.spell } end
  end

  -- Enchanters in the group, sorted by rank (highest first), with `key` preferred on tie.
  local enchanters, selfEnchRank = {}, nil
  for k, oc in pairs(chars) do
    for _, p in pairs(oc.professions or {}) do
      if p.skillLine == ns.ENCHANTING then
        local rk = p.rank or 0
        if k == key then selfEnchRank = math.max(selfEnchRank or 0, rk) end
        enchanters[#enchanters + 1] = { key = k, rank = rk }
      end
    end
  end
  table.sort(enchanters, function(a, b)
    if a.rank ~= b.rank then return a.rank > b.rank end
    if (a.key == key) ~= (b.key == key) then return a.key == key end
    return a.key < b.key
  end)
  local function EnchanterFor(reqSkill, bound)
    reqSkill = reqSkill or 1
    if selfEnchRank and selfEnchRank >= reqSkill then return key end
    if bound then return nil end
    for _, en in ipairs(enchanters) do
      if en.rank >= reqSkill then return en.key end
    end
  end

  local function DisenchantValue(y)
    local v, ok = 0, true
    for mat, n in pairs(y) do
      local cost = ns.BuyCost(mat, n)
      if cost then v = v + cost else ok = false end
    end
    return ok and v or nil
  end

  for _, cand in ipairs(candidates) do
    local item, f = cand.item, cand.facts
    local bound = (ns.IsBoP and ns.IsBoP(item)) or (c.bound and c.bound[item])
    local entry = { item = item, yield = cand.yield }
    local inv = INVTYPE[f.equipLoc]
    for i, s in ipairs(slots) do
      local match = ns.GearScore and ns.GearScore.EnchantMatchesItem
        and ns.GearScore.EnchantMatchesItem(s.spell, f.classID, inv, f.subclassID)
        or (inv and f.classID == s.class and Bit(s.mask, inv))
      if match then
        entry.verdict, entry.spell = "target", s.spell
        table.remove(slots, i)
        break
      end
    end
    if not entry.verdict and not bound then
      for other, oc in pairs(chars) do
        if other ~= key and ns.UpgradeFor(item, oc) then
          entry.verdict, entry.to = "gear", other
          break
        end
      end
    end
    if not entry.verdict then
      local reqSkill = ns.DisenchantSkill and ns.DisenchantSkill(item) or 1
      local enchanter = EnchanterFor(reqSkill, bound)
      local de = (ns.DisenchantPrice and ns.DisenchantPrice(item)) or DisenchantValue(cand.yield)
      local ah = not bound and ((ns.ResalePrice and ns.ResalePrice(item)) or (ns.PriceSource and ns.PriceSource(item))) or nil
      if ah and ns.AuctionDeposit then
        local keep = (ns.AHCutMultiplier and ns.AHCutMultiplier()) or ((ns.IsNeutralAH and ns.IsNeutralAH()) and 0.85 or 0.95)
        ah = ah * keep - ns.AuctionDeposit(item) * ns.DepositLoss(item)
      end
      local vendor = f.sellPrice or 0
      if vendor <= 0 and ns.MerchantSell then vendor = ns.MerchantSell(item) or 0 end
      if ah and ah > math.max(de or 0, vendor) * SELL_RATIO and (de or vendor > 0) then
        entry.verdict, entry.ah, entry.de = "sell", ah, de
      elseif enchanter and (not de or de >= vendor) then
        entry.verdict, entry.de = "disenchant", de
        for mat in pairs(cand.yield) do
          for _, oc in pairs(chars) do
            if ns.NeedOf(oc, mat) > 0 then entry.useful = true end
          end
        end
        if not bound and enchanter ~= key then entry.enchanter = enchanter end
      else
        entry = nil
      end
    end
    if entry then out[#out + 1] = entry end
  end
  local order = { target = 1, gear = 2, disenchant = 3, sell = 4 }
  table.sort(out, function(a, b)
    if order[a.verdict] ~= order[b.verdict] then return order[a.verdict] < order[b.verdict] end
    return (a.useful and 1 or 0) > (b.useful and 1 or 0)
  end)
  return out
end

local pending -- { t, before = bag snapshot, loot = { [itemID] = n } }

local function DB()
  if type(ComradeCraftDB.disenchants) ~= "table" then ComradeCraftDB.disenchants = {} end
  ComradeCraftDB.disenchants.raw = ComradeCraftDB.disenchants.raw or {}
  return ComradeCraftDB.disenchants
end

local function ItemFacts(item)
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local name, _, quality, ilvl, reqLevel, _, _, _, _, _, _, classID = get(item)
  return name and { quality = quality, ilvl = ilvl, reqLevel = reqLevel or 0, classID = classID } or nil
end

-- Pure: the disenchantable item that went missing between two snapshots (count dropped), ignoring loot.
function ns.DisenchantedItem(before, after, loot)
  local fallback
  for item, n in pairs(before) do
    if (after[item] or 0) < n and not (loot and loot[item]) then
      local f = Facts(item)
      if f and f.classID then
        if (f.classID == 2 or f.classID == 4) and (f.quality or 0) >= 2 and (f.quality or 0) <= 4 then
          return item
        end
      elseif not fallback then
        fallback = item
      end
    end
  end
  return fallback
end

local function Finish(p)
  p = p or pending
  if pending == p then pending = nil end
  if not (p and p.loot and next(p.loot)) then return end
  local source = ns.DisenchantedItem(p.before, ns.ScanBagContents(), p.loot)
  if not source then return end
  local facts = ItemFacts(source) or {}
  local raw = DB().raw
  raw[#raw + 1] = { item = source, ilvl = facts.ilvl, reqLevel = facts.reqLevel, quality = facts.quality,
    classID = facts.classID, loot = p.loot, t = time() }
  if #raw > MAX_RAW then table.remove(raw, 1) end
  ns.InvalidateDECache()
  ns.Log(("disenchant: item %d -> %d result types"):format(source, (function()
    local n = 0
    for _ in pairs(p.loot) do n = n + 1 end
    return n
  end)()))
end

ns.On("UNIT_SPELLCAST_START", function(unit, guid, spell)
  if unit == "player" and spell == DISENCHANT and ComradeCraftDB then
    pending = { t = time(), guid = guid, before = ns.ScanBagContents() }
  end
end)

-- A cancelled cast leaves no sample: a loot window opened later must not be logged as its result.
local function Mine(unit, guid, spell)
  return unit == "player" and spell == DISENCHANT and pending and pending.guid == guid
end
ns.On("UNIT_SPELLCAST_SUCCEEDED", function(unit, guid, spell)
  if Mine(unit, guid, spell) then pending.ok = true end
end)
for _, ev in ipairs({ "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_FAILED" }) do
  ns.On(ev, function(unit, guid, spell) if Mine(unit, guid, spell) and not pending.ok then pending = nil end end)
end
-- STOP also ends a cast that succeeds, and may come before SUCCEEDED: decide a moment later.
ns.On("UNIT_SPELLCAST_STOP", function(unit, guid, spell)
  if not Mine(unit, guid, spell) or pending.ok then return end
  local p = pending
  local function check() if pending == p and not p.ok then pending = nil end end
  if C_Timer then C_Timer.After(0.2, check) else check() end
end)

ns.On("LOOT_OPENED", function()
  if not pending or time() - pending.t > WINDOW then return end
  local loot = {}
  for i = 1, (GetNumLootItems and GetNumLootItems()) or 0 do
    local link = GetLootSlotLink and GetLootSlotLink(i)
    if link and issecretvalue and issecretvalue(link) then link = nil end
    local id = type(link) == "string" and tonumber(link:match("item:(%d+)"))
    local _, _, qty = GetLootSlotInfo(i)
    if qty and issecretvalue and issecretvalue(qty) then qty = nil end
    if id then loot[id] = (loot[id] or 0) + (qty or 1) end
  end
  pending.loot = loot
end)

-- The source item leaves the bags when the loot window closes (auto-loot included).
ns.On("LOOT_CLOSED", function()
  local p = pending
  if p and p.loot and C_Timer then
    if pending == p then pending = nil end
    C_Timer.After(0.5, function() Finish(p) end)
  end
end)
