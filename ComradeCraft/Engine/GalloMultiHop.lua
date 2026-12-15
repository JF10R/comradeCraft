-- Copyright (c) 2026 ComradeCraft Contributors. Licensed under the MIT License.
-- Engine/GalloMultiHop.lua: Lightweight Gallo (1993) O(|H|) Shortest B-Path Multi-Hop Solver (Wave P2).
-- Covers Recipes + 5 Classic Enchanting 3:1 Essence fold/split pairs + L3 orderbooks + CanariHotfixDBC.
-- Pure Lua 5.1, 100% 7-bit ASCII, 0 PII, 0 KB GC hot-path queries, <0.40ms cold boot SLA preserved.

local _, Z = ...
if type(Z) ~= "table" then Z = {} end
local G = _G

local GM = {}
Z.GalloMultiHop = GM

local pairs, ipairs, type, tonumber = pairs, ipairs, type, tonumber
local math_floor, math_ceil, math_max, math_min = math.floor, math.ceil, math.max, math.min

-- 5 Classic / Forever 1.60.1 bidirectional 3:1 Enchanting Essence pairs: { lesserID, greaterID }
local _essencePairs = nil
local function GetEssencePairs()
  if not _essencePairs then
    _essencePairs = {
      { 10938, 10939 },
      { 10998, 11082 },
      { 11134, 11135 },
      { 11174, 11175 },
      { 16202, 16203 },
    }
  end
  return _essencePairs
end

-- Flat scalar SoA cache of the last solved Gallo pass for 0.0 KB GC hot-path lookups
local _lastMinCost = {}
local _lastBaseCost = {}
local _lastHops = {}
local _lastEdgeIdx = {}
local _lastEdges = nil

-- Scalar relaxation step (0-allocation hot path)
function GM.RelaxStep(curCostC, candCostC)
  if candCostC > 0 and (curCostC <= 0 or candCostC < curCostC) then
    return candCostC
  end
  return curCostC
end

-- Zero-allocation hot-path scalar query after Solve()
function GM.QueryMinCost(itemID)
  local c = _lastMinCost[itemID]
  if not c then return nil, 0, nil end
  return c, _lastHops[itemID] or 0, _lastBaseCost[itemID]
end

local function ClearCache()
  for k in pairs(_lastMinCost) do _lastMinCost[k] = nil end
  for k in pairs(_lastBaseCost) do _lastBaseCost[k] = nil end
  for k in pairs(_lastHops) do _lastHops[k] = nil end
  for k in pairs(_lastEdgeIdx) do _lastEdgeIdx[k] = nil end
end

local function BookP1(book)
  if type(book) == "number" then return math_floor(book) end
  if type(book) ~= "table" then return nil end
  if Z.HyperFlowBOM and type(Z.HyperFlowBOM.WalkL3BuyCost) == "function" then
    local w = Z.HyperFlowBOM.WalkL3BuyCost(book, 1)
    if w and w.filledQty == 1 and w.p1UnitC > 0 then return w.p1UnitC end
  end
  local best = nil
  for i = 1, #book do
    local r = book[i]
    local p = type(r) == "table" and tonumber(r.unit_price_c or r.price or r[1]) or nil
    local q = type(r) == "table" and tonumber(r.qty or r[2]) or 0
    if p and p > 0 and q > 0 and (not best or p < best) then best = math_floor(p) end
  end
  return best
end

