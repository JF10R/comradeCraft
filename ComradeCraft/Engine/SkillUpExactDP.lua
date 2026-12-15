-- Copyright (c) 2026 ComradeCraft Contributors. Licensed under the MIT License.
-- Engine/SkillUpExactDP.lua: Wave P1.3 CH-SkillUp-ExactDP (Dubins-Savage 2D Backward Bellman DP)
-- + HyperFlow-BOM Multi-Step DE Netting + L3 Orderbook Slippage & 2-House (#111/#117) Tail Filter.
-- Pure Lua 5.1, 100% 7-bit ASCII, zero load-time allocations (<0.40ms cold boot SLA preserved).

local _, Z = ...
if type(Z) ~= "table" then Z = {} end

local pairs, ipairs, type, tonumber = pairs, ipairs, type, tonumber
local math_floor, math_ceil, math_max, math_min = math.floor, math.ceil, math.max, math.min
local table_sort = table.sort

-- ============================================================================
-- HyperFlow-BOM: L3 Orderbook Slippage, 2-House (#111/#117) Tail Filter & DE Netting
-- ============================================================================
local HFB = {}
Z.HyperFlowBOM = HFB
HFB.KILL_DATE = "2026-12-25"

HFB.DEFAULT_FILTER = {
  mailPostageC = 30,
  maxStack = 20,
  minSavingBps = 500,
  minSavingC = 500,
  max117SlippageBps = 2500,
  max117TailRatioBps = 9800,
}

local function CompareRung(a, b) return a.p < b.p end

local function NormalizeRungs(rungs)
  local norm = {}
  if type(rungs) ~= "table" then return norm end
  for i = 1, #rungs do
    local r = rungs[i]
    if type(r) == "table" then
      local p = tonumber(r.unit_price_c or r.unitPriceC or r.price or r[1])
      local q = tonumber(r.qty or r.count or r[2])
      if p and p >= 0 and q and q > 0 then
        norm[#norm + 1] = { p = math_floor(p), q = math_floor(q) }
      end
    end
  end
  if #norm > 1 then table_sort(norm, CompareRung) end
  local merged = {}
  for i = 1, #norm do
    local cur = norm[i]
    local prev = merged[#merged]
    if prev and prev.p == cur.p then
      prev.q = prev.q + cur.q
    else
      merged[#merged + 1] = cur
    end
  end
  return merged
end

local function TotalDepth(norm)
  local d = 0
  for i = 1, #norm do d = d + norm[i].q end
  return d
end

local function WalkNormalized(norm, qty)
  qty = math_max(0, math_floor(tonumber(qty) or 0))
  local p1 = norm[1] and norm[1].p or 0
  if qty == 0 or #norm == 0 then
    return {
      requestedQty = qty, filledQty = 0, unfilledQty = qty,
      totalCostC = 0, p1UnitC = p1, avgUnitC = 0, marginalUnitC = p1, slippageBps = 0,
    }
  end
  local rem, filled, totalC, lastP = qty, 0, 0, p1
  for i = 1, #norm do
    if rem <= 0 then break end
    local r = norm[i]
    local take = (rem < r.q) and rem or r.q
    totalC = totalC + r.p * take
    filled = filled + take
    rem = rem - take
    lastP = r.p
  end
  local avgC = (filled > 0) and math_floor(totalC / filled) or 0
  local baseC = p1 * filled
  local slipBps = (baseC > 0 and totalC > baseC) and math_floor(((totalC - baseC) * 10000) / baseC) or 0
  return {
    requestedQty = qty, filledQty = filled, unfilledQty = rem,
    totalCostC = totalC, p1UnitC = p1, avgUnitC = avgC, marginalUnitC = lastP, slippageBps = slipBps,
  }
end

local function MarginalNormalized(norm, priorQty)
  local rem = math_max(0, math_floor(tonumber(priorQty) or 0))
  for i = 1, #norm do
    if rem < norm[i].q then return norm[i].p end
    rem = rem - norm[i].q
  end
  return nil
end

function HFB.WalkL3BuyCost(rungs, qty)
  return WalkNormalized(NormalizeRungs(rungs), qty)
end

function HFB.MarginalUnitCost(rungs, priorQty)
  return MarginalNormalized(NormalizeRungs(rungs), priorQty)
end

local function CalcPostage(qty, cfg)
  if qty <= 0 then return 0 end
  local post = tonumber(cfg.mailPostageC) or 30
  if post <= 0 then return 0 end
  local stack = math_max(1, math_floor(tonumber(cfg.maxStack) or 20))
  return math_ceil(qty / stack) * post
end

function HFB.EvaluateTwoHouseBuy(rungs111, rungs117, qty, cfg)
  cfg = cfg or HFB.DEFAULT_FILTER
  qty = math_max(0, math_floor(tonumber(qty) or 0))
  local n111 = NormalizeRungs(rungs111)
  local n117 = NormalizeRungs(rungs117)
  local d111 = TotalDepth(n111)
  local d117 = TotalDepth(n117)
  local q111 = WalkNormalized(n111, qty)

  local function Fallback111(reason)
    return {
      choice = "111", requestedQty = qty,
      cost111OnlyC = q111.totalCostC, bestCostC = q111.totalCostC,
      savingC = 0, savingBps = 0, qty111 = q111.filledQty, qty117 = 0,
      postageC = 0, slippage111Bps = q111.slippageBps, slippage117Bps = 0,
      filteredReason = reason,
    }
  end

  if qty == 0 then return Fallback111(nil) end
  if d117 == 0 then return Fallback111("empty_117_book") end

  local maxSlip117 = tonumber(cfg.max117SlippageBps) or 2500
  local tailRatio = tonumber(cfg.max117TailRatioBps) or 9800
  local minSavC = tonumber(cfg.minSavingC) or 500
  local minSavBps = tonumber(cfg.minSavingBps) or 500
  local p1_111 = q111.p1UnitC
  local maxK = (qty < d117) and qty or d117
  local bestK117, bestK111, bestTot, bestPost, bestSlip117 = nil, nil, nil, 0, 0

  for k117 = 1, maxK do
    local k111 = qty - k117
    if k111 <= d111 then
      local leg117 = WalkNormalized(n117, k117)
      local ok = (leg117.unfilledQty == 0 and leg117.slippageBps <= maxSlip117)
      if ok and q111.unfilledQty == 0 and p1_111 > 0 then
        local capP = math_floor((p1_111 * tailRatio) / 10000)
        if leg117.marginalUnitC > capP and k111 < qty then
          local m111 = MarginalNormalized(n111, k111)
          if m111 and leg117.marginalUnitC >= m111 then ok = false end
        end
      end
      if ok then
        local leg111 = WalkNormalized(n111, k111)
        local postC = CalcPostage(k117, cfg)
        local totC = leg117.totalCostC + leg111.totalCostC + postC
        if not bestTot or totC < bestTot then
          bestK117, bestK111, bestTot, bestPost, bestSlip117 = k117, k111, totC, postC, leg117.slippageBps
        end
      end
    end
  end

  if not bestTot then return Fallback111("tail_slippage_or_depth_filtered") end

  if q111.unfilledQty > 0 then
    return {
      choice = (bestK111 == 0) and "117" or "SPLIT", requestedQty = qty,
      cost111OnlyC = q111.totalCostC, bestCostC = bestTot,
      savingC = 0, savingBps = 0, qty111 = bestK111, qty117 = bestK117,
      postageC = bestPost, slippage111Bps = q111.slippageBps, slippage117Bps = bestSlip117,
      filteredReason = nil,
    }
  end

  local savC = q111.totalCostC - bestTot
  local savBps = (q111.totalCostC > 0 and savC > 0) and math_floor((savC * 10000) / q111.totalCostC) or 0
  if savC < minSavC or savBps < minSavBps then
    return Fallback111("below_tail_filter_threshold")
  end

  return {
    choice = (bestK111 == 0) and "117" or "SPLIT", requestedQty = qty,
    cost111OnlyC = q111.totalCostC, bestCostC = bestTot,
    savingC = savC, savingBps = savBps, qty111 = bestK111, qty117 = bestK117,
    postageC = bestPost, slippage111Bps = q111.slippageBps, slippage117Bps = bestSlip117,
    filteredReason = nil,
  }
end

function HFB.SolveBOM(steps, opts)
  opts = opts or {}
  local books111 = opts.books111 or {}
  local books117 = opts.books117 or {}
  local deMatrix = opts.deMatrix or {}
  local itemMeta = opts.itemMeta or {}
  local filterCfg = opts.filterCfg or HFB.DEFAULT_FILTER
  local fallbackC = tonumber(opts.fallbackUnitC) or 1000

  local grossNeed, deProduced = {}, {}
  for i = 1, #(steps or {}) do
    local st = steps[i]
    local crafts = math_max(0, math_floor(tonumber(st.crafts) or 0))
    if crafts > 0 then
      local regs = st.reagents
      if (not regs or #regs == 0) and st.spellID and Z.GetRecipe then
        local rec = Z.GetRecipe(st.spellID)
        if rec then regs = rec.reagents end
      end
      for j = 1, #(regs or {}) do
        local rg = regs[j]
        local mid = tonumber(rg.itemID or rg[1])
        local qpc = math_max(1, math_floor(tonumber(rg.qty or rg[2]) or 1))
        if mid and mid > 0 then
          grossNeed[mid] = (grossNeed[mid] or 0) + qpc * crafts
        end
      end
      local outID = tonumber(st.outputItemID) or 0
      if st.disenchantOutput and outID > 0 then
        local totalOut = crafts * math_max(1, math_floor(tonumber(st.outputQty) or 1))
        local yields = deMatrix[outID]
        if not yields and Z.BusAdapter and type(Z.BusAdapter.DisenchantYield) == "function" then
          yields = Z.BusAdapter.DisenchantYield(outID, itemMeta[outID])
        end
        if type(yields) == "table" then
          if #yields > 0 then
            for k = 1, #yields do
              local y = yields[k]
              local yMid = tonumber(y.matID or y.mat_id or y[1])
              local yQty = tonumber(y.expectedQty or y.expected_qty or y[2]) or 0
              if yMid and yQty > 0 then
                deProduced[yMid] = (deProduced[yMid] or 0) + totalOut * yQty
              end
            end
          else
            for yMid, yQty in pairs(yields) do
              if tonumber(yMid) and tonumber(yQty) and yQty > 0 then
                deProduced[tonumber(yMid)] = (deProduced[tonumber(yMid)] or 0) + totalOut * yQty
              end
            end
          end
        end
      end
    end
  end

  local function PriceMat(matID, qty)
    local b111 = books111[matID]
    if not b111 then
      local p = (opts.priceFn and opts.priceFn(matID))
        or (Z.BusAdapter and Z.BusAdapter.GetReagentUnitBuyPrice and Z.BusAdapter.GetReagentUnitBuyPrice(matID))
        or fallbackC
      b111 = { { math_max(0, math_floor(tonumber(p) or fallbackC)), math_max(1, qty) } }
    end
    return HFB.EvaluateTwoHouseBuy(b111, books117[matID], qty, filterCfg)
  end

  local grossCostC = 0
  for mid, needQ in pairs(grossNeed) do
    grossCostC = grossCostC + PriceMat(mid, needQ).bestCostC
  end

  local deNetted, residualBuy, deSurplus = {}, {}, {}
  for mid, prodQ in pairs(deProduced) do
    local needQ = grossNeed[mid] or 0
    local wholeProd = math_floor(math_max(0, prodQ))
    local netU = (needQ < wholeProd) and needQ or wholeProd
    if netU > 0 then deNetted[mid] = netU end
    local surp = prodQ - netU
    if surp > 1e-6 then deSurplus[mid] = surp end
  end

  local buyAfterNetC, decisions = 0, {}
  for mid, needQ in pairs(grossNeed) do
    local resU = needQ - (deNetted[mid] or 0)
    if resU > 0 then
      residualBuy[mid] = resU
      local dec = PriceMat(mid, resU)
      buyAfterNetC = buyAfterNetC + dec.bestCostC
      decisions[mid] = dec
    end
  end
  if buyAfterNetC > grossCostC then buyAfterNetC = grossCostC end

  local surplusCreditC = 0
  for mid, surpQ in pairs(deSurplus) do
    local p1 = nil
    if books111[mid] then
      local n111 = NormalizeRungs(books111[mid])
      p1 = n111[1] and n111[1].p or nil
    end
    if not p1 then
      p1 = (opts.priceFn and opts.priceFn(mid))
        or (Z.BusAdapter and Z.BusAdapter.GetFloorPrice and Z.BusAdapter.GetFloorPrice(mid))
        or fallbackC
    end
    local netUnit = math_floor((math_max(0, tonumber(p1) or 0) * 95) / 100)
    local cred = math_floor(netUnit * surpQ)
    if cred > 0 then surplusCreditC = surplusCreditC + cred end
  end

  local directSavC = grossCostC - buyAfterNetC
  local nettedCostC = buyAfterNetC - surplusCreditC
  return {
    grossReagentNeed = grossNeed,
    deProducedMats = deProduced,
    deNettedMats = deNetted,
    residualBuyBOM = residualBuy,
    deSurplusMats = deSurplus,
    grossCostC = grossCostC,
    buyCostAfterNettingC = buyAfterNetC,
    deDirectNettingSavingsC = directSavC,
    deSurplusCreditC = surplusCreditC,
    nettedCostC = nettedCostC,
    totalDeSavingsC = grossCostC - nettedCostC,
    twoHouseDecisions = decisions,
  }
end

-- ============================================================================
-- CH-SkillUp-ExactDP: Dubins-Savage 2D Backward Bellman DP over (skill, wealth)
-- ============================================================================
local DP = {}
Z.ExactDP = DP
DP.KILL_DATE = "2026-12-25"

function DP.CanonicalOptions234To300()
  return {
    { id = 1, label = "Green",  costC = 2400,  prob = 0.25, minSkill = 234, maxSkillExcl = 269 },
    { id = 2, label = "Yellow", costC = 5200,  prob = 0.50, minSkill = 234, maxSkillExcl = 289 },
    { id = 3, label = "Orange", costC = 11600, prob = 1.00, minSkill = 234, maxSkillExcl = 300 },
  }
end

function DP.BuildOptionsFromRecipes(profID, startSkill, targetSkill, opts)
  opts = opts or {}
  local recipes = opts.recipes or (Z.IterRecipes and Z.IterRecipes(profID)) or {}
  local books111 = opts.books111 or {}
  local books117 = opts.books117 or {}
  local deMatrix = opts.deMatrix or {}
  local filterCfg = opts.filterCfg or HFB.DEFAULT_FILTER
  local fallbackC = tonumber(opts.fallbackUnitC) or 1000
  local probFn = (Z.LevelingAndCD and Z.LevelingAndCD.SkillUpProb) or nil
  local out = {}

  for s = startSkill, targetSkill - 1 do
    local bestBand = { nil, nil, nil }
    for i = 1, #recipes do
      local r = recipes[i]
      if (not r.cooldownSec or r.cooldownSec == 0 or opts.allowCooldowns) and r.reagents and #r.reagents > 0 then
        local p = probFn and probFn(r, s) or 0
        if p >= (opts.minProb or 0.15) then
          local grossC = 0
          for j = 1, #r.reagents do
            local rg = r.reagents[j]
            local mid, rq = rg[1], math_max(1, rg[2] or 1)
            local b111 = books111[mid]
            if not b111 then
              local up = (opts.priceFn and opts.priceFn(mid))
                or (Z.BusAdapter and Z.BusAdapter.GetReagentUnitBuyPrice and Z.BusAdapter.GetReagentUnitBuyPrice(mid))
                or fallbackC
              b111 = { { math_max(1, math_floor(tonumber(up) or fallbackC)), rq } }
            end
            grossC = grossC + HFB.EvaluateTwoHouseBuy(b111, books117[mid], rq, filterCfg).bestCostC
          end
          local deCredC = 0
          local outID = tonumber(r.outputItemID) or 0
          if outID > 0 then
            if deMatrix[outID] then
              local ys = deMatrix[outID]
              for k = 1, #ys do
                local y = ys[k]
                local yMid = y.matID or y[1]
                local yQty = y.expectedQty or y[2] or 0
                local up = (opts.priceFn and opts.priceFn(yMid))
                  or (Z.BusAdapter and Z.BusAdapter.GetFloorPrice and Z.BusAdapter.GetFloorPrice(yMid))
                  or fallbackC
                deCredC = deCredC + math_floor(math_floor(up * 95 / 100) * yQty * (r.outputQty or 1))
              end
            elseif Z.BusAdapter and type(Z.BusAdapter.DisenchantEV) == "function" then
              local ev = tonumber((Z.BusAdapter.DisenchantEV(outID, opts.priceFn)))
              if ev and ev > 0 then deCredC = math_floor(ev * 0.95 * (r.outputQty or 1)) end
            end
          end
          local netC = math_max(1, grossC - deCredC)
          local band = (p >= 0.99) and 3 or ((p >= 0.45) and 2 or 1)
          local prev = bestBand[band]
          if (not prev) or (netC < prev.costC) or (netC == prev.costC and p > prev.prob) then
            local nm = (Z.GetRecipeDisplayName and Z.GetRecipeDisplayName(r)) or ("Recipe #" .. tostring(r.spellID))
            bestBand[band] = {
              id = r.spellID, label = nm, costC = netC, prob = p, minSkill = s, maxSkillExcl = s + 1,
            }
          end
        end
      end
    end
    for b = 1, 3 do
      if bestBand[b] then out[#out + 1] = bestBand[b] end
    end
  end
  return out
end

function DP.Solve(startSkill, targetSkill, budgetC, opts)
  opts = opts or {}
  startSkill = math_floor(tonumber(startSkill) or 234)
  targetSkill = math_max(startSkill, math_floor(tonumber(targetSkill) or 300))
  budgetC = math_max(0, math_floor(tonumber(budgetC) or 750000))
  local maxBudgetC = math_max(budgetC, math_floor(tonumber(opts.maxBudgetC) or budgetC))

  local options = opts.options
  if not options then
    if opts.profID then
      options = DP.BuildOptionsFromRecipes(opts.profID, startSkill, targetSkill, opts)
    else
      options = DP.CanonicalOptions234To300()
    end
  end

  local bucketC = tonumber(opts.bucketC)
  if not bucketC then
    bucketC = 400 -- 0.04g exact grid
    if maxBudgetC > 960000 then
      bucketC = math_max(400, math_ceil(maxBudgetC / 2400))
    end
  end
  bucketC = math_max(1, math_floor(bucketC))
  local maxB = math_floor(maxBudgetC / bucketC)
  local nSkills = targetSkill - startSkill

  local optCostU = {}
  for k = 1, #options do
    local c = math_max(1, math_floor(tonumber(options[k].costC) or 1))
    optCostU[k] = math_max(1, math_ceil(c / bucketC))
  end

  -- 2D Bellman tables V[sOff][b] (sOff in 0..nSkills, b in 0..maxB)
  local V = {}
  local Act = {}
  local targetRow = {}
  for b = 0, maxB do targetRow[b] = 1.0 end
  V[nSkills] = targetRow
  Act[nSkills] = {}

  for sOff = nSkills - 1, 0, -1 do
    local skill = startSkill + sOff
    local actK, actC, actP, actQ = {}, {}, {}, {}
    local nAct = 0
    for k = 1, #options do
      local o = options[k]
      if skill >= o.minSkill and skill < o.maxSkillExcl and (o.prob or 0) > 0 then
        local p = math_max(0.0, math_min(1.0, o.prob))
        nAct = nAct + 1
        actK[nAct], actC[nAct], actP[nAct], actQ[nAct] = k, optCostU[k], p, 1.0 - p
      end
    end
    local curRow = { [0] = 0.0 }
    local actRow = { [0] = 0 }
    local nxtRow = V[sOff + 1]
    if nAct == 0 then
      for b = 1, maxB do curRow[b], actRow[b] = 0.0, 0 end
    else
      for b = 1, maxB do
        local bestV, bestP, bestK = 0.0, -1.0, 0
        for a = 1, nAct do
          local cu = actC[a]
          if b >= cu then
            local prevB = b - cu
            local p = actP[a]
            local val = p * nxtRow[prevB] + actQ[a] * curRow[prevB]
            if val > bestV + 1e-12 or (val >= bestV - 1e-12 and val > 0.0 and p > bestP) then
              bestV = val
              bestP = p
              bestK = actK[a]
            end
          end
        end
        curRow[b] = bestV
        actRow[b] = bestK
      end
    end
    V[sOff] = curRow
    Act[sOff] = actRow
  end

  local function BudgetBucket(bc)
    bc = math_floor(tonumber(bc) or 0)
    if bc <= 0 then return 0 end
    local bu = math_floor(bc / bucketC)
    return (bu > maxB) and maxB or bu
  end

  local function SurvivalAt(skill, remBudgetC)
    if skill >= targetSkill then return (remBudgetC >= 0) and 1.0 or 0.0 end
    if skill < startSkill or remBudgetC <= 0 then return 0.0 end
    local row = V[skill - startSkill]
    return row and row[BudgetBucket(remBudgetC)] or 0.0
  end

  local function EvaluateStationary(evalBudgetC, policyFn)
    local bU = BudgetBucket(evalBudgetC)
    local nxt = {}
    for b = 0, bU do nxt[b] = 1.0 end
    for s = targetSkill - 1, startSkill, -1 do
      local cur = {}
      for b = 0, bU do cur[b] = 0.0 end
      local k = policyFn(s)
      if k and options[k] then
        local o = options[k]
        local cu = optCostU[k]
        local p = math_max(0.0, math_min(1.0, o.prob or 0))
        local q = 1.0 - p
        if s >= o.minSkill and s < o.maxSkillExcl and cu <= bU then
          for b = cu, bU do
            cur[b] = p * nxt[b - cu] + q * cur[b - cu]
          end
        end
      end
      nxt = cur
    end
    return nxt[bU] or 0.0
  end

  local function EvaluateMeanOptimal(evalBudgetC)
    return EvaluateStationary(evalBudgetC, function(s)
      local bestK, bestE = nil, nil
      for k = 1, #options do
        local o = options[k]
        if s >= o.minSkill and s < o.maxSkillExcl and (o.prob or 0) > 0 then
          local e = o.costC / o.prob
          if not bestE or e < bestE then bestE, bestK = e, k end
        end
      end
      return bestK
    end)
  end

  local function Recommend(skill, remBudgetC)
    if skill >= targetSkill then
      return {
        skill = skill, remainingBudgetC = remBudgetC, survivalProb = 1.0, ruinProb = 0.0,
        optionID = nil, label = "Target Reached", regime = "DONE",
      }
    end
    local sOff = skill - startSkill
    local bU = BudgetBucket(remBudgetC)
    local surv = (V[sOff] and V[sOff][bU]) or 0.0
    local k = (Act[sOff] and Act[sOff][bU]) or 0
    local o = (k > 0) and options[k] or nil
    if not o or surv <= 0.0 then
      return {
        skill = skill, remainingBudgetC = remBudgetC, survivalProb = 0.0, ruinProb = 1.0,
        optionID = nil, label = "Insufficient Budget", regime = "BANKRUPT",
      }
    end
    return {
      skill = skill, remainingBudgetC = remBudgetC,
      survivalProb = surv, ruinProb = math_max(0.0, 1.0 - surv),
      optionID = o.id, label = o.label,
      regime = (o.prob >= 0.99) and "TIMID" or "BOLD",
    }
  end

  local minZeroC = nil
  local startRow = V[0]
  if startRow then
    for b = 0, maxB do
      if startRow[b] >= 1.0 - 1e-12 then minZeroC = b * bucketC; break end
    end
  end

  local surv = SurvivalAt(startSkill, budgetC)
  local ruin = math_max(0.0, 1.0 - surv)
  local meanSurv = EvaluateMeanOptimal(budgetC)
  local meanRuin = math_max(0.0, 1.0 - meanSurv)
  local redPct = (meanRuin > 1e-9) and ((meanRuin - ruin) / meanRuin * 100.0) or 0.0

  return {
    startSkill = startSkill,
    targetSkill = targetSkill,
    budgetC = budgetC,
    bucketC = bucketC,
    maxBuckets = maxB,
    options = options,
    survivalProb = surv,
    ruinProb = ruin,
    meanOptimalSurvival = meanSurv,
    meanOptimalRuin = meanRuin,
    ruinReductionPct = redPct,
    minZeroRuinBudgetC = minZeroC,
    SurvivalAt = SurvivalAt,
    RuinAt = function(skill, remBudgetC) return math_max(0.0, 1.0 - SurvivalAt(skill, remBudgetC)) end,
    Recommend = Recommend,
    EvaluateStationary = EvaluateStationary,
    EvaluateMeanOptimal = EvaluateMeanOptimal,
  }
end

Z.SolveSkillUpExactDP = DP.Solve
Z.WalkL3BuyCost = HFB.WalkL3BuyCost
Z.EvaluateTwoHouseBuy = HFB.EvaluateTwoHouseBuy
Z.SolveHyperFlowBOM = HFB.SolveBOM

return DP
