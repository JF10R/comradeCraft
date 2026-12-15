-- Sync: peer-to-peer sharing over addon messages (AceComm), no server.
--   PING:  presence only (account id), once at login on the GUILD channel; can be turned off.
--   HELLO: summaries of the characters the player chose to share; whispered ONLY to players
--          the player added, at login and at most once a minute after a shared change.
--   REQ:   asks for full records that changed. DATA: one full record (shared characters only).
--   DIR:   guild directory entry ("G", Directory.lua): professions and recipes of listed characters.
-- Privacy: nothing about a character leaves the client unless it is marked shared (full record,
-- only to added players) or listed (professions and recipes, only to the guild). Everything
-- received is validated before it is stored.
local _, ns = ...
local L = ns.L

local PREFIX = "ComradeCraft"
local PROTO = 1
local HELLO_DEBOUNCE = 60   -- seconds between a local meta change and the next HELLO
local STOCK_DEBOUNCE = 15   -- seconds between a stock-only change and a lightweight Stock Delta ("S")
local REPLY_COOLDOWN = 30   -- seconds between two HELLO replies to the same peer
local MAX_CHARS, MAX_PROFS, MAX_RECIPES, MAX_ITEMS, MAX_FARM, MAX_TRANSIT = 50, 20, 3000, 2000, 40, 30
local MAX_SKEW = 86400                    -- a remote `updated` later than now + 1 day is rejected
local MAX_STUBS, STUB_TTL = 50, 30 * 86400 -- players not in the group: name and last seen only

local Sync = {}
ns.Sync = Sync
Sync.PROTO = PROTO

-- Encoding --------------------------------------------------------------------------------

local function Libs()
  local LS = LibStub and LibStub("LibSerialize", true)
  local LD = LibStub and LibStub("LibDeflate", true)
  return LS, LD
end

local function HasNativeEncoding()
  return type(C_EncodingUtil) == "table"
    and type(C_EncodingUtil.CompressString) == "function"
    and type(C_EncodingUtil.DecompressString) == "function"
end

local function CompressionMethodDeflate()
  return Enum and Enum.CompressionMethod and Enum.CompressionMethod.Deflate or nil
end

function Sync.Encode(msg)
  local LS, LD = Libs()
  if not LS then return nil end
  local raw = LS:Serialize(msg)
  if type(raw) ~= "string" then return nil end
  if HasNativeEncoding() then
    local okC, comp = pcall(C_EncodingUtil.CompressString, raw, CompressionMethodDeflate())
    if okC and type(comp) == "string" then
      if type(C_EncodingUtil.EncodeBase64) == "function" then
        local okB, b64 = pcall(C_EncodingUtil.EncodeBase64, comp)
        if okB and type(b64) == "string" then return "!E1:" .. b64 end
      elseif LD then
        return LD:EncodeForWoWAddonChannel(comp)
      end
    end
  end
  if not LD then return nil end
  return LD:EncodeForWoWAddonChannel(LD:CompressDeflate(raw))
end

-- Wire caps: <= 2048 B on GUILD/PARTY/INSTANCE_CHAT, <= 12 KB on friend WHISPER DATA.
Sync.MAX_WIRE_PUBLIC = 2048
Sync.MAX_WIRE_DATA = 12 * 1024
Sync.MAX_WIRE, Sync.MAX_INFLATED = 12 * 1024, 96 * 1024

function Sync.Decode(text, dist)
  local LS, LD = Libs()
  if not (LS and type(text) == "string") then return nil end
  local isPublic = (dist == "GUILD" or dist == "PARTY" or dist == "INSTANCE_CHAT")
  local maxWire = isPublic and Sync.MAX_WIRE_PUBLIC or Sync.MAX_WIRE
  if #text > maxWire then return nil end
  local raw = nil
  if text:sub(1, 4) == "!E1:" then
    if not (HasNativeEncoding() and type(C_EncodingUtil.DecodeBase64) == "function") then return nil end
    local okB, comp = pcall(C_EncodingUtil.DecodeBase64, text:sub(5))
    if okB and type(comp) == "string" then
      local okD, dec = pcall(C_EncodingUtil.DecompressString, comp, CompressionMethodDeflate())
      if okD and type(dec) == "string" then raw = dec end
    end
  else
    if not LD then return nil end
    local compressed = LD:DecodeForWoWAddonChannel(text)
    if type(compressed) == "string" then
      if HasNativeEncoding() then
        local okD, dec = pcall(C_EncodingUtil.DecompressString, compressed, CompressionMethodDeflate())
        if okD and type(dec) == "string" then raw = dec end
      end
      if not raw then
        raw = LD:DecompressDeflate(compressed)
      end
    end
  end
  if type(raw) ~= "string" or #raw > Sync.MAX_INFLATED then return nil end
  local ok, msg = LS:Deserialize(raw)
  return ok and type(msg) == "table" and msg or nil
end

-- Validation (everything from the network goes through these) ----------------------------

local function Num(v, lo, hi)
  v = tonumber(v)
  if v and v == v and v >= lo and v <= hi then return math.floor(v) end
end

local function Str(v, maxLen)
  if type(v) == "string" and #v > 0 and #v <= maxLen and not v:find("[%c|]") then return v end
end

local function Class(v)
  v = Str(v, 16)
  return v and v:match("^[A-Z]+$") and v or nil
end
Sync.Num, Sync.Str, Sync.Class = Num, Str, Class

-- Skill-up totals per color ({ [color] = { n, gained, expected } }), for the shared calibration.
local COLORS = { orange = true, yellow = true, green = true, grey = true }
function Sync.CleanSkillups(s)
  if type(s) ~= "table" then return nil end
  local out = {}
  for color, x in pairs(s) do
    if COLORS[color] and type(x) == "table" then
      local n = Num(x[1], 0, 1000000)
      local gained = Num(x[2], 0, n or 0)
      local expected = tonumber(x[3])
      if n and gained and expected and expected == expected and expected >= 0 and expected <= n then
        out[color] = { n = n, gained = gained, expected = expected }
      end
    end
  end
  return out
end

local function SkillupTotals()
  local s = ComradeCraftDB and ComradeCraftDB.skillups
  if type(s) ~= "table" or type(s.colors) ~= "table" then return nil end
  local out = {}
  for color, c in pairs(s.colors) do
    if COLORS[color] and type(c) == "table"
      and type(c.n) == "number" and type(c.gained) == "number" and type(c.expected) == "number" then
      out[color] = { c.n, c.gained, c.expected }
    end
  end
  return next(out) and out or nil
end

-- Summary: { u = updated, cl = class, lv = level, ba = bankAlt, p = { [skillLine] = { rank, max, name } } }
function Sync.CleanSummary(s)
  if type(s) ~= "table" then return nil end
  local out = { u = Num(s.u, 0, 2 ^ 31) or 0, cl = Class(s.cl), lv = Num(s.lv, 1, 200),
    sp = Str(s.sp, 40), ba = s.ba and true or nil, p = {} }
  if out.u > time() + MAX_SKEW then out.u = 0 end -- kept (still shared), but never fetched for it
  local n = 0
  for line, x in pairs(type(s.p) == "table" and s.p or {}) do
    line = Num(line, 1, 2 ^ 24)
    if line and type(x) == "table" and n < MAX_PROFS then
      out.p[line] = { Num(x[1], 0, 1000) or 0, Num(x[2], 0, 1000) or 0, Str(x[3], 40) }
      n = n + 1
    end
  end
  return out
end

