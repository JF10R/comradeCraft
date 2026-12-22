-- Solver: Coupled stochastic control & convex orderbook crafting optimizer (ADVISORY).
-- 1. Exact Stochastic Skill-Up Bellman MDP (SolveSkillPath) with 3-tranche demand-capped
--    liquidation (AH floor up to phi-corrected absorption -> demand-capped Disenchant ->
--    unlimited NPC vendorSell) and intermediate recycling + multi-hub #111/#117 manifest.
-- 2. Leontief Recursive Production Hypergraph + Convex LOB Depth Curve (SolveRecursiveBatch,
--    OptimalBatchQty) across all recipes, unlimited vs limited vendors, #111/#117 + 30c/stack
--    postage, and 3x Lesser <-> 1x Greater free essence folds.
-- 3. Cooldown Portfolio Valuation (EvaluateCooldownSpell, EvaluateCooldownPortfolio) incl.
--    item-use Salt Shaker (#15846 -> 2x Cured Rugged Hide), reporting BOTH Simple Payback
--    (gold only, no time) AND Time-Adjusted Payback (@ lambda g/h, warning against fresh L35 alts).
local _, ns = ...
local L = ns.L

local Solver = {}
ns.Solver = Solver

local HOME_HOUSE_DEFAULT = 111
local NEUTRAL_HOUSE_DEFAULT = 117
local POSTAGE_PER_STACK = 30
local AH_CUT_HOME = 0.05
local AH_CUT_NEUTRAL = 0.15
-- Empirical realized/p1 exit ratio across Classic/Forever AH sales (N=180 closed sales).
local DEFAULT_EXIT_FACTOR = 0.89
Solver.EMPIRICAL_EXIT_FACTOR = DEFAULT_EXIT_FACTOR
local DEFAULT_SLIPPAGE_ALPHA = 0.15
local DEFAULT_OUTPUT_IMPACT = 0.05
local DEFAULT_CRAFT_SEC = 2.5
local DE_RECOVERY_FACTOR = 0.85
local DEFAULT_DE_CAP_PER_ITEM = 10   -- max units per crafted item absorbed via DE dust/essence market
local DEFAULT_GLOBAL_DE_BUDGET = 40  -- max total items disenchanted across a single 1->300 skill route
local DEFAULT_PROF_SWAP_HOURS = 1.5  -- shopping + trainer + crafting hours for a prof swap on an L35+ alt
local MAX_DAG_DEPTH = 6
local SOON_WINDOW_SEC = 7200 -- 2 hours

-- Canonical skill lines & English aliases for /cc path and programmatic resolution.
local PROF_BY_NAME = {
  alchemy = 171, alch = 171,
  blacksmithing = 164, bs = 164,
  cooking = 185, cook = 185,
  enchanting = 333, ench = 333,
  engineering = 202, eng = 202, engi = 202,
  firstaid = 129, ["first aid"] = 129, fa = 129,
  leatherworking = 165, lw = 165,
  mining = 186, smelting = 186,
  tailoring = 197, tail = 197, tailor = 197,
}
local PROF_DISPLAY = {
  [129] = "First Aid", [164] = "Blacksmithing", [165] = "Leatherworking",
  [171] = "Alchemy", [185] = "Cooking", [186] = "Mining",
  [197] = "Tailoring", [202] = "Engineering", [333] = "Enchanting",
}

-- Canonical high-value profession cooldowns (Mooncloth reqSkill = 231 verified in-game on Forever 1.60.1).
local CANONICAL_COOLDOWNS = {
  { spell = 18560, line = 197, reqSkill = 231, recipeItem = 14526, defaultLen = 342000, label = "Mooncloth" },
  { spell = 19566, itemCooldown = 15846, cureSpell = 19047, line = 165, reqSkill = 250, toolItem = 15846, defaultLen = 255600, label = "Salt Shaker -> 2x Cured Rugged Hide" },
  { spell = 17187, line = 171, reqSkill = 275, recipeItem = 12958, defaultLen = 169200, label = "Transmute: Arcanite" },
  { spell = 17566, line = 171, reqSkill = 275, recipeItem = 13485, defaultLen = 82800, label = "Transmute: Undeath to Water" },
  { spell = 17561, line = 171, reqSkill = 275, recipeItem = 13484, defaultLen = 82800, label = "Transmute: Water to Air" },
  { spell = 17562, line = 171, reqSkill = 275, recipeItem = 13483, defaultLen = 82800, label = "Transmute: Earth to Water" },
  { spell = 17559, line = 171, reqSkill = 275, recipeItem = 13482, defaultLen = 82800, label = "Transmute: Air to Fire" },
  { spell = 17560, line = 171, reqSkill = 275, recipeItem = 13486, defaultLen = 82800, label = "Transmute: Fire to Earth" },
  { spell = 17565, line = 171, reqSkill = 275, recipeItem = 13489, defaultLen = 82800, label = "Transmute: Life to Earth" },
  { spell = 1317279, line = 171, reqSkill = 275, recipeItem = nil, defaultLen = 169200, label = "Transmute: Legionite" },
}
local COOLDOWN_META = {}
for _, cd in ipairs(CANONICAL_COOLDOWNS) do COOLDOWN_META[cd.spell] = cd end

-- Empirical multi-unit head-of-queue lot fraction phi for 1-unit cooldown goods.
-- `sold_certain` only observes partial decrements of surviving lots (qty >= 2 -> qty' >= 1),
-- making raw `sold_certain` ~24x blind on 1-unit goods (Mooncloth 94% 1-lots, Arcanite 94%, Salt 98%).
local EMPIRICAL_DETECT_PHI = {
  [14342] = 0.042,  -- Mooncloth (2.82 certain -> ~67 corrected/day)
  [12360] = 0.053,  -- Arcanite Bar (5.19 certain -> ~97 corrected/day)
  [15409] = 0.019,  -- Refined Deeprock Salt (0.36 certain -> clamped 0.04 floor -> ~9-19/day)
  [15407] = 0.798,  -- Cured Rugged Hide (71.3 certain -> ~89 corrected/day)
  [220688] = 0.075, -- Legionite Bar
}
local DEFAULT_LAMBDA_GOLD_PER_HR = 24.0 -- shadow player time value (24g/h)
local DEFAULT_FRESH_ALT_HOURS_35 = 35.0 -- L1 -> L35 Artisan profession gate (~32-39h)
local DEFAULT_FRESH_ALT_HOURS_20 = 8.0  -- L1 -> L20 Expert profession gate (~7-8.5h)

-- Producers index (rebuilt cleanly whenever ns.Recipes table/build changes or Solver.InvalidateIndex() runs).
local prodIndex, prodBuild, prodSrc = nil, nil, nil

local function GetProducers()
  if prodIndex and prodBuild == ns.RecipesBuild and prodSrc == ns.Recipes then
    return prodIndex
  end
  local idx = {}
  for spell, r in pairs(ns.Recipes or {}) do
    local item = r[5]
    if item and item ~= 0 then
      local list = idx[item]
      if not list then list = {} idx[item] = list end
      list[#list + 1] = spell
    end
  end
  for _, list in pairs(idx) do table.sort(list) end
  prodIndex, prodBuild, prodSrc = idx, ns.RecipesBuild, ns.Recipes
  return prodIndex
end

function Solver.InvalidateIndex()
  prodIndex, prodSrc = nil, nil
end
if type(ns.InvalidateProducers) == "function" then
  local origInv = ns.InvalidateProducers
  ns.InvalidateProducers = function(...)
    Solver.InvalidateIndex()
    return origInv(...)
  end
end

-- Profession resolution -------------------------------------------------------------------

function Solver.ResolveProfession(profIdOrName)
  if type(profIdOrName) == "number" then
    return profIdOrName, (ns.ProfName and ns.ProfName(profIdOrName, PROF_DISPLAY[profIdOrName])) or PROF_DISPLAY[profIdOrName] or ("#" .. tostring(profIdOrName))
  end
  if type(profIdOrName) == "string" then
    local trimmed = profIdOrName:match("^%s*(.-)%s*$")
    local asNum = tonumber(trimmed)
    if asNum then return Solver.ResolveProfession(asNum) end
    local low = trimmed:lower()
    local line = PROF_BY_NAME[low]
    if line then
      return line, (ns.ProfName and ns.ProfName(line, PROF_DISPLAY[line])) or PROF_DISPLAY[line]
    end
    for id, disp in pairs(PROF_DISPLAY) do
      local loc = (ns.ProfName and ns.ProfName(id, disp)) or disp
      if loc:lower() == low or disp:lower():find(low, 1, true) == 1 then
        return id, loc
      end
    end
  end
  return nil, nil
end

-- Exact Classic / WoW Forever 1.60.1 skill-up probability ---------------------------------

function Solver.RecipeReqSkill(spellID)
  local r = ns.Recipes and ns.Recipes[spellID]
  if not r then return nil end
  local yellow = r[2] or 1
  local seen = ComradeCraftDB and ComradeCraftDB.trainer and ComradeCraftDB.trainer[spellID]
  if seen and type(seen.req) == "number" then
    return math.max(1, math.min(seen.req, yellow))
  end
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  local libReq = lib and lib.GetRequiredSkill and lib:GetRequiredSkill(r[1], spellID)
  if libReq and ns.RequiredSkill then
    local req = ns.RequiredSkill(spellID, libReq)
    if req then return math.max(1, req) end
  elseif type(libReq) == "number" and libReq > 0 then
    return math.max(1, math.min(libReq, yellow))
  end
  return math.max(1, yellow - 25)
end

-- Exact Classic/Forever 1.60.1 skill-up probability p(s, r):
--   1.0                                      if r_orange <= s < r_yellow
--   clamp((r_gray - s) / max(1, r_gray - r_yellow), 0.05, 0.99)  if r_yellow <= s < r_gray
--   0                                        otherwise
function Solver.SkillUpProb(spellID, s, reqOverride)
  local r = ns.Recipes and ns.Recipes[spellID]
  if not r then return 0 end
  local orange = reqOverride or Solver.RecipeReqSkill(spellID) or 1
  local yellow = r[2] or orange
  local gray = r[3] or yellow
  if s < orange or s >= gray then return 0 end
  if s < yellow then return 1.0 end
  local denom = math.max(1, gray - yellow)
  local raw = (gray - s) / denom
  if raw < 0.05 then return 0.05 end
  if raw > 0.99 then return 0.99 end
  return raw
end

-- Multi-Hub (#111 / #117) Convex Orderbook Engine -----------------------------------------

local function MaxStackSize(itemID)
  local meta = ns.ItemMeta and ns.ItemMeta[itemID]
  if meta and type(meta[5]) == "number" and meta[5] > 0 then return meta[5] end
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local st = get and select(8, get(itemID))
  if type(st) == "number" and st > 0 then return st end
  return 20
end

local function IsStackableItem(itemID)
  return MaxStackSize(itemID) > 1
end

local function LookupHouseMap(liveAH, houseID)
  if type(liveAH) ~= "table" or not houseID then return nil end
  return liveAH[houseID] or liveAH[tostring(houseID)]
end

function Solver.GetBookEntry(itemID, houseID, opts)
  local liveAH = opts and opts.liveAH
  local hmap = LookupHouseMap(liveAH, houseID)
  if type(hmap) == "table" then
    local e = hmap[itemID] or hmap[tostring(itemID)]
    if type(e) == "table" and type(e.p1) == "number" and e.p1 > 0 then
      return e
    end
  end
  if ns.GetExternalBook then
    local ext = ns.GetExternalBook(itemID, houseID)
    if type(ext) == "table" and type(ext.p1) == "number" and ext.p1 > 0 then
      return ext
    end
  end
  local home = (opts and opts.homeHouse) or HOME_HOUSE_DEFAULT
  if houseID == home then
    local book = ComradeCraftDB and type(ComradeCraftDB.ahBook) == "table" and ComradeCraftDB.ahBook[itemID]
    if type(book) == "table" and type(book.p1) == "number" and book.p1 > 0 then
      local ttl = ns.AH_PRICE_TTL or 86400
      if not book.t or (time() - book.t) <= ttl then
        return book
      end
    end
    local p = opts and opts.prices and opts.prices[itemID]
    if not p and ns.PriceSource then p = ns.PriceSource(itemID) end
    if type(p) == "number" and p > 0 then
      local ahE = ComradeCraftDB and ComradeCraftDB.ahPrices and ComradeCraftDB.ahPrices[itemID]
      local q1 = (type(ahE) == "table" and type(ahE.n) == "number" and ahE.n > 0) and math.max(1, ahE.n) or (IsStackableItem(itemID) and 20 or 1)
      return { p1 = p, p2 = p, q1 = q1, qty = q1 * 3 }
    end
  end
  return nil
end

-- Evaluates total copper cost to buy `qty` units from a single house orderbook entry.
-- Uses exact discrete L2 `levels` when present; beyond visible depth (or when levels are absent)
-- integrates convex slippage p(u) = pBase * (1 + alpha * (u - q1) / max(1, q1)).
function Solver.EvalHouseBuyCost(entry, qty, alpha)
  if not (entry and type(entry.p1) == "number" and entry.p1 > 0 and qty and qty > 0) then
    return nil
  end
  alpha = alpha or DEFAULT_SLIPPAGE_ALPHA
  local rem = qty
  local total = 0
  local levels = entry.levels
  if type(levels) == "table" and #levels > 0 then
    local lastPrice = entry.p1
    local cumDepth = 0
    for i = 1, #levels do
      local lv = levels[i]
      local lp = lv and lv.price
      local lq = lv and lv.qty
      if type(lp) == "number" and lp > 0 and type(lq) == "number" and lq > 0 then
        local take = rem < lq and rem or lq
        total = total + take * lp
        rem = rem - take
        lastPrice = lp
        cumDepth = cumDepth + lq
        if rem <= 1e-9 then return total, entry.p1 end
      end
    end
    -- Exhausted visible L2 levels: convex tail slippage from lastPrice.
    local baseQ = math.max(1, cumDepth)
    total = total + lastPrice * rem * (1 + 0.5 * alpha * (rem / baseQ))
    return total, entry.p1
  end
  -- Summary book { p1, q1, p2, qty } without L2 levels array.
  local p1 = entry.p1
  local q1 = math.max(1, tonumber(entry.q1) or 1)
  local p2 = (type(entry.p2) == "number" and entry.p2 >= p1) and entry.p2 or p1
  local take1 = rem < q1 and rem or q1
  total = total + take1 * p1
  rem = rem - take1
  if rem <= 1e-9 then return total, p1 end
  -- Remaining units step up to p2 with convex depth slippage beyond q1.
  -- If total depth `entry.qty` is large (e.g. 10,000 Linen on #111), moderate effective depth scale
  -- so deep commodities do not hallucinate 10x slippage at 60 units while thin books spike sharply.
  local totalDepth = tonumber(entry.qty) or q1
  local effDepth = math.max(q1, math.min(totalDepth, q1 * 10))
  total = total + p2 * rem * (1 + 0.5 * alpha * (rem / effDepth))
  return total, p1
end

local function IsUnlimitedVendor(itemID)
  if not itemID then return false end
  if ns.NOT_VENDOR_ITEMS and ns.NOT_VENDOR_ITEMS[itemID] then return false end
  if ns.LIMITED_VENDOR_SCROLLS and ns.LIMITED_VENDOR_SCROLLS[itemID] then return false end
  if not (ns.IsVendorItem and ns.IsVendorItem(itemID)) then return false end
  local p = ns.ItemPrices and ns.ItemPrices[itemID]
  return p ~= nil and type(p[2]) == "number" and p[2] > 0
end

local function VendorUnitPrice(itemID)
  if not IsUnlimitedVendor(itemID) then return nil end
  return ns.ItemPrices[itemID][2]
end

-- Compares unlimited Vendor, Home AH (#111), and Neutral AH (#117 + 30c/stack postage).
-- Also evaluates a 2-hub split when Home #111 has a cheap thin tranche q1 < qty and #117 is cheaper on the tail.
function Solver.BestBuyCurve(itemID, qty, opts)
  qty = math.max(1, qty or 1)
  local vPrice = VendorUnitPrice(itemID)
  if vPrice then
    local tot = vPrice * qty
    return {
      item = itemID, qty = qty, hub = "vendor", totalCost = tot, avgUnitCost = vPrice,
      p1 = vPrice, slippagePct = 0, postage = 0, qty111 = 0, qty117 = 0,
    }
  end
  local alpha = (opts and opts.slippageAlpha) or DEFAULT_SLIPPAGE_ALPHA
  local home = (opts and opts.homeHouse) or HOME_HOUSE_DEFAULT
  local neut = (opts and opts.neutralHouse) or NEUTRAL_HOUSE_DEFAULT
  local allowNeutral = not (opts and opts.allowNeutral == false)
  local stack = MaxStackSize(itemID)

  local eHome = Solver.GetBookEntry(itemID, home, opts)
  local cHome, p1Home = Solver.EvalHouseBuyCost(eHome, qty, alpha)
  local eNeut = allowNeutral and Solver.GetBookEntry(itemID, neut, opts) or nil
  local cNeutRaw, p1Neut = Solver.EvalHouseBuyCost(eNeut, qty, alpha)
  local postageNeut = cNeutRaw and (math.ceil(qty / stack) * POSTAGE_PER_STACK) or 0
  local cNeut = cNeutRaw and (cNeutRaw + postageNeut) or nil

  local bestHub, bestCost, bestP1, bestPostage, q111, q117 = nil, nil, nil, 0, 0, 0
  if cHome then
    bestHub, bestCost, bestP1, bestPostage, q111, q117 = "ah" .. tostring(home), cHome, p1Home, 0, qty, 0
  end
  if cNeut and (not bestCost or cNeut < bestCost) then
    bestHub, bestCost, bestP1, bestPostage, q111, q117 = "ah" .. tostring(neut), cNeut, p1Neut, postageNeut, 0, qty
  end
  -- Check hybrid split: take cheap top tranche q1 from home house + remainder from neutral (or vice versa).
  if eHome and eNeut and qty > 1 then
    local q1H = math.min(qty - 1, math.max(1, math.floor(tonumber(eHome.q1) or 1)))
    if q1H >= 1 and q1H < qty then
      local tail = qty - q1H
      local hPart = Solver.EvalHouseBuyCost(eHome, q1H, alpha)
      local nPart = Solver.EvalHouseBuyCost(eNeut, tail, alpha)
      local post = math.ceil(tail / stack) * POSTAGE_PER_STACK
      if hPart and nPart and (hPart + nPart + post) < (bestCost or 1e18) then
        bestHub = "split"
        bestCost = hPart + nPart + post
        bestP1 = math.min(p1Home, p1Neut)
        bestPostage = post
        q111, q117 = q1H, tail
      end
    end
  end
  if not bestCost then return nil end
  local avg = bestCost / qty
  local slip = bestP1 > 0 and math.max(0, (avg - bestP1) / bestP1 * 100) or 0
  return {
    item = itemID, qty = qty, hub = bestHub, totalCost = bestCost, avgUnitCost = avg,
    p1 = bestP1, slippagePct = slip, postage = bestPostage, qty111 = q111, qty117 = q117,
  }
end

-- Output liquidation profile & concave absorption curve -----------------------------------

-- FX7 1-unit lot detectability factor phi: fraction of snapshots where head-of-queue lot has qty >= 2.
function Solver.DetectabilityPhi(itemID, entry, opts)
  if opts and opts.phi and type(opts.phi[itemID]) == "number" then
    return math.max(0.04, math.min(1.0, opts.phi[itemID]))
  end
  local emp = itemID and EMPIRICAL_DETECT_PHI[itemID]
  if emp then return math.max(0.04, emp) end
  if not IsStackableItem(itemID) then return 0.05 end
  if entry and (tonumber(entry.q1) or 20) <= 1 and (tonumber(entry.qty) or 20) <= 25 then
    return 0.08
  end
  return 1.0
end

-- Converts raw `sold_certain` daily flow into detectability-corrected demand `certain / max(0.04, phi)`.
-- Returns correctedPerDay, certainFloorPerDay, effPhi.
function Solver.CorrectedDemandPerDay(itemID, rawCertainPerDay, entry, opts)
  local floorVal = math.max(0, tonumber(rawCertainPerDay) or 0)
  local effPhi = Solver.DetectabilityPhi(itemID, entry, opts)
  return floorVal / math.max(0.04, effPhi), floorVal, effPhi
end

function Solver.LiquidationProfile(itemID, opts)
  if not itemID or itemID == 0 then
    return {
      ahFloor = 0, ahNet = 0, vendorSell = 0, deEV = 0, deNet = 0, deAbsorbCap = 0,
      salvageFloor = 0, absorbCap = 0, phi = 1.0, isBoP = true, isStackable = false,
    }
  end
  -- Prefer live Forever 1.60.1 `GetItemInfo`, then standalone `ComradeCraftDB.vendorSell`,
  -- then any registered external provider, BEFORE static `ns.ItemPrices[itemID][1]` DBC data
  -- so any server-side sell-price override always wins.
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local liveSell = get and select(11, get(itemID))
  local dbSell = ComradeCraftDB and type(ComradeCraftDB.vendorSell) == "table" and ComradeCraftDB.vendorSell[itemID]
  local extSell = ns.GetExternalVendorSell and ns.GetExternalVendorSell(itemID)
  local p = ns.ItemPrices and ns.ItemPrices[itemID]
  local vendorSell = (type(liveSell) == "number" and liveSell > 0 and liveSell)
    or (type(dbSell) == "number" and dbSell > 0 and dbSell)
    or (type(extSell) == "number" and extSell > 0 and extSell)
    or (p and p[1]) or 0
  local isBoP = ns.IsBoP and ns.IsBoP(itemID) ~= false or false
  local stackable = IsStackableItem(itemID)
  local home = (opts and opts.homeHouse) or HOME_HOUSE_DEFAULT
  local neut = (opts and opts.neutralHouse) or NEUTRAL_HOUSE_DEFAULT
  local exitFactor = (opts and opts.exitFactor) or DEFAULT_EXIT_FACTOR

  local ahFloor = 0
  local ahCut = AH_CUT_HOME
  local entry = nil
  if not isBoP then
    entry = Solver.GetBookEntry(itemID, home, opts)
    if entry and entry.p1 and entry.p1 > 0 then
      ahFloor = entry.p1
    elseif opts and opts.allowNeutralExit then
      local eNeut = Solver.GetBookEntry(itemID, neut, opts)
      if eNeut and eNeut.p1 and eNeut.p1 > 0 then
        entry, ahFloor, ahCut = eNeut, eNeut.p1, AH_CUT_NEUTRAL
      end
    end
    if ahFloor == 0 and ns.ResalePrice then
      ahFloor = ns.ResalePrice(itemID) or 0
    end
  end
  local deposit = ns.AuctionDeposit and ns.AuctionDeposit(itemID) or math.max(1, math.floor(vendorSell * 0.05))
  local depLoss = ns.DepositLoss and ns.DepositLoss(itemID) or (ns.DEPOSIT_LOSS or 0.25)
  local ahNet = (ahFloor > 0) and math.max(0, ahFloor * (1 - ahCut) * exitFactor - deposit * depLoss) or 0

  local deRaw = 0
  if not (opts and opts.hasEnchanter == false) then
    deRaw = (ns.DisenchantPrice and ns.DisenchantPrice(itemID))
      or (ns.DisenchantEstimate and ns.DisenchantEstimate(itemID)) or 0
  end
  local dePostage = (not stackable and opts and opts.dePostage ~= nil) and tonumber(opts.dePostage) or (not stackable and POSTAGE_PER_STACK or 0)
  local deEV = deRaw > 0 and math.max(0, deRaw * DE_RECOVERY_FACTOR - dePostage) or 0
  local deNet = math.max(vendorSell, deEV)
  -- Demand-capped DE absorption (P1 2: DE mats only absorb a bounded share of mass-route output;
  -- beyond deAbsorbCap, excess items liquidate strictly at unlimited NPC vendorSell!).
  local deAbsorbCap = 0
  if deEV > vendorSell then
    if opts and opts.deSaleCap and opts.deSaleCap[itemID] ~= nil then
      deAbsorbCap = math.max(0, opts.deSaleCap[itemID])
    else
      deAbsorbCap = math.max(0, (opts and opts.maxDEPerItem) or DEFAULT_DE_CAP_PER_ITEM)
    end
  end
  local salvageFloor = deAbsorbCap > 0 and deNet or vendorSell

  local phi = Solver.DetectabilityPhi(itemID, entry, opts)
  local certainFloor, correctedPerDay = nil, nil

  -- Absorption ceiling: never assume selling 80 bracers on a dead market, AND never choke 1-unit
  -- goods (Mooncloth, Arcanite, Salt, BoEs) by raw `sold_certain` without 1/max(0.04, phi) correction!
  local cap = 0
  local horizon = (opts and opts.horizonDays) or (stackable and 3 or 2)
  local shareCap = (opts and opts.marketShareCap) or 1.0
  if not isBoP and ahNet > vendorSell then
    if opts and opts.saleCap and opts.saleCap[itemID] ~= nil then
      cap = math.max(0, opts.saleCap[itemID])
    elseif opts and opts.soldCertainPerDay and opts.soldCertainPerDay[itemID] ~= nil then
      correctedPerDay, certainFloor, phi = Solver.CorrectedDemandPerDay(itemID, opts.soldCertainPerDay[itemID], entry, opts)
      cap = math.max(stackable and 1 or 0, math.floor(correctedPerDay * shareCap * horizon))
      if not stackable then cap = math.min(cap, ns.GEAR_SALE_CAP or 5) end
    elseif opts and opts.soldPerDay and opts.soldPerDay[itemID] ~= nil then
      local rawRate = opts.soldPerDay[itemID]
      if opts.soldPerDayIsCertain or EMPIRICAL_DETECT_PHI[itemID] then
        correctedPerDay, certainFloor, phi = Solver.CorrectedDemandPerDay(itemID, rawRate, entry, opts)
        rawRate = correctedPerDay
      end
      cap = math.max(0, math.floor(rawRate * shareCap * horizon))
      if not stackable then cap = math.min(cap, ns.GEAR_SALE_CAP or 5) end
    else
      local rpd = ns.RealmSoldPerDay and ns.RealmSoldPerDay(itemID)
      if rpd ~= nil then
        if EMPIRICAL_DETECT_PHI[itemID] and EMPIRICAL_DETECT_PHI[itemID] < 0.25 then
          correctedPerDay, certainFloor, phi = Solver.CorrectedDemandPerDay(itemID, rpd, entry, opts)
          cap = math.max(1, math.floor(correctedPerDay * shareCap * horizon))
        else
          cap = ns.SaleCap and ns.SaleCap(itemID) or math.floor(rpd * horizon)
        end
      elseif entry then
        local bookQty = tonumber(entry.qty) or tonumber(entry.q1) or 1
        if EMPIRICAL_DETECT_PHI[itemID] and EMPIRICAL_DETECT_PHI[itemID] < 0.25 then
          cap = math.max(10, math.min(90, math.floor(math.sqrt(bookQty / math.max(0.04, phi)) * 1.8)))
        elseif stackable then
          cap = math.max(5, math.min(60, math.floor(math.sqrt(bookQty) * 2.5)))
        else
          cap = math.max(1, math.min(2, math.min(ns.GEAR_SALE_CAP or 5, bookQty)))
        end
      else
        cap = stackable and (ns.DEFAULT_SALE_CAP or 5) or 1
      end
    end
  end
  return {
    item = itemID, ahFloor = ahFloor, ahNet = ahNet, vendorSell = vendorSell,
    deEV = deEV, deNet = deNet, deAbsorbCap = deAbsorbCap,
    salvageFloor = salvageFloor, absorbCap = cap, phi = phi,
    certainPerDayFloor = certainFloor, correctedPerDay = correctedPerDay,
    isBoP = isBoP, isStackable = stackable, deposit = deposit,
  }
end

-- Exact 3-tranche concave output revenue for `totalUnits` of `itemID`:
--   1. First min(totalUnits, absorbCap) units earn ahNet (with mild supply-pressure impact beta).
--   2. Next min(rem, deAbsorbCap, remGlobalDE) units earn demand-capped deNet = max(vendorSell, 0.85*deRaw - postage).
--   3. All remaining units earn unlimited NPC vendorSell!
-- Returns totalRev, revAH, revSalvage (= revDE + revVendor), prof, revDE, revVendor, usedDE.
function Solver.EvalOutputRevenue(itemID, totalUnits, opts, profOverride, remGlobalDE)
  local prof = profOverride or Solver.LiquidationProfile(itemID, opts)
  if totalUnits <= 0 then
    return 0, 0, 0, prof, 0, 0, 0
  end
  local vendor = prof.vendorSell or 0
  local deNet = prof.deNet or vendor
  local ahNet = prof.ahNet or 0
  local capAH = (ahNet > deNet or (prof.deAbsorbCap or 0) == 0 and ahNet > vendor) and (prof.absorbCap or 0) or 0
  local qAH = totalUnits < capAH and totalUnits or capAH
  local remAfterAH = totalUnits - qAH

  local capDE = prof.deAbsorbCap or 0
  if remGlobalDE ~= nil and remGlobalDE < capDE then capDE = math.max(0, remGlobalDE) end
  local qDE = (deNet > vendor and capDE > 0) and (remAfterAH < capDE and remAfterAH or capDE) or 0
  local qVendor = remAfterAH - qDE

  local beta = (opts and opts.outputImpact ~= nil) and opts.outputImpact or DEFAULT_OUTPUT_IMPACT
  local revAH = 0
  if qAH > 0 then
    if beta <= 0 or qAH <= 1 then
      revAH = qAH * ahNet
    else
      local avgFactor = 1 - beta * ((qAH - 1) / (2 * math.max(1, capAH)))
      local floorUnit = qDE > 0 and deNet or vendor
      revAH = qAH * math.max(floorUnit, ahNet * avgFactor)
    end
  end
  local revDE = qDE * deNet
  local revVendor = qVendor * vendor
  local revSalv = revDE + revVendor
  return revAH + revSalv, revAH, revSalv, prof, revDE, revVendor, qDE
end

-- Component 2: Leontief Recursive Production Hypergraph + Convex LOB ----------------------

-- Recursively resolves how to source `reqQty` of `itemID` (buy vs vendor vs essence fold vs sub-craft).
-- When `unitMemo` is passed and `reqQty == 1`, reuses cached unit-cost nodes for O(1) DAG lookup.
local function ResolveItemDAG(itemID, reqQty, opts, depth, visiting, unitMemo)
  if reqQty <= 0 then return { item = itemID, qty = 0, mode = "zero", cost = 0 } end
  if visiting[itemID] then return nil end
  local useMemo = unitMemo ~= nil and reqQty == 1 and depth == 0
  if useMemo then
    local cached = unitMemo[itemID]
    if cached ~= nil then return cached or nil end
  end

  local stock = opts and opts.stock
  local bestNode = nil

  -- Option A: Direct buy (vendor / #111 / #117 / split)
  local buy = Solver.BestBuyCurve(itemID, reqQty, opts)
  if buy then
    bestNode = {
      item = itemID, qty = reqQty, mode = buy.hub == "vendor" and "vendor" or "buy",
      hub = buy.hub, cost = buy.totalCost, buyInfo = buy,
    }
  end

  -- Option B: Free bidirectional Essence Fold (3x Lesser <-> 1x Greater)
  local trans = depth < MAX_DAG_DEPTH and ns.ITEM_TRANSFORMS and ns.ITEM_TRANSFORMS[itemID]
  if trans and not visiting[trans.other] then
    visiting[itemID] = true
    local otherQty = trans.isSmall and math.ceil(reqQty / trans.ratio) or (reqQty * trans.ratio)
    local otherBuy = Solver.BestBuyCurve(trans.other, otherQty, opts)
    visiting[itemID] = nil
    if otherBuy and (not bestNode or otherBuy.totalCost < bestNode.cost) then
      bestNode = {
        item = itemID, qty = reqQty, mode = "fold",
        cost = otherBuy.totalCost, foldFrom = trans.other, foldQty = otherQty,
        buyInfo = otherBuy, hub = otherBuy.hub,
      }
    end
  end

  -- Option C: Craft via any non-cooldown producer recipe (Leontief hyperedge)
  if depth < MAX_DAG_DEPTH then
    local producers = GetProducers()[itemID]
    if producers then
      local knownOnly = opts and opts.knownOnly
      local known = opts and opts.known
      local allowCooldownSubs = opts and opts.allowCooldownSubs
      visiting[itemID] = true
      for i = 1, #producers do
        local subSpell = producers[i]
        local subR = ns.Recipes[subSpell]
        local allowed = (not knownOnly) or (known and known[subSpell])
        if subR and allowed and (allowCooldownSubs or not (ns.IsCooldownRecipe and ns.IsCooldownRecipe(subSpell))) then
          local subYield = math.max(1, subR[6] or 1)
          local subCrafts = math.ceil(reqQty / subYield - 1e-9)
          local children = {}
          local subCost = 0
          local ok = true
          local reag = subR[7]
          for j = 1, #reag, 2 do
            local rItem, rCnt = reag[j], reag[j + 1] * subCrafts
            local child = ResolveItemDAG(rItem, rCnt, opts, depth + 1, visiting, nil)
            if not child then ok = false break end
            children[#children + 1] = child
            subCost = subCost + child.cost
          end
          if ok and (not bestNode or subCost < bestNode.cost) then
            bestNode = {
              item = itemID, qty = reqQty, mode = "craft",
              spell = subSpell, crafts = subCrafts, outputQty = subCrafts * subYield,
              cost = subCost, buyCost = buy and buy.totalCost or nil,
              children = children,
            }
          end
        end
      end
      visiting[itemID] = nil
    end
  end

  -- Stock credit if explicitly provided and no price was found
  if not bestNode and stock and (stock[itemID] or 0) >= reqQty then
    bestNode = { item = itemID, qty = reqQty, mode = "stock", cost = 0 }
  end
  if useMemo then unitMemo[itemID] = bestNode or false end
  return bestNode
end

local function CollectDAGLeaves(node, rawMap, subList, foldList)
  if not node then return end
  if node.mode == "vendor" or node.mode == "buy" then
    rawMap[node.item] = (rawMap[node.item] or 0) + node.qty
  elseif node.mode == "fold" then
    rawMap[node.foldFrom] = (rawMap[node.foldFrom] or 0) + node.foldQty
    local saved = (node.buyInfo and node.cost) and 0 or 0
    foldList[#foldList + 1] = {
      fromItem = node.foldFrom, fromQty = node.foldQty, toItem = node.item, toQty = node.qty,
      cost = node.cost, saved = saved,
    }
  elseif node.mode == "craft" then
    subList[#subList + 1] = {
      spell = node.spell, item = node.item, crafts = node.crafts, outputQty = node.outputQty,
      craftCost = node.cost, buyCost = node.buyCost,
      saved = node.buyCost and math.max(0, node.buyCost - node.cost) or 0,
    }
    for i = 1, #(node.children or {}) do
      CollectDAGLeaves(node.children[i], rawMap, subList, foldList)
    end
  end
end

-- Build consolidated multi-hub shopping manifest from aggregated raw item counts.
local function BuildShoppingManifest(rawMap, opts)
  local shopping = {}
  local byHub = { vendor = 0, home = 0, neutral = 0, postage = 0 }
  local totalCost = 0
  local totalLinear = 0
  local homeKey = "ah" .. tostring((opts and opts.homeHouse) or HOME_HOUSE_DEFAULT)
  local stock = opts and opts.stock
  for itemID, rawQty in pairs(rawMap) do
    local needQty = math.ceil(rawQty - 1e-9)
    if stock and (stock[itemID] or 0) > 0 then
      needQty = math.max(0, needQty - stock[itemID])
    end
    if needQty > 0 then
      local curve = Solver.BestBuyCurve(itemID, needQty, opts)
      if not curve then return nil end
      totalCost = totalCost + curve.totalCost
      totalLinear = totalLinear + curve.p1 * needQty
      byHub.postage = byHub.postage + (curve.postage or 0)
      if curve.hub == "vendor" then
        byHub.vendor = byHub.vendor + curve.totalCost
      elseif curve.hub == homeKey then
        byHub.home = byHub.home + curve.totalCost
      elseif curve.hub == "split" then
        -- Approximate split attribution cleanly
        local hFrac = curve.qty111 / needQty
        byHub.home = byHub.home + curve.totalCost * hFrac
        byHub.neutral = byHub.neutral + curve.totalCost * (1 - hFrac)
      else
        byHub.neutral = byHub.neutral + curve.totalCost
      end
      shopping[#shopping + 1] = {
        item = itemID, qty = needQty, hub = curve.hub,
        totalCost = curve.totalCost, avgUnitCost = curve.avgUnitCost,
        p1 = curve.p1, slippagePct = curve.slippagePct, postage = curve.postage,
        qty111 = curve.qty111, qty117 = curve.qty117,
      }
    end
  end
  table.sort(shopping, function(a, b)
    if a.totalCost ~= b.totalCost then return a.totalCost > b.totalCost end
    return a.item < b.item
  end)
  return shopping, totalCost, totalLinear, byHub
end

function Solver.SolveRecursiveBatch(spellID, qty, opts)
  local r = ns.Recipes and ns.Recipes[spellID]
  if not r then return nil end
  qty = math.max(1, math.floor((qty or 1) + 0.5))
  local yield = math.max(1, r[6] or 1)
  local outItem = r[5] or 0
  local totalOutput = qty * yield

  local children = {}
  local visiting = {}
  if outItem ~= 0 then visiting[outItem] = true end
  local reag = r[7]
  for i = 1, #reag, 2 do
    local rItem, rCnt = reag[i], reag[i + 1] * qty
    local child = ResolveItemDAG(rItem, rCnt, opts, 0, visiting)
    if not child then return nil end
    children[#children + 1] = child
  end

  local rawMap, subCrafts, essenceFolds = {}, {}, {}
  for i = 1, #children do
    CollectDAGLeaves(children[i], rawMap, subCrafts, essenceFolds)
  end

  -- Re-evaluate global raw demand on exact convex LOB curves so shared reagents walk the book together.
  local shopping, totalCost, totalLinearCost, byHub = BuildShoppingManifest(rawMap, opts)
  if not shopping then return nil end

  local grossRev, revAH, revSalv, liqProf = Solver.EvalOutputRevenue(outItem, totalOutput, opts)
  local netProfit = grossRev - totalCost
  local linearRev = (liqProf.ahNet > liqProf.salvageFloor and liqProf.ahNet or liqProf.salvageFloor) * totalOutput
  local linearProfit = linearRev - totalLinearCost

  return {
    spell = spellID,
    qty = qty,
    outputItem = outItem,
    outputQty = totalOutput,
    totalCost = totalCost,
    linearCost = totalLinearCost,
    avgUnitCost = totalCost / totalOutput,
    grossRevenue = grossRev,
    revAH = revAH,
    revSalvage = revSalv,
    netProfit = netProfit,
    linearProfit = linearProfit,
    marginPct = totalCost > 0 and (netProfit / totalCost * 100) or 0,
    absorbCap = liqProf.absorbCap,
    liquidation = liqProf,
    shopping = shopping,
    byHub = byHub,
    subCrafts = subCrafts,
    essenceFolds = essenceFolds,
    tree = { spell = spellID, item = outItem, qty = totalOutput, crafts = qty, children = children },
  }
end

-- Exact profit-maximizing integer batch size q* under convex LOB costs & concave absorption.
function Solver.OptimalBatchQty(spellID, opts)
  local r = ns.Recipes and ns.Recipes[spellID]
  if not r then return nil end
  local yield = math.max(1, r[6] or 1)
  local outItem = r[5] or 0
  local liq = Solver.LiquidationProfile(outItem, opts)
  local isCD = (not (opts and opts.ignoreCooldown)) and ns.IsCooldownRecipe and ns.IsCooldownRecipe(spellID)

  local b1 = Solver.SolveRecursiveBatch(spellID, 1, opts)
  if not b1 then return nil end
  if b1.netProfit <= 0 then
    return {
      spell = spellID, optimalQty = 0, maxNetProfit = 0, batch = b1,
      marginalProfitAtStar = b1.netProfit, linearHallucinationProfit = b1.linearProfit,
      slippageAvoided = 0, absorbCap = liq.absorbCap, stopReason = "unprofitable",
    }
  end
  if isCD then
    return {
      spell = spellID, optimalQty = 1, maxNetProfit = b1.netProfit, batch = b1,
      marginalProfitAtStar = b1.netProfit, linearHallucinationProfit = b1.linearProfit,
      slippageAvoided = math.max(0, b1.linearProfit - b1.netProfit),
      absorbCap = liq.absorbCap, stopReason = "cooldown_cap",
    }
  end

  local capCrafts = liq.absorbCap > 0 and math.ceil(liq.absorbCap / yield) or 1
  local qMax = (opts and opts.maxQty) or math.min(200, math.max(10, capCrafts + 5))
  local cache = { [1] = b1 }
  local function Eval(q)
    if q < 1 then return nil end
    local hit = cache[q]
    if hit == nil then
      hit = Solver.SolveRecursiveBatch(spellID, q, opts) or false
      cache[q] = hit
    end
    return hit or nil
  end

  local bestQ, bestB = 1, b1
  local function Consider(q)
    local b = Eval(q)
    if b and b.netProfit > bestB.netProfit then
      bestQ, bestB = q, b
    end
    return b
  end

  if qMax <= 32 then
    -- Direct exact scan with early stop once marginal profit turns negative past absorption cap.
    local prevP = b1.netProfit
    for q = 2, qMax do
      local b = Consider(q)
      if not b then break end
      if b.netProfit < prevP and q > capCrafts then break end
      prevP = b.netProfit
    end
  else
    -- Ternary search over unimodal profit Pi(q) = R(q) - C(q), then exact local integer sweep.
    local lo, hi = 1, qMax
    while hi - lo > 6 do
      local m1 = math.floor(lo + (hi - lo) / 3)
      local m2 = math.floor(hi - (hi - lo) / 3)
      local bM1, bM2 = Consider(m1), Consider(m2)
      local p1 = bM1 and bM1.netProfit or -1e18
      local p2 = bM2 and bM2.netProfit or -1e18
      if p1 < p2 then lo = m1 else hi = m2 end
    end
    for q = math.max(1, lo - 2), math.min(qMax, hi + 2) do Consider(q) end
    -- Also probe exact absorption cap boundary in case of discrete kink.
    for q = math.max(1, capCrafts - 2), math.min(qMax, capCrafts + 2) do Consider(q) end
  end

  local prevB = bestQ > 1 and Eval(bestQ - 1) or nil
  local nextB = bestQ < qMax and Eval(bestQ + 1) or nil
  local margAtStar = prevB and (bestB.netProfit - prevB.netProfit) or bestB.netProfit
  local stopReason = "max_qty"
  if bestQ < qMax then
    if bestQ * yield >= liq.absorbCap and liq.absorbCap > 0 and nextB and nextB.netProfit <= bestB.netProfit then
      stopReason = "absorption_cap"
    elseif nextB and nextB.netProfit <= bestB.netProfit then
      stopReason = "lob_slippage"
    end
  end
  local bCap = Eval(math.min(qMax, math.max(bestQ, capCrafts)))
  local linAtStar = bestB.linearProfit
  local linAtCap = bCap and bCap.linearProfit or linAtStar
  local realAtCap = bCap and bCap.netProfit or bestB.netProfit

  return {
    spell = spellID,
    optimalQty = bestQ,
    maxNetProfit = bestB.netProfit,
    batch = bestB,
    marginalProfitAtStar = margAtStar,
    linearProfitAtStar = linAtStar,
    linearMirageAtCap = linAtCap,
    realProfitAtCap = realAtCap,
    linearHallucinationProfit = linAtCap,
    slippageAvoided = math.max(0, linAtCap - realAtCap),
    absorbCap = liq.absorbCap,
    stopReason = stopReason,
  }
end

-- Component 1: Exact Stochastic Skill-Up Bellman MDP --------------------------------------

local function RecipeLearnCostSolver(spell, opts)
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  local item = lib and lib.GetRecipeItem and lib:GetRecipeItem(spell)
  if item then
    local v = ns.ForeverDB and ns.ForeverDB.Vendor and ns.ForeverDB.Vendor(item)
    local p = ns.ItemPrices and ns.ItemPrices[item]
    local npcCost = (v and v.cost and v.cost > 0 and v.cost) or (p and p[2] and p[2] > 0 and p[2]) or nil
    local ahBuy = Solver.BestBuyCurve(item, 1, opts)
    local ahCost = ahBuy and ahBuy.totalCost or nil
    local isLimited = (v and v.limited) or (ns.LIMITED_VENDOR_SCROLLS and ns.LIMITED_VENDOR_SCROLLS[item])
    if isLimited then
      if ahCost and npcCost and ahCost > npcCost * 2 then return ahCost end
      return ahCost or npcCost or 0
    end
    if ns.IsVendorRecipe and ns.IsVendorRecipe(spell) then
      return npcCost or ahCost or 0
    end
    return ahCost or npcCost or 0
  end
  local tr = ComradeCraftDB and ComradeCraftDB.trainer and ComradeCraftDB.trainer[spell]
  return (tr and tr.cost) or 0
end

local function GatherSkillCandidates(line, sTarget, opts)
  local known = opts and opts.known or {}
  local cands = {} -- [spell] = { req = orangeSkill, learn = bool, learnCost = copper }
  local function Add(spell, req, isLearn)
    local r = ns.Recipes and ns.Recipes[spell]
    if not (r and r[1] == line) then return end
    if ns.IsCooldownRecipe and ns.IsCooldownRecipe(spell) then return end
    if req > sTarget or r[3] <= 1 then return end
    local prev = cands[spell]
    if not prev or (not isLearn and prev.learn) or req < prev.req then
      local lc = isLearn and RecipeLearnCostSolver(spell, opts) or 0
      cands[spell] = { spell = spell, req = math.max(1, req), learn = isLearn, learnCost = lc }
    end
  end

  for spell in pairs(known) do
    if ns.Recipes and ns.Recipes[spell] and ns.Recipes[spell][1] == line then
      Add(spell, Solver.RecipeReqSkill(spell) or 1, false)
    end
  end
  if not (opts and opts.knownOnly) then
    -- Auto-granted Apprentice starter recipes (requiredSkill <= 1, not taught by an item):
    -- LibProfessionDB leaves kinds.trainer = nil on starter spells granted when learning the profession!
    local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
    for spell, e in pairs((lib and lib.GetRecipes and lib:GetRecipes(line)) or {}) do
      if (tonumber(e.requiredSkill) or 999) <= 1 and not (ns.TaughtByItem and ns.TaughtByItem(spell))
        and not (lib.IsHiddenRecipe and lib:IsHiddenRecipe(spell)) then
        Add(spell, 1, false)
      end
    end
    if ns.TrainerRecipes then
      for spell, req in pairs(ns.TrainerRecipes(line, sTarget, known)) do Add(spell, req, true) end
    end
    if ns.VendorRecipes then
      for spell, req in pairs(ns.VendorRecipes(line, sTarget, known, opts and opts.char)) do Add(spell, req, true) end
    end
    if (not (opts and opts.includeAHRecipes == false)) and ns.AuctionRecipes then
      for spell, req in pairs(ns.AuctionRecipes(line, sTarget, known)) do Add(spell, req, true) end
    end
    -- Fallback if LibProfessionDB is unavailable or sparse: scan ns.Recipes for trainer-like spells of this line.
    if not next(cands) then
      for spell, r in pairs(ns.Recipes or {}) do
        if r[1] == line then Add(spell, Solver.RecipeReqSkill(spell) or 1, true) end
      end
    end
  end
  return cands
end

-- Exact Backward Dynamic Programming solver:
--   V*(s) = min_{r: r_orange <= s < r_gray} { (UnitNetSink(r) + lambda_sec * tau_craft(r)) / p(s, r)
--                                             + V*(min(sTarget, s + delta_r)) }
-- Uses 2-pass absorption-aware fixed-point iteration so crafts beyond absorbCap(item) liquidate
-- at salvageFloor = max(vendorSell, 0.85 * deEV), and prevents green-farming negative loops.
function Solver.SolveSkillPath(profIdOrName, sStart, sTarget, opts)
  opts = opts or {}
  local line, profName = Solver.ResolveProfession(profIdOrName)
  if not line then return nil, "unknown profession" end
  sStart = math.max(1, math.floor(tonumber(sStart) or 1))
  sTarget = math.min(ns.MAX_SKILL or 300, math.floor(tonumber(sTarget) or 300))
  if sTarget <= sStart then
    return {
      skillLine = line, profession = profName, sStart = sStart, sTarget = sTarget, reached = sStart,
      steps = {}, shopping = {}, subCrafts = {}, byHub = { vendor = 0, home = 0, neutral = 0, postage = 0 },
      totalGrossMatCost = 0, totalLearnCost = 0, totalLiquidation = 0, totalLiquidationAH = 0,
      totalLiquidationSalvage = 0, totalNetCost = 0, totalExpectedCrafts = 0, totalCraftTimeSec = 0,
      bellmanV = 0,
    }
  end

  local lambdaSec = opts.lambdaSec ~= nil and tonumber(opts.lambdaSec) or 10.0 -- default 3.6g/h cast-time tie-breaker
  local craftSec = tonumber(opts.craftTimeSec) or DEFAULT_CRAFT_SEC
  local minGreenProb = tonumber(opts.minGreenProb) or 0.15
  local candsMap = GatherSkillCandidates(line, sTarget, opts)

  -- Fast unit-cost & liquidation memoization across all candidates of this profession.
  local cands = {}
  local dagOpts = {
    liveAH = opts.liveAH, prices = opts.prices, homeHouse = opts.homeHouse, neutralHouse = opts.neutralHouse,
    allowNeutral = opts.allowNeutral, slippageAlpha = opts.slippageAlpha, outputImpact = opts.outputImpact,
    exitFactor = opts.exitFactor, hasEnchanter = opts.hasEnchanter, saleCap = opts.saleCap,
    soldPerDay = opts.soldPerDay, knownOnly = false,
  }
  local prodsByItem = GetProducers()
  local unitCostMemo = {}
  local function FastUnitCost(itemID, depth, visiting)
    local cached = unitCostMemo[itemID]
    if cached ~= nil then return cached or nil end
    if visiting[itemID] then return nil end
    local buy = Solver.BestBuyCurve(itemID, 1, dagOpts)
    local best = buy and buy.totalCost or nil
    local trans = depth < 4 and ns.ITEM_TRANSFORMS and ns.ITEM_TRANSFORMS[itemID]
    if trans and not visiting[trans.other] then
      local oq = trans.isSmall and 1 or trans.ratio
      local ob = Solver.BestBuyCurve(trans.other, oq, dagOpts)
      if ob then
        local eq = trans.isSmall and (ob.totalCost / trans.ratio) or ob.totalCost
        if not best or eq < best then best = eq end
      end
    end
    if depth < 4 then
      local prods = prodsByItem[itemID]
      if prods then
        visiting[itemID] = true
        for i = 1, #prods do
          local sp = prods[i]
          local sr = ns.Recipes[sp]
          if sr and not (ns.IsCooldownRecipe and ns.IsCooldownRecipe(sp)) then
            local sc, ok = 0, true
            local srg = sr[7]
            for j = 1, #srg, 2 do
              local u = FastUnitCost(srg[j], depth + 1, visiting)
              if not u then ok = false break end
              sc = sc + u * srg[j + 1]
            end
            if ok then
              local uOut = sc / math.max(1, sr[6] or 1)
              if not best or uOut < best then best = uOut end
            end
          end
        end
        visiting[itemID] = nil
      end
    end
    unitCostMemo[itemID] = best or false
    return best
  end

  if ns.BeginPriceMemo then ns.BeginPriceMemo() end
  local liqMemo = {}
  for _, c in pairs(candsMap) do
    local r = ns.Recipes[c.spell]
    local reag = r[7]
    local matCost1, ok = 0, true
    local outItem = r[5] or 0
    local visiting = outItem ~= 0 and { [outItem] = true } or {}
    for j = 1, #reag, 2 do
      local u = FastUnitCost(reag[j], 0, visiting)
      if not u then ok = false break end
      matCost1 = matCost1 + u * reag[j + 1]
    end
    if ok then
      local yield = math.max(1, r[6] or 1)
      local liq = liqMemo[outItem]
      if not liq then
        liq = Solver.LiquidationProfile(outItem, dagOpts)
        liqMemo[outItem] = liq
      end
      local ahRecov = math.max(liq.ahNet, liq.deNet, liq.vendorSell) * yield
      local deRecov = math.max(liq.deNet, liq.vendorSell) * yield
      local vendRecov = (liq.vendorSell or 0) * yield
      local unitSinkAH = matCost1 - ahRecov
      local unitSinkDE = matCost1 - deRecov
      local unitSinkVend = matCost1 - vendRecov
      local window = math.max(5, (r[2] or c.req + 20) - c.req)
      local amortLearn = c.learn and (c.learnCost / window) or 0
      cands[#cands + 1] = {
        spell = c.spell, req = c.req, yellow = r[2], gray = r[3],
        delta = math.max(1, r[4] or 1), item = outItem, yield = yield,
        learn = c.learn, learnCost = c.learnCost, amortLearn = amortLearn,
        matCost1 = matCost1, liq = liq,
        unitSinkAH = unitSinkAH, unitSinkDE = unitSinkDE, unitSinkSalv = unitSinkVend,
        ahShare = liq.absorbCap > 0 and 1.0 or 0.0,
        deShare = liq.deAbsorbCap > 0 and 1.0 or 0.0,
      }
    end
  end
  table.sort(cands, function(a, b) return a.spell < b.spell end)

  -- Index candidates active at each skill s in [sStart, sTarget - 1].
  local atSkill = {}
  for s = sStart, sTarget - 1 do atSkill[s] = {} end
  for i = 1, #cands do
    local c = cands[i]
    local lo = math.max(sStart, c.req)
    local hi = math.min(sTarget - 1, c.gray - 1)
    for s = lo, hi do
      local list = atSkill[s]
      list[#list + 1] = c
    end
  end

  local INF = 1e18
  local V, policy = {}, {}

  -- Two-pass absorption-aware backward Bellman DP:
  -- Pass 1 solves with initial AH absorption estimate; Pass 2 updates each item's effective AH
  -- fraction `min(1, absorbCap / Q_planned)` from Pass 1's rollout and re-solves backward DP!
  -- If `sTarget` itself is unreachable due to unpriced high-tier mats, steps down to highest reachable goal.
  local effTarget = sTarget
  local function SolveBackwardTo(goal)
    for k = sStart, sTarget do V[k], policy[k] = INF, nil end
    V[goal] = 0
    for s = goal - 1, sStart, -1 do
      local bestVal = INF
      local bestCand = nil
      local list = atSkill[s]
      for i = 1, #list do
        local c = list[i]
        local p
        if s < c.yellow then
          p = 1.0
        else
          local rawP = (c.gray - s) / math.max(1, c.gray - c.yellow)
          p = rawP < 0.05 and 0.05 or (rawP > 0.99 and 0.99 or rawP)
        end
        if p >= minGreenProb then
          local nextS = math.min(goal, s + c.delta)
          local vNext = V[nextS]
          if vNext and vNext < INF then
            local expCrafts = 1.0 / p
            local remShare = 1.0 - c.ahShare
            local effDEShare = remShare * (c.deShare or 0)
            local effVendShare = math.max(0.0, 1.0 - c.ahShare - effDEShare)
            local unitSink = c.ahShare * c.unitSinkAH + effDEShare * c.unitSinkDE + effVendShare * c.unitSinkSalv
            local stepCraftSink
            if unitSink < 0 then
              stepCraftSink = math.min(1.0, expCrafts) * unitSink
                + math.max(0.0, expCrafts - 1.0) * math.max(1.0, c.unitSinkSalv)
            else
              stepCraftSink = expCrafts * unitSink
            end
            local stepCost = stepCraftSink + expCrafts * (lambdaSec * craftSec) + c.amortLearn
            local candVal = stepCost + vNext
            if candVal < bestVal then
              bestVal, bestCand = candVal, c
            end
          end
        end
      end
      V[s] = bestVal
      policy[s] = bestCand
    end
    return V[sStart] < INF
  end

  if not SolveBackwardTo(effTarget) then
    for g = sTarget - 1, sStart + 1, -1 do
      if SolveBackwardTo(g) then effTarget = g break end
    end
  end
  if V[sStart] < INF then
    local plannedOut = {}
    local s = sStart
    while s < effTarget do
      local c = policy[s]
      if not c then break end
      local p = Solver.SkillUpProb(c.spell, s, c.req)
      if p <= 0 then break end
      local crafts = 1.0 / p
      if c.item ~= 0 then
        plannedOut[c.item] = (plannedOut[c.item] or 0) + crafts * c.yield
      end
      s = math.min(effTarget, s + c.delta)
    end
    for i = 1, #cands do
      local c = cands[i]
      local qTot = plannedOut[c.item] or 0
      local capAH = c.liq.absorbCap or 0
      local capDE = c.liq.deAbsorbCap or 0
      if qTot <= 0 then
        c.ahShare = capAH > 0 and 1.0 or 0.0
        c.deShare = capDE > 0 and 1.0 or 0.0
      else
        c.ahShare = math.min(1.0, capAH / qTot)
        local remQ = math.max(0.0, qTot - capAH)
        c.deShare = remQ > 0 and math.min(1.0, capDE / remQ) or 0.0
      end
    end
    SolveBackwardTo(effTarget)
  end

  -- Forward rollout along V* policy: compress steps, recycle crafted intermediates, aggregate shopping.
  local steps = {}
  local learnedSet = {}
  local totalLearnCost = 0
  local totalExpectedCrafts = 0
  local curS = sStart
  while curS < effTarget do
    local c = policy[curS]
    if not c then break end
    local p = Solver.SkillUpProb(c.spell, curS, c.req)
    if p <= 0 then break end
    local crafts = 1.0 / p
    local nextS = math.min(effTarget, curS + c.delta)
    local last = steps[#steps]
    if last and last.spell == c.spell and last.to == curS then
      last.to = nextS
      last.crafts = last.crafts + crafts
      last.points = last.points + (nextS - curS)
      last.probSum = last.probSum + p
      last.probN = last.probN + 1
    else
      local isNewLearn = c.learn and not learnedSet[c.spell]
      local lc = isNewLearn and c.learnCost or 0
      if isNewLearn then
        learnedSet[c.spell] = true
        totalLearnCost = totalLearnCost + lc
      end
      steps[#steps + 1] = {
        spell = c.spell, from = curS, to = nextS, crafts = crafts, points = nextS - curS,
        probSum = p, probN = 1, learn = isNewLearn, learnCost = lc,
        product = c.item, yield = c.yield, cand = c,
      }
    end
    totalExpectedCrafts = totalExpectedCrafts + crafts
    curS = nextS
  end

  -- Trajectory-wide intermediate recycling & global raw reagent / sub-craft aggregation.
  -- If an earlier step crafts Bolt of Linen/Wool/Silk/Mageweave, later steps consume from that
  -- produced pool FIRST instead of buying or re-crafting bolts, and consumed units are removed
  -- from liquidation so nothing is double-counted!
  local producedPool = {} -- [itemID] = unconsumed units produced by earlier main steps
  local producedGross = {} -- [itemID] = total units produced by main steps
  local rawMap = {}
  local subCraftAgg = {} -- [spellID] = { spell, item, crafts, outputQty }
  local foldAgg = {}

  for i = 1, #steps do
    local st = steps[i]
    local nCrafts = math.ceil(st.crafts - 1e-9)
    st.craftsExact = st.crafts
    st.crafts = nCrafts
    st.avgProb = st.probSum / math.max(1, st.probN)
    st.productQty = nCrafts * st.yield

    local r = ns.Recipes[st.spell]
    local reag = r[7]
    local stepRaw = {}
    local stepUsedPool = 0
    for j = 1, #reag, 2 do
      local rItem, rNeed = reag[j], reag[j + 1] * nCrafts
      local avail = producedPool[rItem] or 0
      if avail > 0 then
        local take = avail < rNeed and avail or rNeed
        producedPool[rItem] = avail - take
        rNeed = rNeed - take
        stepUsedPool = stepUsedPool + take
      end
      if rNeed > 0 then
        local node = ResolveItemDAG(rItem, rNeed, dagOpts, 0, { [st.product] = true })
        if node then
          local sSubs, sFolds = {}, {}
          CollectDAGLeaves(node, stepRaw, sSubs, sFolds)
          for k = 1, #sSubs do
            local sb = sSubs[k]
            local agg = subCraftAgg[sb.spell]
            if not agg then
              agg = { spell = sb.spell, item = sb.item, crafts = 0, outputQty = 0 }
              subCraftAgg[sb.spell] = agg
            end
            agg.crafts = agg.crafts + sb.crafts
            agg.outputQty = agg.outputQty + sb.outputQty
          end
          for k = 1, #sFolds do foldAgg[#foldAgg + 1] = sFolds[k] end
        else
          stepRaw[rItem] = (stepRaw[rItem] or 0) + rNeed
        end
      end
    end
    for itemID, q in pairs(stepRaw) do
      rawMap[itemID] = (rawMap[itemID] or 0) + q
    end
    st.recycledInputs = stepUsedPool
    if st.product ~= 0 then
      producedPool[st.product] = (producedPool[st.product] or 0) + st.productQty
      producedGross[st.product] = (producedGross[st.product] or 0) + st.productQty
    end
  end

  -- Consolidated multi-hub shopping manifest priced on exact convex LOB curves!
  local shopping, totalGrossMatCost, totalLinearMatCost, byHub = BuildShoppingManifest(rawMap, opts)
  shopping = shopping or {}
  totalGrossMatCost = totalGrossMatCost or 0
  totalLinearMatCost = totalLinearMatCost or 0
  byHub = byHub or { vendor = 0, home = 0, neutral = 0, postage = 0 }

  -- Exact global 3-tranche demand-capped liquidation (AH -> demand-capped DE -> unlimited NPC vendor).
  local totalLiq, totalLiqAH, totalLiqDE, totalLiqVendor = 0, 0, 0, 0
  local remGlobalDE = (opts.globalDECap ~= nil) and math.max(0, tonumber(opts.globalDECap) or 0) or DEFAULT_GLOBAL_DE_BUDGET
  local remItems = {}
  for itemID, remQty in pairs(producedPool) do
    if remQty > 0 then
      local prof = liqMemo[itemID] or Solver.LiquidationProfile(itemID, dagOpts)
      liqMemo[itemID] = prof
      remItems[#remItems + 1] = { item = itemID, qty = remQty, prof = prof, deGain = (prof.deNet or 0) - (prof.vendorSell or 0) }
    end
  end
  -- Allocate global DE demand budget to items with highest (deNet - vendorSell) surplus first!
  table.sort(remItems, function(a, b)
    if a.deGain ~= b.deGain then return a.deGain > b.deGain end
    return a.item < b.item
  end)
  local liquidations = {}
  for i = 1, #remItems do
    local entry = remItems[i]
    local rev, rAH, rSalv, prof, rDE, rVend, usedDE = Solver.EvalOutputRevenue(
      entry.item, entry.qty, dagOpts, entry.prof, remGlobalDE)
    remGlobalDE = math.max(0, remGlobalDE - (usedDE or 0))
    totalLiq = totalLiq + rev
    totalLiqAH = totalLiqAH + rAH
    totalLiqDE = totalLiqDE + (rDE or 0)
    totalLiqVendor = totalLiqVendor + (rVend or 0)
    liquidations[#liquidations + 1] = {
      item = entry.item, qty = entry.qty, produced = producedGross[entry.item] or entry.qty,
      totalRev = rev, revAH = rAH, revDE = rDE or 0, revVendor = rVend or 0, revSalvage = rSalv,
      absorbCap = prof.absorbCap, deAbsorbCap = prof.deAbsorbCap, usedDE = usedDE or 0,
    }
  end
  table.sort(liquidations, function(a, b) return a.totalRev > b.totalRev end)
  local totalLiqSalv = totalLiqDE + totalLiqVendor

  local subCrafts = {}
  for _, agg in pairs(subCraftAgg) do subCrafts[#subCrafts + 1] = agg end
  table.sort(subCrafts, function(a, b) return a.crafts > b.crafts or (a.crafts == b.crafts and a.spell < b.spell) end)

  -- Clean internal refs on steps
  for i = 1, #steps do
    local st = steps[i]
    st.matCostEst = st.cand.matCost1 * st.crafts
    st.cand, st.probSum, st.probN = nil, nil, nil
  end

  local totalNetCost = totalGrossMatCost + totalLearnCost - totalLiq
  local totalCraftTimeSec = totalExpectedCrafts * craftSec

  -- Attach cooldown unlock payback: BOTH Simple Payback (gold only, no time) AND Time-Adjusted
  -- Payback (@ lambda g/h for prof-swap on existing L35+ alt vs fresh L1->L35 alt).
  local cooldownUnlock = nil
  if not (opts and opts.skipCooldownUnlock) then
    for i = 1, #CANONICAL_COOLDOWNS do
      local cd = CANONICAL_COOLDOWNS[i]
      if cd.line == line and curS >= cd.reqSkill then
        local cdVal = Solver.EvaluateCooldownSpell(cd.spell, opts)
        if cdVal and cdVal.couponPerDay and cdVal.couponPerDay > 0 then
          local patCost = cd.recipeItem and RecipeLearnCostSolver(cd.spell, opts) or 0
          local toolBuy = cd.toolItem and Solver.BestBuyCurve(cd.toolItem, 1, opts) or nil
          local toolCost = (toolBuy and toolBuy.totalCost) or (cd.toolItem and 35000) or 0
          local goldOnlySetup = math.max(0, totalNetCost) + patCost + toolCost
          local lambdaGph = (opts.lambdaGoldPerHr ~= nil) and tonumber(opts.lambdaGoldPerHr) or DEFAULT_LAMBDA_GOLD_PER_HR
          local swapHrs = (opts.profSwapHours ~= nil) and tonumber(opts.profSwapHours) or DEFAULT_PROF_SWAP_HOURS
          local totalFreshHrs = (opts.freshAltHours ~= nil) and tonumber(opts.freshAltHours)
            or ((curS <= 225 and DEFAULT_FRESH_ALT_HOURS_20 or DEFAULT_FRESH_ALT_HOURS_35) + swapHrs)
          local swapTimeSetup = goldOnlySetup + math.max(0, swapHrs) * lambdaGph * 10000
          local freshTimeCost = math.max(0, totalFreshHrs) * lambdaGph * 10000
          local freshSetup = goldOnlySetup + freshTimeCost
          local activeHrs = (opts.levelingHours ~= nil) and math.max(0, tonumber(opts.levelingHours) or 0) or 0
          local activeTotalHrs = activeHrs > 0 and (activeHrs + math.max(0, swapHrs)) or 0
          local activeSetup = goldOnlySetup + activeTotalHrs * lambdaGph * 10000
          local freshDays = freshSetup / cdVal.couponPerDay
          cooldownUnlock = {
            spell = cd.spell, name = cd.label, reqSkill = cd.reqSkill,
            patternCost = patCost, toolCost = toolCost,
            netPerCast = cdVal.netPerCast, couponPerDay = cdVal.couponPerDay,
            goldOnlySetupCost = goldOnlySetup,
            profSwapSetupCost = goldOnlySetup,
            profSwapHours = swapHrs,
            profSwapTimeAdjustedSetupCost = swapTimeSetup,
            freshAltHours = totalFreshHrs, lambdaGoldPerHr = lambdaGph,
            freshAltTimeCost = freshTimeCost, freshAltSetupCost = freshSetup,
            simplePaybackDays = goldOnlySetup / cdVal.couponPerDay,
            timeAdjustedSwapDays = swapTimeSetup / cdVal.couponPerDay,
            timeAdjustedFreshAltDays = freshDays,
            paybackProfSwapDays = goldOnlySetup / cdVal.couponPerDay,
            paybackFreshAltDays = freshDays,
            freshAltVerdict = freshDays > 45 and "DO_NOT_ROLL_FRESH_ALT_FOR_ONE_LINE" or "MARGINAL",
            setupCost = activeSetup,
            paybackDays = activeSetup / cdVal.couponPerDay,
          }
          break
        end
      end
    end
  end
  if ns.EndPriceMemo then ns.EndPriceMemo() end

  return {
    skillLine = line,
    profession = profName,
    sStart = sStart,
    sTarget = sTarget,
    reached = curS,
    steps = steps,
    shopping = shopping,
    byHub = byHub,
    subCrafts = subCrafts,
    essenceFolds = foldAgg,
    liquidations = liquidations,
    totalGrossMatCost = totalGrossMatCost,
    totalLinearMatCost = totalLinearMatCost,
    totalLearnCost = totalLearnCost,
    totalLiquidation = totalLiq,
    totalLiquidationAH = totalLiqAH,
    totalLiquidationDE = totalLiqDE,
    totalLiquidationVendor = totalLiqVendor,
    totalLiquidationSalvage = totalLiqSalv,
    totalNetCost = totalNetCost,
    totalExpectedCrafts = totalExpectedCrafts,
    totalCraftTimeSec = totalCraftTimeSec,
    bellmanV = V[sStart] < INF and V[sStart] or nil,
    cooldownUnlock = cooldownUnlock,
  }
end

-- Component 1B: RCSP Bellman v2 Working-Capital Solver + P50/P90 Cost Distribution ---------
-- Resource-Constrained Shortest Path (RCSP) over skill states [sStart .. sTarget]:
--   1. Enforces PeakDrawdown <= opts.cashCap (ONLY immediate NPC vendorSell recycles working cash;
--      FX9-capped AH resales and DE lock cash for T_clear and NEVER exceed FX9 eff_day).
--   2. Supports cooperative <= 2ms/frame slicing via LibComradeBus:RunSliced (async or sync).
--   3. Computes exact deterministic seeded Monte-Carlo P50 (median) and P90 (tail) copper cost
--      quantiles over Geometric(p(s, r)) skill-up variance across orange/yellow/green steps.
do
  local RCSP_DEFAULT_BUDGET_MS = 2.0
  local RCSP_DEFAULT_MC_SAMPLES = 200
  local RCSP_INF = 1e18

  local function NowMs()
    if type(debugprofilestop) == "function" then
      local ok, v = pcall(debugprofilestop)
      if ok and type(v) == "number" then return v end
    end
    if type(GetTime) == "function" then
      local ok, v = pcall(GetTime)
      if ok and type(v) == "number" then return v * 1000.0 end
    end
    if type(os) == "table" and type(os.clock) == "function" then
      return os.clock() * 1000.0
    end
    return 0
  end

  local function MaybeYield(st)
    if not st then return end
    local now = NowMs()
    local elapsed = now - st.sliceStart
    if elapsed > st.maxSliceMs then st.maxSliceMs = elapsed end
    if st.canYield and elapsed >= st.budgetMs then
      st.slices = st.slices + 1
      coroutine.yield()
      st.sliceStart = NowMs()
    end
  end

  local function GetBus()
    if type(LibStub) == "table" and type(LibStub.GetLibrary) == "function" then
      local lib = LibStub:GetLibrary("LibComradeBus-1.0", true)
      if lib then return lib end
    end
    return type(_G) == "table" and type(_G.LibComradeBus) == "table" and _G.LibComradeBus or nil
  end

  -- Lookup FX9 daily effective absorption cap for an item (opts.fx9EffDay -> bus price.netExit@1 -> profile).
  local function EffectiveFX9Cap(itemID, liq, opts)
    local baseCap = (liq and liq.absorbCap) or 0
    if baseCap <= 0 then return 0, 0 end
    local horizon = (opts and tonumber(opts.horizonDays)) or 1
    if horizon < 0 then horizon = 0 end
    local fx9Day = nil
    if opts and type(opts.fx9EffDay) == "table" and type(opts.fx9EffDay[itemID]) == "number" then
      fx9Day = math.max(0, opts.fx9EffDay[itemID])
    elseif opts and type(opts.fx9EffDay) == "number" then
      fx9Day = math.max(0, opts.fx9EffDay)
    else
      local bus = GetBus()
      if bus and bus.HasProvider and bus.HasProvider("price.netExit@1") then
        local _, rate = bus.Query("price.netExit@1", "get", itemID)
        if type(rate) == "number" and rate == rate and rate >= 0 then
          fx9Day = rate
        end
      end
    end
    if fx9Day ~= nil then
      local fx9Units = math.floor(fx9Day * horizon + 1e-9)
      return math.min(baseCap, fx9Units), fx9Day
    end
    return baseCap, baseCap / math.max(1, horizon)
  end

  -- Deterministic LCG seeded Monte-Carlo over exact Geometric(p) skill-up draws.
  -- Returns p50Gross, p90Gross, p50Net, p90Net, meanGross, stdGross, p50Crafts, p90Crafts.
  local function ComputeSkillQuantiles(stepDist, learnCost, fixedOffsetNet, nSamples)
    nSamples = math.max(40, math.min(500, math.floor(tonumber(nSamples) or RCSP_DEFAULT_MC_SAMPLES)))
    local baseGross = learnCost or 0
    local baseCrafts = 0
    local stochPts = {}
    for i = 1, #stepDist do
      local pt = stepDist[i]
      if pt.p >= 0.999999 then
        baseGross = baseGross + pt.unitCost
        baseCrafts = baseCrafts + 1
      else
        stochPts[#stochPts + 1] = pt
      end
    end
    if #stochPts == 0 then
      local g = math.floor(baseGross + 0.5)
      local net = math.floor(baseGross - (fixedOffsetNet or 0) + 0.5)
      return g, g, net, net, g, 0, baseCrafts, baseCrafts
    end
    -- Deterministic LCG (Park-Miller / glibc compatible within 53-bit IEEE-754 mantissa)
    local seed = 1337421
    local function NextU()
      seed = (seed * 1664525 + 1013904223) % 4294967296
      local u = (seed + 0.5) / 4294967296
      if u <= 1e-9 then u = 1e-9 elseif u >= 1 - 1e-9 then u = 1 - 1e-9 end
      return u
    end

    local grossArr, netArr, craftArr = {}, {}, {}
    local sumG, sumG2 = 0, 0
    local logFn = math.log
    local floorFn = math.floor
    for s = 1, nSamples do
      local g = baseGross
      local cr = baseCrafts
      local extraVendor = 0
      for j = 1, #stochPts do
        local pt = stochPts[j]
        local log1mp = pt.log1mp
        local k = 1 + floorFn(logFn(NextU()) / log1mp)
        if k < 1 then k = 1 elseif k > 200 then k = 200 end
        g = g + k * pt.unitCost
        cr = cr + k
        if k > 1 and pt.extraSalvage > 0 then
          extraVendor = extraVendor + (k - 1) * pt.extraSalvage
        end
      end
      local net = g - (fixedOffsetNet or 0) - extraVendor
      grossArr[s] = g
      netArr[s] = net
      craftArr[s] = cr
      sumG = sumG + g
      sumG2 = sumG2 + g * g
    end
    table.sort(grossArr)
    table.sort(netArr)
    table.sort(craftArr)
    local idx50 = math.max(1, math.min(nSamples, math.floor(nSamples * 0.50 + 0.5)))
    local idx90 = math.max(1, math.min(nSamples, math.floor(nSamples * 0.90 + 0.5)))
    local meanG = sumG / nSamples
    local varG = math.max(0, (sumG2 / nSamples) - meanG * meanG)
    return math.floor(grossArr[idx50] + 0.5),
      math.floor(grossArr[idx90] + 0.5),
      math.floor(netArr[idx50] + 0.5),
      math.floor(netArr[idx90] + 0.5),
      math.floor(meanG + 0.5),
      math.floor(math.sqrt(varG) + 0.5),
      craftArr[idx50],
      craftArr[idx90]
  end

  local function RunRCSPCore(profIdOrName, sStart, sTarget, opts, sliceState)
    opts = opts or {}
    local line, profName = Solver.ResolveProfession(profIdOrName)
    if not line then return nil, "unknown profession" end
    sStart = math.max(1, math.floor(tonumber(sStart) or 1))
    sTarget = math.min(ns.MAX_SKILL or 300, math.floor(tonumber(sTarget) or 300))
    local cashCap = (opts.cashCap ~= nil) and math.max(0, tonumber(opts.cashCap) or 0) or RCSP_INF

    if sTarget <= sStart then
      return {
        skillLine = line, profession = profName, sStart = sStart, sTarget = sTarget, reached = sStart,
        steps = {}, shopping = {}, subCrafts = {}, essenceFolds = {}, liquidations = {},
        byHub = { vendor = 0, home = 0, neutral = 0, postage = 0 },
        totalGrossMatCost = 0, totalLinearMatCost = 0, totalLearnCost = 0,
        totalLiquidation = 0, totalLiquidationAH = 0, totalLiquidationDE = 0,
        totalLiquidationVendor = 0, totalLiquidationSalvage = 0, totalNetCost = 0,
        totalExpectedCrafts = 0, totalCraftTimeSec = 0,
        cashCap = cashCap, peakOutlay = 0, peakDrawdown = 0,
        immediateVendorRecycle = 0, lockedAHCash = 0,
        cashCapBinding = false, cashCapTruncated = false, lagrangeMu = 0, fx9Capped = true,
        p50Copper = 0, p90Copper = 0, p50NetCopper = 0, p90NetCopper = 0,
        meanCopper = 0, stdCopper = 0, p50Crafts = 0, p90Crafts = 0,
        costSummary = "0c median, 0c P90",
        sliceBudgetMs = sliceState.budgetMs, sliceCount = sliceState.slices, maxSliceMs = sliceState.maxSliceMs,
      }
    end

    local lambdaSec = opts.lambdaSec ~= nil and tonumber(opts.lambdaSec) or 10.0
    local craftSec = tonumber(opts.craftTimeSec) or DEFAULT_CRAFT_SEC
    local minGreenProb = tonumber(opts.minGreenProb) or 0.15
    local candsMap = GatherSkillCandidates(line, sTarget, opts)

    local dagOpts = {
      liveAH = opts.liveAH, prices = opts.prices, homeHouse = opts.homeHouse, neutralHouse = opts.neutralHouse,
      allowNeutral = opts.allowNeutral, slippageAlpha = opts.slippageAlpha, outputImpact = opts.outputImpact,
      exitFactor = opts.exitFactor, hasEnchanter = opts.hasEnchanter, saleCap = opts.saleCap,
      soldPerDay = opts.soldPerDay, soldCertainPerDay = opts.soldCertainPerDay,
      horizonDays = opts.horizonDays, fx9EffDay = opts.fx9EffDay, knownOnly = false,
    }
    local prodsByItem = GetProducers()
    local unitCostMemo = {}
    local function FastUnitCost(itemID, depth, visiting)
      local cached = unitCostMemo[itemID]
      if cached ~= nil then return cached or nil end
      if visiting[itemID] then return nil end
      local buy = Solver.BestBuyCurve(itemID, 1, dagOpts)
      local best = buy and buy.totalCost or nil
      local trans = depth < 4 and ns.ITEM_TRANSFORMS and ns.ITEM_TRANSFORMS[itemID]
      if trans and not visiting[trans.other] then
        local oq = trans.isSmall and 1 or trans.ratio
        local ob = Solver.BestBuyCurve(trans.other, oq, dagOpts)
        if ob then
          local eq = trans.isSmall and (ob.totalCost / trans.ratio) or ob.totalCost
          if not best or eq < best then best = eq end
        end
      end
      if depth < 4 then
        local prods = prodsByItem[itemID]
        if prods then
          visiting[itemID] = true
          for i = 1, #prods do
            local sp = prods[i]
            local sr = ns.Recipes[sp]
            if sr and not (ns.IsCooldownRecipe and ns.IsCooldownRecipe(sp)) then
              local sc, ok = 0, true
              local srg = sr[7]
              for j = 1, #srg, 2 do
                local u = FastUnitCost(srg[j], depth + 1, visiting)
                if not u then ok = false break end
                sc = sc + u * srg[j + 1]
              end
              if ok then
                local uOut = sc / math.max(1, sr[6] or 1)
                if not best or uOut < best then best = uOut end
              end
            end
          end
          visiting[itemID] = nil
        end
      end
      unitCostMemo[itemID] = best or false
      return best
    end

    if ns.BeginPriceMemo then ns.BeginPriceMemo() end
    local cands, liqMemo = {}, {}
    local candCount = 0
    for _, c in pairs(candsMap) do
      candCount = candCount + 1
      if (candCount % 16) == 0 then MaybeYield(sliceState) end
      local r = ns.Recipes[c.spell]
      local reag = r[7]
      local matCost1, ok = 0, true
      local outItem = r[5] or 0
      local visiting = outItem ~= 0 and { [outItem] = true } or {}
      for j = 1, #reag, 2 do
        local u = FastUnitCost(reag[j], 0, visiting)
        if not u then ok = false break end
        matCost1 = matCost1 + u * reag[j + 1]
      end
      if ok then
        local yield = math.max(1, r[6] or 1)
        local liq = liqMemo[outItem]
        if not liq then
          liq = Solver.LiquidationProfile(outItem, dagOpts)
          local fx9Units, fx9Day = EffectiveFX9Cap(outItem, liq, opts)
          liq.fx9Cap = fx9Units
          liq.fx9EffDay = fx9Day
          liq.absorbCap = fx9Units
          liqMemo[outItem] = liq
        end
        local ahRecov = math.max(liq.ahNet, liq.deNet, liq.vendorSell) * yield
        local deRecov = math.max(liq.deNet, liq.vendorSell) * yield
        local vendRecov = (liq.vendorSell or 0) * yield
        local window = math.max(5, (r[2] or c.req + 20) - c.req)
        local amortLearn = c.learn and (c.learnCost / window) or 0
        cands[#cands + 1] = {
          spell = c.spell, req = c.req, yellow = r[2], gray = r[3],
          delta = math.max(1, r[4] or 1), item = outItem, yield = yield,
          learn = c.learn, learnCost = c.learnCost, amortLearn = amortLearn,
          matCost1 = matCost1, vendRecov = vendRecov, liq = liq,
          unitSinkAH = matCost1 - ahRecov,
          unitSinkDE = matCost1 - deRecov,
          unitSinkSalv = matCost1 - vendRecov,
          unitWorkAH = matCost1,
          unitWorkVend = math.max(0, matCost1 - vendRecov),
          ahShare = liq.absorbCap > 0 and 1.0 or 0.0,
          deShare = liq.deAbsorbCap > 0 and 1.0 or 0.0,
        }
      end
    end
    table.sort(cands, function(a, b) return a.spell < b.spell end)

    local atSkill = {}
    for s = sStart, sTarget - 1 do atSkill[s] = {} end
    for i = 1, #cands do
      local c = cands[i]
      local lo = math.max(sStart, c.req)
      local hi = math.min(sTarget - 1, c.gray - 1)
      for s = lo, hi do
        local list = atSkill[s]
        list[#list + 1] = c
      end
    end

    -- Evaluate a policy generated for (mu, forceVendorRecycle) with exact forward rollout,
    -- FX9-capped liquidation, working-capital peak tracking, and optional cash-cap truncation.
    local function SolvePolicy(goal, mu, forceVendorRecycle)
      local V, policy = {}, {}
      for k = sStart, sTarget do V[k], policy[k] = RCSP_INF, nil end
      V[goal] = 0
      for s = goal - 1, sStart, -1 do
        if ((goal - s) % 20) == 0 then MaybeYield(sliceState) end
        local bestVal, bestCand = RCSP_INF, nil
        local list = atSkill[s]
        for i = 1, #list do
          local c = list[i]
          local p
          if s < c.yellow then
            p = 1.0
          else
            local rawP = (c.gray - s) / math.max(1, c.gray - c.yellow)
            p = rawP < 0.05 and 0.05 or (rawP > 0.99 and 0.99 or rawP)
          end
          if p >= minGreenProb then
            local nextS = math.min(goal, s + c.delta)
            local vNext = V[nextS]
            if vNext and vNext < RCSP_INF then
              local expCrafts = 1.0 / p
              local ahSh = forceVendorRecycle and 0.0 or c.ahShare
              local deSh = forceVendorRecycle and 0.0 or ((1.0 - ahSh) * (c.deShare or 0))
              local vendSh = math.max(0.0, 1.0 - ahSh - deSh)
              local unitSink = ahSh * c.unitSinkAH + deSh * c.unitSinkDE + vendSh * c.unitSinkSalv
              local stepSink = unitSink < 0
                and (math.min(1.0, expCrafts) * unitSink + math.max(0.0, expCrafts - 1.0) * math.max(1.0, c.unitSinkSalv))
                or (expCrafts * unitSink)
              local unitWork = ahSh * c.unitWorkAH + deSh * c.unitWorkAH + vendSh * c.unitWorkVend
              local stepWork = expCrafts * unitWork + c.amortLearn
              local candVal = stepSink + expCrafts * (lambdaSec * craftSec) + c.amortLearn + mu * stepWork + vNext
              if candVal < bestVal then
                bestVal, bestCand = candVal, c
              end
            end
          end
        end
        V[s], policy[s] = bestVal, bestCand
      end
      if V[sStart] >= RCSP_INF then return nil end
      return policy, V[sStart]
    end

    local function RolloutAndMeasure(policy, goal, forceVendorRecycle, enforceCap)
      local steps, stepDist = {}, {}
      local learnedSet = {}
      local totalLearnCost, totalExpectedCrafts = 0, 0
      local producedPool, producedGross = {}, {}
      local rawMap, subCraftAgg, foldAgg = {}, {}, {}
      local cumSpend, cumImmVendor, peakOutlay = 0, 0, 0
      local ahUsedByItem = {}
      local curS = sStart
      local truncated = false
      local remGlobalDE = (opts.globalDECap ~= nil) and math.max(0, tonumber(opts.globalDECap) or 0) or DEFAULT_GLOBAL_DE_BUDGET
      local stockAvail = {}
      if type(opts.stock) == "table" then
        for id, q in pairs(opts.stock) do stockAvail[id] = q end
      end

      -- Walk point-by-point so we can both enforce cashCap cleanly and record exact p(s) per point!
      local ptRecords = {}
      while curS < goal do
        local c = policy[curS]
        if not c then break end
        local p = Solver.SkillUpProb(c.spell, curS, c.req)
        if p <= 0 then break end
        local crafts = 1.0 / p
        local nextS = math.min(goal, curS + c.delta)
        ptRecords[#ptRecords + 1] = {
          s = curS, nextS = nextS, cand = c, p = p, crafts = crafts,
        }
        curS = nextS
      end

      -- Compress consecutive points of the same spell into steps, respecting cashCap if enforceCap=true.
      local grouped = {}
      for i = 1, #ptRecords do
        local pt = ptRecords[i]
        local last = grouped[#grouped]
        if last and last.cand.spell == pt.cand.spell and last.to == pt.s then
          last.to = pt.nextS
          last.crafts = last.crafts + pt.crafts
          last.points = last.points + (pt.nextS - pt.s)
          last.probSum = last.probSum + pt.p
          last.probN = last.probN + 1
          last.pts[#last.pts + 1] = pt
        else
          grouped[#grouped + 1] = {
            cand = pt.cand, from = pt.s, to = pt.nextS, crafts = pt.crafts,
            points = pt.nextS - pt.s, probSum = pt.p, probN = 1, pts = { pt },
          }
        end
      end

      -- Pre-scan which produced items are consumed by a LATER step (so we don't vendor-recycle them).
      local neededLater = {}
      for i = 1, #grouped do
        local g = grouped[i]
        local r = ns.Recipes[g.cand.spell]
        local nC = math.ceil(g.crafts - 1e-9)
        local reag = r and r[7] or {}
        for j = 1, #reag, 2 do
          neededLater[reag[j]] = (neededLater[reag[j]] or 0) + reag[j + 1] * nC
        end
      end

      local reachedS = sStart
      for i = 1, #grouped do
        if (i % 8) == 0 then MaybeYield(sliceState) end
        local g = grouped[i]
        local c = g.cand
        local nCrafts = math.ceil(g.crafts - 1e-9)
        local isNewLearn = c.learn and not learnedSet[c.spell]
        local lc = isNewLearn and c.learnCost or 0

        -- Compute incremental mat outlay for this step (accounting for recycled pool & initial stock).
        local r = ns.Recipes[c.spell]
        local reag = r[7]
        local stepRaw, stepSubs, stepFolds = {}, {}, {}
        local stepUsedPool = 0
        local tmpPool, tmpStock = {}, {}
        for j = 1, #reag, 2 do
          local rItem, rNeed = reag[j], reag[j + 1] * nCrafts
          local availP = (tmpPool[rItem] ~= nil and tmpPool[rItem]) or (producedPool[rItem] or 0)
          if availP > 0 then
            local take = availP < rNeed and availP or rNeed
            tmpPool[rItem] = availP - take
            rNeed = rNeed - take
            stepUsedPool = stepUsedPool + take
          end
          if rNeed > 0 then
            local availS = (tmpStock[rItem] ~= nil and tmpStock[rItem]) or (stockAvail[rItem] or 0)
            if availS > 0 then
              local takeS = availS < rNeed and availS or rNeed
              tmpStock[rItem] = availS - takeS
              rNeed = rNeed - takeS
            end
          end
          if rNeed > 0 then
            local node = ResolveItemDAG(rItem, rNeed, dagOpts, 0, { [c.item] = true })
            if node then
              CollectDAGLeaves(node, stepRaw, stepSubs, stepFolds)
            else
              stepRaw[rItem] = (stepRaw[rItem] or 0) + rNeed
            end
          end
        end

        local stepMatCost = 0
        for itemID, q in pairs(stepRaw) do
          local curve = Solver.BestBuyCurve(itemID, math.ceil(q - 1e-9), opts)
          stepMatCost = stepMatCost + (curve and curve.totalCost or (FastUnitCost(itemID, 0, {}) or 0) * q)
        end

        -- Immediate vendor recycling for outputs NOT needed by later steps & NOT held for AH/DE.
        local prodQty = nCrafts * c.yield
        local keepForLater = (c.item ~= 0) and math.min(prodQty, neededLater[c.item] or 0) or 0
        local excessOut = math.max(0, prodQty - keepForLater)
        local liq = c.liq
        local fx9Cap = liq.fx9Cap or liq.absorbCap or 0
        local prevAH = ahUsedByItem[c.item] or 0
        local ahAlloc = 0
        if not forceVendorRecycle and c.item ~= 0 and (liq.ahNet or 0) > (liq.vendorSell or 0) and fx9Cap > prevAH then
          ahAlloc = math.min(excessOut, fx9Cap - prevAH)
        end
        local remAfterAH = excessOut - ahAlloc
        local deAlloc = 0
        if not forceVendorRecycle and c.item ~= 0 and (liq.deNet or 0) > (liq.vendorSell or 0) and (liq.deAbsorbCap or 0) > 0 and remGlobalDE > 0 then
          deAlloc = math.min(remAfterAH, math.min(liq.deAbsorbCap, remGlobalDE))
        end
        local vendAlloc = math.max(0, remAfterAH - deAlloc)
        local stepImmVend = vendAlloc * (liq.vendorSell or 0)

        -- Peak working-capital drawdown during this step:
        -- If vendor-recycling unit-by-unit, max working capital is cumSpend - cumImmVendor + stepLearn + single-craft outlay + net step drift.
        local curOutlayBefore = cumSpend - cumImmVendor
        local unitGross = nCrafts > 0 and (stepMatCost / nCrafts) or 0
        local stepEndOutlay = curOutlayBefore + lc + stepMatCost - stepImmVend
        -- During a vendor-recycled step, at least 1 craft's mats are purchased before vendoring that craft;
        -- for non-vendor-recycled steps, all step mats are laid out.
        local stepPeak = vendAlloc > 0
          and math.max(curOutlayBefore + lc + unitGross, stepEndOutlay)
          or stepEndOutlay

        if enforceCap and stepPeak > cashCap + 1e-6 then
          -- Try partial crafts within this step to advance as far as cashCap allows.
          local remBudget = cashCap - curOutlayBefore - lc
          local perCraftNetWork = nCrafts > 0 and ((stepMatCost - stepImmVend) / nCrafts) or 0
          if remBudget >= unitGross and unitGross > 0 and #g.pts > 1 then
            local fitCrafts = perCraftNetWork <= 0 and nCrafts
              or math.max(0, math.floor((remBudget - unitGross) / math.max(1, perCraftNetWork)) + 1)
            local accCrafts, fitPts = 0, {}
            for pi = 1, #g.pts do
              if accCrafts + g.pts[pi].crafts <= fitCrafts + 1e-6 then
                accCrafts = accCrafts + g.pts[pi].crafts
                fitPts[#fitPts + 1] = g.pts[pi]
              else
                break
              end
            end
            if #fitPts > 0 then
              local frac = math.ceil(accCrafts - 1e-9) / nCrafts
              nCrafts = math.ceil(accCrafts - 1e-9)
              stepMatCost = stepMatCost * frac
              stepImmVend = stepImmVend * frac
              prodQty = nCrafts * c.yield
              stepEndOutlay = curOutlayBefore + lc + stepMatCost - stepImmVend
              stepPeak = math.min(cashCap, math.max(curOutlayBefore + lc + unitGross, stepEndOutlay))
              g.to = fitPts[#fitPts].nextS
              g.points = g.to - g.from
              g.crafts = accCrafts
              g.pts = fitPts
              for itemID, q in pairs(stepRaw) do stepRaw[itemID] = q * frac end
              truncated = true
            else
              truncated = true
              break
            end
          else
            truncated = true
            break
          end
        end

        -- Commit this step!
        for k, v in pairs(tmpPool) do producedPool[k] = v end
        for k, v in pairs(tmpStock) do stockAvail[k] = v end
        if isNewLearn then
          learnedSet[c.spell] = true
          totalLearnCost = totalLearnCost + lc
        end
        for itemID, q in pairs(stepRaw) do rawMap[itemID] = (rawMap[itemID] or 0) + q end
        for k = 1, #stepSubs do
          local sb = stepSubs[k]
          local agg = subCraftAgg[sb.spell]
          if not agg then
            agg = { spell = sb.spell, item = sb.item, crafts = 0, outputQty = 0 }
            subCraftAgg[sb.spell] = agg
          end
          agg.crafts = agg.crafts + sb.crafts
          agg.outputQty = agg.outputQty + sb.outputQty
        end
        for k = 1, #stepFolds do foldAgg[#foldAgg + 1] = stepFolds[k] end

        if c.item ~= 0 then
          producedPool[c.item] = (producedPool[c.item] or 0) + keepForLater
          producedGross[c.item] = (producedGross[c.item] or 0) + prodQty
          ahUsedByItem[c.item] = prevAH + ahAlloc
        end
        remGlobalDE = math.max(0, remGlobalDE - deAlloc)

        cumSpend = cumSpend + lc + stepMatCost
        cumImmVendor = cumImmVendor + stepImmVend
        if stepPeak > peakOutlay then peakOutlay = stepPeak end
        totalExpectedCrafts = totalExpectedCrafts + g.crafts
        reachedS = g.to

        local stepUnitCost = nCrafts > 0 and (stepMatCost / nCrafts) or c.matCost1
        local extraSalv = (liq.vendorSell or 0) * c.yield
        for pi = 1, #g.pts do
          local pt = g.pts[pi]
          local pp = pt.p
          stepDist[#stepDist + 1] = {
            p = pp,
            log1mp = pp < 0.999999 and math.log(math.max(1e-9, 1 - pp)) or -1e9,
            unitCost = stepUnitCost,
            extraSalvage = extraSalv,
          }
        end

        steps[#steps + 1] = {
          spell = c.spell, from = g.from, to = g.to, crafts = nCrafts, craftsExact = g.crafts,
          points = g.points, avgProb = g.probSum / math.max(1, g.probN),
          learn = isNewLearn, learnCost = lc, product = c.item, yield = c.yield,
          productQty = prodQty, recycledInputs = stepUsedPool, matCostEst = stepMatCost,
          immediateVendorSell = stepImmVend, ahUnits = ahAlloc, deUnits = deAlloc, vendorUnits = vendAlloc,
          stepOutlayPeak = stepPeak,
        }
        if truncated then break end
      end

      -- Consolidated multi-hub shopping manifest.
      local shopping, totalGrossMatCost, totalLinearMatCost, byHub = BuildShoppingManifest(rawMap, opts)
      shopping = shopping or {}
      totalGrossMatCost = totalGrossMatCost or 0
      totalLinearMatCost = totalLinearMatCost or 0
      byHub = byHub or { vendor = 0, home = 0, neutral = 0, postage = 0 }

      -- Aggregate exact FX9-capped liquidation across steps + unconsumed pool.
      local totalLiq, totalLiqAH, totalLiqDE, totalLiqVendor = 0, 0, 0, 0
      local byItemAgg = {}
      for i = 1, #steps do
        local st = steps[i]
        if st.product ~= 0 then
          local a = byItemAgg[st.product]
          if not a then
            a = { item = st.product, ah = 0, de = 0, vend = 0 }
            byItemAgg[st.product] = a
          end
          a.ah = a.ah + st.ahUnits
          a.de = a.de + st.deUnits
          a.vend = a.vend + st.vendorUnits
        end
      end
      for itemID, leftover in pairs(producedPool) do
        if leftover > 0 then
          local a = byItemAgg[itemID]
          if not a then
            a = { item = itemID, ah = 0, de = 0, vend = 0 }
            byItemAgg[itemID] = a
          end
          a.vend = a.vend + leftover
          local prof = liqMemo[itemID] or Solver.LiquidationProfile(itemID, dagOpts)
          cumImmVendor = cumImmVendor + leftover * (prof.vendorSell or 0)
        end
      end

      local liquidations = {}
      for itemID, a in pairs(byItemAgg) do
        local prof = liqMemo[itemID] or Solver.LiquidationProfile(itemID, dagOpts)
        local fx9Cap = prof.fx9Cap or prof.absorbCap or 0
        local qAH = math.min(a.ah, fx9Cap)
        local overflowAH = a.ah - qAH
        local qDE = a.de
        local qVend = a.vend + overflowAH
        local rAH = qAH * (prof.ahNet or 0)
        local rDE = qDE * (prof.deNet or prof.vendorSell or 0)
        local rVend = qVend * (prof.vendorSell or 0)
        local rev = rAH + rDE + rVend
        totalLiq = totalLiq + rev
        totalLiqAH = totalLiqAH + rAH
        totalLiqDE = totalLiqDE + rDE
        totalLiqVendor = totalLiqVendor + rVend
        liquidations[#liquidations + 1] = {
          item = itemID, qty = qAH + qDE + qVend, produced = producedGross[itemID] or (qAH + qDE + qVend),
          totalRev = rev, revAH = rAH, revDE = rDE, revVendor = rVend, revSalvage = rDE + rVend,
          absorbCap = fx9Cap, fx9Cap = fx9Cap, fx9EffDay = prof.fx9EffDay or fx9Cap,
          ahUnits = qAH, deUnits = qDE, vendorUnits = qVend,
        }
      end
      table.sort(liquidations, function(a, b) return a.totalRev > b.totalRev end)

      local subCrafts = {}
      for _, agg in pairs(subCraftAgg) do subCrafts[#subCrafts + 1] = agg end
      table.sort(subCrafts, function(a, b) return a.crafts > b.crafts or (a.crafts == b.crafts and a.spell < b.spell) end)

      local totalNetCost = totalGrossMatCost + totalLearnCost - totalLiq
      local finalOutlay = math.max(0, totalGrossMatCost + totalLearnCost - totalLiqVendor)
      if not enforceCap then
        peakOutlay = math.max(peakOutlay, finalOutlay)
      else
        peakOutlay = math.min(cashCap, math.max(0, peakOutlay))
      end

      local p50G, p90G, p50N, p90N, meanG, stdG, p50C, p90C =
        ComputeSkillQuantiles(stepDist, totalLearnCost, totalLiq, opts.mcSamples)

      return {
        skillLine = line, profession = profName, sStart = sStart, sTarget = sTarget, reached = reachedS,
        steps = steps, shopping = shopping, byHub = byHub, subCrafts = subCrafts,
        essenceFolds = foldAgg, liquidations = liquidations,
        totalGrossMatCost = totalGrossMatCost, totalLinearMatCost = totalLinearMatCost,
        totalLearnCost = totalLearnCost,
        totalLiquidation = totalLiq, totalLiquidationAH = totalLiqAH,
        totalLiquidationDE = totalLiqDE, totalLiquidationVendor = totalLiqVendor,
        totalLiquidationSalvage = totalLiqDE + totalLiqVendor,
        totalNetCost = totalNetCost,
        totalExpectedCrafts = totalExpectedCrafts,
        totalCraftTimeSec = totalExpectedCrafts * craftSec,
        cashCap = cashCap,
        peakOutlay = math.floor(peakOutlay + 0.5),
        peakDrawdown = math.floor(peakOutlay + 0.5),
        immediateVendorRecycle = math.floor(totalLiqVendor + 0.5),
        lockedAHCash = math.floor(totalLiqAH + 0.5),
        cashCapBinding = false,
        cashCapTruncated = truncated,
        lagrangeMu = 0,
        fx9Capped = true,
        p50Copper = p50G, p90Copper = p90G,
        p50NetCopper = p50N, p90NetCopper = p90N,
        meanCopper = meanG, stdCopper = stdG,
        p50Crafts = p50C, p90Crafts = p90C,
        costSummary = (ns.Money and (ns.Money(p50G) .. " median, " .. ns.Money(p90G) .. " P90"))
          or (tostring(p50G) .. "c median, " .. tostring(p90G) .. "c P90"),
      }
    end

    -- Find highest reachable target <= sTarget.
    local effTarget = sTarget
    local basePolicy = SolvePolicy(effTarget, 0, false)
    if not basePolicy then
      for g = sTarget - 1, sStart + 1, -1 do
        basePolicy = SolvePolicy(g, 0, false)
        if basePolicy then effTarget = g break end
      end
    end
    if not basePolicy then
      if ns.EndPriceMemo then ns.EndPriceMemo() end
      return nil, "no feasible skill path"
    end

    -- 2-pass absorption update for basePolicy so ahShare reflects FX9-capped volume.
    do
      local plannedOut = {}
      local s = sStart
      while s < effTarget do
        local c = basePolicy[s]
        if not c then break end
        local p = Solver.SkillUpProb(c.spell, s, c.req)
        if p <= 0 then break end
        if c.item ~= 0 then
          plannedOut[c.item] = (plannedOut[c.item] or 0) + (1.0 / p) * c.yield
        end
        s = math.min(effTarget, s + c.delta)
      end
      for i = 1, #cands do
        local c = cands[i]
        local qTot = plannedOut[c.item] or 0
        local capAH = c.liq.fx9Cap or c.liq.absorbCap or 0
        local capDE = c.liq.deAbsorbCap or 0
        if qTot <= 0 then
          c.ahShare = capAH > 0 and 1.0 or 0.0
          c.deShare = capDE > 0 and 1.0 or 0.0
        else
          c.ahShare = math.min(1.0, capAH / qTot)
          local remQ = math.max(0.0, qTot - capAH)
          c.deShare = remQ > 0 and math.min(1.0, capDE / remQ) or 0.0
        end
      end
      basePolicy = SolvePolicy(effTarget, 0, false) or basePolicy
    end

    local bestRes = RolloutAndMeasure(basePolicy, effTarget, false, false)
    if bestRes.peakOutlay <= cashCap then
      bestRes.cashCapBinding = false
      bestRes.lagrangeMu = 0
    else
      -- Working-capital constraint is binding: search Lagrangian multiplier mu + vendor-recycle mode!
      local feasible = nil
      local function Consider(pol, muVal, forceVend)
        if not pol then return end
        local r = RolloutAndMeasure(pol, effTarget, forceVend, false)
        r.lagrangeMu = muVal
        r.cashCapBinding = true
        if r.peakOutlay <= cashCap then
          if not feasible or r.reached > feasible.reached
            or (r.reached == feasible.reached and r.totalNetCost < feasible.totalNetCost) then
            feasible = r
          end
        end
      end

      -- Try immediate vendor-recycling at mu=0 first, then ascending Lagrangian penalties.
      local muGrid = { 0, 0.25, 1.0, 4.0, 16.0, 64.0 }
      for mi = 1, #muGrid do
        local muVal = muGrid[mi]
        if muVal > 0 then
          Consider(SolvePolicy(effTarget, muVal, false), muVal, false)
        end
        Consider(SolvePolicy(effTarget, muVal, true), muVal, true)
        MaybeYield(sliceState)
        if feasible and muVal >= 1.0 then break end
      end

      if feasible then
        bestRes = feasible
      else
        -- Even minimum-working-capital full path exceeds cashCap: enforce strict cap truncation.
        local minWorkPol = SolvePolicy(effTarget, 100.0, true) or basePolicy
        bestRes = RolloutAndMeasure(minWorkPol, effTarget, true, true)
        bestRes.cashCapBinding = true
        bestRes.lagrangeMu = 100.0
      end
    end

    if ns.EndPriceMemo then ns.EndPriceMemo() end
    local totalMs = math.max(0, NowMs() - sliceState.startTotal)
    if (NowMs() - sliceState.sliceStart) > sliceState.maxSliceMs then
      sliceState.maxSliceMs = NowMs() - sliceState.sliceStart
    end
    bestRes.sliceBudgetMs = sliceState.budgetMs
    bestRes.sliceCount = math.max(1, sliceState.slices)
    bestRes.maxSliceMs = sliceState.maxSliceMs
    bestRes.elapsedMs = totalMs
    return bestRes
  end

  function Solver.SolveSkillPathRCSP(profIdOrName, sStart, sTarget, opts)
    opts = opts or {}
    local budgetMs = math.max(0.2, tonumber(opts.sliceBudgetMs) or RCSP_DEFAULT_BUDGET_MS)
    if opts.async == true then
      return Solver.SolveSkillPathRCSPAsync(profIdOrName, sStart, sTarget, opts, opts.onComplete)
    end
    local now = NowMs()
    local sliceState = {
      budgetMs = budgetMs,
      canYield = (coroutine.running() ~= nil),
      slices = 1,
      sliceStart = now,
      startTotal = now,
      maxSliceMs = 0,
    }
    return RunRCSPCore(profIdOrName, sStart, sTarget, opts, sliceState)
  end

  function Solver.SolveSkillPathRCSPAsync(profIdOrName, sStart, sTarget, opts, onComplete)
    opts = opts or {}
    local cb = type(onComplete) == "function" and onComplete or opts.onComplete
    local budgetMs = math.max(0.2, tonumber(opts.sliceBudgetMs) or RCSP_DEFAULT_BUDGET_MS)
    local taskName = "rcsp:" .. tostring(profIdOrName) .. ":" .. tostring(sStart) .. ":" .. tostring(sTarget)
    local bus = GetBus()
    local co = coroutine.create(function()
      local now = NowMs()
      local sliceState = {
        budgetMs = budgetMs,
        canYield = true,
        slices = 1,
        sliceStart = now,
        startTotal = now,
        maxSliceMs = 0,
      }
      local res, err = RunRCSPCore(profIdOrName, sStart, sTarget, opts, sliceState)
      if type(cb) == "function" then pcall(cb, res, err) end
    end)
    if bus and type(bus.RunSliced) == "function" then
      bus:RunSliced(taskName, co, budgetMs)
      return true, taskName
    end
    -- Headless fallback if LibComradeBus is absent: step coroutine synchronously.
    while coroutine.status(co) ~= "dead" do
      local ok, err = coroutine.resume(co)
      if not ok then return false, err end
    end
    return true, taskName
  end
end

-- Component 3: Cooldown Bond Valuation & Portfolio ----------------------------------------

local function EvalSaltShakerCooldown(cdLen, opts)
  -- Salt Shaker (itemID 15846, spell 19566, 71.0h = 255,600s):
  -- 1x Deeprock Salt (8150) -> 1x Refined Deeprock Salt (15409)
  -- Combined with Leatherworking spell 19047 (+1x Rugged Hide 8171) -> 2x Cured Rugged Hide (15407)!
  local saltBuy = Solver.BestBuyCurve(8150, 1, opts)
  if not saltBuy then return nil end
  local hideBuy = Solver.BestBuyCurve(8171, 1, opts)
  local exitOpts = {}
  for k, v in pairs(opts or {}) do exitOpts[k] = v end
  if exitOpts.allowNeutralExit == nil then exitOpts.allowNeutralExit = true end

  local rawRev = Solver.EvalOutputRevenue(15409, 1, exitOpts)
  local rawNet = rawRev - saltBuy.totalCost

  local curedRev, curedNet = 0, -1e18
  local cureR = ns.Recipes and ns.Recipes[19047]
  local cureYield = (cureR and cureR[6]) or 2
  if hideBuy then
    curedRev = Solver.EvalOutputRevenue(15407, cureYield, exitOpts)
    curedNet = curedRev - (saltBuy.totalCost + hideBuy.totalCost)
  end

  local useCured = hideBuy ~= nil and curedNet >= rawNet and curedRev > 0
  local bestNet = useCured and curedNet or rawNet
  local bestRev = useCured and curedRev or rawRev
  local bestCost = useCured and (saltBuy.totalCost + hideBuy.totalCost) or saltBuy.totalCost
  local outItem = useCured and 15407 or 15409
  local shop = { saltBuy }
  if useCured and hideBuy then shop[2] = hideBuy end
  local castsPerDay = 86400 / cdLen
  local couponPerDay = bestNet * castsPerDay
  return {
    spell = 19566,
    itemCooldown = 15846,
    cureSpell = useCured and 19047 or nil,
    name = useCured and "Salt Shaker -> 2x Cured Rugged Hide" or "Salt Shaker (Refined Deeprock Salt)",
    skillLine = 165,
    outputItem = outItem,
    outputQty = useCured and cureYield or 1,
    cdSec = cdLen,
    cdHours = cdLen / 3600,
    castsPerDay = castsPerDay,
    matCost = bestCost,
    grossRevenue = bestRev,
    netPerCast = bestNet,
    rawSaltNet = rawNet,
    curedHideNet = curedNet > -1e17 and curedNet or nil,
    couponPerDay = couponPerDay,
    annualizedCopper = couponPerDay * 365,
    shopping = shop,
  }
end

function Solver.EvaluateCooldownSpell(spellID, opts)
  if spellID == 15846 then spellID = 19566 end
  local meta = COOLDOWN_META[spellID]
  local cdLen = (ComradeCraftDB and ComradeCraftDB.cooldownLength and ComradeCraftDB.cooldownLength[spellID])
    or (ns.RecipeCooldowns and ns.RecipeCooldowns[spellID])
    or (meta and meta.defaultLen)
  if not (cdLen and cdLen > 0) then return nil end

  if spellID == 19566 then
    return EvalSaltShakerCooldown(cdLen, opts)
  end

  local r = ns.Recipes and ns.Recipes[spellID]
  if not r then return nil end
  local batch = Solver.SolveRecursiveBatch(spellID, 1, opts)
  if not batch then return nil end
  local castsPerDay = 86400 / cdLen
  local couponPerDay = batch.netProfit * castsPerDay
  return {
    spell = spellID,
    name = (meta and meta.label) or (ns.SpellName and ns.SpellName(spellID)) or ("spell:" .. tostring(spellID)),
    skillLine = r[1],
    outputItem = batch.outputItem,
    cdSec = cdLen,
    cdHours = cdLen / 3600,
    castsPerDay = castsPerDay,
    matCost = batch.totalCost,
    grossRevenue = batch.grossRevenue,
    netPerCast = batch.netProfit,
    couponPerDay = couponPerDay,
    annualizedCopper = couponPerDay * 365,
    shopping = batch.shopping,
  }
end

-- Collects all tracked alt cooldowns from both ComradeCraftDB.chars[*].cooldowns and ComradeCraftDB.cooldowns.
function Solver.CollectTrackedCooldowns()
  local merged, hasCharCD = {}, {}
  local function Put(charKey, spell, readyAt)
    if type(spell) ~= "number" or type(readyAt) ~= "number" then return end
    local icd = ns.ITEM_COOLDOWNS and ns.ITEM_COOLDOWNS[spell]
    if icd then spell = icd.spell end
    local k = tostring(charKey) .. "|" .. tostring(spell)
    local prev = merged[k]
    if not prev or readyAt > prev.readyAt then
      merged[k] = { charKey = charKey, spell = spell, readyAt = readyAt }
    end
  end
  if ComradeCraftDB then
    for key, c in pairs(ComradeCraftDB.chars or {}) do
      if type(c) == "table" and type(c.cooldowns) == "table" then
        hasCharCD[key] = true
        for spell, readyAt in pairs(c.cooldowns) do Put(key, spell, readyAt) end
      end
    end
    if type(ComradeCraftDB.cooldowns) == "table" then
      for k, v in pairs(ComradeCraftDB.cooldowns) do
        if type(v) == "table" then
          if type(v.readyAt) == "number" and (type(v.spell) == "number" or type(v.item) == "number") then
            local ck = v.char or tostring(k)
            if not hasCharCD[ck] then Put(ck, v.spell or v.item, v.readyAt) end
          elseif not hasCharCD[k] then
            for spell, readyAt in pairs(v) do Put(tostring(k), spell, readyAt) end
          end
        end
      end
    end
  end
  local out = {}
  for _, e in pairs(merged) do out[#out + 1] = e end
  table.sort(out, function(a, b)
    if a.readyAt ~= b.readyAt then return a.readyAt < b.readyAt end
    if a.charKey ~= b.charKey then return a.charKey < b.charKey end
    return a.spell < b.spell
  end)
  return out
end

function Solver.EvaluateCooldownPortfolio(opts)
  opts = opts or {}
  local nowS = opts.now or (GetServerTime and GetServerTime()) or time()
  local bonds = {}
  local bondBySpell = {}

  for i = 1, #CANONICAL_COOLDOWNS do
    local cd = CANONICAL_COOLDOWNS[i]
    local val = Solver.EvaluateCooldownSpell(cd.spell, opts)
    if val then
      bonds[#bonds + 1] = val
      bondBySpell[cd.spell] = val
    end
  end
  table.sort(bonds, function(a, b) return a.couponPerDay > b.couponPerDay end)

  local tracked = Solver.CollectTrackedCooldowns()
  local active = {}
  local totalDailyCoupon, readyValueCopper = 0, 0
  local readyCount, soon2hCount = 0, 0
  for i = 1, #tracked do
    local tr = tracked[i]
    local val = bondBySpell[tr.spell] or Solver.EvaluateCooldownSpell(tr.spell, opts)
    if val then bondBySpell[tr.spell] = val end
    local rem = tr.readyAt - nowS
    local status = rem <= 0 and "READY" or (rem <= SOON_WINDOW_SEC and "SOON_2H" or "COOLING")
    local netCast = val and val.netPerCast or 0
    local daily = val and val.couponPerDay or 0
    if daily > 0 then totalDailyCoupon = totalDailyCoupon + daily end
    if status == "READY" then
      readyCount = readyCount + 1
      if netCast > 0 then readyValueCopper = readyValueCopper + netCast end
    elseif status == "SOON_2H" then
      soon2hCount = soon2hCount + 1
    end
    active[#active + 1] = {
      charKey = tr.charKey,
      spell = tr.spell,
      name = (val and val.name) or (ns.SpellName and ns.SpellName(tr.spell)) or ("spell:" .. tostring(tr.spell)),
      readyAt = tr.readyAt,
      remainingSec = math.max(0, rem),
      status = status,
      netPerCast = netCast,
      couponPerDay = daily,
    }
  end

  -- Compute Simple Payback (gold only, no time) AND Time-Adjusted Payback (@ lambda g/h):
  -- Mooncloth target = 231 (verified learned at 231 on WoW Forever 1.60.1), LW Salt->Hide = 250, Arcanite = 275.
  local altPaybacks = {}
  local targets = opts.altTargets or {
    { spell = 18560, line = 197, target = 231, label = "Mooncloth" },
    { spell = 19566, line = 165, target = 250, toolItem = 15846, label = "Salt Shaker -> 2x Cured Rugged Hide" },
    { spell = 17187, line = 171, target = 275, label = "Transmute: Arcanite" },
  }
  if not opts.skipAltPayback then
    local lambdaGph = (opts.lambdaGoldPerHr ~= nil) and tonumber(opts.lambdaGoldPerHr) or DEFAULT_LAMBDA_GOLD_PER_HR
    local swapHrs = (opts.profSwapHours ~= nil) and tonumber(opts.profSwapHours) or DEFAULT_PROF_SWAP_HOURS
    local activeHrs = (opts.levelingHours ~= nil) and math.max(0, tonumber(opts.levelingHours) or 0) or 0
    local pOpts = {}
    for k, v in pairs(opts) do pOpts[k] = v end
    pOpts.skipCooldownUnlock = true
    for i = 1, #targets do
      local t = targets[i]
      local val = bondBySpell[t.spell] or Solver.EvaluateCooldownSpell(t.spell, opts)
      if val and val.couponPerDay > 0 then
        local path = Solver.SolveSkillPath(t.line, 1, t.target, pOpts)
        if path and path.reached >= t.target then
          local patCost = t.spell ~= 19566 and RecipeLearnCostSolver(t.spell, opts) or 0
          local toolBuy = t.toolItem and Solver.BestBuyCurve(t.toolItem, 1, opts) or nil
          local toolCost = (toolBuy and toolBuy.totalCost) or (t.toolItem and 35000) or 0
          local goldOnlySetup = math.max(0, path.totalNetCost) + patCost + toolCost
          local swapTimeSetup = goldOnlySetup + math.max(0, swapHrs) * lambdaGph * 10000
          local totalFreshHrs = (opts.freshAltHours ~= nil) and tonumber(opts.freshAltHours)
            or ((t.target <= 225 and DEFAULT_FRESH_ALT_HOURS_20 or DEFAULT_FRESH_ALT_HOURS_35) + swapHrs)
          local freshTimeCost = math.max(0, totalFreshHrs) * lambdaGph * 10000
          local freshSetup = goldOnlySetup + freshTimeCost
          local activeTotalHrs = activeHrs > 0 and (activeHrs + math.max(0, swapHrs)) or 0
          local activeSetup = goldOnlySetup + activeTotalHrs * lambdaGph * 10000
          local freshDays = freshSetup / val.couponPerDay
          altPaybacks[#altPaybacks + 1] = {
            spell = t.spell,
            label = t.label,
            skillLine = t.line,
            targetSkill = t.target,
            levelingGrossCost = path.totalGrossMatCost,
            levelingLiquidation = path.totalLiquidation,
            levelingLiquidationAH = path.totalLiquidationAH,
            levelingLiquidationDE = path.totalLiquidationDE,
            levelingLiquidationVendor = path.totalLiquidationVendor,
            levelingNetCost = path.totalNetCost,
            patternCost = patCost,
            toolCost = toolCost,
            goldOnlySetupCost = goldOnlySetup,
            profSwapSetupCost = goldOnlySetup,
            profSwapHours = swapHrs,
            profSwapTimeAdjustedSetupCost = swapTimeSetup,
            freshAltHours = totalFreshHrs,
            lambdaGoldPerHr = lambdaGph,
            freshAltTimeCost = freshTimeCost,
            freshAltSetupCost = freshSetup,
            simplePaybackDays = goldOnlySetup / val.couponPerDay,
            timeAdjustedSwapDays = swapTimeSetup / val.couponPerDay,
            timeAdjustedFreshAltDays = freshDays,
            paybackProfSwapDays = goldOnlySetup / val.couponPerDay,
            paybackFreshAltDays = freshDays,
            freshAltVerdict = freshDays > 45 and "DO_NOT_ROLL_FRESH_ALT_FOR_ONE_LINE" or "MARGINAL",
            totalSetupCost = activeSetup,
            netPerCast = val.netPerCast,
            couponPerDay = val.couponPerDay,
            paybackDays = activeSetup / val.couponPerDay,
          }
        end
      end
    end
  end

  return {
    bonds = bonds,
    active = active,
    altPaybacks = altPaybacks,
    readyCount = readyCount,
    soon2hCount = soon2hCount,
    readyValueCopper = readyValueCopper,
    totalDailyCoupon = totalDailyCoupon,
  }
end

-- Slash Commands (/cc path, /cc dag, /cc cd) ----------------------------------------------

local function FormatCopperSigned(c)
  c = math.floor((c or 0) + 0.5)
  if c < 0 then return "-" .. ns.Money(-c) end
  return ns.Money(c)
end

local function CmdPath(rest)
  local a, b, c = (rest or ""):match("^(%S+)%s*(%S*)%s*(%S*)$")
  local profArg = a or "Tailoring"
  local sFrom = tonumber(b) or 1
  local sTo = tonumber(c) or 250
  if not b or b == "" then
    local line = Solver.ResolveProfession(profArg)
    local ch = ns.CharData and ns.CharData()
    for _, p in pairs(ch and ch.professions or {}) do
      if p.skillLine == line then sFrom, sTo = math.max(1, p.rank or 1), math.max((p.rank or 1) + 25, p.max or 300) break end
    end
  end
  local res, err = Solver.SolveSkillPath(profArg, sFrom, sTo)
  if not res then
    ns.Print(L["Solver: %s"]:format(tostring(err or "no route")))
    return
  end
  ns.Print(L["Bellman path %s %d->%d: %d steps, ~%d crafts, gross %s, liq %s, net %s"]:format(
    res.profession, res.sStart, res.reached, #res.steps, math.ceil(res.totalExpectedCrafts),
    ns.Money(math.floor(res.totalGrossMatCost + 0.5)),
    ns.Money(math.floor(res.totalLiquidation + 0.5)),
    FormatCopperSigned(res.totalNetCost))
    .. L[" [AH %s / DE %s / vendor %s]"]:format(
      ns.Money(math.floor((res.totalLiquidationAH or 0) + 0.5)),
      ns.Money(math.floor((res.totalLiquidationDE or 0) + 0.5)),
      ns.Money(math.floor((res.totalLiquidationVendor or 0) + 0.5))))
  for i = 1, math.min(8, #res.steps) do
    local st = res.steps[i]
    ns.Print(("  %d-%d: %dx %s (p=%.0f%%)"):format(
      st.from, st.to, st.crafts, ns.SpellName(st.spell), st.avgProb * 100))
  end
  if res.cooldownUnlock then
    local u = res.cooldownUnlock
    ns.Print(L["Simple payback (gold only, no time) %s: +%s/cast (~%s/day) = %.1f days"]:format(
      u.name, ns.Money(math.floor(u.netPerCast + 0.5)),
      ns.Money(math.floor(u.couponPerDay + 0.5)), u.simplePaybackDays)
      .. L[" | Time-adj (@%dg/h): swap %.1fd, fresh L35 %.0fd (skip fresh alt for 1 line)"]:format(
        math.floor((u.lambdaGoldPerHr or DEFAULT_LAMBDA_GOLD_PER_HR) + 0.5),
        u.timeAdjustedSwapDays, u.timeAdjustedFreshAltDays))
  end
end

local function CmdDag(rest)
  local spStr, qStr = (rest or ""):match("^(%S+)%s*(%S*)$")
  local spellID = tonumber(spStr)
  if not (spellID and ns.Recipes and ns.Recipes[spellID]) then
    ns.Print(L["Usage: /cc dag <spellID> [qty]"])
    return
  end
  local qty = tonumber(qStr)
  if qty and qty > 0 then
    local b = Solver.SolveRecursiveBatch(spellID, qty)
    if not b then ns.Print(L["Solver: no price data for %s"]:format(ns.SpellName(spellID))) return end
    ns.Print(L["DAG %dx %s: cost %s, rev %s, net %s (cap %d)"]:format(
      b.qty, ns.SpellName(spellID), ns.Money(math.floor(b.totalCost + 0.5)),
      ns.Money(math.floor(b.grossRevenue + 0.5)), FormatCopperSigned(b.netProfit), b.absorbCap))
  else
    local opt = Solver.OptimalBatchQty(spellID)
    if not opt then ns.Print(L["Solver: no price data for %s"]:format(ns.SpellName(spellID))) return end
    ns.Print(L["Optimal batch %s: q*=%d, net %s (cap %d, stop: %s)"]:format(
      ns.SpellName(spellID), opt.optimalQty, FormatCopperSigned(opt.maxNetProfit),
      opt.absorbCap, opt.stopReason))
  end
end

local function CmdCd()
  local pf = Solver.EvaluateCooldownPortfolio()
  ns.Print(L["Cooldown portfolio: %d ready (%s), %d within 2h, ~%s/day total"]:format(
    pf.readyCount, ns.Money(math.floor(pf.readyValueCopper + 0.5)),
    pf.soon2hCount, ns.Money(math.floor(pf.totalDailyCoupon + 0.5))))
  for i = 1, math.min(5, #pf.active) do
    local a = pf.active[i]
    local stTxt = a.status == "READY" and L["ready"]
      or L["ready in %d min"]:format(math.ceil(a.remainingSec / 60))
    ns.Print(("  %s - %s: %s (+%s, ~%s/d)"):format(
      ns.DisplayName(a.charKey), a.name, stTxt,
      FormatCopperSigned(a.netPerCast), FormatCopperSigned(a.couponPerDay)))
  end
  for i = 1, #pf.altPaybacks do
    local ap = pf.altPaybacks[i]
    ns.Print(L["Simple payback (gold only, no time) %s (1->%d): %s / %s/day = %.1f days"]:format(
      ap.label, ap.targetSkill, ns.Money(math.floor(ap.goldOnlySetupCost + 0.5)),
      ns.Money(math.floor(ap.couponPerDay + 0.5)), ap.simplePaybackDays)
      .. L[" | Time-adj (@%dg/h): swap %.1fd, fresh L35 %.0fd (skip fresh alt for 1 line)"]:format(
        math.floor((ap.lambdaGoldPerHr or DEFAULT_LAMBDA_GOLD_PER_HR) + 0.5),
        ap.timeAdjustedSwapDays, ap.timeAdjustedFreshAltDays))
  end
end

local function CmdRcsp(rest)
  local a, b, c, d = (rest or ""):match("^(%S+)%s*(%S*)%s*(%S*)%s*(%S*)$")
  local profArg = (a and a ~= "") and a or "Tailoring"
  local sFrom = tonumber(b) or 1
  local sTo = tonumber(c) or 250
  local cashG = tonumber(d)
  if not b or b == "" then
    local line = Solver.ResolveProfession(profArg)
    local ch = ns.CharData and ns.CharData()
    for _, p in pairs(ch and ch.professions or {}) do
      if p.skillLine == line then sFrom, sTo = math.max(1, p.rank or 1), math.max((p.rank or 1) + 25, p.max or 300) break end
    end
  end
  local opts = cashG and { cashCap = math.floor(cashG * 10000 + 0.5) } or {}
  local res, err = Solver.SolveSkillPathRCSP(profArg, sFrom, sTo, opts)
  if not res then
    ns.Print("RCSP Solver: " .. tostring(err or "no feasible path"))
    return
  end
  ns.Print(("RCSP %s %d->%d: net %s | P50 %s | P90 %s (%d steps)"):format(
    tostring(res.profession or profArg), tonumber(res.sStart) or sFrom, tonumber(res.reached) or sTo,
    FormatCopperSigned(res.totalNetCost or 0),
    FormatCopperSigned(res.p50NetCopper or res.totalNetCost or 0),
    FormatCopperSigned(res.p90NetCopper or res.totalNetCost or 0),
    #(res.steps or {})))
end

if ns.commands then
  ns.commands.path = CmdPath
  ns.commands.rcsp = CmdRcsp
  ns.commands.skillpath = CmdRcsp
  ns.commands.dag = CmdDag
  ns.commands.cd = CmdCd
end
