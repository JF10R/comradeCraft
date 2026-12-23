-- LoginCanary: Cooperative 1 ms/frame background schematic audit (B3), Multi-Yield minMade +
-- CHAT_MSG_LOOT realized yield tracker (323 H1), SkillLog live color auto-calibration overrides
-- (323 H1), and formal Simplest / Cheapest / Profitable route contract checker (323 H2).
-- Pure Lua 5.1, 100% enUS English, zero protected APIs, standalone-safe.
local _, ns = ...

local LC = {}
ns.LoginCanary = LC

local G = type(_G) == "table" and _G or {}
local pairs, ipairs, type, pcall = pairs, ipairs, type, pcall
local tonumber, tostring = tonumber, tostring
local math_floor, math_max, math_min = math.floor, math.max, math.min
local table_sort = table.sort
local coroutine_yield = coroutine.yield

LC.BUDGET_MS = 1.0
LC.BATCH_PER_YIELD = 24
LC.LOOT_WINDOW_SEC = 3

local function GetBus()
  if type(G.LibStub) == "table" and type(G.LibStub.GetLibrary) == "function" then
    local lib = G.LibStub:GetLibrary("LibComradeBus-1.0", true)
    if lib then return lib end
  end
  return type(G.LibComradeBus) == "table" and G.LibComradeBus or nil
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
  return (type(G.time) == "function" and tonumber(G.time())) or 0
end

local function InCombat()
  return type(G.InCombatLockdown) == "function" and G.InCombatLockdown() == true
end

local function RealmKey()
  local r = type(G.GetRealmName) == "function" and G.GetRealmName() or "Default"
  return tostring(r or "Default")
end

-- ============================================================================
-- 1. Multi-Yield Static Fallback Table & minMade Worst-Case Helper (323 H1)
-- ============================================================================
-- Classic / WoW Forever 1.60.1 multi-yield & variable-yield spells: { minMade, maxMade }.
LC.MULTI_YIELD_FALLBACK = {
  [3919]  = { 1, 3 },     -- Rough Dynamite (variable 1-3, avg 2)
  [3931]  = { 1, 3 },     -- Coarse Dynamite (variable 1-3, avg 2)
  [3946]  = { 1, 5 },     -- Heavy Dynamite (variable 1-5, avg 3)
  [12586] = { 1, 3 },     -- Solid Dynamite (variable 1-3, avg 2)
  [23069] = { 1, 3 },     -- Dense Dynamite (variable 1-3, avg 2)
  [8334]  = { 1, 3 },     -- EZ-Thro Dynamite
  [23000] = { 1, 3 },     -- EZ-Thro Dynamite II
  [3923]  = { 2, 2 },     -- Rough Copper Bomb
  [3937]  = { 2, 4 },     -- Large Copper Bomb
  [3941]  = { 2, 2 },     -- Small Bronze Bomb
  [3950]  = { 2, 4 },     -- Big Bronze Bomb
  [3962]  = { 2, 4 },     -- Iron Grenade
  [3967]  = { 2, 2 },     -- Big Iron Bomb
  [19790] = { 2, 4 },     -- Thorium Grenade
  [3920]  = { 200, 200 }, -- Crafted Light Shot
  [3930]  = { 200, 200 }, -- Crafted Heavy Shot
  [3947]  = { 200, 200 }, -- Crafted Solid Shot
  [12614] = { 200, 200 }, -- Hi-Impact Mithril Slugs
  [19800] = { 1, 1 },     -- Masterwork Target Dummy
  [19796] = { 200, 200 }, -- Thorium Shells
  [3973]  = { 5, 5 },     -- Silver Contact
  [2659]  = { 2, 2 },     -- Smelt Bronze
  [3449]  = { 2, 2 },     -- Shadow Oil
  [3454]  = { 2, 2 },     -- Frost Oil
  [2549]  = { 3, 3 },     -- Seasoned Wolf Kabob
  [3371]  = { 2, 2 },     -- Blood Sausage
  [6414]  = { 2, 2 },     -- Roasted Kodo Meat
  [6415]  = { 2, 2 },     -- Fillet of Frenzy
  [6416]  = { 2, 2 },     -- Strider Stew
  [6417]  = { 2, 2 },     -- Dig Rat Stew
  [6418]  = { 2, 2 },     -- Crispy Lizard Tail
  [6419]  = { 2, 2 },     -- Lean Venison
  [6510]  = { 3, 3 },     -- Blinding Powder
  [1259341] = { 3, 3 },   -- Potent Anti-Venom (Forever 1.60.1)
}

