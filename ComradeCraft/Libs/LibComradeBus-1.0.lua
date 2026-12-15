-- LibComradeBus-1.0.lua (MIT License — Shared Semantic Capability Bus for Comrade Suite)
-- Pure Lua 5.1, headless-safe, 100% enUS English, zero addon-specific hard dependencies.
-- Provides: versioned ports, quality*freshness resolver, N=3 circuit breaker, pub/sub,
-- shared BAG_UPDATE_DELAYED diff + GET_ITEM_INFO_RECEIVED fan-out, combat-paused RunSliced
-- coroutine scheduler, and Health()/Perf() diagnostics.

local MAJOR, MINOR = "LibComradeBus-1.0", 1

local G = type(_G) == "table" and _G or {}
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
bus.BREAKER_THRESHOLD = 3
bus.DEFAULT_BUDGET_MS = 2.0

local pairs, ipairs, type, pcall = pairs, ipairs, type, pcall
local tonumber, tostring = tonumber, tostring
local table_sort, table_remove = table.sort, table.remove
local math_max, math_min = math.max, math.min
local coroutine_create, coroutine_resume, coroutine_status = coroutine.create, coroutine.resume, coroutine.status

local function ShiftSelf(a, b, ...)
  if a == bus then return b, ... end
  return a, b, ...
end

local function IsSecret(v)
  return type(G.issecretvalue) == "function" and G.issecretvalue(v) == true
end

local function NowMs()
  if type(G.debugprofilestop) == "function" then
    local ok, v = pcall(G.debugprofilestop)
    if ok and type(v) == "number" then return v end
  end
  if type(G.GetTime) == "function" then
    local ok, v = pcall(G.GetTime)
    if ok and type(v) == "number" then return v * 1000.0 end
  end
  if type(os) == "table" and type(os.clock) == "function" then
    return os.clock() * 1000.0
  end
  return 0
end

local function NowEpoch()
  if type(G.time) == "function" then
    local ok, v = pcall(G.time)
    if ok and type(v) == "number" then return v end
  end
  return 0
end

local function InCombat()
  return type(G.InCombatLockdown) == "function" and G.InCombatLockdown() == true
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
bus._subs = bus._subs or {}
bus._subErrors = bus._subErrors or {}
bus._addons = bus._addons or {}
bus._loadTimes = bus._loadTimes or {}
bus._loadStarts = bus._loadStarts or {}
bus._hints = bus._hints or {}
bus._bagStock = bus._bagStock or {}
bus._schedQueue = bus._schedQueue or {}
bus._schedStats = bus._schedStats or { completed = 0, totalMs = 0, errors = 0 }
bus._bootMs = bus._bootMs or NowMs()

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
  }
  bus._addons[owner] = true
  return true
end

function bus.Unprovide(a, b, c)
  local port, owner = ShiftSelf(a, b, c)
  local map = type(port) == "string" and bus._providers[port] or nil
  if not (map and owner and map[owner]) then return false end
  map[owner] = nil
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

local function EvalFreshness(p)
  if not p.freshnessFn then return 1.0 end
  local ok, f = pcall(p.freshnessFn)
  if ok and type(f) == "number" and f == f then
    return math_max(0.0, math_min(1.0, f))
  end
  return 0.0
end

