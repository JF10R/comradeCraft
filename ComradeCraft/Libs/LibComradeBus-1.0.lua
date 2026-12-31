-- LibComradeBus-1.0.lua (MIT License - Shared Semantic Capability Bus for Comrade Suite)
-- Pure Lua 5.1, headless-safe, 100% ASCII enUS, zero per-query table/closure allocations.
-- MINOR = 3 (T3.3): canonical 5-repo bus; pre-sorted per-port cache, static comparator,
-- single-provider fast path, safe upgrade OnEvent re-bind, re-entrant Publish/Unsubscribe,
-- non-aliasing stock.self@1 snapshots, reagent-bag probe, combat-idle scheduler pump.

local MAJOR, MINOR = "LibComradeBus-1.0", 3

local G = type(_G) == "table" and _G or {}
if type(G.LibStub) ~= "table" and type(G.LibStub) ~= "function" then
  local libs, minors = {}, {}
  G.LibStub = setmetatable({
    minor = 1, libs = libs, minors = minors,
    NewLibrary = function(self, major, minor)
      minor = tonumber(type(minor) == "string" and minor:match("%d+") or minor) or 0
      local old = self.minors[major]
      if old and old >= minor then return nil end
      self.minors[major] = minor
      self.libs[major] = self.libs[major] or {}
      return self.libs[major], old
    end,
    GetLibrary = function(self, major, silent)
      local lib = self.libs[major]
      if not lib and not silent then error("Cannot find library: " .. tostring(major), 2) end
      return lib, self.minors[major]
    end,
    IterateLibraries = function(self) return pairs(self.libs) end,
  }, { __call = function(self, major, silent) return self:GetLibrary(major, silent) end })
end
local existing = type(G.LibComradeBus) == "table" and G.LibComradeBus or nil
local ls = type(G.LibStub) == "table" and G.LibStub or nil
local bus = nil

if ls and type(ls.NewLibrary) == "function" then
  if existing and (existing._minor or 0) >= MINOR then
    if type(ls.libs) == "table" then ls.libs[MAJOR] = existing end
    if type(ls.minors) == "table" then ls.minors[MAJOR] = existing._minor end
    return existing
  end
  local stubLib = ls:NewLibrary(MAJOR, MINOR)
  if not stubLib then
    local cur = type(ls.GetLibrary) == "function" and ls:GetLibrary(MAJOR, true) or nil
    if cur then G.LibComradeBus = cur end
    return cur
  end
  if existing and existing ~= stubLib then
    for k, v in pairs(existing) do
      if stubLib[k] == nil then stubLib[k] = v end
    end
  end
  bus = stubLib
else
  if existing and (existing._minor or 0) >= MINOR then
    return existing
  end
  bus = existing or {}
end

G.LibComradeBus = bus
bus.MAJOR = MAJOR
bus.MINOR = MINOR
bus._minor = MINOR
bus.BREAKER_THRESHOLD = bus.BREAKER_THRESHOLD or 3
bus.DEFAULT_BUDGET_MS = bus.DEFAULT_BUDGET_MS or 2.0
bus.FRESHNESS_TTL_SEC = 5.0

local pairs, type, pcall, rawget = pairs, type, pcall, rawget
local tonumber, tostring = tonumber, tostring
local table_sort, table_remove, table_concat = table.sort, table.remove, table.concat
local string_format = string.format
local math_max, math_min = math.max, math.min
local coroutine_create, coroutine_resume, coroutine_status = coroutine.create, coroutine.resume, coroutine.status

local function ShiftSelf(a, b, ...)
  if a == bus then return b, ... end
  return a, b, ...
end

local function IsSecret(v)
  local fn = G.issecretvalue
  return type(fn) == "function" and fn(v) == true
end

local function NowSec()
  local gt = G.GetTime
  if type(gt) == "function" then
    local v = gt()
    if type(v) == "number" then return v end
  end
  if type(os) == "table" and type(os.clock) == "function" then
    return os.clock()
  end
  return 0.0
end

local function NowMs()
  local dp = G.debugprofilestop
  if type(dp) == "function" then
    local ok, v = pcall(dp)
    if ok and type(v) == "number" then return v end
  end
  return NowSec() * 1000.0