function LC.GetRealizedYield(spellID)
  local db = G.ComradeCraftDB and G.ComradeCraftDB.realizedYields
  local rec = db and spellID and db[spellID]
  if type(rec) ~= "table" or (tonumber(rec.n) or 0) <= 0 then return nil end
  local n = tonumber(rec.n) or 0
  local sum = tonumber(rec.sum) or 0
  return {
    n = n,
    avg = sum / n,
    min = tonumber(rec.min) or 1,
    max = tonumber(rec.max) or 1,
    last = tonumber(rec.last) or 1,
  }
end

-- Resolves authoritative yield info for `spellID`:
-- Priority: (1) live foreverRecipePatches, (2) live C_TradeSkillUI.GetRecipeSchematic,
-- (3) LC.MULTI_YIELD_FALLBACK, (4) static ns.Recipes[spellID][6].
-- Also attaches realized average from CHAT_MSG_LOOT when observed.
function LC.GetYield(spellID)
  local minMade, maxMade, source = nil, nil, "static"
  local patches = G.ComradeCraftDB and G.ComradeCraftDB.foreverRecipePatches
  local p = patches and spellID and patches[spellID]
  if type(p) == "table" and tonumber(p.qMin) and tonumber(p.qMin) > 0 then
    minMade = math_floor(tonumber(p.qMin))
    maxMade = math_max(minMade, math_floor(tonumber(p.qMax) or minMade))
    source = "forever_patch"
  end

  if not minMade then
    local T = G.C_TradeSkillUI
    if type(T) == "table" and type(T.GetRecipeSchematic) == "function" and spellID then
      local ok, sch = pcall(T.GetRecipeSchematic, spellID, false)
      if ok and type(sch) == "table" and tonumber(sch.quantityMin) and tonumber(sch.quantityMin) > 0 then
        minMade = math_floor(tonumber(sch.quantityMin))
        maxMade = math_max(minMade, math_floor(tonumber(sch.quantityMax) or minMade))
        source = "schematic"
      end
    end
  end

  if not minMade and spellID and LC.MULTI_YIELD_FALLBACK[spellID] then
    local fb = LC.MULTI_YIELD_FALLBACK[spellID]
    minMade, maxMade, source = fb[1], fb[2], "fallback"
  end

  if not minMade then
    local r = ns.Recipes and spellID and ns.Recipes[spellID]
    local q = math_max(1, tonumber(r and r[6]) or 1)
    minMade = math_max(1, tonumber(r and r.qMin) or q)
    maxMade = math_max(minMade, tonumber(r and r.qMax) or q)
  end

  local expected = (minMade + maxMade) / 2.0
  local real = LC.GetRealizedYield(spellID)
  local realizedAvg = real and real.avg or nil
  -- When >= 5 realized crafts observed on this spell, blend/expose realized average cleanly
  if real and real.n >= 5 and realizedAvg and realizedAvg > 0 then
    expected = realizedAvg
    source = source .. "+realized"
  end

  return {
    spell = spellID,
    minMade = minMade,
    maxMade = maxMade,
    expected = expected,
    realizedAvg = realizedAvg,
    samples = real and real.n or 0,
    isVariable = (maxMade > minMade),
    source = source,
  }
end