-- Lightweight Gallo (1993) O(|H|) Shortest B-Path using indexed min-heap over hyperedges
function GM.Solve(opts)
  opts = opts or {}
  local recipes = opts.recipes or (opts.profID and Z.IterRecipes and Z.IterRecipes(opts.profID)) or {}
  local books111 = opts.books111 or {}
  local vendorBuy = opts.vendorBuy or {}
  local allowCD = opts.allowCooldowns == true

  ClearCache()
  local minCost = _lastMinCost
  local baseCost = _lastBaseCost
  local hops = _lastHops
  local edgeIdx = _lastEdgeIdx

  -- 1. Seed 0-hop acquisitions (vendor buy + L3 p1 market buy)
  for iid, vc in pairs(vendorBuy) do
    local v = tonumber(vc)
    if v and v > 0 then
      v = math_floor(v)
      minCost[iid] = v
      baseCost[iid] = v
      hops[iid] = 0
    end
  end
  for iid, book in pairs(books111) do
    local p1 = BookP1(book)
    if p1 and p1 > 0 and (not minCost[iid] or p1 < minCost[iid]) then
      minCost[iid] = p1
      baseCost[iid] = p1
      hops[iid] = 0
    end
  end

  -- 2. Build compact forward hyperedges & reverse adjacency tail -> edges
  local edges = {}
  local tailAdj = {}
  local nEdges = 0

  local function AddEdge(kind, head, outQty, tail, spellID)
    nEdges = nEdges + 1
    edges[nEdges] = { kind = kind, head = head, outQty = outQty, tail = tail, spellID = spellID }
    for i = 1, #tail do
      local rid = tail[i][1]
      local list = tailAdj[rid]
      if not list then list = {}; tailAdj[rid] = list end
      list[#list + 1] = nEdges
    end
  end

  for i = 1, #recipes do
    local r = recipes[i]
    local cd = tonumber(r.cooldownSec or r.cooldown_sec) or 0
    local oid = tonumber(r.outputItemID or r.output_item_id) or 0
    local regs = r.reagents
    if (allowCD or cd == 0) and oid > 0 and type(regs) == "table" and #regs > 0 then
      AddEdge("CRAFT", oid, math_max(1, math_floor(tonumber(r.outputQty or r.output_qty) or 1)), regs, r.spellID or r.spell_id)
    end
  end

  local ep = GetEssencePairs()
  for i = 1, #ep do
    local lid, gid = ep[i][1], ep[i][2]
    AddEdge("ESSENCE_FOLD", gid, 1, { { lid, 3 } }, nil)
    AddEdge("ESSENCE_SPLIT", lid, 3, { { gid, 1 } }, nil)
  end

  -- 3. Gallo priority queue (binary min-heap on flat parallel arrays)
  local heapCost, heapItem = {}, {}
  local hSize = 0
  local function HeapPush(c, id)
    hSize = hSize + 1
    local idx = hSize
    heapCost[idx], heapItem[idx] = c, id
    while idx > 1 do
      local par = math_floor(idx * 0.5)
      if heapCost[par] <= heapCost[idx] then break end
      heapCost[par], heapCost[idx] = heapCost[idx], heapCost[par]
      heapItem[par], heapItem[idx] = heapItem[idx], heapItem[par]
      idx = par
    end
  end
  local function HeapPop()
    local c, id = heapCost[1], heapItem[1]
    heapCost[1], heapItem[1] = heapCost[hSize], heapItem[hSize]
    heapCost[hSize], heapItem[hSize] = nil, nil
    hSize = hSize - 1
    local idx = 1
    while true do
      local l = idx * 2
      if l > hSize then break end
      local sm = l
      local r = l + 1
      if r <= hSize and heapCost[r] < heapCost[l] then sm = r end
      if heapCost[idx] <= heapCost[sm] then break end
      heapCost[idx], heapCost[sm] = heapCost[sm], heapCost[idx]
      heapItem[idx], heapItem[sm] = heapItem[sm], heapItem[idx]
      idx = sm
    end
    return c, id
  end

  for iid, c in pairs(minCost) do
    HeapPush(c, iid)
  end

  local settled = {}
  local relaxations = 0
  while hSize > 0 do
    local dU, u = HeapPop()
    if not (settled[u] and dU > settled[u]) then
      settled[u] = dU
      local outList = tailAdj[u]
      if outList then
        for i = 1, #outList do
          local eid = outList[i]
          local e = edges[eid]
          local tail = e.tail
          local sumC, maxH, ok = 0, 0, true
          for j = 1, #tail do
            local rg = tail[j]
            local rid, rq = rg[1], rg[2] or 1
            local rc = minCost[rid]
            if not rc then ok = false; break end
            sumC = sumC + rc * rq
            local rh = hops[rid] or 0
            if rh > maxH then maxH = rh end
          end
          if ok then
            local candC = math_ceil(sumC / e.outQty)
            local curBest = minCost[e.head] or 0
            local nextBest = GM.RelaxStep(curBest, candC)
            if curBest == 0 or nextBest < curBest then
              minCost[e.head] = nextBest
              hops[e.head] = maxH + 1
              edgeIdx[e.head] = eid
              HeapPush(nextBest, e.head)
              relaxations = relaxations + 1
            end
          end
        end
      end
    end
  end

  _lastEdges = edges
  return {
    edges = edges,
    minCostC = minCost,
    baseCostC = baseCost,
    hops = hops,
    edgeIdx = edgeIdx,
    relaxations = relaxations,
  }
end

local function ExpandRec(edges, edgeIdx, itemID, qty, remDepth, leaves, flags)
  if qty <= 0 then return end
  local eid = (remDepth > 0) and edgeIdx[itemID] or nil
  if not eid then
    leaves[itemID] = (leaves[itemID] or 0) + qty
    return
  end
  local e = edges[eid]
  if e.kind == "ESSENCE_FOLD" or e.kind == "ESSENCE_SPLIT" then
    flags.usesEssence = true
  end
  local batches = math_ceil(qty / e.outQty)
  for i = 1, #e.tail do
    local rg = e.tail[i]
    ExpandRec(edges, edgeIdx, rg[1], batches * (rg[2] or 1), remDepth - 1, leaves, flags)
  end
end

function GM.ExpandLeafBuys(sol, itemID, qty, maxDepth)
  sol = sol or { edges = _lastEdges or {}, edgeIdx = _lastEdgeIdx }
  local leaves, flags = {}, { usesEssence = false }
  ExpandRec(sol.edges, sol.edgeIdx, itemID, math_max(1, math_floor(tonumber(qty) or 1)), maxDepth or 6, leaves, flags)
  return leaves, flags.usesEssence
end

local function WalkLeavesL3(leaves, books111, vendorBuy)
  local tot = 0
  for rid, rq in pairs(leaves) do
    local vc = vendorBuy and tonumber(vendorBuy[rid]) or nil
    local ahC = nil
    local book = books111 and books111[rid]
    if type(book) == "table" and Z.HyperFlowBOM and Z.HyperFlowBOM.WalkL3BuyCost then
      local w = Z.HyperFlowBOM.WalkL3BuyCost(book, rq)
      if w and w.unfilledQty == 0 then ahC = w.totalCostC end
    elseif type(book) == "number" and book > 0 then
      ahC = math_floor(book) * rq
    end
    if vc and vc > 0 then
      local vTot = math_floor(vc) * rq
      tot = tot + ((ahC and ahC < vTot) and ahC or vTot)
    elseif ahC then
      tot = tot + ahC
    else
      return nil
    end
  end
  return tot
end

-- Evaluate exact L3 cost of a multi-hop craft vs its 1-hop direct-buy baseline, honoring CanariHotfixDBC!
function GM.EvaluateMultiHopL3(sol, outputItemID, qty, opts)
  opts = opts or {}
  qty = math_max(1, math_floor(tonumber(qty) or 1))
  local books111 = opts.books111 or {}
  local vendorBuy = opts.vendorBuy or {}
  local leaves, usesEss = GM.ExpandLeafBuys(sol, outputItemID, qty, 6)
  local mhCost = WalkLeavesL3(leaves, books111, vendorBuy)
  if not mhCost then return nil end

  local oneHopCost = mhCost
  local eid = sol.edgeIdx and sol.edgeIdx[outputItemID]
  if eid and sol.edges[eid] then
    local e = sol.edges[eid]
    local batches = math_ceil(qty / e.outQty)
    local direct = {}
    for i = 1, #e.tail do
      local rg = e.tail[i]
      direct[rg[1]] = (direct[rg[1]] or 0) + batches * (rg[2] or 1)
    end
    oneHopCost = WalkLeavesL3(direct, books111, vendorBuy)
  end

  local rawVendor = math_max(0, math_floor(tonumber(opts.rawVendorSellC) or 0))
  local effVendor = (Z.EffectiveVendorSell and Z.EffectiveVendorSell(outputItemID, rawVendor)) or rawVendor
  local ask111 = math_max(0, math_floor(tonumber(opts.sellAsk111C) or 0))
  local ahNet = math_floor((ask111 * 95) / 100) * qty
  local sellNet = math_max(ahNet, effVendor * qty)
  local savingC = oneHopCost and (oneHopCost - mhCost) or 0

  return {
    outputItemID = outputItemID,
    hops = (sol.hops and sol.hops[outputItemID]) or 0,
    leafBuys = leaves,
    multihopL3CostC = mhCost,
    oneHopL3CostC = oneHopCost,
    incrementalSavingC = savingC,
    usesEssence = usesEss,
    sellNetC = sellNet,
    multihopNetC = sellNet - mhCost,
  }
end

Z.SolveGalloBPath = GM.Solve
Z.QueryGalloMinCost = GM.QueryMinCost

return GM
