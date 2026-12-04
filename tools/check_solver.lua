-- Unit & benchmark suite for Solver.lua (Bellman MDP, Leontief DAG + Convex LOB, Cooldown Bonds & Alerts).
-- Run from tools/check_lua.py with its loaded addon, WoW stubs, and optional liveAH telemetry table.
local ns, liveAHReal = ...

local savedDB = ComradeCraftDB
local savedRecipes = ns.Recipes
local savedItemPrices = ns.ItemPrices
local savedPS, savedPSName = ns.PriceSource, ns.PriceSourceName
local savedTime = time
local savedGetServerTime = GetServerTime
local savedNotify = ns.Alerts and ns.Alerts.Notify

local failures, count = {}, 0
local benchStats = {}

local function Restore()
  ComradeCraftDB = savedDB
  ns.Recipes = savedRecipes
  ns.ItemPrices = savedItemPrices
  ns.PriceSource, ns.PriceSourceName = savedPS, savedPSName
  time = savedTime
  GetServerTime = savedGetServerTime
  if ns.UnregisterExternalProvider then ns.UnregisterExternalProvider("test_solver_book") end
  if ns.Alerts then ns.Alerts.Notify = savedNotify end
  if ns.Solver and ns.Solver.InvalidateIndex then ns.Solver.InvalidateIndex() end
  if ns.InvalidateProducers then ns.InvalidateProducers() end
end