-- Computes both expected profit and worst-case (`minMade`) profit for variable-yield recipes.
function LC.WorstCaseProfit(spellID, unitExitCopper, craftCostCopper)
  local y = LC.GetYield(spellID)
  local u = tonumber(unitExitCopper) or 0
  local c = tonumber(craftCostCopper) or 0
  local worst = math_floor(u * y.minMade - c + 0.5)
  local expected = math_floor(u * y.expected - c + 0.5)
  local best = math_floor(u * y.maxMade - c + 0.5)
  return {
    spell = spellID,
    minMade = y.minMade,
    maxMade = y.maxMade,
    expectedYield = y.expected,
    isVariable = y.isVariable,
    worstCaseProfit = worst,
    expectedProfit = expected,
    bestCaseProfit = best,
  }
end

-- ============================================================================
-- 2. CHAT_MSG_LOOT Realized Yield Tracker (323 H1)
-- ============================================================================
local lastCraft = nil

function LC.OnSpellCastSucceeded(unit, spellID)
  if unit ~= "player" or not spellID then return false end
  local r = ns.Recipes and ns.Recipes[spellID]
  if not (r and r[5] and r[5] > 0) then return false end
  lastCraft = {
    spell = spellID,
    item = r[5],
    t = NowEpoch(),
  }
  return true
end

function LC.RecordRealizedYield(spellID, qty)
  local q = math_floor(tonumber(qty) or 0)
  if not (spellID and q > 0) then return nil end
  if not G.ComradeCraftDB then G.ComradeCraftDB = {} end
  G.ComradeCraftDB.realizedYields = G.ComradeCraftDB.realizedYields or {}
  local rec = G.ComradeCraftDB.realizedYields[spellID]
  if type(rec) ~= "table" then
    rec = { n = 0, sum = 0, min = q, max = q, last = q }
    G.ComradeCraftDB.realizedYields[spellID] = rec
  end
  rec.n = (tonumber(rec.n) or 0) + 1
  rec.sum = (tonumber(rec.sum) or 0) + q
  rec.min = math_min(tonumber(rec.min) or q, q)
  rec.max = math_max(tonumber(rec.max) or q, q)
  rec.last = q
  rec.t = NowEpoch()
  return rec
end

-- Parses CHAT_MSG_LOOT for self-crafted item creation ("You create: [Item]x3." / "You receive item: [Item]x2.").
function LC.OnChatMsgLoot(msg)
  if type(msg) ~= "string" or not lastCraft then return false end
  local now = NowEpoch()
  if (now - (lastCraft.t or 0)) > LC.LOOT_WINDOW_SEC then
    lastCraft = nil
    return false
  end
  local low = msg:lower()
  if not (low:find("you create", 1, true) or low:find("you receive item", 1, true) or low:find("you receive loot", 1, true)) then
    return false
  end
  local itemID = tonumber(msg:match("|Hitem:(%d+)"))
  if not itemID or itemID ~= lastCraft.item then return false end
  local qty = tonumber(msg:match("|h%]|rx(%d+)"))
    or tonumber(msg:match("|h|rx(%d+)"))
    or tonumber(msg:match("%]x(%d+)"))
    or tonumber(msg:match("x(%d+)%.?$"))
    or 1
  local spell = lastCraft.spell
  lastCraft = nil
  LC.RecordRealizedYield(spell, qty)
  return true, spell, qty
end

-- ============================================================================
-- 3. SkillLog Live Color Auto-Calibration Override Helper (323 H1)
-- ============================================================================
local DIFF_TO_COLOR = {
  [0] = "orange",
  [1] = "yellow",
  [2] = "green",
  [3] = "grey",
  optimal = "orange",
  medium = "yellow",
  easy = "green",
  trivial = "grey",
  orange = "orange",
  yellow = "yellow",
  green = "green",
  grey = "grey",
  gray = "grey",
}

function LC.NormalizeColor(raw)
  if raw == nil then return nil end
  if type(raw) == "string" then return DIFF_TO_COLOR[raw:lower()] end
  return DIFF_TO_COLOR[raw]