end

local function NowEpoch()
  local tf = G.time
  if type(tf) == "function" then
    local ok, v = pcall(tf)
    if ok and type(v) == "number" then return v end
  end
  return 0
end

local function InCombat()
  local ic = G.InCombatLockdown
  return type(ic) == "function" and ic() == true
end

bus.PORTS = {
  "price.floor@1", "price.fair@1", "price.netExit@1", "price.de@1", "price.vendor@1",
  "stock.self@1", "stock.account@1",
  "item.score@1", "item.upgrade@1", "combat.ttk@1",
  "nav.waypoint@1", "nav.eta@1", "quest.forItem@1", "quest.upcoming@1",
  "craft.cost@1", "craft.reserve@1", "craft.unlock@1",
  "intent.shop@1", "shadow.lambda@1",
}

bus._providers = bus._providers or {}
bus._sortedCache = {}
bus._subs = bus._subs or {}
bus._subErrors = bus._subErrors or {}
bus._pubDepth = bus._pubDepth or {}
bus._subDirty = bus._subDirty or {}
bus._addons = bus._addons or {}
bus._loadTimes = bus._loadTimes or {}
bus._loadStarts = bus._loadStarts or {}
bus._hints = bus._hints or {}
bus._bagStock = bus._bagStock or {}
bus._schedQueue = bus._schedQueue or {}
bus._schedStats = bus._schedStats or { completed = 0, totalMs = 0, errors = 0 }
bus._bootMs = bus._bootMs or NowMs()

local sortedCache = bus._sortedCache

local function EvalFreshness(p)
  local ffn = p.freshnessFn
  if not ffn then return 1.0 end
  local ok, f = pcall(ffn)
  if ok and type(f) == "number" and f == f then
    return math_max(0.0, math_min(1.0, f))
  end
  return 0.0
end

-- Module-level static comparator: 0 closure allocations per sort.
local function CompareProviders(x, y)
  local sx, sy = x._cachedScore or 0, y._cachedScore or 0
  if sx ~= sy then return sx > sy end
  local px, py = x.priority or 50, y.priority or 50
  if px ~= py then return px > py end
  return (x.owner or "") < (y.owner or "")
end

local function InvalidatePort(port)
  if type(port) == "string" then
    sortedCache[port] = nil
  end
end

local function RebuildPortCache(port, nowSec)
  local map = bus._providers[port]
  local entry = sortedCache[port]
  if not map then
    if entry then
      entry.n = 0
      entry.hasFresh = false
      for i = #entry.list, 1, -1 do entry.list[i] = nil end
    end
    return nil
  end
  if not entry then
    entry = { list = {}, n = 0, ts = 0.0, hasFresh = false }
    sortedCache[port] = entry
  end
  local list = entry.list
  local prevLen = #list
  local n = 0
  local hasFresh = false
  for _, p in pairs(map) do
    if not p.tripped then
      if not p.calls then p.calls = 0 end
      if not p.errors then p.errors = 0 end
      if p.freshnessFn then hasFresh = true end
      local fresh = EvalFreshness(p)
      p._cachedFresh = fresh
      p._cachedScore = (p.quality or p.priority or 50) * fresh
      n = n + 1
      list[n] = p
    end
  end
  for i = n + 1, prevLen do
    list[i] = nil
  end
  if n > 1 then
    table_sort(list, CompareProviders)
  end
  entry.n = n
  entry.hasFresh = hasFresh
  entry.ts = nowSec or (hasFresh and NowSec() or 0.0)
  return entry
end

function bus.InvalidateCache(a, b)
  local port = ShiftSelf(a, b)
  if type(port) == "string" and port ~= "" then
    sortedCache[port] = nil
  else
    for k in pairs(sortedCache) do sortedCache[k] = nil end
  end
end

function bus.RegisterAddon(a, b)
  local name = ShiftSelf(a, b)
  if type(name) == "string" and name ~= "" then
    bus._addons[name] = true
  end
end