local function SortedCandidates(port)
  local map = bus._providers[port]
  if not map then return nil end
  local list = {}
  for _, p in pairs(map) do
    if not p.tripped then
      local fresh = EvalFreshness(p)
      local score = (p.quality or p.priority or 50) * fresh
      list[#list + 1] = { p = p, score = score, fresh = fresh }
    end
  end
  if #list > 1 then
    table_sort(list, function(x, y)
      if x.score ~= y.score then return x.score > y.score end
      if x.p.priority ~= y.p.priority then return x.p.priority > y.p.priority end
      return x.p.owner < y.p.owner
    end)
  end
  return list
end

function bus.Query(a, b, c, ...)
  local port, method
  if a == bus then
    port, method = b, c
    return bus._queryImpl(port, method, ...)
  else
    port, method = a, b
    return bus._queryImpl(port, method, c, ...)
  end
end

function bus._queryImpl(port, method, ...)
  if type(port) ~= "string" or port == "" then return nil end
  local cands = SortedCandidates(port)
  if not cands or #cands == 0 then return nil end
  local thresh = bus.BREAKER_THRESHOLD or 3
  for i = 1, #cands do
    local p = cands[i].p
    local fn = nil
    if type(p.fnTbl) == "function" then
      fn = p.fnTbl
    elseif type(p.fnTbl) == "table" then
      fn = (method ~= nil and p.fnTbl[method]) or (method == nil and (p.fnTbl.get or p.fnTbl.query or p.fnTbl.call)) or nil
    end
    if type(fn) == "function" then
      p.calls = p.calls + 1
      local ok, r1, r2, r3, r4, r5 = pcall(fn, ...)
      if ok then
        p.errors = 0
        if not p.tripped and p.status ~= "GREEN" then p.status = "GREEN" end
        if r1 ~= nil then
          return r1, r2, r3, r4, r5
        end
      else
        p.errors = p.errors + 1
        p.totalErrors = p.totalErrors + 1
        p.lastError = tostring(r1)
        p.lastErrorTs = NowEpoch()
        if p.errors >= thresh then
          p.tripped = true
          p.status = "RED"
        else
          p.status = "YELLOW"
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
    if list[i].owner == owner then
      table_remove(list, i)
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
  local sent = 0
  for i = 1, #list do
    local sub = list[i]
    if sub and type(sub.fn) == "function" then
      local ok, err = pcall(sub.fn, ...)
      if ok then
        sent = sent + 1
      else
        bus._subErrors[sub.owner] = { event = event, err = tostring(err), ts = NowEpoch() }
      end
    end
  end
  return sent
end

local function ScanSelfBags()
  local cur = {}
  local getSlots = (type(G.C_Container) == "table" and G.C_Container.GetContainerNumSlots) or G.GetContainerNumSlots
  local getInfo = type(G.C_Container) == "table" and G.C_Container.GetContainerItemInfo or nil
  local getLegacy = G.GetContainerItemInfo
  if type(getSlots) == "function" then
    local baseBags = (type(G.NUM_BAG_SLOTS) == "number" and G.NUM_BAG_SLOTS) or 4
    local rCount = (type(G.NUM_REAGENTBAG_SLOTS) == "number" and G.NUM_REAGENTBAG_SLOTS)
      or (type(G.Constants) == "table" and type(G.Constants.InventoryConstants) == "table"
          and tonumber(G.Constants.InventoryConstants.NumReagentBagSlots))
      or 0
    if rCount <= 0 then
      local totBags = (type(G.NUM_TOTAL_EQUIPPED_BAG_SLOTS) == "number" and G.NUM_TOTAL_EQUIPPED_BAG_SLOTS) or 0
      if totBags > baseBags then rCount = totBags - baseBags end
    end
    if rCount <= 0 then
      local extra = baseBags + 1
      local bankFirst = type(G.Enum) == "table" and type(G.Enum.BagIndex) == "table" and tonumber(G.Enum.BagIndex.BankBag_1) or nil
      if not bankFirst or bankFirst > extra then
        local okE, nE = pcall(getSlots, extra)
        if okE and not IsSecret(nE) and (tonumber(nE) or 0) > 0 then rCount = 1 end
      end
    end
    local maxBag = baseBags + math_max(0, rCount)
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
  local prev, diff, changed = bus._bagStock, {}, false
  for id, qty in pairs(cur) do
    local d = qty - (prev[id] or 0)
    if d ~= 0 then diff[id] = d; changed = true end
  end
  for id, qty in pairs(prev) do
    if not cur[id] and qty ~= 0 then diff[id] = -qty; changed = true end
  end
  bus._bagStock = cur
  return diff, cur, changed
end

function bus.OnBagUpdateDelayed()
  local diff, cur, changed = ScanSelfBags()
  if changed then
    bus._publishImpl("stock.self@1", diff, cur)
  end
  return diff, cur, changed
end

if not bus.HasProvider("stock.self@1") then
  bus.Provide("stock.self@1", "LibComradeBus", {
    get = function(itemID)
      local id = tonumber(itemID)
      return id and (bus._bagStock[id] or 0) or 0
    end,
    getAll = function() return bus._bagStock end,
    rescan = function() return bus.OnBagUpdateDelayed() end,
  }, { priority = 40 })
end

local function EnsureSchedulerPump()
  local f = bus._frame
  if not (f and type(f.SetScript) == "function") then return end
  if #bus._schedQueue > 0 then
    if not bus._pumpActive then
      bus._pumpActive = true
      f:SetScript("OnUpdate", function() bus.StepScheduler() end)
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
    table_sort(list, function(x, y) return x.owner < y.owner end)
    portsOut[port] = { active = activeOwner, providers = list }
  end
  table_sort(tripped, function(x, y)
    if x.port ~= y.port then return x.port < y.port end
    return x.owner < y.owner
  end)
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
  local lines = { string.format("[LibComradeBus] Health: %s (%d tripped)", h.status, #h.tripped) }
  local portKeys = {}
  for k in pairs(h.ports) do portKeys[#portKeys + 1] = k end
  table_sort(portKeys)
  for i = 1, #portKeys do
    local pk = portKeys[i]
    local p = h.ports[pk]
    local parts = {}
    for j = 1, #p.providers do
      local pr = p.providers[j]
      parts[#parts + 1] = string.format("%s[%s%s]", pr.owner, pr.status, pr.tripped and ":TRIPPED" or "")
    end
    lines[#lines + 1] = string.format("  %s -> %s (%s)", pk, tostring(p.active or "NONE"), table.concat(parts, ", "))
  end
  for k, txt in pairs(h.hints) do
    lines[#lines + 1] = string.format("  [HINT:%s] %s", tostring(k), tostring(txt))
  end
  return lines, h
end

function bus.FormatPerf()
  local p = bus.Perf()
  local lines = {
    string.format("[LibComradeBus] Perf: total=%.1f KB | sched active=%d done=%d (%.2f ms)",
      p.totalMemKB, p.scheduler.active, p.scheduler.completed, p.scheduler.totalMs),
  }
  for i = 1, #p.addons do
    local a = p.addons[i]
    lines[#lines + 1] = string.format("  %s: %.1f KB | load %.2f ms", a.name, a.memKB, a.loadMs)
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

if not bus._frame and type(G.CreateFrame) == "function" then
  local f = G.CreateFrame("Frame")
  if f and type(f.RegisterEvent) == "function" and type(f.SetScript) == "function" then
    bus._frame = f
    pcall(f.RegisterEvent, f, "BAG_UPDATE_DELAYED")
    pcall(f.RegisterEvent, f, "MAIL_CLOSED")
    pcall(f.RegisterEvent, f, "GET_ITEM_INFO_RECEIVED")
    pcall(f.RegisterEvent, f, "ADDON_LOADED")
    pcall(f.RegisterEvent, f, "PLAYER_LOGIN")
    f:SetScript("OnEvent", function(_, event, arg1, arg2)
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
            bus.OnBagUpdateDelayed()
          end)
        else
          bus.OnBagUpdateDelayed()
        end
      elseif event == "MAIL_CLOSED" then
        if bus._mailBagTimer and type(bus._mailBagTimer.Cancel) == "function" then
          pcall(bus._mailBagTimer.Cancel, bus._mailBagTimer)
          bus._mailBagTimer = nil
        end
        bus.OnBagUpdateDelayed()
      elseif event == "PLAYER_LOGIN" then
        bus.OnBagUpdateDelayed()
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
      elseif event == "ADDON_LOADED" and type(arg1) == "string" then
        if arg1:sub(1, 7) == "Comrade" then
          bus._addons[arg1] = true
          if not bus._loadTimes[arg1] then
            local t0 = bus._loadStarts[arg1] or bus._bootMs or NowMs()
            bus._loadTimes[arg1] = math_max(0, NowMs() - t0)
          end
        end
      end
    end)
  end
end

return bus