end

-- Compares live color at `rank` against static `ns.RecipeColor(spellID, rank)`.
-- Stores per-realm Forever override in ComradeCraftDB.foreverColorOverrides whenever they disagree.
function LC.ObserveColor(spellID, rank, rawLiveColor)
  local liveColor = LC.NormalizeColor(rawLiveColor)
  local r = tonumber(rank)
  if not (spellID and r and r > 0 and liveColor) then return false, nil end
  local staticColor = ns.RecipeColor and ns.RecipeColor(spellID, r) or nil
  if not staticColor or staticColor == liveColor then
    return false, staticColor
  end
  if not G.ComradeCraftDB then G.ComradeCraftDB = {} end
  G.ComradeCraftDB.foreverColorOverrides = G.ComradeCraftDB.foreverColorOverrides or {}
  local rk = RealmKey()
  G.ComradeCraftDB.foreverColorOverrides[rk] = G.ComradeCraftDB.foreverColorOverrides[rk] or {}
  local entry = {
    spell = spellID,
    rank = r,
    color = liveColor,
    staticColor = staticColor,
    b = ns.ClientBuild and ns.ClientBuild() or nil,
    t = NowEpoch(),
  }
  G.ComradeCraftDB.foreverColorOverrides[rk][spellID] = entry
  return true, entry
end

-- Returns effective difficulty color: checks per-realm live override at matching rank first,
-- falling back to ns.RecipeColor(spellID, rank).
function LC.GetEffectiveColor(spellID, rank)
  local r = tonumber(rank)
  local overrides = G.ComradeCraftDB and G.ComradeCraftDB.foreverColorOverrides
  local byRealm = overrides and overrides[RealmKey()]
  local ov = byRealm and spellID and byRealm[spellID]
  if type(ov) == "table" and ov.color then
    if (not r) or ov.rank == r then
      if (not ns.BoundIsCurrent) or (not ov.b) or ns.BoundIsCurrent(ov) then
        return ov.color, true
      end
    end
  end
  return (ns.RecipeColor and ns.RecipeColor(spellID, r)) or "grey", false
end

-- Scans currently open profession window and records any Forever color mismatches.
function LC.ObserveOpenTradeSkillColors(rankOverride)
  local T = G.C_TradeSkillUI
  if not (type(T) == "table" and type(T.GetAllRecipeIDs) == "function" and type(T.GetRecipeInfo) == "function") then
    return 0
  end
  local rank = tonumber(rankOverride)
  if not rank and type(T.GetBaseProfessionInfo) == "function" then
    local ok, info = pcall(T.GetBaseProfessionInfo)
    if ok and type(info) == "table" then rank = tonumber(info.skillLevel) end
  end
  if not (rank and rank > 0) then return 0 end
  local okIds, ids = pcall(T.GetAllRecipeIDs)
  if not (okIds and type(ids) == "table") then return 0 end
  local recorded = 0
  for _, id in ipairs(ids) do
    local okInfo, info = pcall(T.GetRecipeInfo, id)
    if okInfo and type(info) == "table" and info.relativeDifficulty ~= nil then
      local changed = LC.ObserveColor(id, rank, info.relativeDifficulty)
      if changed then recorded = recorded + 1 end
    end
  end
  return recorded
end

-- ============================================================================
-- 4. Cooperative 1 ms/frame Background Login Schematic Canary (B3)
-- ============================================================================
LC.state = {
  running = false,
  completed = false,
  scanned = 0,
  total = 0,
  patched = 0,
  errors = 0,
  startedMs = 0,
  elapsedMs = 0,
  lastBuild = nil,
}

local canaryQueue = nil
local canaryIdx = 0