function bus.MarkLoadStart(a, b)
  local name = ShiftSelf(a, b)
  if type(name) == "string" and name ~= "" then
    bus._addons[name] = true
    bus._loadStarts[name] = NowMs()
  end
end

function bus.MarkLoadEnd(a, b)
  local name = ShiftSelf(a, b)
  if type(name) == "string" and name ~= "" then
    bus._addons[name] = true
    local t0 = bus._loadStarts[name]
    if type(t0) == "number" then
      bus._loadTimes[name] = math_max(0, NowMs() - t0)
    end
  end
end

function bus.SetHint(a, b, c)
  local key, text = ShiftSelf(a, b, c)
  if type(key) ~= "string" or key == "" then return end
  bus._hints[key] = (type(text) == "string" and text ~= "") and text or nil
end

function bus.Provide(a, b, c, d, e)
  local port, owner, fnTbl, opts = ShiftSelf(a, b, c, d, e)
  if type(port) ~= "string" or port == "" or type(owner) ~= "string" or owner == "" then
    return false
  end
  if type(fnTbl) ~= "table" and type(fnTbl) ~= "function" then
    return false
  end
  opts = type(opts) == "table" and opts or {}
  local prio = tonumber(opts.priority) or 50
  local qual = tonumber(opts.quality) or prio
  local map = bus._providers[port]
  if not map then
    map = {}
    bus._providers[port] = map
  end
  map[owner] = {
    port = port,
    owner = owner,
    fnTbl = fnTbl,
    priority = prio,
    quality = qual,
    freshnessFn = type(opts.freshnessFn) == "function" and opts.freshnessFn or nil,
    errors = 0,
    totalErrors = 0,
    calls = 0,
    tripped = false,
    status = "GREEN",
    lastError = nil,
    lastErrorTs = 0,
    _cachedFresh = 1.0,
    _cachedScore = qual,
  }
  bus._addons[owner] = true
  InvalidatePort(port)
  return true
end

function bus.Unprovide(a, b, c)
  local port, owner = ShiftSelf(a, b, c)
  local map = type(port) == "string" and bus._providers[port] or nil
  if not (map and owner and map[owner]) then return false end
  map[owner] = nil
  InvalidatePort(port)
  return true
end

function bus.HasProvider(a, b)
  local port = ShiftSelf(a, b)
  local map = type(port) == "string" and bus._providers[port] or nil
  if not map then return false end
  for _, p in pairs(map) do
    if not p.tripped then return true end
  end
  return false
end

local function HandleProviderError(port, p, err)
  local thresh = bus.BREAKER_THRESHOLD or 3
  p.errors = p.errors + 1
  p.totalErrors = p.totalErrors + 1
  p.lastError = tostring(err)
  p.lastErrorTs = NowEpoch()
  if p.errors >= thresh then
    p.tripped = true
    p.status = "RED"
    InvalidatePort(port)
  else
    p.status = "YELLOW"
  end
end

function bus.Query(a, b, c, ...)
  if a == bus then
    return bus._queryImpl(b, c, ...)
  end
  return bus._queryImpl(a, b, c, ...)
end