local function Case(name, fn)
  local startErrs = #__errors
  local ok, err = pcall(fn)
  Restore()
  if #__errors > startErrs then ok, err = false, table.concat(__errors, " / ", startErrs + 1) end
  if not ok then failures[#failures + 1] = name .. ": " .. tostring(err) end
  count = count + 1
end

-- 1. Exact Classic/Forever 1.60.1 skill-up probability boundaries.
Case("SkillUpProb exact orange/yellow/green/gray boundaries", function()
  -- Bolt of Linen (2963): orange=1, yellow=25, gray=50
  assert(ns.Solver.SkillUpProb(2963, 1, 1) == 1.0, "orange start = 1.0")
  assert(ns.Solver.SkillUpProb(2963, 24, 1) == 1.0, "orange end = 1.0")
  assert(math.abs(ns.Solver.SkillUpProb(2963, 25, 1) - 0.99) < 1e-9, "yellow start clamped to 0.99")
  assert(math.abs(ns.Solver.SkillUpProb(2963, 37, 1) - (13 / 25)) < 1e-9, "mid yellow/green = 13/25")
  assert(math.abs(ns.Solver.SkillUpProb(2963, 49, 1) - 0.05) < 1e-9, "near gray clamped to 0.05")
  assert(ns.Solver.SkillUpProb(2963, 50, 1) == 0, "at gray = 0")
  assert(ns.Solver.SkillUpProb(2963, 5, 10) == 0, "below orange = 0")
end)

-- 2. Convex LOB orderbook walk (exact L2 levels + convex tail slippage).
Case("EvalHouseBuyCost L2 levels and convex tail slippage", function()
  local entry = {
    p1 = 426, q1 = 13, p2 = 500, qty = 200,
    levels = { { price = 426, qty = 13 }, { price = 500, qty = 20 } },
  }
  local c10, p1 = ns.Solver.EvalHouseBuyCost(entry, 10, 0.15)
  assert(c10 == 4260 and p1 == 426, "within top level: exact 10 * 426")
  local c20 = ns.Solver.EvalHouseBuyCost(entry, 20, 0.15)
  assert(c20 == 13 * 426 + 7 * 500, "across L2 levels: exact 13*426 + 7*500, got " .. tostring(c20))
  local c50 = ns.Solver.EvalHouseBuyCost(entry, 50, 0.20)
  local expectedTail = 500 * 17 * (1 + 0.5 * 0.20 * (17 / 33))
  assert(math.abs(c50 - (13 * 426 + 20 * 500 + expectedTail)) < 1e-6, "exhausted levels: convex tail integral")
  -- Summary book without levels array
  local flat = { p1 = 100, q1 = 5, p2 = 120, qty = 10 }
  local c15 = ns.Solver.EvalHouseBuyCost(flat, 15, 0.20)
  assert(c15 > 5 * 100 + 10 * 120, "summary book applies convex slippage beyond q1")
end)

-- 3. Multi-hub routing: unlimited vendor vs #111 vs #117 (+30c/stack postage) vs split.
Case("BestBuyCurve routes across vendor, #111, #117+postage, and split", function()
  -- Vendor reagent (Coarse Thread 2320) -> vendor hub, 0 slippage
  local v = ns.Solver.BestBuyCurve(2320, 10, { liveAH = { [111] = { [2320] = { p1 = 500, q1 = 20, qty = 20 } } } })
  assert(v and v.hub == "vendor" and v.totalCost == 100 and v.slippagePct == 0, "unlimited vendor wins over AH")
  -- #117 cheaper than #111 even after 30c/stack postage (Mageweave-like)
  local liveAH = {
    [111] = { [4338] = { p1 = 540, q1 = 20, p2 = 540, qty = 500 } },
    [117] = { [4338] = { p1 = 511, q1 = 20, p2 = 511, qty = 500 } },
  }
  local b20 = ns.Solver.BestBuyCurve(4338, 20, { liveAH = liveAH })
  assert(b20 and b20.hub == "ah117" and b20.postage == 30 and b20.totalCost == 20 * 511 + 30,
    "neutral #117 + 30c postage beats #111, got " .. tostring(b20 and b20.hub))
  -- 2-hub split: #111 has 5 cheap units @ 200c then jumps to 900c; #117 has deep 400c
  local splitBook = {
    [111] = { [999701] = { p1 = 200, q1 = 5, p2 = 900, qty = 100, levels = { { price = 200, qty = 5 }, { price = 900, qty = 95 } } } },
    [117] = { [999701] = { p1 = 400, q1 = 20, p2 = 400, qty = 100 } },
  }
  local sp = ns.Solver.BestBuyCurve(999701, 20, { liveAH = splitBook })
  assert(sp and sp.hub == "split" and sp.qty111 == 5 and sp.qty117 == 15 and sp.postage == 30,
    "2-hub split takes 5 on #111 + 15 on #117")
end)

-- 4. 3-Tranche demand-capped liquidation (AH -> demand-capped DE -> unlimited NPC vendorSell).
Case("EvalOutputRevenue enforces AH cap, DE demand cap, and NPC vendor fallback", function()
  local oIP = ns.ItemPrices[999710]
  local oDE = ns.DisenchantPrice
  ns.ItemPrices[999710] = { 200, 0 } -- vendorSell = 2s
  ns.DisenchantPrice = function(id) return id == 999710 and 1000 or nil end -- 0.85 * 10s - 30c postage = 8s20c
  local opts = {
    liveAH = { [111] = { [999710] = { p1 = 5000, q1 = 1, p2 = 5000, qty = 2 } } },
    saleCap = { [999710] = 3 },
    deSaleCap = { [999710] = 10 },
    outputImpact = 0,
    exitFactor = 1.0,
  }
  local tot, rAH, rSalv, prof, rDE, rVend, usedDE = ns.Solver.EvalOutputRevenue(999710, 80, opts)
  assert(prof.absorbCap == 3 and prof.deAbsorbCap == 10, "3 AH cap + 10 DE cap")
  assert(usedDE == 10 and math.abs(rDE - 10 * prof.deNet) < 1e-6, "exactly 10 bracers disenchanted")
  assert(math.abs(rVend - 67 * 200) < 1e-6, "remaining 67 bracers liquidate strictly at 200c NPC vendorSell!")
  assert(math.abs(rSalv - (rDE + rVend)) < 1e-6 and math.abs(tot - (rAH + rDE + rVend)) < 1e-6, "3-way split sums cleanly")
  ns.ItemPrices[999710] = oIP
  ns.DisenchantPrice = oDE
end)

-- 5. Leontief Recursive DAG: sub-craft vs buy + free 3x Lesser <-> 1x Greater Essence fold + global LOB sum.
Case("SolveRecursiveBatch expands sub-crafts, essence folds, and sums shared LOB demand", function()
  -- Craft 999721 -> output 999720 using 1x intermediate 999722 + 1x Greater Magic Essence (10939)
  -- Sub-recipe 999723 -> 999722 using 2x raw 999724
  ns.Recipes[999721] = { 333, 50, 75, 1, 999720, 1, { 999722, 1, 10939, 1, 999724, 1 } }
  ns.Recipes[999723] = { 333, 40, 60, 1, 999722, 1, { 999724, 2 } }
  ns.Solver.InvalidateIndex()
  local liveAH = {
    [111] = {
      [999720] = { p1 = 5000, q1 = 5, p2 = 5000, qty = 50 },
      [999722] = { p1 = 2000, q1 = 5, p2 = 2000, qty = 50 }, -- expensive on AH
      [999724] = { p1 = 100, q1 = 5, p2 = 250, qty = 50, levels = { { price = 100, qty = 5 }, { price = 250, qty = 45 } } },
      [10939] = { p1 = 900, q1 = 5, p2 = 900, qty = 20 },  -- Greater Magic Essence 9s
      [10938] = { p1 = 200, q1 = 30, p2 = 200, qty = 60 }, -- 3x Lesser = 6s < 9s -> fold!
    },
  }
  local b = ns.Solver.SolveRecursiveBatch(999721, 3, { liveAH = liveAH, exitFactor = 1.0, outputImpact = 0 })
  assert(b and #b.subCrafts == 1 and b.subCrafts[1].spell == 999723, "sub-craft 999723 chosen over 20s AH")
  assert(#b.essenceFolds == 1 and b.essenceFolds[1].fromItem == 10938 and b.essenceFolds[1].fromQty == 9,
    "3x Lesser Magic Essence folded into Greater Magic Essence")
  -- Global raw demand for 999724 = 3*(2 from sub + 1 direct) = 9 units -> 5@100 + 4@250 = 1500c!
  local raw999724
  for _, s in ipairs(b.shopping) do if s.item == 999724 then raw999724 = s end end
  assert(raw999724 and raw999724.qty == 9 and raw999724.totalCost == 1500,
    "shared raw reagent summed across DAG branches on convex LOB: expected 1500c, got " .. tostring(raw999724 and raw999724.totalCost))
  ns.Recipes[999721], ns.Recipes[999723] = nil, nil
end)

-- 6. OptimalBatchQty exact interior q* vs naive linear hallucination.
Case("OptimalBatchQty finds interior convex-LOB optimum and stops before slippage loss", function()
  -- 1x output 999730 sells at 1000c (net 950c); recipe uses 5x reagent 999731
  -- Reagent LOB: 20 @ 100c (4 crafts profitable at 500c), then 200 @ 220c (1100c > 950c -> loss!)
  ns.Recipes[999732] = { 197, 200, 250, 1, 999730, 1, { 999731, 5 } }
  ns.Solver.InvalidateIndex()
  local liveAH = {
    [111] = {
      [999730] = { p1 = 1000, q1 = 20, p2 = 1000, qty = 100 },
      [999731] = { p1 = 100, q1 = 20, p2 = 220, qty = 220, levels = { { price = 100, qty = 20 }, { price = 220, qty = 200 } } },
    },
  }
  local opt = ns.Solver.OptimalBatchQty(999732, { liveAH = liveAH, saleCap = { [999730] = 30 }, exitFactor = 1.0, outputImpact = 0 })
  assert(opt and opt.optimalQty == 4 and opt.stopReason == "lob_slippage",
    "exact interior optimum q*=4 on L2 step, got q*=" .. tostring(opt and opt.optimalQty) .. " stop=" .. tostring(opt and opt.stopReason))
  assert(opt.linearHallucinationProfit > opt.maxNetProfit * 5, "linear p1 hallucinates massive phantom profit")
  ns.Recipes[999732] = nil
end)

-- 7. Bellman MDP optimality + intermediate recycling + absorption cap.
Case("SolveSkillPath Bellman MDP minimizes net sink and recycles intermediates", function()
  -- Custom profession line 999:
  -- Recipe A (999741): req=1 (orange 1..15, gray 25), produces intermediate 999740 (cost 100c, salvage 10c)
  -- Recipe B (999742): req=15 (orange 15..25, gray 35), consumes 1x 999740 (AH 500c!), produces 999743 (salvage 80c)
  -- Recipe C (999744): req=1 (orange 1..25, gray 35), uses raw 999745 (cost 300c, salvage 10c)
  ns.Recipes[999741] = { 999, 15, 25, 1, 999740, 1, { 999746, 1 } }
  ns.Recipes[999742] = { 999, 25, 35, 1, 999743, 1, { 999740, 1 } }
  ns.Recipes[999744] = { 999, 25, 35, 1, 999747, 1, { 999745, 1 } }
  ComradeCraftDB = { chars = {}, trainer = { [999741] = { req = 1, cost = 0 }, [999742] = { req = 15, cost = 0 }, [999744] = { req = 1, cost = 0 } } }
  ns.ItemPrices[999740], ns.ItemPrices[999743], ns.ItemPrices[999747] = { 10, 0 }, { 80, 0 }, { 10, 0 }
  ns.Solver.InvalidateIndex()
  local liveAH = {
    [111] = {
      [999746] = { p1 = 100, q1 = 100, p2 = 100, qty = 200 },
      [999740] = { p1 = 500, q1 = 100, p2 = 500, qty = 200 },
      [999745] = { p1 = 300, q1 = 100, p2 = 300, qty = 200 },
    },
  }
  local known = { [999741] = true, [999742] = true, [999744] = true }
  local res = ns.Solver.SolveSkillPath(999, 1, 25, {
    liveAH = liveAH, known = known, knownOnly = true, saleCap = { [999740] = 0, [999743] = 0, [999747] = 0 },
    lambdaSec = 0,
  })
  assert(res and res.reached == 25 and #res.steps >= 2, "Bellman reached 25 via A -> B")
  assert(res.steps[1].spell == 999741 and res.steps[2].spell == 999742,
    "Bellman chose cheap A then B (consuming recycled intermediate)")
  assert(res.steps[2].recycledInputs > 0, "step 2 recycled intermediates produced by step 1")
  assert(res.totalNetCost < 24 * 290, "Bellman strictly beat naive Recipe C (24*290c)")
  ns.Recipes[999741], ns.Recipes[999742], ns.Recipes[999744] = nil, nil, nil
  ns.ItemPrices[999740], ns.ItemPrices[999743], ns.ItemPrices[999747] = nil, nil, nil
end)

-- 8. Cooldown Bond Valuation & Guaranteed Login + 2h-Soon Alert (chars & ComradeCraftDB.cooldowns).
Case("EvaluateCooldownPortfolio and Alerts login/2h-soon notifications", function()
  local nowS = 1800000000
  time = function() return nowS end
  GetServerTime = function() return nowS end
  local liveAH = {
    [111] = { [14342] = { p1 = 519696, q1 = 9, p2 = 519898, qty = 161 } },
    [117] = { [14256] = { p1 = 13075, q1 = 20, p2 = 13075, qty = 119 } },
  }
  ns.RegisterExternalProvider("test_solver_book", {
    getBook = function(id, house) return liveAH[house] and liveAH[house][id] or nil end,
  })
  ComradeCraftDB = {
    ahBook = liveAH[111],
    chars = {
      ["TailorAlt-Realm"] = { class = "MAGE", cooldowns = { [18560] = nowS - 60 } }, -- Mooncloth READY
    },
    cooldowns = {
      ["AlchAlt-Realm"] = { [17187] = nowS + 3600 }, -- Arcanite ready in 60m (<2h)
    },
    alerts = { cdSeeded = true, cdAlerted = { ["TailorAlt-Realm|18560"] = nowS - 60 }, cdSoonAlerted = {} },
  }
  local pf = ns.Solver.EvaluateCooldownPortfolio({ liveAH = liveAH, now = nowS, skipAltPayback = true })
  assert(pf.readyCount == 1 and pf.soon2hCount == 1, "portfolio counts 1 READY + 1 SOON_2H")
  assert(pf.readyValueCopper > 400000, "Mooncloth ready value > 40g")
  assert(pf.totalDailyCoupon > 100000, "Mooncloth daily coupon > 10g/day")
  local fired = {}
  ns.Alerts.Notify = function(t) fired[#fired + 1] = t end
  -- Even though cdAlerted already saw this readyAt in an earlier session, login check MUST fire!
  ns.Alerts.CheckCooldowns(true)
  local sawReady, sawSoon = false, false
  for _, n in ipairs(fired) do
    if n.title:find("Cooldown ready:", 1, true) and n.text:find("/d)", 1, true) then sawReady = true end
    if n.title:find("Cooldown ready soon:", 1, true) and n.text:find("60 min", 1, true) then sawSoon = true end
  end
  assert(sawReady and sawSoon, "login check fires BOTH ready Mooncloth (with coupon) AND within-2h Arcanite from ComradeCraftDB.cooldowns")
end)

-- 9. Slash commands (/cc path, /cc dag, /cc cd) & Goldmaking integration.
Case("Slash commands /cc path, /cc dag, /cc cd and Goldmaking integration", function()
  assert(SLASH_COMRADECRAFT2 == "/cc", "/cc slash alias registered")
  local liveAH = {
    [111] = {
      [2589] = { p1 = 23, q1 = 20, p2 = 23, qty = 5000 },
      [2996] = { p1 = 60, q1 = 20, p2 = 60, qty = 500 },
      [14047] = { p1 = 426, q1 = 13, p2 = 500, qty = 1000, levels = { { price = 426, qty = 13 }, { price = 500, qty = 200 } } },
      [14048] = { p1 = 2912, q1 = 59, p2 = 2913, qty = 2000 },
      [14342] = { p1 = 519696, q1 = 9, p2 = 519898, qty = 161 },
    },
    [117] = { [14256] = { p1 = 13075, q1 = 20, p2 = 13075, qty = 119 } },
  }
  ComradeCraftDB.ahBook = liveAH[111]
  ns.RegisterExternalProvider("test_solver_book", {
    getBook = function(id, house) return liveAH[house] and liveAH[house][id] or nil end,
  })
  ns.PriceSource = function(id)
    local e = liveAH[111][id] or liveAH[117][id]
    return e and e.p1 or nil
  end
  SlashCmdList.COMRADECRAFT("path Tailoring 1 25")
  SlashCmdList.COMRADECRAFT("dag 18401 5")
  SlashCmdList.COMRADECRAFT("dag 18401")
  SlashCmdList.COMRADECRAFT("cd")
  local optG = ns.OptimalCraftEconomics(18401, nil, { liveAH = liveAH })
  assert(optG and optG.optimalQty > 0, "Goldmaking ns.OptimalCraftEconomics wired")
  assert(ns.GoldBatch({ stackable = true, optimalBatch = 7 }) == 7, "GoldBatch honors optimalBatch q*")
end)

-- 10. Real live_telemetry.json (or realistic fallback) Tailoring 1->231 Mooncloth Simple & Time-Adjusted Payback (<25ms).
Case("Tailoring 1->231 Mooncloth unlock + 3-way liquidation split + <25ms speed gate", function()
  assert(math.abs(ns.Solver.EMPIRICAL_EXIT_FACTOR - 0.89) < 1e-9, "empirical exit factor = 0.89")
  local lah = liveAHReal or {
    [111] = {
      [2589] = { p1 = 23, q1 = 20, p2 = 23, qty = 32157 },
      [2592] = { p1 = 125, q1 = 20, p2 = 125, qty = 10977 },
      [4306] = { p1 = 15, q1 = 20, p2 = 15, qty = 19585 },
      [4338] = { p1 = 540, q1 = 20, p2 = 540, qty = 14724 },
      [14047] = { p1 = 426, q1 = 13, p2 = 500, qty = 8451, levels = { { price = 426, qty = 13 }, { price = 500, qty = 167 } } },
      [14048] = { p1 = 2912, q1 = 59, p2 = 2913, qty = 2801 },
      [14342] = { p1 = 519696, q1 = 9, p2 = 519898, qty = 161 },
    },
    [117] = {
      [4338] = { p1 = 511, q1 = 20, p2 = 511, qty = 5471 },
      [14256] = { p1 = 13075, q1 = 20, p2 = 13075, qty = 119 },
    },
  }
  local opts = { liveAH = lah, homeHouse = 111, neutralHouse = 117 }
  ns.Solver.SolveSkillPath("Tailoring", 1, 10, opts)
  local t0 = os.clock()
  local path = ns.Solver.SolveSkillPath("Tailoring", 1, 231, opts)
  local ms = (os.clock() - t0) * 1000
  local optBolt = ns.Solver.OptimalBatchQty(18401, opts)
  assert(path and path.reached == 231, "Tailoring 1->231 reached 231, got " .. tostring(path and path.reached))
  assert(path.cooldownUnlock and path.cooldownUnlock.spell == 18560 and path.cooldownUnlock.reqSkill == 231,
    "Mooncloth unlock attached at reqSkill=231 (Forever verified)")
  assert(math.abs(path.totalLiquidation - (path.totalLiquidationAH + path.totalLiquidationDE + path.totalLiquidationVendor)) < 1e-6,
    "3-way liquidation split (AH + DE + Vendor) sums exactly to totalLiquidation")
  assert(path.cooldownUnlock.simplePaybackDays > 0 and path.cooldownUnlock.simplePaybackDays < 25,
    "Simple gold-only payback realistic, got " .. tostring(path.cooldownUnlock.simplePaybackDays))
  assert(path.cooldownUnlock.timeAdjustedFreshAltDays > 65
    and path.cooldownUnlock.freshAltVerdict == "DO_NOT_ROLL_FRESH_ALT_FOR_ONE_LINE",
    "Fresh L35 alt time-adjusted payback >65d & flagged DO_NOT_ROLL")
  assert(ms < 25, ("Tailoring 1->231 Bellman MDP took %.2f ms (budget < 25 ms)"):format(ms))
  assert(optBolt and optBolt.optimalQty > 0 and optBolt.realProfitAtCap < optBolt.linearMirageAtCap,
    "Bolt of Runecloth convex LOB beats naive linear mirage at cap")
  benchStats.pathMs = ms
  benchStats.netGold = path.totalNetCost / 10000
  benchStats.grossGold = path.totalGrossMatCost / 10000
  benchStats.liqGold = path.totalLiquidation / 10000
  benchStats.liqAHGold = path.totalLiquidationAH / 10000
  benchStats.liqDEGold = path.totalLiquidationDE / 10000
  benchStats.liqVendGold = path.totalLiquidationVendor / 10000
  benchStats.simpleDays = path.cooldownUnlock.simplePaybackDays
  benchStats.swapTimeDays = path.cooldownUnlock.timeAdjustedSwapDays
  benchStats.freshPaybackDays = path.cooldownUnlock.timeAdjustedFreshAltDays
  benchStats.mcCouponGold = path.cooldownUnlock.couponPerDay / 10000
  benchStats.mcNetGold = path.cooldownUnlock.netPerCast / 10000
  benchStats.boltQStar = optBolt.optimalQty
end)

-- 11. FX7 (coordination/269): Salt Shaker item-use CD (#15846 -> spell 19566, 71h -> 2x Cured Rugged Hide),
--     paybackProfSwapDays vs paybackFreshAltDays, and 1-unit sold_certain 1/max(0.04, phi) correction.
Case("FX7 Salt Shaker item-use CD, swap vs fresh-alt payback, and 1-unit phi correction", function()
  local nowS = 1805000000
  local oCCont = C_Container
  time = function() return nowS end
  GetServerTime = function() return nowS end
  local oGT = GetTime
  GetTime = function() return 100 end
  C_Container = {
    GetContainerNumSlots = oCCont.GetContainerNumSlots,
    GetContainerItemInfo = oCCont.GetContainerItemInfo,
    GetItemCooldown = function(itemID)
      if itemID == 15846 then return 100, 255600 end -- 71h Salt Shaker lock
      return 0, 0
    end,
  }
  local liveAH = {
    [111] = {
      [8150] = { p1 = 400, q1 = 20, p2 = 400, qty = 200 },     -- Deeprock Salt 4s
      [8171] = { p1 = 514, q1 = 20, p2 = 514, qty = 1152 },    -- Rugged Hide 5s14c
      [15409] = { p1 = 365564, q1 = 1, p2 = 365564, qty = 20 },-- Refined Deeprock Salt 36.56g
      [15407] = { p1 = 220000, q1 = 10, p2 = 220000, qty = 80 },-- Cured Rugged Hide 22g (2x = 44g!)
      [15846] = { p1 = 35000, q1 = 3, p2 = 35000, qty = 5 },   -- Salt Shaker tool 3.50g
      [14342] = { p1 = 519696, q1 = 1, p2 = 519898, qty = 161 },
      [12360] = { p1 = 328999, q1 = 1, p2 = 328999, qty = 17 },
      [2589] = { p1 = 23, q1 = 20, p2 = 23, qty = 5000 },
      [2592] = { p1 = 125, q1 = 20, p2 = 125, qty = 5000 },
      [4306] = { p1 = 15, q1 = 20, p2 = 15, qty = 5000 },
      [4338] = { p1 = 511, q1 = 20, p2 = 511, qty = 5000 },
      [14047] = { p1 = 500, q1 = 20, p2 = 500, qty = 5000 },
    },
    [117] = { [14256] = { p1 = 13075, q1 = 20, p2 = 13075, qty = 119 } },
  }
  ComradeCraftDB = {
    ahBook = liveAH[111],
    chars = {
      ["Test-Realm"] = { class = "MAGE", level = 36, bags = { [15846] = 1 }, known = {} },
    },
    alerts = { cdSeeded = true, cdAlerted = {}, cdSoonAlerted = {} },
  }
  ns.Alerts.ScanCooldowns()
  local c = ComradeCraftDB.chars["Test-Realm"]
  assert(c.cooldowns[19566] == nowS + 255600, "Salt Shaker item-use CD scanned into c.cooldowns[19566]")
  assert(ComradeCraftDB.cooldownLength[19566] == 255600, "Salt Shaker 71h length recorded")
  -- Advance to ready and verify login alert names Salt Shaker + coupon
  c.cooldowns[19566] = nowS - 5
  local fired = {}
  ns.Alerts.Notify = function(t) fired[#fired + 1] = t end
  ns.Alerts.CheckCooldowns(true)
  assert(#fired == 1 and fired[1].title:find("Salt Shaker", 1, true) and fired[1].text:find("/d)", 1, true),
    "Salt Shaker ready alert fires with display name & coupon: " .. tostring(fired[1] and fired[1].title))

  -- Verify Salt Shaker -> 2x Cured Rugged Hide valuation (~13g/day) beats raw salt
  local ss = ns.Solver.EvaluateCooldownSpell(19566, { liveAH = liveAH, exitFactor = 1.0 })
  assert(ss and ss.cureSpell == 19047 and ss.outputItem == 15407 and ss.outputQty == 2,
    "Salt Shaker picks 2x Cured Rugged Hide exit")
  assert(ss.curedHideNet > ss.rawSaltNet and ss.couponPerDay > 130000,
    "Salt -> 2x Cured Rugged Hide yields >13g/day coupon, got " .. tostring(ss.couponPerDay))

  -- Verify paybackProfSwapDays vs paybackFreshAltDays (0h swap vs 35h * 24g/h = +840g fresh L35 alt)
  local pfSwap = ns.Solver.EvaluateCooldownPortfolio({ liveAH = liveAH, now = nowS })
  local mcPay
  for _, ap in ipairs(pfSwap.altPaybacks) do if ap.spell == 18560 then mcPay = ap end end
  assert(mcPay and mcPay.paybackProfSwapDays < 15 and mcPay.paybackFreshAltDays > 65,
    "Mooncloth reconciles prof-swap (~6d) vs fresh L35 alt (~75-85d)")
  local pfExplicit35 = ns.Solver.EvaluateCooldownPortfolio({ liveAH = liveAH, now = nowS, levelingHours = 35, lambdaGoldPerHr = 24 })
  local mc35
  for _, ap in ipairs(pfExplicit35.altPaybacks) do if ap.spell == 18560 then mc35 = ap end end
  assert(mc35 and math.abs(mc35.paybackDays - mc35.paybackFreshAltDays) < 1e-6,
    "opts.levelingHours=35 sets active paybackDays to fresh-alt horizon")

  -- Verify 1-unit sold_certain detectability phi correction (certain / max(0.04, phi))
  local corrMC, rawMC, phiMC = ns.Solver.CorrectedDemandPerDay(14342, 2.82, liveAH[111][14342])
  assert(math.abs(phiMC - 0.042) < 1e-6 and corrMC > 65 and rawMC == 2.82,
    "Mooncloth 2.82 certain/day -> ~67.1 corrected/day via phi=0.042")
  local corrSalt, _, phiSalt = ns.Solver.CorrectedDemandPerDay(15409, 0.36, liveAH[111][15409])
  assert(math.abs(phiSalt - 0.04) < 1e-6 and math.abs(corrSalt - 9.0) < 1e-6,
    "Refined Deeprock Salt phi=0.019 clamped at max(0.04, phi) -> 9.0/day")
  local profMC = ns.Solver.LiquidationProfile(14342, { liveAH = liveAH, soldCertainPerDay = { [14342] = 2.82 } })
  assert(profMC.absorbCap >= 180, "Mooncloth 3d absorbCap uses corrected ~67/d (~201), never choked at 8!")

  C_Container, GetTime = oCCont, oGT
end)

if #failures > 0 then
  error("solver tests failed (" .. #failures .. "/" .. count .. "):\n  " .. table.concat(failures, "\n  "))
end
return count, benchStats