-- Full record, wire shape: { class, level, updated, bankAlt, professions = { [name] = { rank, max,
-- skillLine, icon } }, known = { [skillLine] = { spellID, ... } }, owned = { [itemID] = n },
-- farm = { [itemID] = target } }.
-- Only spells in our recipe table and items in our price table are kept.
function Sync.CleanRecord(r)
  if type(r) ~= "table" then return nil end
  local out = { class = Class(r.class), level = Num(r.level, 1, 200), updated = Num(r.updated, 0, 2 ^ 31) or 0,
    spec = Str(r.spec, 40), specIcon = Num(r.specIcon, 1, 2 ^ 31) or Str(r.specIcon, 120),
    specOverride = Str(r.specOverride, 24), bankAlt = r.bankAlt and true or nil,
    route = (r.route == "profit" or r.route == "simple") and r.route or nil,
    professions = {}, known = {}, bags = {}, equipped = {} }
  if out.updated > time() + MAX_SKEW then return nil end -- would freeze the owner's real updates
  local reserved = type(r.reserved) == "table" and r.reserved or {}
  -- Planned skill per profession: { [skillLine] = target }.
  local nt = 0
  for line, t in pairs(type(r.targets) == "table" and r.targets or {}) do
    line, t = Num(line, 1, 2 ^ 31), Num(t, 1, 300)
    if line and t and nt < MAX_PROFS then
      out.targets = out.targets or {}
      out.targets[line] = t
      nt = nt + 1
    end
  end
  for slot, item in pairs(type(r.equipped) == "table" and r.equipped or {}) do
    slot, item = Num(slot, 1, 19), Num(item, 1, 2 ^ 31)
    if slot and item then out.equipped[slot] = item end
  end
  local n = 0
  for name, p in pairs(type(r.professions) == "table" and r.professions or {}) do
    name = Str(name, 40)
    if name and type(p) == "table" and n < MAX_PROFS then
      out.professions[name] = { rank = Num(p.rank, 0, 1000) or 0, max = Num(p.max, 0, 1000) or 0,
        skillLine = Num(p.skillLine, 1, 2 ^ 24), icon = Num(p.icon, 1, 2 ^ 31) }
      n = n + 1
    end
  end
  local spells = 0
  for line, list in pairs(type(r.known) == "table" and r.known or {}) do
    line = Num(line, 1, 2 ^ 24)
    if line and type(list) == "table" then
      local set = {}
      for _, spell in ipairs(list) do
        spell = Num(spell, 1, 2 ^ 31)
        local rec = spell and ns.Recipes[spell]
        if rec and rec[1] == line and spells < MAX_RECIPES then
          set[spell] = true
          spells = spells + 1
        end
      end
      out.known[line] = set
    end
  end
  local items = 0
  for item, count in pairs(type(r.owned) == "table" and r.owned or {}) do
    item, count = Num(item, 1, 2 ^ 31), Num(count, 1, 1000000)
    if item and count and (out.bankAlt or ns.ItemPrices[item] or reserved[item]) and items < MAX_ITEMS then
      out.bags[item] = count
      items = items + 1
    end
  end
  -- Active outgoing mail in transit (1h Classic/Forever delay).
  local tr = {}
  local nowS = (GetServerTime and GetServerTime()) or time()
  for _, e in ipairs(type(r.inTransit) == "table" and r.inTransit or {}) do
    if type(e) == "table" and #tr < MAX_TRANSIT then
      local to = Str(e.t or e.to, 80)
      local it = Num(e.i or e.item, 1, 2 ^ 31)
      local q = Num(e.q or e.qty, 1, 1000000)
      local arr = Num(e.a or e.arrives, 1, 2 ^ 31)
      local snt = Num(e.s or e.sent, 0, 2 ^ 31) or math.max(0, (arr or 0) - 3600)
      if to and it and q and arr and arr > nowS and arr <= nowS + 7200 then
        tr[#tr + 1] = { to = ns.RenamedKey and ns.RenamedKey(to) or to, item = it, qty = q, sent = snt, arrives = arr }
      end
    end
  end
  out.inTransit = #tr > 0 and tr or nil
  -- Farming assignments (group plan): positive counts, MAX_FARM at most.
  local farm, nf = {}, 0
  for item, target in pairs(type(r.farm) == "table" and r.farm or {}) do
    item, target = Num(item, 1, 2 ^ 31), Num(target, 1, 1000000)
    if item and target and nf < MAX_FARM then
      farm[item] = target
      nf = nf + 1
    end
  end
  out.farm = nf > 0 and farm or nil
  -- Profession cooldowns: { [spellID] = readyAt }, up to 20 entries.
  local cds, nc = {}, 0
  for spell, readyAt in pairs(type(r.cooldowns) == "table" and r.cooldowns or {}) do
    spell, readyAt = Num(spell, 1, 2 ^ 31), Num(readyAt, 0, 2 ^ 31)
    if spell and readyAt and ns.Recipes[spell] and nc < 20 then
      cds[spell] = readyAt
      nc = nc + 1
    end
  end
  out.cooldowns = nc > 0 and cds or nil
  -- Equipped enchant IDs & bag sizes (for Group Upgrades audit).
  local ench, ne = {}, 0
  for slot, eid in pairs(type(r.enchants) == "table" and r.enchants or {}) do
    slot, eid = Num(slot, 1, 19), Num(eid, 0, 2 ^ 24)
    if slot and eid and ne < 12 then ench[slot] = eid ne = ne + 1 end
  end
  out.enchants = ne > 0 and ench or nil
  local bs = {}
  for i = 1, 4 do
    local sz = type(r.bagSizes) == "table" and Num(r.bagSizes[i], 0, 64)
    if sz then bs[i] = sz end
  end
  out.bagSizes = #bs > 0 and bs or nil
  -- Shared wishlist items pinned by this peer character (max 15).
  local wl = {}
  for _, e in ipairs(type(r.wishlist) == "table" and r.wishlist or {}) do
    if type(e) == "table" and #wl < 15 then
      local sp, qty = Num(e.s, 1, 2 ^ 31), Num(e.q, 1, 999)
      local rec = sp and ns.Recipes[sp]
      if rec and qty then
        wl[#wl + 1] = { id = Str(e.id, 32) or tostring(sp), spell = sp, item = rec[5] or 0,
          qty = qty, forWho = Str(e.w, 40), note = Str(e.n, 80) }
      end
    end
  end
  out.wishlist = #wl > 0 and wl or nil
  -- Reserved items tagged by this character for a specific group member (max 40).
  local res, nr = {}, 0
  for item, rv in pairs(reserved) do
    item = Num(item, 1, 2 ^ 31)
    if item and type(rv) == "table" and nr < MAX_FARM then
      local to, qty = Str(rv.t or rv.to, 80), Num(rv.q or rv.qty, 1, 1000000)
      if to and qty then
        res[item] = { to = ns.RenamedKey and ns.RenamedKey(to) or to, qty = qty }
        nr = nr + 1
      end
    end
  end
  out.reserved = nr > 0 and res or nil
  -- Opt-in group standing C.O.D. buy bids (max 30, 48h staleness expiry).
  local cb, ncb = {}, 0
  local codTTL = (ns.Requests and ns.Requests.COD_BID_TTL) or (48 * 3600)
  for item, bv in pairs(type(r.codBids) == "table" and r.codBids or {}) do
    item = Num(item, 1, 2 ^ 31)
    if item and type(bv) == "table" and ncb < 30 then
      local q = Num(bv.q or bv.qty, 1, 10000)
      local p = Num(bv.p or bv.unit, 1, 100000000)
      local ts = Num(bv.t, 1, nowS + MAX_SKEW)
      if q and p and ts and (nowS - ts) <= codTTL then
        cb[item] = { qty = q, unit = p, t = ts }
        ncb = ncb + 1
      end
    end
  end
  out.codBids = ncb > 0 and cb or nil
  return out
end

-- Local data -> wire ----------------------------------------------------------------------

local function Summary(c)
  local p = {}
  for name, x in pairs(c.professions or {}) do
    if x.skillLine then p[x.skillLine] = { x.rank, x.max, name } end
  end
  return { u = c.updated or 0, cl = c.class, lv = c.level, sp = c.spec, ba = c.bankAlt or nil, p = p }
end

local function CollectSyncOwned(c)
  local owned = {}
  local isBank = c.bankAlt and true or false
  local sources = {
    { map = c.bags, bound = c.bound },
    { map = c.bank, bound = c.bankBound },
    { map = c.mail, bound = nil },
  }
  for _, s in ipairs(sources) do
    local src, bnd = s.map, s.bound
    if src then
      for item, n in pairs(src) do
        local isBound = bnd and bnd[item] or false
        local bop = ns.IsBoP and ns.IsBoP(item)
        local keep = false
        if ns.ItemPrices[item] or (c.reserved and c.reserved[item]) then
          -- Keep unbound mats/intermediates (and genuine BoP crafting reagents for `c`'s own UpdateNeeds),
          -- but never export a soulbound non-BoP item (`isBound` with `bop ~= true`) since peers have no `out.bound`.
          keep = (not isBound) or (bop == true)
        elseif isBank then
          -- Bank-alt non-reagent stock: strictly unbound and confirmed non-BoP (`bop == false`).
          keep = (not isBound) and (bop == false)
        end
        if keep then owned[item] = (owned[item] or 0) + n end
      end
    end
  end
  return owned
end
Sync.CollectOwned = CollectSyncOwned

local function Record(c, key)
  local known = {}
  for line, set in pairs(c.known or {}) do
    local list = {}
    for spell in pairs(set) do list[#list + 1] = spell end
    known[line] = list
  end
  local owned = CollectSyncOwned(c)
  local profs = {}
  for name, p in pairs(c.professions or {}) do
    profs[name] = { rank = p.rank, max = p.max, skillLine = p.skillLine, icon = p.icon }
  end
  local farm, nf = {}, 0
  for item, a in pairs(ComradeCraftDB.farm or {}) do
    if a.char == key and nf < MAX_FARM then
      farm[item] = a.target
      nf = nf + 1
    end
  end
  local cds, nc = {}, 0
  for spell, readyAt in pairs(c.cooldowns or {}) do
    if nc < 20 then cds[spell] = readyAt nc = nc + 1 end
  end
  local wl = {}
  for _, e in ipairs(ComradeCraftDB.wishlist or {}) do
    if e.char == key and #wl < 15 then
      wl[#wl + 1] = { id = e.id, s = e.spell, q = e.qty, w = e.forWho, n = e.note }
    end
  end
  local res, nr = {}, 0
  for item, rv in pairs(c.reserved or {}) do
    if nr < MAX_FARM and rv and rv.to and (rv.qty or 0) > 0 then
      res[item] = { t = rv.to, q = rv.qty }
      nr = nr + 1
    end
  end
  local tr = {}
  local nowS = (GetServerTime and GetServerTime()) or time()
  for _, e in ipairs(c.inTransit or {}) do
    if #tr < MAX_TRANSIT and type(e) == "table" and (e.arrives or 0) > nowS and (e.qty or 0) > 0 then
      tr[#tr + 1] = { t = e.to, i = e.item, q = e.qty, s = e.sent, a = e.arrives }
    end
  end
  local codBids = ns.Requests and ns.Requests.BuildLocalCodBids and ns.Requests.BuildLocalCodBids(key) or nil
  return { class = c.class, level = c.level, spec = c.spec, specIcon = c.specIcon,
    specOverride = c.specOverride, bankAlt = c.bankAlt or nil, route = c.route, targets = c.targets, updated = c.updated,
    professions = profs, known = known, owned = owned, equipped = c.equipped, enchants = c.enchants,
    bagSizes = c.bagSizes, farm = nf > 0 and farm or nil, cooldowns = nc > 0 and cds or nil,
    wishlist = #wl > 0 and wl or nil, reserved = nr > 0 and res or nil,
    inTransit = #tr > 0 and tr or nil, codBids = codBids }
end

-- Compact stock-only payload ("S") for fast incremental sync without re-sending recipes/professions.
local function StockPayload(c, key)
  local owned = CollectSyncOwned(c)
  local farm, nf = {}, 0
  for item, a in pairs(ComradeCraftDB.farm or {}) do
    if a.char == key and nf < MAX_FARM then farm[item] = a.target nf = nf + 1 end
  end
  local wl = {}
  for _, e in ipairs(ComradeCraftDB.wishlist or {}) do
    if e.char == key and #wl < 15 then
      wl[#wl + 1] = { id = e.id, s = e.spell, q = e.qty, w = e.forWho, n = e.note }
    end
  end
  local res, nr = {}, 0
  for item, rv in pairs(c.reserved or {}) do
    if nr < MAX_FARM and rv and rv.to and (rv.qty or 0) > 0 then
      res[item] = { t = rv.to, q = rv.qty }
      nr = nr + 1
    end
  end
  local tr = {}
  local nowS = (GetServerTime and GetServerTime()) or time()
  for _, e in ipairs(c.inTransit or {}) do
    if #tr < MAX_TRANSIT and type(e) == "table" and (e.arrives or 0) > nowS and (e.qty or 0) > 0 then
      tr[#tr + 1] = { t = e.to, i = e.item, q = e.qty, s = e.sent, a = e.arrives }
    end
  end
  local codBids = ns.Requests and ns.Requests.BuildLocalCodBids and ns.Requests.BuildLocalCodBids(key) or nil
  return { u = c.updated or time(), owned = owned, farm = nf > 0 and farm or nil,
    wishlist = #wl > 0 and wl or nil, reserved = nr > 0 and res or nil,
    inTransit = #tr > 0 and tr or nil, codBids = codBids }
end

-- Converts a validated remote record back into wire shape for Mesh Sync relay.
local function RemoteToWire(rec)
  local known = {}
  for line, set in pairs(rec.known or {}) do
    local list = {}
    for spell in pairs(set) do list[#list + 1] = spell end
    known[line] = list
  end
  local wl
  if rec.wishlist and #rec.wishlist > 0 then
    wl = {}
    for _, e in ipairs(rec.wishlist) do
      wl[#wl + 1] = { id = e.id, s = e.spell, q = e.qty, w = e.forWho, n = e.note }
    end
  end
  local res
  if rec.reserved and next(rec.reserved) then
    res = {}
    for item, rv in pairs(rec.reserved) do res[item] = { t = rv.to, q = rv.qty } end
  end
  local tr
  if rec.inTransit and #rec.inTransit > 0 then
    tr = {}
    local nowS = (GetServerTime and GetServerTime()) or time()
    for _, e in ipairs(rec.inTransit) do
      if (e.arrives or 0) > nowS and (e.qty or 0) > 0 then
        tr[#tr + 1] = { t = e.to, i = e.item, q = e.qty, s = e.sent, a = e.arrives }
      end
    end
    if #tr == 0 then tr = nil end
  end
  local cb
  if type(rec.codBids) == "table" and next(rec.codBids) then
    local nowS = (GetServerTime and GetServerTime()) or time()
    local codTTL = (ns.Requests and ns.Requests.COD_BID_TTL) or (48 * 3600)
    local outCb = {}
    for item, bv in pairs(rec.codBids) do
      if type(bv) == "table" and (bv.qty or 0) > 0 and (bv.unit or 0) > 0
        and type(bv.t) == "number" and (nowS - bv.t) <= codTTL then
        outCb[item] = { q = bv.qty, p = bv.unit, t = bv.t }
      end
    end
    if next(outCb) then cb = outCb end
  end
  return { class = rec.class, level = rec.level, spec = rec.spec, specIcon = rec.specIcon,
    specOverride = rec.specOverride, bankAlt = rec.bankAlt or nil, route = rec.route, targets = rec.targets, updated = rec.updated,
    professions = rec.professions, known = known, owned = rec.bags, equipped = rec.equipped,
    enchants = rec.enchants, bagSizes = rec.bagSizes, farm = rec.farm, cooldowns = rec.cooldowns,
    wishlist = wl, reserved = res, inTransit = tr, codBids = cb }
end

local function DB()
  local db = ComradeCraftDB
  db.peers = db.peers or {}
  db.remote = db.remote or {}
  db.pendingAdd = db.pendingAdd or {}
  if not db.accountId then
    db.accountId = ("%08x%06x"):format(math.random(0, 0x7fffffff), (time() or 0) % 0x1000000)
  end
  return db
end

-- Transport -------------------------------------------------------------------------------

local queue = {}       -- messages waiting for the player to leave an instance
local queued = {}      -- [QueueKey] = index in queue: a newer message replaces the waiting one
local whispered = {}   -- [name] = time, to hide "No player named X" after our whispers
local lastWhisperPurge = 0

local function PurgeWhispered(now)
  for name, t in pairs(whispered) do
    if now - t >= 10 then whispered[name] = nil end
  end
  lastWhisperPurge = now
end

local function Blocked()
  return IsInInstance and (IsInInstance()) and true or false
end

-- Type + target, plus what tells two messages of a type apart (record key, request id, keys asked).
local function QueueKey(msg, dist, target)
  local parts = { tostring(msg.t), dist or "", target or "", tostring(msg.key or ""), tostring(msg.orig or ""),
    tostring(msg.rid or (type(msg.q) == "table" and msg.q.rid) or "") }
  for _, k in ipairs(type(msg.k) == "table" and msg.k or {}) do parts[#parts + 1] = tostring(k) end
  for _, rk in ipairs(type(msg.rk) == "table" and msg.rk or {}) do
    if type(rk) == "table" then parts[#parts + 1] = tostring(rk.p) .. ">" .. tostring(rk.k) end
  end
  return table.concat(parts, "|")
end

-- Overridable for tests: sends an encoded string.
function Sync.transport(text, dist, target)
  local comm = LibStub and LibStub("AceComm-3.0", true)
  if comm then comm:SendCommMessage(PREFIX, text, dist, target, "BULK") end
end

function Sync.Send(msg, dist, target)
  if Blocked() then
    local qk = QueueKey(msg, dist, target)
    local i = queued[qk] or #queue + 1
    queue[i], queued[qk] = { msg = msg, dist = dist, target = target }, i
    return
  end
  local text = Sync.Encode(msg)
  if not text then return end
  local isPublic = (dist == "GUILD" or dist == "PARTY" or dist == "INSTANCE_CHAT")
  if isPublic and #text > Sync.MAX_WIRE_PUBLIC then return end
  if #text > Sync.MAX_WIRE then return end
  if dist == "WHISPER" and target then
    local now = time()
    if now - lastWhisperPurge >= 60 then PurgeWhispered(now) end
    whispered[target] = now
  end
  Sync.transport(text, dist, target)
end

function Sync.Flush()
  if Blocked() or #queue == 0 then return end
  local pending = queue
  queue, queued = {}, {}
  for _, q in ipairs(pending) do Sync.Send(q.msg, q.dist, q.target) end
end
Sync.QueueSize = function() return #queue end

-- Messages --------------------------------------------------------------------------------

-- Mesh Sync index: { [originPeerId] = { [charKey] = updated } } for mutually included peers.
-- Carries ONLY timestamps (no character data); receivers fetch newer records on demand.
local function MeshIndex()
  local db = DB()
  local out, n = {}, 0
  for key, rec in pairs(db.remote or {}) do
    local pid = rec and rec.peer
    local peer = pid and db.peers[pid]
    if peer and peer.included and (rec.updated or 0) > 0 and n < MAX_CHARS then
      out[pid] = out[pid] or {}
      out[pid][key] = rec.updated
      n = n + 1
    end
  end
  return n > 0 and out or nil
end

local function MaxSharedUpdated()
  local best = 0
  for _, c in pairs(ComradeCraftDB.chars or {}) do
    if c.shared and (c.updated or 0) > best then best = c.updated end
  end
  return best
end

-- Only characters the player marked shared (c.shared) are ever sent.
function Sync.Hello(reply)
  local chars, n = {}, 0
  for key, c in pairs(ComradeCraftDB.chars or {}) do
    if c.shared and n < MAX_CHARS then
      chars[key] = Summary(c)
      n = n + 1
    end
  end
  return { t = "H", v = PROTO, id = DB().accountId, r = reply or nil, c = chars,
    m = MeshIndex(), sk = SkillupTotals(),
    dr = ns.Demand and ns.Demand.SyncPayload and ns.Demand.SyncPayload() or nil }
end

-- True when `key` (and optional record/summary) already belongs to one of this account's characters.
-- An un-upgraded 1-word local alt never blocks a peer's 2-word character with the same first name + class.
local function IsLocalChar(db, key, rec)
  if not (db and db.chars and key) then return false end
  if db.chars[key] then return true end
  local kBare = (key:match("^([^-]+)") or key):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
  local kTwo = kBare:find(" ", 1, true) ~= nil
  local cls = rec and (rec.class or rec.cl) or nil
  local probe = cls and { class = cls } or rec
  for lKey, lRec in pairs(db.chars) do
    local lBare = (lKey:match("^([^-]+)") or lKey):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
    local lTwo = lBare:find(" ", 1, true) ~= nil
    if not (kTwo and not lTwo) and ns.IsSameChar and ns.IsSameChar(key, lKey, probe, lRec) then return true end
  end
  local meKey = ns.CharKey and ns.CharKey()
  if meKey and meKey ~= "" then
    local mBare = (meKey:match("^([^-]+)") or meKey):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
    local mTwo = mBare:find(" ", 1, true) ~= nil
    local pCls = UnitClass and select(2, UnitClass("player")) -- the class token (2nd value)
    if not (kTwo and not mTwo) and ns.IsSameChar and ns.IsSameChar(key, meKey, probe, pCls and { class = pCls } or nil) then
      return true
    end
  end
  return false
end

-- The one "First Last-<realm>" key in `chars` that a first-name key ("First-<realm>") became,
-- skipping keys you already hold (with class disambiguation on first-name homonyms).
function Sync.UpgradedKey(old, chars, remote, oldClass)
  local bare, r = old:match("^([^-]+)-(.*)$")
  bare = bare or old
  if bare:find(" ", 1, true) then return nil end
  local function Norm(x) return type(x) == "string" and x:gsub("[%s%-']", ""):lower() or "" end
  local fl, nr, found = bare:lower(), Norm(r), nil
  for k, v in pairs(chars) do
    local b2, r2 = k:match("^([^-]+)-(.*)$")
    b2 = b2 or k
    local n2 = Norm(r2)
    local kClass = type(v) == "table" and (v.cl or v.class) or nil
    local classOk = not (oldClass and kClass and oldClass ~= kClass)
    if not remote[k] and classOk and b2:find(" ", 1, true) and (b2:match("^%S+") or ""):lower() == fl
      and (n2 == nr or n2 == "" or nr == "") then
      if found then return nil end
      found = k
    end
  end
  return found
end

local requested = {} -- [peerId] = { [key] = time } for pending "S"->"R"->"D" fetches

local function IsRenamedOrShadowed(db, ownerId, key, rec)
  if ns.RenamedKey and ns.RenamedKey(key) ~= key then return true end
  for rKey, rRec in pairs(db.remote or {}) do
    if type(rRec) == "table" and rRec.peer == ownerId and rKey ~= key
      and ns.IsSameChar and ns.IsSameChar(key, rKey, rec, rRec) then
      return true
    end
  end
  local ownerPeer = db.peers and db.peers[ownerId]
  if ownerPeer and type(ownerPeer.chars) == "table" and not ownerPeer.chars[key] then
    if Sync.UpgradedKey(key, ownerPeer.chars, {}, rec and (rec.class or rec.cl)) then
      return true
    end
  end
  return false
end

local function RequestChanged(id, meshTable)
  local db = DB()
  local peer = db.peers[id]
  if not (peer and peer.included and peer.name) then return end
  local keys = {}
  for key, s in pairs(peer.chars or {}) do
    local have = db.remote[key]
    local owned = have and have.peer and have.peer ~= id -- another owner's: the record would be refused
    if not owned and not IsLocalChar(db, key, s) and (not have or (have.updated or 0) < (s.u or 0)) then keys[#keys + 1] = key end
  end
  local rkeys = {}
  if type(meshTable) == "table" then
    for origId, cmap in pairs(meshTable) do
      origId = Str(origId, 32)
      local origPeer = origId and origId ~= db.accountId and origId ~= id and db.peers[origId]
      if origPeer and origPeer.included and type(cmap) == "table" then
        for key, ts in pairs(cmap) do
          key = Str(key, 80)
          ts = Num(ts, 1, time() + MAX_SKEW)
          local have = key and db.remote[key]
          local owned = have and have.peer and have.peer ~= origId
          local unsharedTs = origPeer.unshared and origPeer.unshared[key]
          local missingAfterHello = origPeer.helloAt and not (origPeer.chars and origPeer.chars[key])
            and ts and ts <= (origPeer.helloMaxU or 0)
          if key and ts and not owned and not IsLocalChar(db, key)
            and not IsRenamedOrShadowed(db, origId, key)
            and not (unsharedTs and ts <= unsharedTs)
            and not missingAfterHello
            and (not have or (have.updated or 0) < ts) and #rkeys < MAX_CHARS then
            rkeys[#rkeys + 1] = { p = origId, k = key }
          end
        end
      end
    end
  end
  if #keys > 0 or #rkeys > 0 then
    Sync.Send({ t = "R", v = PROTO, id = db.accountId, k = keys, rk = #rkeys > 0 and rkeys or nil }, "WHISPER", peer.name)
  end
end

-- Shared summaries, whispered to the players the player added (never to the guild).
-- Also sends a zero-data guild presence pulse (accountId + timestamp) so guildmates who
-- switched to another alt sync immediately without needing to know their new alt name.
function Sync.AnnounceToGroup(skipGuildPulse)
  if not ComradeCraftDB then return end
  local db = DB()
  local hello = Sync.Hello()
  local anyIncluded = false
  for _, peer in pairs(db.peers) do
    if peer.included and peer.name then
      anyIncluded = true
      Sync.Send(hello, "WHISPER", peer.name)
    end
  end
  for _, p in pairs(db.pendingAdd) do
    if p and p.name then Sync.Send(hello, "WHISPER", p.name) end
  end
  db.settings = db.settings or {}
  local maxU = MaxSharedUpdated()
  if not skipGuildPulse and anyIncluded and maxU > 0 and db.settings.guildPing ~= false and IsInGuild and IsInGuild() then
    Sync.Send({ t = "P", v = PROTO, id = db.accountId, u = maxU }, "GUILD")
  end
end

-- Login: presence ping on the guild channel (unless turned off), then the group update.
function Sync.Announce()
  if not ComradeCraftDB then return end
  local db = DB()
  db.settings = db.settings or {}
  if db.settings.guildPing ~= false and IsInGuild and IsInGuild() then
    Sync.Send({ t = "P", v = PROTO, id = db.accountId, u = MaxSharedUpdated() }, "GUILD")
    if ns.Directory then ns.Directory.NotePing() end
  end
  Sync.AnnounceToGroup(true)
end

-- Splits meta (professions/known/spec/route/bankAlt/cooldowns) from frequent stock changes
-- so bag/mail/reservation updates travel as compact Stock Delta ("S") packets every 15s
-- instead of re-sending full recipe lists every 60s.
local function SortedPairsStr(tbl)
  if type(tbl) ~= "table" then return "" end
  local arr = {}
  for k, v in pairs(tbl) do arr[#arr + 1] = tostring(k) .. ":" .. tostring(v) end
  table.sort(arr)
  return table.concat(arr, ",")
end

local function MetaSignature()
  local parts = {}
  for key, c in pairs(ComradeCraftDB.chars or {}) do
    if c.shared then
      local kn, ks = 0, 0
      for _, set in pairs(c.known or {}) do
        for sp in pairs(set) do kn, ks = kn + 1, ks + sp end
      end
      local pr = {}
      for _, p in pairs(c.professions or {}) do
        if p.skillLine then pr[#pr + 1] = p.skillLine .. ":" .. (p.rank or 0) .. "/" .. (p.max or 0) end
      end
      table.sort(pr)
      local tg = {}
      for line, t in pairs(c.targets or {}) do tg[#tg + 1] = line .. ">" .. t end
      table.sort(tg)
      local bs = {}
      for i = 1, 4 do bs[i] = tostring((c.bagSizes and c.bagSizes[i]) or 0) end
      parts[#parts + 1] = ("%s=%s:%s:%s:%s:%s:%d:%d:%s:%s:%s:%s:%s:%s"):format(
        key, tostring(c.level or 0), tostring(c.spec or ""), tostring(c.specIcon or ""),
        tostring(c.specOverride or ""), tostring(c.route or ""), kn, ks,
        table.concat(pr, ","), table.concat(tg, ","),
        SortedPairsStr(c.equipped), SortedPairsStr(c.enchants),
        table.concat(bs, ","), SortedPairsStr(c.cooldowns))
        .. (c.bankAlt and ":b" or "")
    end
  end
  table.sort(parts)
  return table.concat(parts, ";")
end

local function Signature()
  local parts = {}
  for key, c in pairs(ComradeCraftDB.chars or {}) do
    if c.shared then parts[#parts + 1] = key .. "=" .. tostring(c.updated) .. (c.bankAlt and ":b" or "") end
  end
  table.sort(parts)
  return table.concat(parts, ";")
end

-- Sends a compact stock-only delta ("S") for the active (or specified) shared character to included peers.
function Sync.SendStockDelta(key)
  if not ComradeCraftDB then return false end
  key = key or (ns.CharKey and ns.CharKey())
  local c = key and ComradeCraftDB.chars and ComradeCraftDB.chars[key]
  if not (c and c.shared) then return false end
  local db = DB()
  local msg = { t = "S", v = PROTO, id = db.accountId, key = key, s = StockPayload(c, key) }
  local sent = false
  for _, peer in pairs(db.peers) do
    if peer.included and peer.name then
      Sync.Send(msg, "WHISPER", peer.name)
      sent = true
    end
  end
  return sent
end

local dirtyPending, metaPending, lastSignature, lastMetaSignature = false, false, nil, nil
local lastCharSigs, lastGuildDeltaPing = {}, 0
local function SyncCharSigs()
  lastCharSigs = {}
  for key, c in pairs(ComradeCraftDB and ComradeCraftDB.chars or {}) do
    if c.shared then
      lastCharSigs[key] = key .. "=" .. tostring(c.updated) .. (c.bankAlt and ":b" or "")
    end
  end
end

function Sync.MarkDirty()
  if not C_Timer then return end
  if not dirtyPending then
    dirtyPending = true
    C_Timer.After(STOCK_DEBOUNCE, function()
      dirtyPending = false
      local sig = Signature()
      if sig == lastSignature then return end
      local msig = MetaSignature()
      if lastMetaSignature and msig == lastMetaSignature then
        -- Only stock/reserved/inTransit/wishlist changed: push lightweight delta for each changed alt.
        lastSignature = sig
        local sentAny = false
        for key, c in pairs(ComradeCraftDB.chars or {}) do
          if c.shared then
            local cs = key .. "=" .. tostring(c.updated) .. (c.bankAlt and ":b" or "")
            if lastCharSigs[key] ~= cs then
              lastCharSigs[key] = cs
              if Sync.SendStockDelta(key) then sentAny = true end
            end
          else
            lastCharSigs[key] = nil
          end
        end
        local db = DB()
        db.settings = db.settings or {}
        local maxU = MaxSharedUpdated()
        local now = time()
        if sentAny and maxU > 0 and (now - lastGuildDeltaPing) >= HELLO_DEBOUNCE
          and db.settings.guildPing ~= false and IsInGuild and IsInGuild() then
          lastGuildDeltaPing = now
          Sync.Send({ t = "P", v = PROTO, id = db.accountId, u = maxU }, "GUILD")
        end
      else
        if not metaPending then
          metaPending = true
          C_Timer.After(math.max(1, HELLO_DEBOUNCE - STOCK_DEBOUNCE), function()
            metaPending = false
            local s2, m2 = Signature(), MetaSignature()
            if s2 ~= lastSignature or m2 ~= lastMetaSignature then
              lastSignature, lastMetaSignature = s2, m2
              SyncCharSigs()
              Sync.AnnounceToGroup()
            end
          end)
        end
      end
    end)
  end
end

-- Marks a local character shared or not; unsharing tells the group right away.
function Sync.SetShared(key, on)
  local c = ComradeCraftDB.chars[key]
  if not c then return end
  c.shared = on or nil
  if on then c.updated = math.max((c.updated or 0) + 1, time()) else c.bankAlt = nil end
  Sync.AnnounceToGroup()
  if ns.RefreshWindow then ns.RefreshWindow() end
end

-- Marks a local character as a Shared bank alt: all its stock (bags, bank, mail) appears as
-- available surplus to the group, and group members can request items from it via the addon.
function Sync.SetBankAlt(key, on)
  local c = ComradeCraftDB.chars[key]
  if not c then return end
  c.bankAlt = on and true or nil
  if on then c.shared = true end
  c.updated = time()
  if ns.UpdateNeeds then ns.UpdateNeeds(c) end
  Sync.AnnounceToGroup()
  if ns.RefreshWindow then ns.RefreshWindow() end
end

-- Marks every local character on this account shared or not (one announce).
function Sync.SetAllShared(on)
  local n, now = 0, time()
  for _, c in pairs(ComradeCraftDB.chars or {}) do
    c.shared = on or nil
    if on then c.updated = math.max((c.updated or 0) + 1, now) else c.bankAlt = nil end
    n = n + 1
  end
  Sync.AnnounceToGroup()
  if ns.RefreshWindow then ns.RefreshWindow() end
  return n
end

-- Receiving -------------------------------------------------------------------------------

local function Self() return ns.UnitFullName and ns.UnitFullName("player") or (UnitName and UnitName("player")) end

local function TrustedSenderClass(db, id, peer, sender)
  if IsInGuild and IsInGuild() and GetNumGuildMembers and GetGuildRosterInfo then
    for i = 1, (GetNumGuildMembers() or 0) do
      local gname, _, _, _, _, _, _, _, _, _, gcls = GetGuildRosterInfo(i)
      if gname and gcls and ns.IsSameChar and ns.IsSameChar(sender, gname) then return gcls end
    end
  end
  if IsInGroup and IsInGroup() and GetNumGroupMembers then
    local n = GetNumGroupMembers() or 0
    local prefix = (IsInRaid and IsInRaid()) and "raid" or "party"
    for i = 1, math.min(n, 40) do
      local u = prefix .. i
      local uname = ns.UnitFullName and ns.UnitFullName(u) or (UnitName and UnitName(u))
      if uname and ns.IsSameChar and ns.IsSameChar(sender, uname) then
        local ucls = UnitClass and select(2, UnitClass(u))
        if ucls then return ucls end
      end
    end
  end
  for k, s in pairs(peer.chars or {}) do
    if type(s) == "table" and s.cl and ns.IsSameChar and ns.IsSameChar(sender, k) then return s.cl end
  end
  for k, rec in pairs(db.remote or {}) do
    if type(rec) == "table" and rec.peer == id and rec.class and ns.IsSameChar and ns.IsSameChar(sender, k) then
      return rec.class
    end
  end
  for k, e in pairs(db.directory or {}) do
    if type(e) == "table" and e.peer == id and e.cl and ns.IsSameChar and ns.IsSameChar(sender, k) then
      return e.cl
    end
  end
end

local function HasOtherTwoWord(db, id, peer, sender)
  if not (ns.TwoPartNames and ns.TwoPartNames()) then return false end
  local bare = (sender:match("^[^-]+") or sender):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
  if not bare:find(" ", 1, true) then return false end
  local sFirst = (bare:match("^%S+") or ""):lower()
  local sBase = bare:lower()
  local function Conflict(k)
    if type(k) ~= "string" then return false end
    local kb = (k:match("^[^-]+") or k):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
    if not kb:find(" ", 1, true) then return false end
    return (kb:match("^%S+") or ""):lower() == sFirst and kb:lower() ~= sBase
  end
  for n in pairs(peer.names or {}) do if Conflict(n) then return true end end
  for k in pairs(peer.chars or {}) do if Conflict(k) then return true end end
  for k, rec in pairs(db.remote or {}) do
    if type(rec) == "table" and rec.peer == id and Conflict(k) then return true end
  end
  return false
end

-- Account ids are public (guild pings), so a sender may speak for `id` only if it is a name
-- bound to it, a character that id announced before, or a bound name that gained a surname.
function Sync.SenderAllowed(db, id, peer, sender)
  peer.names = peer.names or {}
  if peer.name and not next(peer.names) then peer.names[peer.name] = true end -- pre-binding record
  if not next(peer.names) or peer.names[sender] then return true end
  local sCls = TrustedSenderClass(db, id, peer, sender)
  local c1 = sCls and { class = sCls } or nil
  local blockSecondSurname = HasOtherTwoWord(db, id, peer, sender)
  local function Same(key, c2)
    if blockSecondSurname then return ns.IsSameChar(sender, key) end
    return ns.IsSameChar(sender, key, c1, c2)
  end
  for name in pairs(peer.names) do
    if Same(name) then return true end
    local oldCls = (peer.chars and peer.chars[name] and peer.chars[name].cl)
      or (db.remote and db.remote[name] and db.remote[name].class)
      or (db.directory and type(db.directory[name]) == "table" and db.directory[name].cl)
    if not blockSecondSurname and Sync.UpgradedKey(name, { [sender] = c1 and { cl = c1.class } or true }, {}, oldCls) then
      peer.names[name] = nil -- one-shot: the bare name cannot gain a second surname
      return true
    end
  end
  for key, s in pairs(peer.chars or {}) do
    if Same(key, type(s) == "table" and s.cl and { class = s.cl } or nil) then return true end
  end
  for key, rec in pairs(db.remote or {}) do
    if type(rec) == "table" and rec.peer == id and Same(key, rec) then return true end
  end
  for key, e in pairs(db.directory or {}) do
    if type(e) == "table" and e.peer == id and Same(key, e.cl and { class = e.cl } or nil) then return true end
  end
  return false
end

-- Players not in the group are stubs (name, last seen): at most MAX_STUBS, none older than STUB_TTL.
function Sync.PrunePeers()
  local db, now, stubs = DB(), time(), {}
  for id, p in pairs(db.peers) do
    if not p.included then
      if now - (p.seen or 0) > STUB_TTL then db.peers[id] = nil else stubs[#stubs + 1] = id end
    end
  end
  if #stubs <= MAX_STUBS then return end
  table.sort(stubs, function(a, b) -- "wants to join" kept longest, then the most recently seen
    local pa, pb = db.peers[a], db.peers[b]
    if (pa.asked and 1 or 0) ~= (pb.asked and 1 or 0) then return not pa.asked end
    return (pa.seen or 0) < (pb.seen or 0)
  end)
  for i = 1, #stubs - MAX_STUBS do db.peers[stubs[i]] = nil end
end

-- A received record's needs are computed at once (one record); the group-wide refreshes
-- (alerts, bags, farm tracker, window) run once, 0.5 s after a burst of messages.
local refreshQueued, recsChanged = false, false
local function FlushRefresh()
  refreshQueued = false
  if recsChanged then
    recsChanged = false
    if ns.Alerts then ns.Alerts.CheckUpgrades() end
    if ns.Bags and ns.Bags.Refresh then ns.Bags.Refresh() end
    if ns.RefreshFarm then ns.RefreshFarm() end
  end
  if ns.RefreshWindow then ns.RefreshWindow() end
end
Sync.FlushRefresh = FlushRefresh
local function RefreshSoon(rec)
  if rec then
    ns.UpdateNeeds(rec)
    if ns.ClearGiveCache then ns.ClearGiveCache() end
    recsChanged = true
  end
  if refreshQueued then return end
  refreshQueued = true
  if C_Timer then C_Timer.After(0.5, FlushRefresh) else FlushRefresh() end
end

local function Invalidate() if ns.InvalidateAllChars then ns.InvalidateAllChars() end end

local function OwnedKeys(db, ownerId)
  local n = 0
  for _, rec in pairs(db.remote) do if rec.peer == ownerId then n = n + 1 end end
  return n
end

local function NamesMatchLoose(a, b)
  if type(a) ~= "string" or type(b) ~= "string" then return false end
  if ns.IsSameChar and ns.IsSameChar(a, b) then return true end
  local ba, ra = a:match("^([^-]+)-(.*)$")
  local bb, rb = b:match("^([^-]+)-(.*)$")
  ba = (ba or a):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " "):lower()
  bb = (bb or b):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " "):lower()
  if ba == "" or bb == "" then return false end
  local function NormR(r) return type(r) == "string" and r:gsub("[%s%-']", ""):lower() or "" end
  local nra, nrb = NormR(ra), NormR(rb)
  if not (nra == nrb or nra == "" or nrb == "") then return false end
  local fa, sa = ba:match("^%S+"), ba:find(" ", 1, true) ~= nil
  local fb, sb = bb:match("^%S+"), bb:find(" ", 1, true) ~= nil
  return fa ~= nil and fa == fb and sa ~= sb
end

-- Only the server-given sender can answer an invite (a peer's own `chars` list is self-declared),
-- and only within PENDING_TTL of the last contact; entries without a time count as expired.
-- Exact identity only: a bare "Alice" never auto-includes "Alice Smith" (shown as asking instead).
local PENDING_TTL = 7 * 86400
local function MatchPendingAdd(tbl, sender)
  if type(tbl) ~= "table" then return false end
  local matched, now = false, time()
  for pk, p in pairs(tbl) do
    local pname = (type(p) == "table" and p.name) or pk
    local fresh = type(p) == "table" and type(p.t) == "number" and (now - p.t) <= PENDING_TTL
    if fresh and type(pname) == "string" and ns.IsSameChar(pname, sender) then
      tbl[pk] = nil
      matched = true
    end
  end
  return matched
end

local combatDecodeQueue = {}
local MAX_COMBAT_DEFER = 16

function Sync.FlushCombatQueue()
  if type(InCombatLockdown) == "function" and InCombatLockdown() then return 0 end
  if #combatDecodeQueue == 0 then return 0 end
  local pending = combatDecodeQueue
  combatDecodeQueue = {}
  local n = 0
  for i = 1, #pending do
    local p = pending[i]
    Sync.OnMessage(p.text, p.dist, p.sender)
    n = n + 1
  end
  return n
end

function Sync.OnMessage(text, dist, sender)
  if not ComradeCraftDB or type(text) ~= "string" then return end
  sender = Ambiguate and Ambiguate(sender or "", "none") or sender
  if not Str(sender, 64) or sender == Self() then return end
  local isPublic = (dist == "GUILD" or dist == "PARTY" or dist == "INSTANCE_CHAT")
  if isPublic and #text > Sync.MAX_WIRE_PUBLIC then return end
  if #text > Sync.MAX_WIRE then return end
  -- Defer large (> 2048 B) DATA packets until out of combat lockdown (zero combat CPU/taint!).
  if not isPublic and #text > Sync.MAX_WIRE_PUBLIC and type(InCombatLockdown) == "function" and InCombatLockdown() then
    if #combatDecodeQueue < MAX_COMBAT_DEFER then
      combatDecodeQueue[#combatDecodeQueue + 1] = { text = text, dist = dist, sender = sender }
    end
    return
  end
  local msg = Sync.Decode(text, dist)
  if not msg or msg.v ~= PROTO then return end
  if msg.t == "D" and type(InCombatLockdown) == "function" and InCombatLockdown() then
    if not isPublic and #combatDecodeQueue < MAX_COMBAT_DEFER then
      combatDecodeQueue[#combatDecodeQueue + 1] = { text = text, dist = dist, sender = sender }
    end
    return
  end
  local db = DB()
  local id = Str(msg.id, 32)
  if not id or id == db.accountId then return end
  local peer = db.peers[id]
  local isNew = not peer
  if isNew then
    peer = { included = false, chars = {} }
    db.peers[id] = peer
  end
  if not Sync.SenderAllowed(db, id, peer, sender) then
    ns.Log(("sync: %s claims account %s bound to %s, ignored"):format(sender, id, tostring(peer.name)))
    -- A player in your group on a new alt: you decide (Manage group), asked once per name.
    if peer.included and not (peer.refusedAlts and peer.refusedAlts[sender]) and peer.pendingAlt ~= sender then
      peer.pendingAlt = sender
      ns.Print(ns.L["%s says it is a character of %s: accept or refuse it in Manage group."]:format(sender, tostring(peer.name)))
      RefreshSoon()
    end
    -- The directory answer is guild-public and goes to the server-given sender: id not needed.
    if msg.t == "P" and ns.Directory then ns.Directory.OnPing(sender, dist) end
    return
  end
  -- Only after SenderAllowed confirms `sender` belongs to an included peer, remember a unique two-part name.
  local first = (sender:match("^%S+") or ""):lower()
  if peer.included and sender:find(" ", 1, true) and ns.RememberFullName
    and not (db.fullNames and db.fullNames[first]) then
    ns.RememberFullName(sender)
  end
  peer.names[sender] = true
  peer.name, peer.seen = sender, time()
  if isNew then Sync.PrunePeers() end
  -- Craft requests: whatever they have not acknowledged yet goes out now that they are online.
  if peer.included and ns.Requests then ns.Requests.OnPeerSeen(id) end

  if msg.t == "P" then
    -- Presence / guild channel pulse. An added player who logged in or updated on any alt
    -- gets our shared summaries right away (works even after alt-switching in guild).
    local pulseU = Num(msg.u, 0, 2 ^ 31) or 0
    local newerPulse = pulseU > (peer.lastPulseU or 0)
    if newerPulse then peer.lastPulseU = pulseU end
    if peer.included and (newerPulse or (time() - (peer.replied or 0)) >= REPLY_COOLDOWN) then
      peer.replied = time()
      Sync.Send(Sync.Hello(not newerPulse), "WHISPER", sender)
    end
    if ns.Directory then ns.Directory.OnPing(sender, dist) end
  elseif msg.t == "G" then
    if ns.Directory then ns.Directory.OnEntry(id, msg, dist, sender) end
  elseif msg.t == "H" then
    local chars, n = {}, 0
    for key, s in pairs(type(msg.c) == "table" and msg.c or {}) do
      key = Str(key, 80)
      local clean = key and n < MAX_CHARS and Sync.CleanSummary(s)
      if clean then
        chars[key] = clean
        n = n + 1
      end
    end
    if MatchPendingAdd(db.pendingAdd, sender) or MatchPendingAdd(Sync.pendingAdd, sender) then
      peer.included = true
    end
    -- Character data only from players in the group; others stay a stub (name, last seen).
    if not peer.included then chars = {} end
    local prevChars = peer.chars
    peer.chars = chars
    peer.skillups = peer.included and Sync.CleanSkillups(msg.sk) or nil
    if peer.included and msg.dr and ns.Demand and ns.Demand.OnPeerRates then
      ns.Demand.OnPeerRates(id, msg.dr)
    end
    -- They added us (only added players get HELLOs). Not added back: shown as "wants to
    -- join" + toast so you can accept on the spot. Added: answer once, then fetch changes.
    if not peer.included then
      local firstAsk = not peer.asked
      peer.asked = true
      if firstAsk and ns.Alerts and ns.Alerts.Notify then
        local peerId, who = id, sender
        ns.Alerts.Notify({
          title = L["%s wants to join your group"]:format(who),
          text = L["Accept to share your checked characters with them."],
          icon = ns.LOGO,
          sticky = true,
          buttons = {
            { L["Accept"], function() Sync.Include(peerId) end },
            { L["Ignore"], function() end },
          },
        })
      end
    elseif not msg.r and (time() - (peer.replied or 0)) >= REPLY_COOLDOWN then
      peer.replied = time()
      Sync.Send(Sync.Hello(true), "WHISPER", sender)
    end
    if peer.included and ns.ForeverDB and ns.ForeverDB.SendToPeer then
      ns.ForeverDB.SendToPeer(id, sender)
    end
    -- Forever: a first-name key they upgraded to "First Last" keeps what you set on it (kit
    -- target, favorite, wishlist) until their full record arrives.
    local renames, usedTargets = {}, {}
    for key, rec in pairs(db.remote) do
      if rec.peer == id and not chars[key] then
        local nk = Sync.UpgradedKey(key, chars, db.remote, rec.class)
        if nk and not usedTargets[nk] then
          renames[key] = nk
          usedTargets[nk] = true
        end
      end
    end
    for old, nk in pairs(renames) do
      if not db.remote[nk] then
        db.remote[nk], db.remote[old] = db.remote[old], nil
        if ns.RebindKeyRefs then ns.RebindKeyRefs(old, nk) end
      end
    end
    if peer.included then
      peer.helloAt = time()
      local maxU = peer.helloMaxU or 0
      for _, s in pairs(chars) do
        if (s.u or 0) > maxU then maxU = s.u end
      end
      if peer.unshared then
        for k in pairs(chars) do peer.unshared[k] = nil end
      end
      for k, s in pairs(type(prevChars) == "table" and prevChars or {}) do
        if not chars[k] and not renames[k] then
          local u = (type(s) == "table" and s.u) or 0
          local ru = (db.remote[k] and db.remote[k].peer == id and db.remote[k].updated) or 0
          local ts = math.max(u, ru)
          peer.unshared = peer.unshared or {}
          peer.unshared[k] = math.max(peer.unshared[k] or 0, ts)
          if ts > maxU then maxU = ts end
        end
      end
      for k, rec in pairs(db.remote) do
        if rec.peer == id and not chars[k] then
          local ts = rec.updated or 0
          peer.unshared = peer.unshared or {}
          peer.unshared[k] = math.max(peer.unshared[k] or 0, ts)
          if ts > maxU then maxU = ts end
        end
      end
      peer.helloMaxU = maxU
    end
    RequestChanged(id, msg.m)
    -- Characters they stopped sharing disappear.
    for key, rec in pairs(db.remote) do
      if rec.peer == id and not chars[key] then db.remote[key] = nil end
    end
    Invalidate()
  elseif msg.t == "F" then
    -- Shared game data, accepted from included peers, guildmates, or party/instance when partySync is enabled.
    local partyOK = (dist == "PARTY" or dist == "INSTANCE_CHAT")
      and (not ns.ForeverDB or not ns.ForeverDB.PartySyncOn or ns.ForeverDB.PartySyncOn())
    if (peer.included or dist == "GUILD" or partyOK) and ns.ForeverDB and ns.ForeverDB.OnRemote then
      ns.ForeverDB.OnRemote(id, msg, sender, nil, dist)
    end
  elseif msg.t == "R" then
    if not peer.included then
      peer.asked = true -- shown as "wants to join" in the suggestions
    else
      -- Each key answered once, at most MAX_CHARS records per list (a repeated list must not flood).
      local seen, n = {}, 0
      for _, key in ipairs(type(msg.k) == "table" and msg.k or {}) do
        if n >= MAX_CHARS then break end
        key = Str(key, 80)
        local c = key and not seen[key] and db.chars[key]
        if key then seen[key] = true end
        if c and c.shared then
          n = n + 1
          Sync.Send({ t = "D", v = PROTO, id = db.accountId, key = key, rec = Record(c, key) }, "WHISPER", sender)
        end
      end
      -- Mesh Sync relay: forward mutually-trusted peers' latest records when asked.
      local rseen, rn = {}, 0
      for _, rk in ipairs(type(msg.rk) == "table" and msg.rk or {}) do
        if rn >= MAX_CHARS then break end
        if type(rk) == "table" then
          local origId, key = Str(rk.p, 32), Str(rk.k, 80)
          local origPeer = origId and db.peers[origId]
          local rec = key and db.remote[key]
          local dup = origId and key and rseen[origId .. "|" .. key]
          if origId and key then rseen[origId .. "|" .. key] = true end
          if not dup and origPeer and origPeer.included and rec and rec.peer == origId then
            rn = rn + 1
            Sync.Send({ t = "D", v = PROTO, id = db.accountId, orig = origId, key = key, rec = RemoteToWire(rec) },
              "WHISPER", sender)
          end
        end
      end
    end
  elseif msg.t == "Q" then
    if peer.included and ns.Requests then ns.Requests.OnRemote(id, msg.q, sender) end
  elseif msg.t == "A" then
    if peer.included and ns.Requests then ns.Requests.OnAck(id, msg.rid, msg.u) end
  elseif msg.t == "S" then
    -- Compact Stock Delta: updates bags/farm/wishlist/reserved/inTransit in-place without re-sending recipes.
    local key = Str(msg.key, 80)
    local s = type(msg.s) == "table" and msg.s or nil
    local have = key and db.remote[key]
    if peer.included and key and s and not IsLocalChar(db, key, have) then
      if have and have.peer == id then
        local clean = Sync.CleanRecord({
          class = have.class, level = have.level, bankAlt = have.bankAlt,
          updated = s.u, owned = s.owned, farm = s.farm,
          wishlist = s.wishlist, reserved = s.reserved, inTransit = s.inTransit,
          codBids = s.codBids,
        })
        if clean and (clean.updated or 0) >= (have.updated or 0) then
          have.updated = clean.updated
          have.bags = clean.bags
          have.farm = clean.farm
          have.wishlist = clean.wishlist
          have.reserved = clean.reserved
          have.inTransit = clean.inTransit
          have.codBids = clean.codBids
          RefreshSoon(have)
          if clean.inTransit then
            for _, tr in ipairs(clean.inTransit) do
              local tc = db.chars[tr.to] or db.remote[tr.to]
              if tc then RefreshSoon(tc) end
            end
          end
        end
      elseif peer.name then
        -- We don't have the base record yet: request the full record once (unless unshared/renamed).
        local ts = Num(s.u, 0, 2 ^ 31) or 0
        local unsharedTs = peer.unshared and peer.unshared[key]
        if not IsRenamedOrShadowed(db, id, key) and not (unsharedTs and ts <= unsharedTs) then
          requested[id] = requested[id] or {}
          local now = time()
          if not requested[id][key] or (now - requested[id][key]) >= 30 then
            requested[id][key] = now
            Sync.Send({ t = "R", v = PROTO, id = db.accountId, k = { key } }, "WHISPER", peer.name)
          end
        end
      end
    end
  elseif msg.t == "D" then
    if isPublic then return end -- DATA restricted to added friends via WHISPER only
    local key = Str(msg.key, 80)
    local origId = msg.orig and Str(msg.orig, 32) or nil
    local ownerId = origId or id
    local ownerPeer = db.peers[ownerId]
    local have = key and db.remote[key]
    local reqAt = not origId and requested[id] and requested[id][key]
    local wasRequested = reqAt and (time() - reqAt) <= 120
    -- A key stays with its owner; a direct record only for a character the sender announced or requested via "S"->"R".
    local mayStore = (not have or have.peer == ownerId) and (origId or (peer.chars and peer.chars[key]) or wasRequested)
    if peer.included and ownerPeer and ownerPeer.included and key and mayStore then
      local rec = Sync.CleanRecord(msg.rec)
      local rTs = rec and (rec.updated or 0) or 0
      local unsharedTs = ownerPeer.unshared and ownerPeer.unshared[key]
      local missingAfterHello = origId and ownerPeer.helloAt and not (ownerPeer.chars and ownerPeer.chars[key])
        and rTs <= (ownerPeer.helloMaxU or 0)
      local blocked = (origId or wasRequested) and (
        IsRenamedOrShadowed(db, ownerId, key, rec)
        or (unsharedTs and rTs <= unsharedTs)
        or missingAfterHello
      )
      if rec and not blocked and not IsLocalChar(db, key, rec) and (have or OwnedKeys(db, ownerId) < MAX_CHARS) then
        if not origId or not have or (have.updated or 0) < (rec.updated or 0) then
          rec.peer = ownerId
          if origId then rec.relayedBy = id end
          rec.localTargets = have and have.localTargets -- your kit target survives their updates
          db.remote[key] = rec
          if wasRequested then
            requested[id][key] = nil
            peer.chars = peer.chars or {}
            if not peer.chars[key] then peer.chars[key] = Summary(rec) end
          end
          Invalidate()
          RefreshSoon(rec)
        end
      end
    end
  end
  RefreshSoon()
end

-- Group membership ------------------------------------------------------------------------

function Sync.Include(id)
  local db = DB()
  local peer = db.peers[id]
  if not peer then return end
  peer.included, peer.asked = true, nil
  -- An invite this player answered under a looser name (bare first name) is settled: left in
  -- place it is whispered again at every login. An exact invite to someone else never matches.
  for pk, p in pairs(db.pendingAdd) do
    local pname = (type(p) == "table" and p.name) or pk
    local hit = peer.name and NamesMatchLoose(pname, peer.name)
    for n in pairs(peer.names or {}) do hit = hit or NamesMatchLoose(pname, n) end
    if hit then db.pendingAdd[pk] = nil end
  end
  Invalidate()
  if peer.name then Sync.Send(Sync.Hello(), "WHISPER", peer.name) end
  RequestChanged(id)
  if ns.RefreshWindow then ns.RefreshWindow() end
end

function Sync.Exclude(id)
  local db = DB()
  local peer = db.peers[id]
  if not peer then return end
  local wasIncluded = peer.included
  peer.included = false
  peer.chars, peer.skillups = {}, nil
  peer.unshared, peer.helloAt, peer.helloMaxU = nil, nil, nil
  if ns.Demand and ns.Demand.ForgetPeer then ns.Demand.ForgetPeer(id) end
  requested[id] = nil
  for key, rec in pairs(db.remote) do
    if rec.peer == id then db.remote[key] = nil end
  end
  Invalidate()
  -- A HELLO listing no character: their client drops the ones we shared (r = no reply wanted).
  if wasIncluded and peer.name then
    Sync.Send({ t = "H", v = PROTO, id = db.accountId, r = true, c = {} }, "WHISPER", peer.name)
  end
  if ns.RefreshWindow then ns.RefreshWindow() end
end

-- New alt claimed by a player in your group (see OnMessage): accept binds it to the account.
function Sync.AcceptAlt(id)
  local peer = DB().peers[id]
  if not (peer and peer.pendingAlt) then return end
  local alt = peer.pendingAlt
  peer.names = peer.names or {}
  peer.names[alt] = true
  peer.name = alt
  peer.seen = time()
  peer.pendingAlt = nil
  if peer.included then
    Sync.Send(Sync.Hello(), "WHISPER", alt)
    RequestChanged(id)
    if ns.Requests then ns.Requests.OnPeerSeen(id) end
  end
  if ns.RefreshWindow then ns.RefreshWindow() end
end
function Sync.RefuseAlt(id)
  local peer = DB().peers[id]
  if not (peer and peer.pendingAlt) then return end
  peer.refusedAlts = peer.refusedAlts or {}
  peer.refusedAlts[peer.pendingAlt] = true
  peer.pendingAlt = nil
  if ns.RefreshWindow then ns.RefreshWindow() end
end
-- Forget a player entirely (their characters and the names bound to their account): the next
-- contact starts fresh, like a new player.
function Sync.ForgetPeer(id)
  Sync.Exclude(id)
  DB().peers[id] = nil
  if ns.ForeverDB and ns.ForeverDB.ForgetPeer then ns.ForeverDB.ForgetPeer(id) end
  if ns.RefreshWindow then ns.RefreshWindow() end
end

local function PeerMatches(name, peer, matcher)
  if peer.name and matcher(name, peer.name) then return true end
  for k in pairs(peer.names or {}) do
    if matcher(name, k) then return true end
  end
  for k in pairs(peer.chars or {}) do
    if matcher(name, k) then return true end
  end
  return false
end

local function ExactName(a, b)
  return a:lower() == b:lower() or (ns.IsSameChar and ns.IsSameChar(a, b))
end

local function PeerByName(name)
  if type(name) ~= "string" or name == "" then return nil end
  local exact = ExactName
  for id, peer in pairs(DB().peers) do
    if PeerMatches(name, peer, exact) then return id, peer end
  end
  local looseId, loosePeer
  for id, peer in pairs(DB().peers) do
    if PeerMatches(name, peer, NamesMatchLoose) then
      if looseId then return nil end
      looseId, loosePeer = id, peer
    end
  end
  return looseId, loosePeer
end
Sync.PeerByName = PeerByName

-- The one "First Last" for a bare first name in server-given lists (guild, group, friends) or the
-- group; never stubs, mail or directory a stranger can fill. nil when 0 or 2+ (or not Forever).
local function ResolveInviteName(first)
  if not ns.TwoPartNames() or first:find("[%s%-]") then return nil end
  local low, found = first:lower(), nil
  local function Consider(n)
    if type(n) ~= "string" or (issecretvalue and issecretvalue(n)) then return end
    local bare = (n:match("^[^-]+") or n):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
    if not bare:find(" ", 1, true) or (bare:match("^%S+") or ""):lower() ~= low then return end
    if IsLocalChar(DB(), bare) then return end
    if found == nil then found = bare elseif found and found:lower() ~= bare:lower() then found = false end
  end
  if IsInGuild and IsInGuild() and GetNumGuildMembers and GetGuildRosterInfo then
    for i = 1, (GetNumGuildMembers() or 0) do Consider((GetGuildRosterInfo(i))) end
  end
  local prefix = IsInRaid and IsInRaid() and "raid" or "party"
  for i = 1, math.min(GetNumGroupMembers and GetNumGroupMembers() or 0, 40) do
    Consider(ns.UnitFullName and ns.UnitFullName(prefix .. i))
  end
  if C_FriendList and C_FriendList.GetNumFriends and C_FriendList.GetFriendInfoByIndex then
    for i = 1, (C_FriendList.GetNumFriends() or 0) do
      local info = C_FriendList.GetFriendInfoByIndex(i)
      Consider(info and info.name)
    end
  end
  for _, p in pairs(DB().peers) do
    if p.included then
      Consider(p.name)
      for n in pairs(p.names or {}) do Consider(n) end
    end
  end
  return found or nil
end

-- Adds a player by name: includes immediately if already seen, else stores a pending invite
-- and whispers HELLO (retried automatically on login / sync). noResolve: the caller names one
-- specific player (target, quick list, menu), so a bare first name is never swapped for a namesake.
function Sync.AddByName(name, noResolve)
  name = type(name) == "string" and name:match("^%s*(.-)%s*$") or ""
  if name == "" then return false end
  local selfName = Self()
  if selfName and NamesMatchLoose(name, selfName) then
    ns.Print(L["You cannot add yourself."])
    return false
  end
  if not noResolve then name = ResolveInviteName(name) or name end
  local short = name:match("^[^-]+") or name
  local id, found = PeerByName(name)
  -- A player outside the group is included at once only under the exact name typed or resolved.
  if id and not found.included and not PeerMatches(name, found, ExactName) then id = nil end
  if id then
    local db = DB()
    for pk, p in pairs(db.pendingAdd) do
      local pname = (type(p) == "table" and p.name) or pk
      if NamesMatchLoose(pname, name) then db.pendingAdd[pk] = nil end
    end
    Sync.Include(id)
    ns.Print(L["%s added to the group"]:format(name))
    return true
  end
  local db = DB()
  local addKey = (name:find("-", 1, true) and name or short):lower()
  db.pendingAdd[addKey] = { name = name, t = time() }
  Sync.Send(Sync.Hello(), "WHISPER", name)
  ns.Print(L["%s contacted; added as soon as they answer"]:format(name))
  if ns.RefreshWindow then ns.RefreshWindow() end
  return true
end

function Sync.PendingAdds()
  local out = {}
  for k, p in pairs(DB().pendingAdd) do
    if p and p.name then out[#out + 1] = { key = k, name = p.name, t = p.t } end
  end
  table.sort(out, function(a, b) return a.name < b.name end)
  return out
end

function Sync.CancelAdd(key)
  local db = DB()
  if key then db.pendingAdd[key] = nil end
  if ns.RefreshWindow then ns.RefreshWindow() end
end

function Sync.RetryAdd(key)
  local p = key and DB().pendingAdd[key]
  if not (p and p.name) then return end
  p.t = time()
  Sync.Send(Sync.Hello(), "WHISPER", p.name)
  ns.Print(L["%s contacted; added as soon as they answer"]:format(p.name))
  if ns.RefreshWindow then ns.RefreshWindow() end
end

-- Friendly player currently targeted (nil if none or self).
function Sync.TargetPlayerName()
  if not (UnitExists and UnitExists("target") and UnitIsPlayer and UnitIsPlayer("target")) then return nil end
  if UnitIsFriend and not UnitIsFriend("player", "target") then return nil end
  if UnitIsUnit and UnitIsUnit("player", "target") then return nil end
  local name = ns.UnitFullName and ns.UnitFullName("target") or (UnitName and UnitName("target"))
  if not name or (issecretvalue and issecretvalue(name)) then return nil end
  return name
end

-- Online candidates from party/raid, friends list and guild not yet in peers or pending.
-- Returns { { name, class, source = "party"|"friend"|"guild" }, ... }.
function Sync.QuickAddCandidates()
  local db = DB()
  local skip, skipNames, out = {}, {}, {}
  local function AddSkip(n)
    if type(n) ~= "string" or n == "" then return end
    local s = (n:match("^[^-]+") or n):lower()
    skip[s] = true
    skipNames[#skipNames + 1] = n
  end
  AddSkip(Self())
  for k in pairs(ComradeCraftDB and ComradeCraftDB.chars or {}) do AddSkip(k) end
  for _, peer in pairs(db.peers) do
    AddSkip(peer.name)
    for n in pairs(peer.names or {}) do AddSkip(n) end
    for ck in pairs(peer.chars or {}) do AddSkip(ck) end
  end
  for k, p in pairs(db.pendingAdd) do
    AddSkip(k)
    if type(p) == "table" and p.name then AddSkip(p.name) end
  end
  local function Push(name, class, source)
    if not name or name == "" or (issecretvalue and issecretvalue(name)) then return end
    local short = name:match("^[^-]+") or name
    local low = short:lower()
    if skip[low] then return end
    for i = 1, #skipNames do
      if NamesMatchLoose(name, skipNames[i]) then return end
    end
    skip[low] = true
    skipNames[#skipNames + 1] = name
    out[#out + 1] = { name = short, class = class, source = source }
  end
  -- Party / raid
  local nGroup = GetNumGroupMembers and GetNumGroupMembers() or 0
  if nGroup > 0 then
    local prefix = IsInRaid and IsInRaid() and "raid" or "party"
    for i = 1, nGroup do
      local unit = prefix .. i
      if UnitExists and UnitExists(unit) and (not UnitIsConnected or UnitIsConnected(unit))
        and (not UnitIsUnit or not UnitIsUnit(unit, "player")) then
        local cls = UnitClass and select(2, UnitClass(unit))
        Push(ns.UnitFullName and ns.UnitFullName(unit) or (UnitName and UnitName(unit)), cls, "party")
      end
    end
  end
  -- Online friends
  if C_FriendList and C_FriendList.GetNumFriends and C_FriendList.GetFriendInfoByIndex then
    for i = 1, C_FriendList.GetNumFriends() do
      local info = C_FriendList.GetFriendInfoByIndex(i)
      if info and info.connected and info.name then
        Push(info.name, nil, "friend")
      end
    end
  end
  -- Online guildmates
  if IsInGuild and IsInGuild() and GetNumGuildMembers and GetGuildRosterInfo then
    for i = 1, GetNumGuildMembers() do
      local gname, _, _, _, _, _, _, _, online, _, cls = GetGuildRosterInfo(i)
      if online and gname then Push(gname, cls, "guild") end
    end
  end
  local order = { party = 1, friend = 2, guild = 3 }
  table.sort(out, function(a, b)
    if order[a.source] ~= order[b.source] then return order[a.source] < order[b.source] end
    return a.name < b.name
  end)
  return out
end

-- Wiring ----------------------------------------------------------------------------------

-- A far-future date saved before the skew check would freeze that record: let the owner update it.
function Sync.ResetFutureDates()
  for _, rec in pairs(DB().remote) do
    if type(rec) == "table" and (rec.updated or 0) > time() + MAX_SKEW then rec.updated = 0 end
  end
end

ns.On("PLAYER_LOGIN", function()
  for _, p in pairs(DB().peers) do -- older versions kept summaries of players outside the group
    if not p.included then p.chars, p.skillups = {}, nil end
  end
  Sync.ResetFutureDates()
  Sync.PrunePeers()
  local comm = LibStub and LibStub("AceComm-3.0", true)
  if comm then
    comm:Embed(Sync)
    Sync:RegisterComm(PREFIX, function(_, text, dist, sender) Sync.OnMessage(text, dist, sender) end)
  end
  if ChatFrame_AddMessageEventFilter and ERR_CHAT_PLAYER_NOT_FOUND_S then
    ChatFrame_AddMessageEventFilter("CHAT_MSG_SYSTEM", function(_, _, text)
      local now = time()
      local hit = false
      for name, t in pairs(whispered) do
        if now - t >= 10 then
          whispered[name] = nil
        elseif not hit and text == ERR_CHAT_PLAYER_NOT_FOUND_S:format(name) then
          hit = true
        end
      end
      if hit then return true end
    end)
  end
  if C_Timer then C_Timer.After(10, Sync.Announce) end
  if Menu and Menu.ModifyMenu then
    local tags = { "MENU_UNIT_PLAYER", "MENU_UNIT_PARTY", "MENU_UNIT_RAID_PLAYER", "MENU_UNIT_FRIEND", "MENU_UNIT_COMMUNITIES_GUILD_MEMBER" }
    for _, tag in ipairs(tags) do
      pcall(Menu.ModifyMenu, tag, function(_, root, ctx)
        local name = ctx and ctx.name
        if not name and ctx and ctx.unit and UnitIsPlayer and UnitIsPlayer(ctx.unit)
          and (not UnitIsFriend or UnitIsFriend("player", ctx.unit)) then
          name = ns.UnitFullName and ns.UnitFullName(ctx.unit) or (UnitName and UnitName(ctx.unit))
        end
        if not name or name == "" or (issecretvalue and issecretvalue(name)) then return end
        local selfName = Self()
        if selfName and NamesMatchLoose(name, selfName) then return end
        local _, peer = PeerByName(name)
        if peer and peer.included then return end
        local short = name:match("^[^-]+") or name
        local target = short
        local r = name:match("^[^-]+%-(.+)$")
        local mr = GetRealmName and GetRealmName()
        if r and mr and r:gsub("[%s%-']", ""):lower() ~= mr:gsub("[%s%-']", ""):lower() then target = name end
        root:CreateDivider()
        root:CreateButton(L["ComradeCraft: Add to group"], function() Sync.AddByName(target, true) end)
      end)
    end
  end
end)
ns.On("PLAYER_ENTERING_WORLD", function() Sync.Flush() end)
ns.On("ZONE_CHANGED_NEW_AREA", function() Sync.Flush() end)
ns.On("PLAYER_REGEN_ENABLED", function()
  if C_Timer and C_Timer.After then
    C_Timer.After(1.20, function() Sync.FlushCombatQueue() end)
  else
    Sync.FlushCombatQueue()
  end
end)

-- Commands --------------------------------------------------------------------------------

ns.commands.sync = function()
  Sync.Announce()
  ns.Print(L["sync: sent to the players in your group"])
end

-- /comrade share [on|off|all|none]: share the current character or every character on this account.
ns.commands.share = function(arg)
  if arg == "all" then
    local n = Sync.SetAllShared(true)
    ns.Print(L["All characters (%d) are now shared with your group"]:format(n))
    return
  elseif arg == "none" then
    Sync.SetAllShared(false)
    ns.Print(L["No character is shared anymore"])
    return
  end
  local on = arg ~= "off"
  Sync.SetShared(ns.CharKey(), on)
  ns.Print((on and L["%s is shared with your group"] or L["%s is no longer shared"]):format(ns.CharKey()))
end

-- /comrade guildping [on|off]: the login presence signal on the guild channel.
ns.commands.guildping = function(arg)
  local db = DB()
  db.settings = db.settings or {}
  db.settings.guildPing = arg ~= "off"
  ns.Print(db.settings.guildPing and L["guild presence signal: on"] or L["guild presence signal: off"])
end

ns.commands.peers = function()
  local any = false
  for _, peer in pairs(DB().peers) do
    any = true
    local n = 0
    for _ in pairs(peer.chars or {}) do n = n + 1 end
    ns.Print(L["  %s: %d characters, %s"]:format(peer.name or "?", n,
      peer.included and L["in the group"] or (peer.asked and L["wants to join"] or L["suggested"])))
  end
  if not any then ns.Print(L["no peer seen yet (they need ComradeCraft)"]) end
end

ns.commands.add = function(name)
  Sync.AddByName(name)
end

ns.commands.remove = function(name)
  local id = PeerByName(name)
  if id then
    Sync.Exclude(id)
    ns.Print(L["%s removed from the group"]:format(name))
  end
end
