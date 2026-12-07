-- BarterTTC: Value-Balanced Top Trading Cycles (Shapley-Scarf) guild/group barter solver.
-- Pure Lua 5.1 (< 0.5ms): finds 2-, 3-, and 4-player zero-tax, zero-gold material swap cycles
-- across mutually included group/guild characters, sized so each leg is balanced within +/-15%.
local _, ns = ...
local L = ns.L

local BarterTTC = {}
ns.BarterTTC = BarterTTC

local DEFAULT_MAX_HOPS = 4
local DEFAULT_TOL = 0.15
local DEFAULT_MAX_CYCLES = 12

local function ShortName(key)
  if ns.DisplayName then return ns.DisplayName(key) end
  return (type(key) == "string" and key:match("^[^-]+")) or tostring(key or "?")
end

local function IsSame(a, b)
  if a == b then return true end
  return ns.IsSameChar and ns.IsSameChar(a, b) or false
end

local function IsTradeable(c, itemID)
  if not (type(itemID) == "number" and itemID > 0) then return false end
  if ns.IsBoP and ns.IsBoP(itemID) == true then return false end
  if c and c.bound and c.bound[itemID] then return false end
  return true
end

-- Collects each character's missing material wants from active profession plans, Wishlist, and Requests.
local function CollectWants(chars, priceFn)
  local wants = {}
  local function AddWant(key, itemID, qty)
    if not (key and chars[key] and type(itemID) == "number" and itemID > 0) then return end
    qty = math.floor(tonumber(qty) or 0)
    if qty <= 0 then return end
    if ns.IsBoP and ns.IsBoP(itemID) == true then return end
    local p = priceFn(itemID)
    if not (type(p) == "number" and p > 0) then return end
    wants[key] = wants[key] or {}
    wants[key][itemID] = (wants[key][itemID] or 0) + qty
  end

  -- 1. Active profession plans (c.needs[line].items).
  for key, c in pairs(chars) do
    if type(c) == "table" and type(c.needs) == "table" then
      for _, need in pairs(c.needs) do
        if type(need) == "table" and type(need.items) == "table" then
          for itemID, qty in pairs(need.items) do
            AddWant(key, itemID, qty)
          end
        end
      end
    end
  end

  -- 2. Local & remote Wishlist entries (missing reagents not already covered by bags+bank).
  local function AddWishlistFor(key, list)
    local c = chars[key]
    if not (c and type(list) == "table") then return end
    local bags, bank = c.bags or {}, c.bank or {}
    for _, e in ipairs(list) do
      if type(e) == "table" and e.spell and (e.qty or 0) > 0 then
        local r = ns.Recipes and ns.Recipes[e.spell]
        local reag = r and r[7]
        if type(reag) == "table" then
          for i = 1, #reag, 2 do
            local rid, rq = reag[i], (reag[i + 1] or 0) * e.qty
            local have = (bags[rid] or 0) + (bank[rid] or 0)
            local miss = rq - have
            if miss > 0 then AddWant(key, rid, miss) end
          end
        end
      end
    end
  end

  if ComradeCraftDB and type(ComradeCraftDB.wishlist) == "table" then
    local byChar = {}
    for _, e in ipairs(ComradeCraftDB.wishlist) do
      if type(e) == "table" and e.char and chars[e.char] then
        byChar[e.char] = byChar[e.char] or {}
        byChar[e.char][#byChar[e.char] + 1] = e
      end
    end
    for key, list in pairs(byChar) do AddWishlistFor(key, list) end
  end
  for key, c in pairs(chars) do
    if type(c) == "table" and c.peer and type(c.wishlist) == "table" then
      AddWishlistFor(key, c.wishlist)
    end
  end

  -- 3. Active craft Requests (reagents needed by the assigned crafter).
  if ComradeCraftDB and type(ComradeCraftDB.requests) == "table" then
    for _, req in pairs(ComradeCraftDB.requests) do
      if type(req) == "table" and req.to and chars[req.to]
        and (req.status == "pending" or req.status == "accepted" or req.status == "crafting")
        and req.spell and req.spell > 0 and (req.qty or 0) > 0 then
        local r = ns.Recipes and ns.Recipes[req.spell]
        local reag = r and r[7]
        if type(reag) == "table" then
          local c = chars[req.to]
          local bags, bank = c.bags or {}, c.bank or {}
          for i = 1, #reag, 2 do
            local rid, rq = reag[i], (reag[i + 1] or 0) * req.qty
            local have = (bags[rid] or 0) + (bank[rid] or 0)
            local miss = rq - have
            if miss > 0 then AddWant(req.to, rid, miss) end
          end
        end
      end
    end
  end

  return wants
end

-- Collects each character's priced tradeable surpluses (bags + bank minus own plans, reserve, and wants).
local function CollectSurplus(chars, wants, priceFn)
  local surplus, inBags = {}, {}
  for key, c in pairs(chars) do
    if type(c) == "table" then
      local seen = {}
      local bags = type(c.bags) == "table" and c.bags or {}
      local bank = type(c.bank) == "table" and c.bank or {}
      for id, n in pairs(bags) do if type(id) == "number" and (n or 0) > 0 then seen[id] = true end end
      for id, n in pairs(bank) do if type(id) == "number" and (n or 0) > 0 then seen[id] = true end end
      local cWants = wants[key]
      for id in pairs(seen) do
        if not (cWants and cWants[id] and cWants[id] > 0) and IsTradeable(c, id) then
          local p = priceFn(id)
          if type(p) == "number" and p > 0 then
            local spare
            if ns.Surplus then
              spare = ns.Surplus(c, id) or 0
            else
              local bagN = (c.bound and c.bound[id]) and 0 or (bags[id] or 0)
              local bankN = (c.bankBound and c.bankBound[id]) and 0 or (bank[id] or 0)
              local res = c.reserved and c.reserved[id] and (c.reserved[id].qty or 0) or 0
              spare = math.max(0, bagN + bankN - res)
            end
            if spare > 0 then
              surplus[key] = surplus[key] or {}
              surplus[key][id] = math.floor(spare)
              inBags[key] = inBags[key] or {}
              inBags[key][id] = math.min(math.floor(spare), (c.bound and c.bound[id]) and 0 or (bags[id] or 0))
            end
          end
        end
      end
    end
  end
  return surplus, inBags
end

-- Builds best directed transfer edge (u -> v): u sends `item` to v.
local function BuildEdges(nodes, surplus, wants, priceFn)
  local edges = {} -- edges[u][v] = { item, maxQty, unitPrice, maxVal }
  for i = 1, #nodes do
    local u = nodes[i]
    local su = surplus[u]
    if su and next(su) then
      for j = 1, #nodes do
        if i ~= j then
          local v = nodes[j]
          local wv = wants[v]
          if wv and next(wv) then
            local best
            for itemID, sq in pairs(su) do
              local wq = wv[itemID]
              if sq > 0 and wq and wq > 0 then
                local p = priceFn(itemID)
                if type(p) == "number" and p > 0 then
                  local mq = math.min(sq, wq)
                  local mv = mq * p
                  if not best or mv > best.maxVal or (mv == best.maxVal and itemID < best.item) then
                    best = { item = itemID, maxQty = mq, unitPrice = p, maxVal = mv }
                  end
                end
              end
            end
            if best then
              edges[u] = edges[u] or {}
              edges[u][v] = best
            end
          end
        end
      end
    end
  end
  return edges
end

-- Sizes bundle quantities around target value so every participant's sent vs received value
-- is within +/-tol (default 15%). Returns legs, totalValue, maxImbalance or nil.
local function SizeBalancedCycle(path, edges, inBags, tol)
  local k = #path
  local rawLegs = {}
  local minMaxVal, maxUnit = math.huge, 0
  for i = 1, k do
    local u = path[i]
    local v = path[(i % k) + 1]
    local e = edges[u] and edges[u][v]
    if not e or e.maxQty <= 0 then return nil end
    rawLegs[i] = { from = u, to = v, item = e.item, maxQty = e.maxQty, unitPrice = e.unitPrice, maxVal = e.maxVal }
    if e.maxVal < minMaxVal then minMaxVal = e.maxVal end
    if e.unitPrice > maxUnit then maxUnit = e.unitPrice end
  end

  local function TryTarget(targetVal)
    local legs, totalVal = {}, 0
    for i = 1, k do
      local rl = rawLegs[i]
      local q = math.floor(targetVal / rl.unitPrice + 0.5)
      if q < 1 then q = 1 end
      if q > rl.maxQty then q = rl.maxQty end
      local val = q * rl.unitPrice
      legs[i] = {
        from = rl.from,
        to = rl.to,
        item = rl.item,
        qty = q,
        unitPrice = rl.unitPrice,
        value = val,
        inBags = math.min(q, (inBags[rl.from] and inBags[rl.from][rl.item]) or 0),
      }
      totalVal = totalVal + val
    end
    local maxImb = 0
    for i = 1, k do
      local sent = legs[i].value
      local recv = legs[((i - 2) % k) + 1].value
      local denom = math.max(sent, recv)
      if denom <= 0 then return nil end
      local imb = math.abs(sent - recv) / denom
      if imb > tol + 1e-9 then return nil end
      if imb > maxImb then maxImb = imb end
    end
    return legs, totalVal, maxImb
  end

  local legs, totalVal, maxImb = TryTarget(minMaxVal)
  if not legs and maxUnit > minMaxVal then
    legs, totalVal, maxImb = TryTarget(maxUnit)
  end
  if not legs then return nil end

  local pathCopy = {}
  for i = 1, k do pathCopy[i] = path[i] end
  return {
    legs = legs,
    hops = k,
    totalValue = totalVal,
    ahTaxSaved = math.floor(totalVal * 0.05 + 0.5),
    maxImbalance = maxImb,
    path = pathCopy,
  }
end

-- Finds all value-balanced 2..maxHops cycles via Shapley-Scarf TTC pointing + bounded depth-4 DFS.
function BarterTTC.SolveCycles(opts)
  opts = type(opts) == "table" and opts or {}
  local priceFn = opts.priceFn or ns.PriceSource
  if type(priceFn) ~= "function" then return {} end
  local chars = opts.chars or (ns.AllChars and ns.AllChars()) or (ComradeCraftDB and ComradeCraftDB.chars) or {}
  local maxHops = math.min(DEFAULT_MAX_HOPS, math.max(2, math.floor(tonumber(opts.maxHops) or DEFAULT_MAX_HOPS)))
  local tol = tonumber(opts.tol) or DEFAULT_TOL
  local maxCycles = math.max(1, math.floor(tonumber(opts.maxCycles) or DEFAULT_MAX_CYCLES))

  local nodes = {}
  for key, c in pairs(chars) do
    if type(c) == "table" then nodes[#nodes + 1] = key end
  end
  if #nodes < 2 then return {} end
  table.sort(nodes)
  local idxOf = {}
  for i = 1, #nodes do idxOf[nodes[i]] = i end

  local wants = CollectWants(chars, priceFn)
  local surplus, inBags = CollectSurplus(chars, wants, priceFn)
  local results = {}

  local function CommitCycle(cyc)
    results[#results + 1] = cyc
    for i = 1, #cyc.legs do
      local leg = cyc.legs[i]
      if surplus[leg.from] and surplus[leg.from][leg.item] then
        surplus[leg.from][leg.item] = math.max(0, surplus[leg.from][leg.item] - leg.qty)
      end
      if inBags[leg.from] and inBags[leg.from][leg.item] then
        inBags[leg.from][leg.item] = math.max(0, inBags[leg.from][leg.item] - leg.qty)
      end
      if wants[leg.to] and wants[leg.to][leg.item] then
        wants[leg.to][leg.item] = math.max(0, wants[leg.to][leg.item] - leg.qty)
      end
    end
  end

  while #results < maxCycles do
    local edges = BuildEdges(nodes, surplus, wants, priceFn)
    local foundBest = nil

    -- Phase 1: Classic Shapley-Scarf TTC pointing (each node points to its highest-value outgoing transfer).
    local topOut = {}
    for i = 1, #nodes do
      local u = nodes[i]
      local eu = edges[u]
      if eu then
        local bestV, bestVal
        for v, e in pairs(eu) do
          if not bestV or e.maxVal > bestVal or (e.maxVal == bestVal and v < bestV) then
            bestV, bestVal = v, e.maxVal
          end
        end
        if bestV then topOut[u] = bestV end
      end
    end
    local state = {} -- 0/nil unvisited, 1 in stack, 2 done
    for i = 1, #nodes do
      local start = nodes[i]
      if not state[start] and topOut[start] then
        local stack, pos = {}, {}
        local cur = start
        while cur and not state[cur] do
          state[cur] = 1
          stack[#stack + 1] = cur
          pos[cur] = #stack
          cur = topOut[cur]
        end
        if cur and state[cur] == 1 then
          local cStart = pos[cur]
          local cLen = #stack - cStart + 1
          if cLen >= 2 and cLen <= maxHops then
            local path = {}
            for j = cStart, #stack do path[#path + 1] = stack[j] end
            local cyc = SizeBalancedCycle(path, edges, inBags, tol)
            if cyc and (not foundBest or cyc.totalValue > foundBest.totalValue
              or (cyc.totalValue == foundBest.totalValue and cyc.hops < foundBest.hops)) then
              foundBest = cyc
            end
          end
        end
        for j = 1, #stack do state[stack[j]] = 2 end
      end
    end

    -- Phase 2: Bounded canonical-start DFS (depth 2..maxHops) catches balanced cycles when top-1 edges dead-end.
    if not foundBest then
      local visited = {}
      local path = {}
      local function DFS(startIdx, u, depth)
        local eu = edges[u]
        if not eu then return end
        for v in pairs(eu) do
          local vi = idxOf[v]
          if vi == startIdx and depth >= 2 then
            local cyc = SizeBalancedCycle(path, edges, inBags, tol)
            if cyc and (not foundBest or cyc.totalValue > foundBest.totalValue
              or (cyc.totalValue == foundBest.totalValue and cyc.hops < foundBest.hops)) then
              foundBest = cyc
            end
          elseif vi and vi > startIdx and depth < maxHops and not visited[v] then
            visited[v] = true
            path[depth + 1] = v
            DFS(startIdx, v, depth + 1)
            path[depth + 1] = nil
            visited[v] = nil
          end
        end
      end
      for s = 1, #nodes do
        local u = nodes[s]
        if edges[u] then
          visited[u] = true
          path[1] = u
          DFS(s, u, 1)
          path[1] = nil
          visited[u] = nil
        end
      end
    end

    if not foundBest then break end
    CommitCycle(foundBest)
  end

  table.sort(results, function(a, b)
    if a.totalValue ~= b.totalValue then return a.totalValue > b.totalValue end
    if a.hops ~= b.hops then return a.hops < b.hops end
    return (a.path[1] or "") < (b.path[1] or "")
  end)
  return results
end

-- Returns the outgoing leg belonging to `meKey` (default current character), or nil.
function BarterTTC.MyLeg(cycle, meKey)
  if type(cycle) ~= "table" or type(cycle.legs) ~= "table" then return nil end
  meKey = meKey or (ns.CharKey and ns.CharKey())
  if not meKey then return nil end
  for i = 1, #cycle.legs do
    if IsSame(cycle.legs[i].from, meKey) then return cycle.legs[i] end
  end
  return nil
end

-- Formats a cycle path as "A -> B -> C -> A".
function BarterTTC.FormatPath(cycle)
  if type(cycle) ~= "table" or type(cycle.path) ~= "table" or #cycle.path == 0 then return "" end
  local parts = {}
  for i = 1, #cycle.path do parts[#parts + 1] = ShortName(cycle.path[i]) end
  parts[#parts + 1] = ShortName(cycle.path[1])
  return table.concat(parts, " -> ")
end

-- 1-click helper: prefills the Send Mail form for the player's outgoing leg of `cycle`.
-- NEVER calls SendMail (1 hardware click to press Send, 0 auto-send).
function BarterTTC.PrepareMail(cycle, meKey)
  local leg = BarterTTC.MyLeg(cycle, meKey)
  if not leg then
    ns.Print(L["No outgoing leg for your current character in this barter cycle."])
    return false
  end
  if not (ns.Mail and ns.Mail.PrepareItem) then return false end
  if ns.Mail.IsOpen and not ns.Mail.IsOpen() then
    ns.Print(L["Open a mailbox first."])
    return false
  end
  ns.Mail.PrepareItem(leg.to, leg.item, leg.qty)
  return true, leg
end

-- BarterTTC v2: Min-Cost Circulation with Optional Bounded C.O.D. Top-Up (330 4.1 #6) -----
-- Extends pure zero-gold TTC cycles by permitting bounded cash/C.O.D. top-up (`maxCodTopup`)
-- when discrete high-value items (e.g. Arcanite Bar vs herbs) cannot balance within +/-15%.
-- Minimizes circulation cost (postage + cash top-up friction) subject to:
--   1. Every participant's net cash imbalance |sent - recv| <= maxCodTopup
--   2. Net AH tax saved (5% of total circulation value) strictly exceeds postage cost
--   3. Preserves 100% of SolveCycles (v1) behavior when maxCodTopup == 0.
do
  local POSTAGE_PER_LEG = 30
  local DEFAULT_COD_FRICTION = 0.01 -- slight preference for balanced zero-gold swaps over cash top-ups

  local function SettleImbalances(legs)
    local net = {} -- [charKey] = sent - recv (>0 means owed C.O.D., <0 means pays C.O.D.)
    local order = {}
    for i = 1, #legs do
      local lg = legs[i]
      if net[lg.from] == nil then net[lg.from] = 0 order[#order + 1] = lg.from end
      if net[lg.to] == nil then net[lg.to] = 0 order[#order + 1] = lg.to end
      net[lg.from] = net[lg.from] + lg.value
      net[lg.to] = net[lg.to] - lg.value
    end
    table.sort(order)
    local payers, receivers = {}, {}
    local maxAbsImb = 0
    for i = 1, #order do
      local k = order[i]
      local d = math.floor(net[k] + (net[k] >= 0 and 0.5 or -0.5))
      if math.abs(d) > maxAbsImb then maxAbsImb = math.abs(d) end
      if d < 0 then
        payers[#payers + 1] = { key = k, amt = -d }
      elseif d > 0 then
        receivers[#receivers + 1] = { key = k, amt = d }
      end
    end
    local topups = {}
    local totalTopup = 0
    local pi, ri = 1, 1
    while pi <= #payers and ri <= #receivers do
      local pay, rec = payers[pi], receivers[ri]
      local xfer = math.min(pay.amt, rec.amt)
      if xfer > 0 then
        topups[#topups + 1] = { from = pay.key, to = rec.key, copper = xfer }
        totalTopup = totalTopup + xfer
        pay.amt = pay.amt - xfer
        rec.amt = rec.amt - xfer
      end
      if pay.amt <= 0 then pi = pi + 1 end
      if rec.amt <= 0 then ri = ri + 1 end
    end
    return topups, totalTopup, maxAbsImb
  end

  local function SizeCycleV2(path, edges, inBags, tol, maxCodTopup)
    local k = #path
    local rawLegs = {}
    local minMaxVal, maxMaxVal, maxUnit = math.huge, 0, 0
    for i = 1, k do
      local u = path[i]
      local v = path[(i % k) + 1]
      local e = edges[u] and edges[u][v]
      if not e or e.maxQty <= 0 then return nil end
      rawLegs[i] = { from = u, to = v, item = e.item, maxQty = e.maxQty, unitPrice = e.unitPrice, maxVal = e.maxVal }
      if e.maxVal < minMaxVal then minMaxVal = e.maxVal end
      if e.maxVal > maxMaxVal then maxMaxVal = e.maxVal end
      if e.unitPrice > maxUnit then maxUnit = e.unitPrice end
    end

    local candidates = { minMaxVal }
    if maxUnit > minMaxVal then candidates[#candidates + 1] = maxUnit end
    if maxCodTopup > 0 and maxMaxVal > minMaxVal then
      candidates[#candidates + 1] = math.min(maxMaxVal, minMaxVal + maxCodTopup)
      candidates[#candidates + 1] = maxMaxVal
    end

    local bestCyc = nil
    for ci = 1, #candidates do
      local targetVal = candidates[ci]
      local legs, totalVal = {}, 0
      for i = 1, k do
        local rl = rawLegs[i]
        local q = math.floor(targetVal / rl.unitPrice + 0.5)
        if q < 1 then q = 1 end
        if q > rl.maxQty then q = rl.maxQty end
        local val = q * rl.unitPrice
        legs[i] = {
          from = rl.from,
          to = rl.to,
          item = rl.item,
          qty = q,
          unitPrice = rl.unitPrice,
          value = val,
          inBags = math.min(q, (inBags[rl.from] and inBags[rl.from][rl.item]) or 0),
        }
        totalVal = totalVal + val
      end

      local maxRelImb = 0
      for i = 1, k do
        local sent = legs[i].value
        local recv = legs[((i - 2) % k) + 1].value
        local denom = math.max(sent, recv)
        if denom > 0 then
          local r = math.abs(sent - recv) / denom
          if r > maxRelImb then maxRelImb = r end
        end
      end

      local topups, totalTopup, maxAbsImb = SettleImbalances(legs)
      local balancedPure = (maxRelImb <= tol + 1e-9)
      local balancedCod = (maxCodTopup > 0 and maxAbsImb <= maxCodTopup + 1e-6)
      if balancedPure or balancedCod then
        local postage = k * POSTAGE_PER_LEG
        local ahTaxSaved = math.floor(totalVal * 0.05 + 0.5)
        -- If pure-balanced within tol, zero C.O.D. top-ups are required unless caller forces exact settlement.
        local effTopups = balancedPure and {} or topups
        local effTopupCopper = balancedPure and 0 or totalTopup
        local circCost = postage + math.floor(effTopupCopper * DEFAULT_COD_FRICTION + 0.5)
        local netSavings = ahTaxSaved - postage
        if netSavings > 0 then
          local score = netSavings - math.floor(effTopupCopper * DEFAULT_COD_FRICTION + 0.5)
          if not bestCyc or score > bestCyc.circulationScore
            or (score == bestCyc.circulationScore and totalVal > bestCyc.totalValue) then
            local pathCopy = {}
            for i = 1, k do pathCopy[i] = path[i] end
            bestCyc = {
              legs = legs,
              hops = k,
              totalValue = totalVal,
              ahTaxSaved = ahTaxSaved,
              postageCost = postage,
              netSavings = netSavings,
              circulationCost = circCost,
              circulationScore = score,
              maxImbalance = maxRelImb,
              maxCopperImbalance = maxAbsImb,
              codTopups = effTopups,
              totalCodTopup = effTopupCopper,
              usedCodTopup = (#effTopups > 0),
              path = pathCopy,
            }
          end
        end
      end
    end
    return bestCyc
  end

  function BarterTTC.SolveCyclesV2(opts)
    opts = type(opts) == "table" and opts or {}
    local maxCodTopup = math.max(0, math.floor(tonumber(opts.maxCodTopup) or 0))
    if maxCodTopup == 0 and opts.forceV2 ~= true then
      local v1 = BarterTTC.SolveCycles(opts)
      for i = 1, #v1 do
        local c = v1[i]
        c.codTopups = {}
        c.totalCodTopup = 0
        c.usedCodTopup = false
        c.postageCost = c.hops * POSTAGE_PER_LEG
        c.netSavings = (c.ahTaxSaved or 0) - c.postageCost
      end
      return v1
    end

    local priceFn = opts.priceFn or ns.PriceSource
    if type(priceFn) ~= "function" then return {} end
    local chars = opts.chars or (ns.AllChars and ns.AllChars()) or (ComradeCraftDB and ComradeCraftDB.chars) or {}
    local maxHops = math.min(DEFAULT_MAX_HOPS, math.max(2, math.floor(tonumber(opts.maxHops) or DEFAULT_MAX_HOPS)))
    local tol = tonumber(opts.tol) or DEFAULT_TOL
    local maxCycles = math.max(1, math.floor(tonumber(opts.maxCycles) or DEFAULT_MAX_CYCLES))

    local nodes = {}
    for key, c in pairs(chars) do
      if type(c) == "table" then nodes[#nodes + 1] = key end
    end
    if #nodes < 2 then return {} end
    table.sort(nodes)
    local idxOf = {}
    for i = 1, #nodes do idxOf[nodes[i]] = i end

    local wants = CollectWants(chars, priceFn)
    local surplus, inBags = CollectSurplus(chars, wants, priceFn)
    local results = {}

    local function Commit(cyc)
      results[#results + 1] = cyc
      for i = 1, #cyc.legs do
        local leg = cyc.legs[i]
        if surplus[leg.from] and surplus[leg.from][leg.item] then
          surplus[leg.from][leg.item] = math.max(0, surplus[leg.from][leg.item] - leg.qty)
        end
        if inBags[leg.from] and inBags[leg.from][leg.item] then
          inBags[leg.from][leg.item] = math.max(0, inBags[leg.from][leg.item] - leg.qty)
        end
        if wants[leg.to] and wants[leg.to][leg.item] then
          wants[leg.to][leg.item] = math.max(0, wants[leg.to][leg.item] - leg.qty)
        end
      end
    end

    while #results < maxCycles do
      local edges = BuildEdges(nodes, surplus, wants, priceFn)
      local foundBest = nil
      local visited, path = {}, {}
      local function DFS(startIdx, u, depth)
        local eu = edges[u]
        if not eu then return end
        for v in pairs(eu) do
          local vi = idxOf[v]
          if vi == startIdx and depth >= 2 then
            local cyc = SizeCycleV2(path, edges, inBags, tol, maxCodTopup)
            if cyc and (not foundBest or cyc.circulationScore > foundBest.circulationScore
              or (cyc.circulationScore == foundBest.circulationScore and cyc.totalValue > foundBest.totalValue)
              or (cyc.circulationScore == foundBest.circulationScore and cyc.totalValue == foundBest.totalValue and cyc.hops < foundBest.hops)) then
              foundBest = cyc
            end
          elseif vi and vi > startIdx and depth < maxHops and not visited[v] then
            visited[v] = true
            path[depth + 1] = v
            DFS(startIdx, v, depth + 1)
            path[depth + 1] = nil
            visited[v] = nil
          end
        end
      end
      for s = 1, #nodes do
        local u = nodes[s]
        if edges[u] then
          visited[u] = true
          path[1] = u
          DFS(s, u, 1)
          path[1] = nil
          visited[u] = nil
        end
      end
      if not foundBest then break end
      Commit(foundBest)
    end

    table.sort(results, function(a, b)
      if a.netSavings ~= b.netSavings then return a.netSavings > b.netSavings end
      if a.totalValue ~= b.totalValue then return a.totalValue > b.totalValue end
      if a.hops ~= b.hops then return a.hops < b.hops end
      return (a.path[1] or "") < (b.path[1] or "")
    end)
    return results
  end

  -- 1-click Mailbox helper for BarterTTC v2: attaches outgoing item and fills optional C.O.D.
  -- top-up when `leg.to` owes `meKey` a balancing top-up. NEVER calls SendMail!
  function BarterTTC.PrepareMailV2(cycle, meKey)
    local ok, leg = BarterTTC.PrepareMail(cycle, meKey)
    if not ok then return false end
    local codAmt = 0
    for i = 1, #(cycle.codTopups or {}) do
      local t = cycle.codTopups[i]
      if IsSame(t.to, leg.from) and IsSame(t.from, leg.to) then
        codAmt = codAmt + (t.copper or 0)
      end
    end
    if codAmt > 0 then
      if SendMailCODButton and SendMailCODButton.Click then pcall(SendMailCODButton.Click, SendMailCODButton) end
      if SendMailMoney and MoneyInputFrame_SetCopper then
        pcall(MoneyInputFrame_SetCopper, SendMailMoney, codAmt)
      end
    end
    return true, leg, codAmt
  end
end