function bus._queryImpl(port, method, ...)
  if port == nil then return nil end
  local entry = sortedCache[port]
  if not entry then
    if type(port) ~= "string" then return nil end
    entry = RebuildPortCache(port)
    if not entry then return nil end
  elseif entry.hasFresh and entry.n > 1 then
    local now = NowSec()
    if (now - entry.ts) >= (bus.FRESHNESS_TTL_SEC or 5.0) then
      entry = RebuildPortCache(port, now)
      if not entry then return nil end
    end
  end

  local n = entry.n
  if n == 0 then return nil end
  local cands = entry.list

  -- Zero-alloc single-provider fast path (CZ-25B)
  if n == 1 then
    local p = cands[1]
    if p.tripped then
      InvalidatePort(port)
      return nil
    end
    local fnTbl = p.fnTbl
    local fn
    if type(fnTbl) == "table" then
      if method ~= nil then
        fn = fnTbl[method]
      else
        fn = fnTbl.get or fnTbl.query or fnTbl.call
      end
    else
      fn = fnTbl
    end
    if type(fn) == "function" then
      p.calls = p.calls + 1
      local ok, r1, r2, r3, r4, r5 = pcall(fn, ...)
      if ok then
        if p.errors ~= 0 then
          p.errors = 0
          p.status = "GREEN"
        end
        if r1 ~= nil then return r1, r2, r3, r4, r5 end
        return nil
      end
      HandleProviderError(port, p, r1)
    end
    return nil
  end

  -- Multi-provider zero-alloc fallback loop over pre-sorted cands
  for i = 1, n do
    local p = cands[i]
    if p and not p.tripped then
      local fnTbl = p.fnTbl
      local fn
      if type(fnTbl) == "table" then
        if method ~= nil then
          fn = fnTbl[method]
        else
          fn = fnTbl.get or fnTbl.query or fnTbl.call
        end
      else
        fn = fnTbl
      end
      if type(fn) == "function" then
        p.calls = p.calls + 1
        local ok, r1, r2, r3, r4, r5 = pcall(fn, ...)
        if ok then
          if p.errors ~= 0 then
            p.errors = 0
            p.status = "GREEN"
          end
          if r1 ~= nil then return r1, r2, r3, r4, r5 end
        else
          HandleProviderError(port, p, r1)
        end
      end
    end
  end
  return nil
end