local function BuildCanaryQueue()
  local ids = {}
  for spellID in pairs(ns.Recipes or {}) do
    if type(spellID) == "number" and spellID > 0 then
      ids[#ids + 1] = spellID
    end
  end
  table_sort(ids)
  return ids
end

-- Audits one spellID against live C_TradeSkillUI.GetRecipeSchematic(spellID, false) and writes
-- any Forever divergence into ComradeCraftDB.foreverRecipePatches[spellID].
function LC.AuditSpell(spellID)
  local r = ns.Recipes and spellID and ns.Recipes[spellID]
  if not r then return false, "unknown_spell" end
  local T = G.C_TradeSkillUI
  if not (type(T) == "table" and type(T.GetRecipeSchematic) == "function") then
    return false, "no_api"
  end
  if type(ns.VerifyRecipeSchematic) == "function" then
    local ok, changed, patch = pcall(ns.VerifyRecipeSchematic, spellID, r)
    if not ok then return false, "error:" .. tostring(changed) end
    return changed and true or false, patch
  end
  -- Standalone fallback if Scan.lua helper unavailable
  local ok, sch = pcall(T.GetRecipeSchematic, spellID, false)
  if not (ok and type(sch) == "table") then return false, "no_schematic" end
  local qMin = tonumber(sch.quantityMin)
  local qMax = tonumber(sch.quantityMax)
  local outItem = tonumber(sch.outputItemID)
  if qMin and qMin > 0 then
    qMin = math_floor(qMin)
    qMax = math_max(qMin, math_floor(qMax or qMin))
  end
  local curMin = tonumber(r.qMin or r[6]) or 1
  local curMax = tonumber(r.qMax or r[6]) or curMin
  local diff = (qMin and (qMin ~= curMin or qMax ~= curMax))
    or (outItem and outItem > 0 and r[5] and r[5] > 0 and outItem ~= r[5])
  if not diff then return false, nil end
  local patch = {
    reagents = r[7],
    qMin = qMin or curMin,
    qMax = qMax or curMax,
    outItem = (outItem and outItem > 0) and outItem or r[5],
    b = ns.ClientBuild and ns.ClientBuild() or nil,
    t = NowEpoch(),
  }
  if not G.ComradeCraftDB then G.ComradeCraftDB = {} end
  G.ComradeCraftDB.foreverRecipePatches = G.ComradeCraftDB.foreverRecipePatches or {}
  G.ComradeCraftDB.foreverRecipePatches[spellID] = patch
  return true, patch
end

-- Deterministic synchronous step (for headless unit tests or manual catch-up).
function LC.StepSync(maxCount)
  if not canaryQueue then
    canaryQueue = BuildCanaryQueue()
    canaryIdx = 0
    LC.state.total = #canaryQueue
    LC.state.scanned = 0
    LC.state.patched = 0
    LC.state.errors = 0
    LC.state.completed = false
    LC.state.running = true
    LC.state.startedMs = NowMs()
  end
  if InCombat() then return 0, "combat_paused" end
  local cap = tonumber(maxCount) or #canaryQueue
  local doneThisStep = 0
  while canaryIdx < #canaryQueue and doneThisStep < cap and not InCombat() do
    canaryIdx = canaryIdx + 1
    local spellID = canaryQueue[canaryIdx]
    local changed, detail = LC.AuditSpell(spellID)
    LC.state.scanned = LC.state.scanned + 1
    if changed then
      LC.state.patched = LC.state.patched + 1
    elseif type(detail) == "string" and detail:sub(1, 6) == "error:" then
      LC.state.errors = LC.state.errors + 1
    end
    doneThisStep = doneThisStep + 1
  end
  LC.state.elapsedMs = math_max(0, NowMs() - (LC.state.startedMs or 0))
  if canaryIdx >= #canaryQueue then
    LC.state.running = false
    LC.state.completed = true
    LC.state.lastBuild = ns.ClientBuild and ns.ClientBuild() or nil
    return doneThisStep, "completed"
  end
  return doneThisStep, "yielded"
end

-- Launches the cooperative 1 ms/frame login canary via LibComradeBus:RunSliced (paused in combat).
function LC.Start(opts)
  opts = type(opts) == "table" and opts or {}
  local T = G.C_TradeSkillUI
  if not (type(T) == "table" and type(T.GetRecipeSchematic) == "function") then
    return false, "no_schematic_api"
  end
  local curBuild = ns.ClientBuild and ns.ClientBuild() or nil
  if LC.state.completed and not opts.force and curBuild and LC.state.lastBuild == curBuild then
    return false, "already_completed"
  end
  local budgetMs = tonumber(opts.budgetMs) or LC.BUDGET_MS
  canaryQueue = BuildCanaryQueue()
  canaryIdx = 0
  LC.state.total = #canaryQueue
  LC.state.scanned = 0
  LC.state.patched = 0
  LC.state.errors = 0
  LC.state.running = true
  LC.state.completed = false
  LC.state.startedMs = NowMs()
  LC.state.elapsedMs = 0

  local function CoroBody()
    while canaryIdx < #canaryQueue do
      if InCombat() then
        coroutine_yield()
      else
        local t0 = NowMs()
        local batch = 0
        while canaryIdx < #canaryQueue and batch < LC.BATCH_PER_YIELD and not InCombat() do
          canaryIdx = canaryIdx + 1
          local spellID = canaryQueue[canaryIdx]
          local changed, detail = LC.AuditSpell(spellID)
          LC.state.scanned = LC.state.scanned + 1
          if changed then
            LC.state.patched = LC.state.patched + 1
          elseif type(detail) == "string" and detail:sub(1, 6) == "error:" then
            LC.state.errors = LC.state.errors + 1
          end
          batch = batch + 1
          if (NowMs() - t0) >= budgetMs then break end
        end
        LC.state.elapsedMs = math_max(0, NowMs() - (LC.state.startedMs or 0))
        if canaryIdx < #canaryQueue then
          coroutine_yield()
        end
      end
    end
    LC.state.running = false
    LC.state.completed = true
    LC.state.lastBuild = ns.ClientBuild and ns.ClientBuild() or nil
    LC.state.elapsedMs = math_max(0, NowMs() - (LC.state.startedMs or 0))
    if ns.Log then
      ns.Log(("canary: audited %d/%d recipes, %d Forever patches, %d errors (%.1f ms)")
        :format(LC.state.scanned, LC.state.total, LC.state.patched, LC.state.errors, LC.state.elapsedMs))
    end
  end

  local bus = GetBus()
  if bus and type(bus.RunSliced) == "function" then
    local ok = bus.RunSliced("ComradeCraft_LoginCanary", CoroBody, budgetMs)
    return ok, ok and "scheduled_bus" or "bus_failed"
  end
  -- Fallback when LibComradeBus is absent: step synchronously in small chunks via C_Timer.After
  if G.C_Timer and type(G.C_Timer.After) == "function" then
    local function Pump()
      local _, st = LC.StepSync(LC.BATCH_PER_YIELD)
      if st == "yielded" or st == "combat_paused" then
        G.C_Timer.After(0.05, Pump)
      end
    end
    G.C_Timer.After(0.5, Pump)
    return true, "scheduled_timer"
  end
  return false, "no_scheduler"
end

function LC.GetStatus()
  local s = {}
  for k, v in pairs(LC.state) do s[k] = v end
  return s
end

-- ============================================================================
-- 5. Formal Simplest / Cheapest / Profitable Route Contract Checker (323 H2)
-- ============================================================================
local function EvalRouteSummary(startRank, targetRank, known, allKnown, owned, learnable, mode, stock, breaks, opts)
  if type(ns.ComputeNeeds) ~= "function" then return nil end
  local gross, reached, plan, info = ns.ComputeNeeds(startRank, targetRank, known, allKnown, owned, learnable, mode, stock, breaks, nil, opts)
  local grossCost = 0
  local toBuyCost = 0
  for item, qty in pairs(gross or {}) do
    local u = (ns.BuyCost and ns.BuyCost(item, 1)) or (ns.PriceSource and ns.PriceSource(item)) or 0
    grossCost = grossCost + u * qty
    local have = owned and owned[item] or 0
    local miss = math_max(0, qty - have)
    toBuyCost = toBuyCost + u * miss
  end
  local netCost = (ns.RouteNetCost and ns.RouteNetCost(gross, plan, allKnown, mode)) or grossCost
  return {
    mode = mode,
    startRank = startRank,
    targetRank = targetRank,
    reached = reached or startRank,
    gross = gross or {},
    plan = plan or {},
    info = info or {},
    grossCost = grossCost,
    toBuyCost = toBuyCost,
    netCost = netCost,
    steps = #(plan or {}),
  }
end

-- Verifies formal Simplest / Cheapest / Profitable economic invariants (323 H2).
-- `spec`: { startRank, targetRank, known, allKnown, owned, learnable, stock, breaks, sampleSpells }
--      OR precomputed { simple = ..., cheap = ..., profit = ..., sampleSpells = ... }.
function LC.CheckRouteContracts(spec)
  spec = type(spec) == "table" and spec or {}
  local simple = spec.simple
  local cheap = spec.cheap
  local profit = spec.profit
  if not (simple and cheap and profit) then
    local sr = tonumber(spec.startRank) or 1
    local tr = tonumber(spec.targetRank) or 50
    local kn = spec.known or {}
    local ak = spec.allKnown or kn
    local ow = spec.owned or {}
    local lr = spec.learnable
    local br = spec.breaks
    -- Simplest treats owned bag mats as 0c stock (matching Needs.lua:1454)
    local simpleStock = {}
    for k, v in pairs(spec.stock or {}) do simpleStock[k] = v end
    for k, v in pairs(ow) do
      if v > (simpleStock[k] or 0) then simpleStock[k] = v end
    end
    simple = EvalRouteSummary(sr, tr, kn, ak, ow, lr, "simple", simpleStock, br, spec.opts)
    cheap  = EvalRouteSummary(sr, tr, kn, ak, ow, lr, "cheap",  spec.stock, br, spec.opts)
    profit = EvalRouteSummary(sr, tr, kn, ak, ow, lr, "profit", spec.stock, br, spec.opts)
  end

  local checks = {}
  local function AssertCheck(name, cond, detail)
    checks[#checks + 1] = { name = name, ok = cond and true or false, detail = detail or "" }
  end

  -- 1. All 3 modes exist and reach valid monotonic ranks
  for _, r in ipairs({ simple, cheap, profit }) do
    local okBounds = (r ~= nil) and (r.reached >= (r.startRank or 0)) and (r.reached <= (r.targetRank or 300))
    AssertCheck("bounds:" .. tostring(r and r.mode or "?"), okBounds,
      r and ("reached " .. tostring(r.reached) .. " in [" .. tostring(r.startRank) .. "," .. tostring(r.targetRank) .. "]") or "missing route")
  end

  -- 2. Simplest cash outlay contract: with owned mats in stock, simple toBuyCost <= cheap toBuyCost (when same reach)
  if simple and cheap and simple.reached == cheap.reached then
    local tol = math_max(1, cheap.toBuyCost * 0.05)
    AssertCheck("simplest_bag_outlay", simple.toBuyCost <= cheap.toBuyCost + tol,
      ("simple toBuy=%.0fc vs cheap toBuy=%.0fc"):format(simple.toBuyCost, cheap.toBuyCost))
  else
    AssertCheck("simplest_bag_outlay", simple ~= nil and cheap ~= nil, "different reach; skipped outlay comparison")
  end

  -- 3. Cheapest opportunity-cost contract: cheap grossCost <= simple grossCost (when same reach)
  if simple and cheap and simple.reached == cheap.reached then
    local tol = math_max(1, simple.grossCost * 0.05)
    AssertCheck("cheapest_opportunity_cost", cheap.grossCost <= simple.grossCost + tol,
      ("cheap gross=%.0fc vs simple gross=%.0fc"):format(cheap.grossCost, simple.grossCost))
  else
    AssertCheck("cheapest_opportunity_cost", simple ~= nil and cheap ~= nil, "different reach; skipped gross comparison")
  end

  -- 4. Profitable net-cost contract: profit netCost <= cheap netCost (when same reach)
  if profit and cheap and profit.reached == cheap.reached then
    local tol = math_max(1, math.abs(cheap.netCost) * 0.05)
    AssertCheck("profitable_net_cost", profit.netCost <= cheap.netCost + tol,
      ("profit net=%.0fc vs cheap net=%.0fc"):format(profit.netCost, cheap.netCost))
  else
    AssertCheck("profitable_net_cost", profit ~= nil and cheap ~= nil, "different reach; skipped net comparison")
  end

  -- 5. Variable-yield worst-case contract: minMade <= expected <= maxMade and worstCaseProfit <= expectedProfit
  local sampleSpells = spec.sampleSpells or { 3946, 3919, 3947 }
  local yieldOK, yieldDetail = true, "all valid"
  for _, sp in ipairs(sampleSpells) do
    local y = LC.GetYield(sp)
    local wp = LC.WorstCaseProfit(sp, 500, 300)
    if not (y.minMade >= 1 and y.minMade <= y.expected and y.expected <= y.maxMade and wp.worstCaseProfit <= wp.expectedProfit) then
      yieldOK = false
      yieldDetail = "invalid yield bounds on spell " .. tostring(sp)
      break
    end
  end
  AssertCheck("variable_yield_monotonic", yieldOK, yieldDetail)

  local passed, failed = 0, 0
  for _, ch in ipairs(checks) do
    if ch.ok then passed = passed + 1 else failed = failed + 1 end
  end
  return {
    ok = (failed == 0),
    passed = passed,
    failed = failed,
    checks = checks,
    routes = { simple = simple, cheap = cheap, profit = profit },
  }
end

-- Event hooks (all read-only, combat-safe, zero protected APIs)
if type(ns.On) == "function" then
  ns.On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
    LC.OnSpellCastSucceeded(unit, spellID)
  end)
  ns.On("CHAT_MSG_LOOT", function(msg)
    LC.OnChatMsgLoot(msg)
  end)
  ns.On("TRADE_SKILL_SHOW", function()
    LC.ObserveOpenTradeSkillColors()
  end)
  ns.On("TRADE_SKILL_LIST_UPDATE", function()
    LC.ObserveOpenTradeSkillColors()
  end)
  ns.On("PLAYER_LOGIN", function()
    if G.C_Timer and type(G.C_Timer.After) == "function" then
      G.C_Timer.After(2.0, function() LC.Start() end)
    end
  end)
end

-- Expose public APIs
G.ComradeCraftAPI = G.ComradeCraftAPI or {}
G.ComradeCraftAPI.GetRecipeYield = LC.GetYield
G.ComradeCraftAPI.GetWorstCaseProfit = LC.WorstCaseProfit
G.ComradeCraftAPI.GetEffectiveRecipeColor = LC.GetEffectiveColor
G.ComradeCraftAPI.GetLoginCanaryStatus = LC.GetStatus
G.ComradeCraftAPI.CheckRouteContracts = LC.CheckRouteContracts

if type(ns.commands) == "table" then
  ns.commands.canary = function(arg)
    if arg == "run" then
      local ok, why = LC.Start({ force = true })
      if ns.Print then ns.Print(("LoginCanary: %s (%s)"):format(ok and "started" or "skipped", tostring(why))) end
      return
    end
    local s = LC.GetStatus()
    if ns.Print then
      ns.Print(("LoginCanary: %s | scanned %d/%d | patches %d | errors %d | %.1f ms"):format(
        s.completed and "completed" or (s.running and "running" or "idle"),
        s.scanned, s.total, s.patched, s.errors, s.elapsedMs))
    end
  end
end

return LC