function bus.Subscribe(a, b, c, d)
  local event, owner, fn = ShiftSelf(a, b, c, d)
  if type(event) ~= "string" or event == "" or type(owner) ~= "string" or type(fn) ~= "function" then
    return false
  end
  local list = bus._subs[event]
  if not list then
    list = {}
    bus._subs[event] = list
  end
  for i = 1, #list do
    if list[i].owner == owner then
      list[i].fn = fn
      list[i]._dead = nil
      return true
    end
  end
  list[#list + 1] = { owner = owner, fn = fn }
  bus._addons[owner] = true
  return true
end

function bus.Unsubscribe(a, b, c)
  local event, owner = ShiftSelf(a, b, c)
  local list = type(event) == "string" and bus._subs[event] or nil
  if not list then return false end
  for i = #list, 1, -1 do
    if list[i].owner == owner and not list[i]._dead then
      if (bus._pubDepth[event] or 0) > 0 then
        list[i]._dead = true
        bus._subDirty[event] = true
      else
        table_remove(list, i)
      end
      return true
    end
  end
  return false
end

function bus.Publish(a, b, ...)
  if a == bus then
    return bus._publishImpl(b, ...)
  end
  return bus._publishImpl(a, b, ...)
end

function bus._publishImpl(event, ...)
  local list = type(event) == "string" and bus._subs[event] or nil
  if not list or #list == 0 then return 0 end
  local depth = (bus._pubDepth[event] or 0) + 1
  bus._pubDepth[event] = depth
  local sent = 0
  local n = #list
  for i = 1, n do
    local sub = list[i]
    if sub and not sub._dead and type(sub.fn) == "function" then
      local ok, err = pcall(sub.fn, ...)
      if ok then
        sent = sent + 1
      else
        bus._subErrors[sub.owner] = { event = event, err = tostring(err), ts = NowEpoch() }
      end
    end
  end
  depth = depth - 1
  bus._pubDepth[event] = depth > 0 and depth or nil
  if depth == 0 and bus._subDirty[event] then
    bus._subDirty[event] = nil
    for i = #list, 1, -1 do
      if list[i]._dead then
        table_remove(list, i)
      end
    end
  end
  return sent
end

bus._bagAlt = bus._bagAlt or {}
bus._bagDiff = bus._bagDiff or {}
if bus._bagsDirty == nil then bus._bagsDirty = true end

local EMPTY_DIFF = {}

local function GetMaxPlayerBag(getSlots)
  local total = tonumber(rawget(G, "NUM_TOTAL_EQUIPPED_BAG_SLOTS"))
  if total and total >= 4 then return total end
  local base = tonumber(rawget(G, "NUM_BAG_SLOTS")) or 4
  local ci = rawget(G, "Constants")
  local ic = type(ci) == "table" and ci.InventoryConstants or nil
  local rSlots = tonumber(type(ic) == "table" and ic.NumReagentBagSlots or nil)
    or tonumber(rawget(G, "NUM_REAGENTBAG_SLOTS"))
    or 0
  if rSlots > 0 then return base + rSlots end
  local en = rawget(G, "Enum")
  local bi = type(en) == "table" and en.BagIndex or nil
  local rIdx = tonumber(type(bi) == "table" and bi.ReagentBag or nil)
  if rIdx and rIdx > base then return rIdx end
  if type(getSlots) == "function" then
    local extra = base + 1
    local bankFirst = tonumber(type(bi) == "table" and bi.BankBag_1 or nil)
    if not bankFirst or bankFirst > extra then
      local okE, nE = pcall(getSlots, extra)
      if okE and not IsSecret(nE) and (tonumber(nE) or 0) > 0 then
        return extra
      end
    end
  end
  return base
end

local function ScanSelfBags()
  local cur = bus._bagAlt
  for k in pairs(cur) do cur[k] = nil end
  local cc = G.C_Container
  local getSlots = (type(cc) == "table" and cc.GetContainerNumSlots) or G.GetContainerNumSlots
  local getInfo = type(cc) == "table" and cc.GetContainerItemInfo or nil
  local getLegacy = G.GetContainerItemInfo
  if type(getSlots) == "function" then
    local maxBag = GetMaxPlayerBag(getSlots)
    for bag = 0, maxBag do
      local okS, nSlots = pcall(getSlots, bag)
      nSlots = (okS and not IsSecret(nSlots) and tonumber(nSlots)) or 0
      for slot = 1, nSlots do
        local iid, cnt = nil, 0
        if type(getInfo) == "function" then
          local okI, info = pcall(getInfo, bag, slot)
          if okI and type(info) == "table" and not IsSecret(info) then
            iid = (not IsSecret(info.itemID)) and tonumber(info.itemID) or nil
            cnt = (not IsSecret(info.stackCount)) and tonumber(info.stackCount) or 1
          end
        elseif type(getLegacy) == "function" then
          local okI, _, cVal, _, _, _, _, _, _, _, idVal = pcall(getLegacy, bag, slot)
          if okI then
            iid = (not IsSecret(idVal)) and tonumber(idVal) or nil
            cnt = (not IsSecret(cVal)) and tonumber(cVal) or 1
          end
        end
        if iid and iid > 0 and cnt > 0 then
          cur[iid] = (cur[iid] or 0) + cnt
        end
      end
    end
  end
  local prev = bus._bagStock
  local changed = false
  for id, qty in pairs(cur) do
    if qty ~= (prev[id] or 0) then changed = true; break end
  end
  if not changed then
    for id, qty in pairs(prev) do
      if not cur[id] and qty ~= 0 then changed = true; break end
    end
  end
  if not changed then
    return EMPTY_DIFF, prev, false
  end
  -- Snapshot fresh tables on actual bag changes so retained diff/cur refs never alias.
  local nextStock, nextDiff = {}, {}
  for id, qty in pairs(cur) do
    nextStock[id] = qty
    local d = qty - (prev[id] or 0)
    if d ~= 0 then nextDiff[id] = d end
  end
  for id, qty in pairs(prev) do
    if not cur[id] and qty ~= 0 then nextDiff[id] = -qty end
  end
  bus._bagStock = nextStock
  bus._bagDiff = nextDiff
  return nextDiff, nextStock, true
end

function bus._ensureSelfBags()
  if bus._bagsDirty then
    bus._bagsDirty = false
    ScanSelfBags()
  end
  return bus._bagStock
end

function bus.OnBagUpdateDelayed()
  bus._bagsDirty = false
  local diff, cur, changed = ScanSelfBags()
  if changed then
    bus._publishImpl("stock.self@1", diff, cur)
  end
  return diff, cur, changed
end

local function OnPassiveBagInvalidated()
  local subs = bus._subs["stock.self@1"]
  if subs and #subs > 0 then
    bus.OnBagUpdateDelayed()
  else
    bus._bagsDirty = true
  end
end

do
  local stockMap = bus._providers["stock.self@1"]
  if not stockMap or stockMap["LibComradeBus"] or not bus.HasProvider("stock.self@1") then
    bus.Provide("stock.self@1", "LibComradeBus", {
      get = function(itemID)
        local id = tonumber(itemID)
        local st = bus._ensureSelfBags()
        return id and (st[id] or 0) or 0
      end,
      getAll = function() return bus._ensureSelfBags() end,
      rescan = function() return bus.OnBagUpdateDelayed() end,
    }, { priority = 40 })
  end
end

local function StepPump()
  bus.StepScheduler()
end

local function EnsureSchedulerPump()
  local f = bus._frame
  if not (f and type(f.SetScript) == "function") then return end
  if #bus._schedQueue > 0 and not InCombat() then
    if not bus._pumpActive then
      bus._pumpActive = true
      f:SetScript("OnUpdate", StepPump)
    end
  elseif bus._pumpActive then
    bus._pumpActive = false
    f:SetScript("OnUpdate", nil)
  end
end

function bus.RunSliced(a, b, c, d)
  local name, coro, budgetMs = ShiftSelf(a, b, c, d)
  if type(coro) == "function" then
    coro = coroutine_create(coro)
  end
  if type(coro) ~= "thread" then return false end
  local nm = tostring(name or "task")
  local budget = math_max(0.2, tonumber(budgetMs) or bus.DEFAULT_BUDGET_MS)
  for i = #bus._schedQueue, 1, -1 do
    if bus._schedQueue[i].name == nm then table_remove(bus._schedQueue, i) end
  end
  bus._schedQueue[#bus._schedQueue + 1] = {
    name = nm, co = coro, budgetMs = budget, steps = 0, totalMs = 0,
  }
  EnsureSchedulerPump()
  return true
end

function bus.StepScheduler(a, b)
  local overrideBudget = ShiftSelf(a, b)
  if #bus._schedQueue == 0 or InCombat() then
    return false, InCombat() and "combat_paused" or "idle"
  end
  local task = bus._schedQueue[1]
  local budget = tonumber(overrideBudget) or task.budgetMs or bus.DEFAULT_BUDGET_MS
  local tStart = NowMs()
  while task and not InCombat() do
    local st = coroutine_status(task.co)
    if st == "dead" then
      table_remove(bus._schedQueue, 1)
      bus._schedStats.completed = bus._schedStats.completed + 1
      task = bus._schedQueue[1]
    else
      local tStep = NowMs()
      local ok, err = coroutine_resume(task.co)
      task.steps = task.steps + 1
      local elapsed = math_max(0, NowMs() - tStep)
      task.totalMs = task.totalMs + elapsed
      bus._schedStats.totalMs = bus._schedStats.totalMs + elapsed
      if not ok then
        bus._schedStats.errors = bus._schedStats.errors + 1
        bus._subErrors["sched:" .. task.name] = { event = "RunSliced", err = tostring(err), ts = NowEpoch() }
        table_remove(bus._schedQueue, 1)
        task = bus._schedQueue[1]
      elseif coroutine_status(task.co) == "dead" then
        table_remove(bus._schedQueue, 1)
        bus._schedStats.completed = bus._schedStats.completed + 1
        task = bus._schedQueue[1]
      end
      if (NowMs() - tStart) >= budget then break end
    end
  end
  EnsureSchedulerPump()
  return true, (#bus._schedQueue == 0) and "done" or "yielded"
end

local function CompareByOwner(x, y) return x.owner < y.owner end
local function CompareTripped(x, y)
  if x.port ~= y.port then return x.port < y.port end
  return x.owner < y.owner
end

function bus.Health()
  local worst = "GREEN"
  local portsOut, tripped = {}, {}
  for port, map in pairs(bus._providers) do
    local list = {}
    local activeOwner, bestScore = nil, -1
    for _, p in pairs(map) do
      local fresh = p.tripped and 0.0 or EvalFreshness(p)
      local score = p.tripped and 0.0 or ((p.quality or p.priority or 50) * fresh)
      if p.status == "RED" then
        worst = "RED"
        tripped[#tripped + 1] = { port = port, owner = p.owner, errors = p.errors, lastError = p.lastError }
      elseif p.status == "YELLOW" and worst == "GREEN" then
        worst = "YELLOW"
      end
      if not p.tripped and score > bestScore then
        bestScore = score
        activeOwner = p.owner
      end
      list[#list + 1] = {
        owner = p.owner, priority = p.priority, quality = p.quality,
        freshness = fresh, score = score, calls = p.calls,
        errors = p.errors, totalErrors = p.totalErrors,
        tripped = p.tripped, status = p.status, lastError = p.lastError,
      }
    end
    table_sort(list, CompareByOwner)
    portsOut[port] = { active = activeOwner, providers = list }
  end
  table_sort(tripped, CompareTripped)
  return {
    status = worst,
    ports = portsOut,
    tripped = tripped,
    hints = bus._hints,
    scheduler = { active = #bus._schedQueue, pausedCombat = InCombat() },
  }
end

function bus.Perf()
  if type(G.UpdateAddOnMemoryUsage) == "function" then
    pcall(G.UpdateAddOnMemoryUsage)
  end
  local names, seen = {}, {}
  for nm in pairs(bus._addons) do
    if not seen[nm] and nm ~= "LibComradeBus" then
      seen[nm] = true
      names[#names + 1] = nm
    end
  end
  table_sort(names)
  local rows, totalMem = {}, 0
  for i = 1, #names do
    local nm = names[i]
    local mem = 0
    if type(G.GetAddOnMemoryUsage) == "function" then
      local ok, m = pcall(G.GetAddOnMemoryUsage, nm)
      if ok and type(m) == "number" and m == m then mem = m end
    end
    totalMem = totalMem + mem
    rows[#rows + 1] = {
      name = nm,
      memKB = mem,
      loadMs = bus._loadTimes[nm] or 0,
    }
  end
  return {
    addons = rows,
    totalMemKB = totalMem,
    scheduler = {
      active = #bus._schedQueue,
      completed = bus._schedStats.completed,
      totalMs = bus._schedStats.totalMs,
      errors = bus._schedStats.errors,
    },
  }
end

function bus.FormatHealth()
  local h = bus.Health()
  local lines = { string_format("[LibComradeBus] Health: %s (%d tripped)", h.status, #h.tripped) }
  local portKeys = {}
  for k in pairs(h.ports) do portKeys[#portKeys + 1] = k end
  table_sort(portKeys)
  for i = 1, #portKeys do
    local pk = portKeys[i]
    local p = h.ports[pk]
    local parts = {}
    for j = 1, #p.providers do
      local pr = p.providers[j]
      parts[#parts + 1] = string_format("%s[%s%s]", pr.owner, pr.status, pr.tripped and ":TRIPPED" or "")
    end
    lines[#lines + 1] = string_format("  %s -> %s (%s)", pk, tostring(p.active or "NONE"), table_concat(parts, ", "))
  end
  for k, txt in pairs(h.hints) do
    lines[#lines + 1] = string_format("  [HINT:%s] %s", tostring(k), tostring(txt))
  end
  return lines, h
end

function bus.FormatPerf()
  local p = bus.Perf()
  local lines = {
    string_format("[LibComradeBus] Perf: total=%.1f KB | sched active=%d done=%d (%.2f ms)",
      p.totalMemKB, p.scheduler.active, p.scheduler.completed, p.scheduler.totalMs),
  }
  for i = 1, #p.addons do
    local a = p.addons[i]
    lines[#lines + 1] = string_format("  %s: %.1f KB | load %.2f ms", a.name, a.memKB, a.loadMs)
  end
  return lines, p
end

local function DefaultPrint(msg)
  if type(G.DEFAULT_CHAT_FRAME) == "table" and type(G.DEFAULT_CHAT_FRAME.AddMessage) == "function" then
    G.DEFAULT_CHAT_FRAME:AddMessage(tostring(msg))
  end
end

function bus.PrintHealth(a, b)
  local fn = ShiftSelf(a, b)
  local outFn = type(fn) == "function" and fn or DefaultPrint
  local lines, h = bus.FormatHealth()
  for i = 1, #lines do outFn(lines[i]) end
  return h
end

function bus.PrintPerf(a, b)
  local fn = ShiftSelf(a, b)
  local outFn = type(fn) == "function" and fn or DefaultPrint
  local lines, p = bus.FormatPerf()
  for i = 1, #lines do outFn(lines[i]) end
  return p
end

local function OnBusEvent(_, event, arg1, arg2)
  if event == "BAG_UPDATE_DELAYED" then
    local mf = rawget(G, "MailFrame")
    local ct = rawget(G, "C_Timer")
    local mailOpen = type(mf) == "table" and type(mf.IsShown) == "function" and mf:IsShown() == true
    if mailOpen and type(ct) == "table" and type(ct.NewTimer) == "function" then
      if bus._mailBagTimer and type(bus._mailBagTimer.Cancel) == "function" then
        pcall(bus._mailBagTimer.Cancel, bus._mailBagTimer)
      end
      bus._mailBagTimer = ct.NewTimer(0.55, function()
        bus._mailBagTimer = nil
        OnPassiveBagInvalidated()
      end)
    else
      OnPassiveBagInvalidated()
    end
  elseif event == "MAIL_CLOSED" then
    if bus._mailBagTimer and type(bus._mailBagTimer.Cancel) == "function" then
      pcall(bus._mailBagTimer.Cancel, bus._mailBagTimer)
      bus._mailBagTimer = nil
    end
    OnPassiveBagInvalidated()
  elseif event == "PLAYER_LOGIN" then
    OnPassiveBagInvalidated()
    if type(G.SlashCmdList) == "table"
      and G.SlashCmdList["COMRADE"] == nil
      and G.SlashCmdList["COMRADECRAFT"] == nil
      and G.SLASH_COMRADE1 == nil then
      G.SLASH_COMRADE1 = "/comrade"
      G.SlashCmdList["COMRADE"] = function(msg)
        local sub = tostring(msg or ""):lower():match("^%s*(%S*)") or ""
        if sub == "perf" or sub == "busperf" then
          bus.PrintPerf()
        else
          bus.PrintHealth()
        end
      end
    end
  elseif event == "GET_ITEM_INFO_RECEIVED" then
    bus._publishImpl("GET_ITEM_INFO_RECEIVED", arg1, arg2)
    bus._publishImpl("item.info@1", arg1, arg2)
  elseif event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_REGEN_ENABLED" then
    EnsureSchedulerPump()
  elseif event == "ADDON_LOADED" and type(arg1) == "string" then
    if arg1:sub(1, 7) == "Comrade" or arg1:sub(-4) == "Zero" or arg1:sub(1, 10) == "ZeroBridge" then
      bus._addons[arg1] = true
      if not bus._loadTimes[arg1] then
        local t0 = bus._loadStarts[arg1] or bus._bootMs or NowMs()
        bus._loadTimes[arg1] = math_max(0, NowMs() - t0)
      end
    end
  end
end

if not bus._frame and type(G.CreateFrame) == "function" then
  bus._frame = G.CreateFrame("Frame")
end
if bus._frame and type(bus._frame.RegisterEvent) == "function" and type(bus._frame.SetScript) == "function" then
  local f = bus._frame
  pcall(f.RegisterEvent, f, "BAG_UPDATE_DELAYED")
  pcall(f.RegisterEvent, f, "MAIL_CLOSED")
  pcall(f.RegisterEvent, f, "GET_ITEM_INFO_RECEIVED")
  pcall(f.RegisterEvent, f, "ADDON_LOADED")
  pcall(f.RegisterEvent, f, "PLAYER_LOGIN")
  pcall(f.RegisterEvent, f, "PLAYER_REGEN_DISABLED")
  pcall(f.RegisterEvent, f, "PLAYER_REGEN_ENABLED")
  f:SetScript("OnEvent", OnBusEvent)
  if bus._pumpActive then
    f:SetScript("OnUpdate", InCombat() and nil or StepPump)
    if InCombat() then bus._pumpActive = false end
  end
end

return bus
