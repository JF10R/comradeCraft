-- Shopping: the mats a plan still misses, as an Auctionator shopping list (one list per
-- profession, replaced on each export), a TSM search text to paste, or chat text.
-- Vendor reagents are left out.
local _, ns = ...
local L = ns.L

local CALLER = "ComradeCraft"

-- Canonical profession cooldown reagents (ensures reserved CD mats already in custody are never re-listed).
local CANONICAL_CD_REAGENTS = {
  [18560] = { [14256] = 2 },             -- Mooncloth (2x Felcloth)
  [17187] = { [12359] = 1, [12363] = 1 }, -- Transmute: Arcanite
  [19566] = { [8150] = 1, [8171] = 1 },   -- Salt Shaker
  [17561] = { [7079] = 1 },               -- Transmute: Water to Air
  [17566] = { [12808] = 1 },              -- Transmute: Undeath to Water
}

local function SortShoppingList(map)
  local out = {}
  for item, n in pairs(map or {}) do
    local q = math.floor((tonumber(n) or 0) + 0.5)
    if q > 0 then out[#out + 1] = { item = item, n = q } end
  end
  table.sort(out, function(a, b)
    if a.n ~= b.n then return a.n > b.n end
    return a.item < b.item
  end)
  return out
end

local function ScanLiveBagsForShopping()
  local counts, anyItem = {}, false
  if not (C_Container and C_Container.GetContainerNumSlots) then return counts, false end
  local maxBag = (ns.GetMaxPlayerBag and ns.GetMaxPlayerBag()) or (NUM_BAG_SLOTS or 4)
  for bag = 0, maxBag do
    local nSlots = C_Container.GetContainerNumSlots(bag) or 0
    for slot = 1, nSlots do
      local info = C_Container.GetContainerItemInfo and C_Container.GetContainerItemInfo(bag, slot)
      if type(info) == "table" and tonumber(info.itemID) then
        local iid = tonumber(info.itemID)
        local qty = tonumber(info.stackCount) or 1
        if qty > 0 then
          counts[iid] = (counts[iid] or 0) + qty
          anyItem = true
        end
      elseif C_Container.GetContainerItemID then
        local iid = C_Container.GetContainerItemID(bag, slot)
        if tonumber(iid) then
          counts[tonumber(iid)] = (counts[tonumber(iid)] or 0) + 1
          anyItem = true
        end
      end
    end
  end
  return counts, anyItem
end

local function CountFreeBagSlots(opts)
  if type(opts) == "table" and opts.freeBagSlots ~= nil then
    return math.max(0, math.floor(tonumber(opts.freeBagSlots) or 0))
  end
  if not (C_Container and C_Container.GetContainerNumFreeSlots) then return nil end
  local maxBag = (ns.GetMaxPlayerBag and ns.GetMaxPlayerBag()) or (NUM_BAG_SLOTS or 4)
  local totalSlots, freeSlots = 0, 0
  for bag = 0, maxBag do
    local nSlots = C_Container.GetContainerNumSlots and (C_Container.GetContainerNumSlots(bag) or 0) or 0
    if nSlots > 0 then
      totalSlots = totalSlots + nSlots
      local okF, free = pcall(C_Container.GetContainerNumFreeSlots, bag)
      if okF and type(free) == "number" and free > 0 then
        freeSlots = freeSlots + free
      end
    end
  end
  if totalSlots <= 0 then return nil end
  return freeSlots
end

local function CollectReservedCDMats(c)
  local reserved = {}
  if type(c) ~= "table" then return reserved end
  local knownSpells = {}
  if type(c.known) == "table" then
    for k, v in pairs(c.known) do
      if type(v) == "table" then
        for sp, flag in pairs(v) do if flag == true then knownSpells[sp] = true end end
      elseif v == true then
        knownSpells[k] = true
      end
    end
  end
  if type(c.cooldowns) == "table" then
    for sp in pairs(c.cooldowns) do
      if tonumber(sp) then knownSpells[tonumber(sp)] = true end
    end
  end
  for sp in pairs(knownSpells) do
    local reag = CANONICAL_CD_REAGENTS[sp]
    if reag then
      for rid, qty in pairs(reag) do
        reserved[rid] = (reserved[rid] or 0) + qty
      end
    elseif ns.COOLDOWN_RECIPES and ns.COOLDOWN_RECIPES[sp] and ns.Recipes and ns.Recipes[sp] and type(ns.Recipes[sp][7]) == "table" then
      local r7 = ns.Recipes[sp][7]
      for j = 1, #r7, 2 do
        local rid, qty = r7[j], r7[j + 1]
        if rid and qty and qty > 0 then
          reserved[rid] = (reserved[rid] or 0) + qty
        end
      end
    end
  end
  return reserved
end

local function BuildUnifiedCustodyMap(c, key, opts)
  local custody = {}
  if type(c) ~= "table" then return custody end
  local liveBags, anyLive = {}, false
  local me = ns.CharKey and ns.CharKey() or nil
  local isSelf = (me ~= nil) and (key == me or (ns.IsSameChar and ns.IsSameChar(key, me)))
  if isSelf and (type(opts) ~= "table" or opts.skipLiveBags ~= true) then
    if type(opts) == "table" and type(opts.liveBags) == "table" then
      liveBags, anyLive = opts.liveBags, true
    else
      liveBags, anyLive = ScanLiveBagsForShopping()
    end
  end
  local seen = {}
  local function markAll(tbl)
    if type(tbl) ~= "table" then return end
    for iid in pairs(tbl) do
      local id = tonumber(iid)
      if id then seen[id] = true end
    end
  end
  markAll(c.bags); markAll(c.bank); markAll(c.mail); markAll(liveBags)
  for id in pairs(seen) do
    local bq = (type(c.bags) == "table" and tonumber(c.bags[id])) or 0
    if anyLive then
      local lq = tonumber(liveBags[id]) or 0
      if lq > bq then bq = lq end
    end
    local bkq = (type(c.bank) == "table" and tonumber(c.bank[id])) or 0
    local mq = (type(c.mail) == "table" and tonumber(c.mail[id])) or 0
    local tot = bq + bkq + mq
    if tot > 0 then custody[id] = tot end
  end
  if key and ns.InTransitFor then
    local _, tlist = ns.InTransitFor(key)
    for _, tr in ipairs(tlist or {}) do
      if tr.item and (tr.qty or 0) > 0 then
        custody[tr.item] = (custody[tr.item] or 0) + tr.qty
      end
    end
  end
  -- Optional cross-addon custody bridge via LibComradeBus (when present)
  local ls = type(LibStub) == "table" and LibStub or nil
  local bus = (ls and type(ls.GetLibrary) == "function" and select(2, pcall(ls.GetLibrary, ls, "LibComradeBus-1.0", true)))
    or (type(_G) == "table" and _G.LibComradeBus) or nil
  if type(bus) == "table" and type(bus.HasProvider) == "function" and bus.HasProvider("capital.milestone@1") then
    custody._busQuery = function(iid)
      local ok, tot = pcall(bus.Query, "capital.milestone@1", "getTotalCustodyCount", iid)
      return ok and tonumber(tot) or 0
    end
  end
  return custody
end

local function CustodyQty(custodyMap, itemID)
  local q = tonumber(custodyMap[itemID]) or 0
  if type(custodyMap._busQuery) == "function" then
    local bq = custodyMap._busQuery(itemID) or 0
    if bq > q then q = bq end
  end
  return q
end

local function ExpandStepRawAHReagents(st)
  local out = {}
  if type(st) ~= "table" or not (ns.Recipes and st.spell and ns.Recipes[st.spell]) then return out end
  local producedBySubs = {}
  for sub in pairs(st.subs or {}) do
    local sr = ns.Recipes[sub]
    if sr and sr[5] and sr[5] ~= 0 then
      producedBySubs[sr[5]] = sub
    end
  end
  local function addRecipe(spell, crafts)
    local r = ns.Recipes[spell]
    local reag = r and r[7]
    if type(reag) ~= "table" or not crafts or crafts <= 0 then return end
    for j = 1, #reag, 2 do
      local item, cnt = reag[j], reag[j + 1]
      if item and cnt and cnt > 0 and not producedBySubs[item] and not (ns.IsVendorItem and ns.IsVendorItem(item)) then
        out[item] = (out[item] or 0) + cnt * crafts
      end
    end
  end
  addRecipe(st.spell, st.crafts or 0)
  for sub, subCrafts in pairs(st.subs or {}) do
    addRecipe(sub, subCrafts)
  end
  return out
end

-- Pure: mats to buy for one profession need, biggest count first: { { item, n } }.
function ns.ShoppingItems(need)
  return SortShoppingList(need and need.items or {})
end

-- Builds Rolling Wave 1 (or fullPath when opts.fullPath == true) shopping list & programmatic wave metadata:
--   waveCost, fullCost, cappedByBudget, cappedByBags, cappedBySkill, targetSkillReached.
-- Nets unified custody (bags + bank + mail) and never re-lists reserved CD mats already in custody.
function ns.BuildRollingWaveShopping(key, line, opts)
  opts = type(opts) == "table" and opts or {}
  local c = ns.AllChars()[key]
  local need = c and c.needs and c.needs[line]
  if not need then return nil end

  local fullPath = (opts.fullPath == true) or (opts.unlimited == true)
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local function unitPrice(itemID)
    if type(opts.priceFn) == "function" then
      local p = tonumber(opts.priceFn(itemID))
      if p and p >= 0 then return p end
    end
    local p = (ns.BuyCost and ns.BuyCost(itemID, 1)) or (ns.PriceSource and ns.PriceSource(itemID))
      or (ns.ItemValue and ns.ItemValue(itemID)) or 0
    return math.max(0, tonumber(p) or 0)
  end
  local function stackSize(itemID)
    if type(opts.stackSizeFn) == "function" then
      local s = tonumber(opts.stackSizeFn(itemID))
      if s and s >= 1 then return math.floor(s) end
    end
    if type(get) == "function" then
      local ok, _, _, _, _, _, _, _, stk = pcall(get, itemID)
      if ok and tonumber(stk) and tonumber(stk) >= 1 then return math.floor(tonumber(stk)) end
    end
    return 20
  end

  local profRank, profTarget
  for _, p in pairs(c.professions or {}) do
    if p.skillLine == line then
      profRank = tonumber(p.rank)
      profTarget = ns.TargetFor and ns.TargetFor(c, p) or tonumber(p.max)
      break
    end
  end
  local startSkill = tonumber(need.rank) or profRank or (need.plan and need.plan[1] and need.plan[1].from) or 0
  local targetSkill = tonumber(need.target) or profTarget or tonumber(need.overReached) or tonumber(need.reached) or startSkill
  local waveSkillStep = math.max(1, math.floor(tonumber(opts.waveSkillStep) or 15))
  local waveSkillCap = math.min(targetSkill, startSkill + waveSkillStep)

  local budget
  if fullPath then
    budget = nil
  elseif opts.budget ~= nil then
    budget = math.max(0, math.floor(tonumber(opts.budget) or 0))
  elseif ns.BudgetFor then
    budget = ns.BudgetFor(key, need.name, opts)
  end
  local freeBagSlots = CountFreeBagSlots(opts)
  local maxBagSlots = (not fullPath and freeBagSlots ~= nil) and math.max(1, freeBagSlots - 2) or nil

  local custodyMap = BuildUnifiedCustodyMap(c, key, opts)
  local reservedCD = CollectReservedCDMats(c)

  -- Combine plan + overPlan steps for full-path accounting
  local allSteps = {}
  for _, st in ipairs(need.plan or {}) do allSteps[#allSteps + 1] = st end
  for _, st in ipairs(need.overPlan or {}) do allSteps[#allSteps + 1] = st end

  -- If need was truncated by budget without overPlan cached, simulate full path non-destructively
  local simFullItems = nil
  if (#allSteps == 0 or (need.overReached or need.reached or startSkill) < targetSkill)
    and ns.SimulateShoppingPlan and (fullPath or need.reason == "budget") then
    local sim = ns.SimulateShoppingPlan(key, line, targetSkill, need.mode, { fullPath = true, unlimited = true })
    if type(sim) == "table" and type(sim.entries) == "table" and #sim.entries > 0 then
      simFullItems = {}
      for _, ent in ipairs(sim.entries) do
        if not ent.isVendor and not ent.isPattern and ent.item_id and (ent.qty or 0) > 0 then
          simFullItems[ent.item_id] = (simFullItems[ent.item_id] or 0) + ent.qty
        end
      end
    end
  end

  local function applyCDGuard(itemID, rawNeed, grossFromSteps)
    local q = math.max(0, math.floor((tonumber(rawNeed) or 0) + 0.5))
    local cdReq = reservedCD[itemID] or 0
    if q > 0 and cdReq > 0 then
      local held = CustodyQty(custodyMap, itemID)
      if held >= cdReq and (grossFromSteps or 0) <= held then
        return 0
      end
    end
    return q
  end

  local function calcCostAndSlots(qtyMap)
    local cost, slots = 0, 0
    for iid, q in pairs(qtyMap) do
      if q > 0 then
        cost = cost + q * unitPrice(iid)
        slots = slots + math.ceil(q / stackSize(iid))
      end
    end
    return math.floor(cost + 0.5), slots
  end

  -- 1. Compute full-path missing map and fullCost
  local fullToBuy = {}
  local fullGrossMap = {}
  if #allSteps > 0 and ns.Recipes and next(ns.Recipes) ~= nil then
    for _, st in ipairs(allSteps) do
      local raw = ExpandStepRawAHReagents(st)
      for iid, amt in pairs(raw) do
        fullGrossMap[iid] = (fullGrossMap[iid] or 0) + amt
      end
    end
    if next(fullGrossMap) ~= nil then
      for iid, amt in pairs(fullGrossMap) do
        local needQ = math.ceil(amt - 1e-9)
        local miss = math.max(0, needQ - CustodyQty(custodyMap, iid))
        miss = applyCDGuard(iid, miss, needQ)
        if miss > 0 then fullToBuy[iid] = miss end
      end
    end
  end
  if next(fullToBuy) == nil then
    local srcMap = simFullItems or (need.items or {})
    local haveMap = (not simFullItems and type(need.have) == "table") and need.have or {}
    for iid, rawQ in pairs(srcMap) do
      if (rawQ or 0) > 0 and not (ns.IsVendorItem and ns.IsVendorItem(iid)) then
        local extraCustody = math.max(0, CustodyQty(custodyMap, iid) - (tonumber(haveMap[iid]) or 0))
        local miss = math.max(0, math.floor(rawQ + 0.5) - extraCustody)
        miss = applyCDGuard(iid, miss, 0)
        if miss > 0 then fullToBuy[iid] = miss end
      end
    end
  elseif simFullItems then
    for iid, sq in pairs(simFullItems) do
      local miss = applyCDGuard(iid, sq, fullGrossMap[iid] or sq)
      if miss > (fullToBuy[iid] or 0) then fullToBuy[iid] = miss end
    end
  end

  local fullCost, fullSlots = calcCostAndSlots(fullToBuy)
  local fullList = SortShoppingList(fullToBuy)

  if fullPath then
    return fullList, {
      waveCost = fullCost,
      fullCost = fullCost,
      cappedByBudget = false,
      cappedByBags = false,
      cappedBySkill = false,
      targetSkillReached = math.max(need.overReached or 0, need.reached or 0, targetSkill),
      startSkill = startSkill,
      fullTargetSkill = targetSkill,
      budget = nil,
      freeBagSlots = freeBagSlots,
      maxBagSlots = nil,
      usedBagSlots = fullSlots,
      fullPath = true,
      items = fullList,
    }
  end

  -- 2. Rolling Wave 1 accumulation: stop at budget, freeBagSlots - 2, or +15 skill milestone
  local waveToBuy = {}
  local waveCost, waveSlots = 0, 0
  local cappedByBudget, cappedByBags, cappedBySkill = false, false, false
  local reachedSkill = startSkill

  if #allSteps > 0 and next(fullGrossMap) ~= nil then
    local curGross = {}
    local stopped = false
    local firstBlockedToBuy = nil
    for _, st in ipairs(allSteps) do
      if stopped then break end
      local sFrom = tonumber(st.from) or reachedSkill
      local sTo = tonumber(st.to) or (sFrom + 1)
      local span = math.max(1, sTo - sFrom)
      local stepRaw = ExpandStepRawAHReagents(st)
      for pt = sFrom, sTo - 1 do
        if pt >= waveSkillCap then
          cappedBySkill = true
          stopped = true
          break
        end
        local nextGross = {}
        for iid, amt in pairs(curGross) do nextGross[iid] = amt end
        for iid, amt in pairs(stepRaw) do
          nextGross[iid] = (nextGross[iid] or 0) + (amt / span)
        end
        local nextToBuy = {}
        for iid, amt in pairs(nextGross) do
          local needQ = math.ceil(amt - 1e-9)
          local miss = math.max(0, needQ - CustodyQty(custodyMap, iid))
          miss = applyCDGuard(iid, miss, needQ)
          if miss > 0 then nextToBuy[iid] = miss end
        end
        local nextCost, nextSlots = calcCostAndSlots(nextToBuy)
        if budget ~= nil and nextCost > budget then
          cappedByBudget = true
          firstBlockedToBuy = nextToBuy
          stopped = true
          break
        end
        if maxBagSlots ~= nil and nextSlots > maxBagSlots then
          cappedByBags = true
          firstBlockedToBuy = nextToBuy
          stopped = true
          break
        end
        curGross = nextGross
        waveToBuy = nextToBuy
        waveCost = nextCost
        waveSlots = nextSlots
        reachedSkill = pt + 1
      end
    end
    -- If even the very first skill point exceeded budget/bags while budget > 0, take the largest affordable/fittable slice
    if next(waveToBuy) == nil and firstBlockedToBuy and (budget == nil or budget > 0) then
      local sortedFirst = SortShoppingList(firstBlockedToBuy)
      for _, e in ipairs(sortedFirst) do
        local q = e.n
        local u = unitPrice(e.item)
        local stk = stackSize(e.item)
        if budget ~= nil and u > 0 then
          local qB = math.floor(math.max(0, budget - waveCost) / u)
          if qB < q then q = qB; cappedByBudget = true end
        end
        if maxBagSlots ~= nil then
          local qS = math.max(0, maxBagSlots - waveSlots) * stk
          if qS < q then q = qS; cappedByBags = true end
        end
        if q > 0 then
          waveToBuy[e.item] = q
          waveCost, waveSlots = calcCostAndSlots(waveToBuy)
        end
      end
    end
  else
    -- Fallback when plan steps are unavailable (item-only need table): apply skill-wave, budget & bag-slot caps
    local skillScale = 1.0
    if targetSkill > startSkill and (targetSkill - startSkill) > waveSkillStep then
      skillScale = waveSkillStep / (targetSkill - startSkill)
      cappedBySkill = true
      reachedSkill = waveSkillCap
    else
      reachedSkill = targetSkill
    end
    for _, e in ipairs(fullList) do
      local q = math.max(1, math.ceil(e.n * skillScale))
      local u = unitPrice(e.item)
      local stk = stackSize(e.item)
      if budget ~= nil and u > 0 then
        local remB = math.max(0, budget - waveCost)
        local qB = math.floor(remB / u)
        if qB < q then
          q = qB
          cappedByBudget = true
        end
      end
      if maxBagSlots ~= nil then
        local remS = math.max(0, maxBagSlots - waveSlots)
        local qS = remS * stk
        if qS < q then
          q = qS
          cappedByBags = true
        end
      end
      if q > 0 then
        waveToBuy[e.item] = q
        waveCost, waveSlots = calcCostAndSlots(waveToBuy)
      end
    end
    if cappedByBudget or cappedByBags then
      local ratio = (fullCost > 0) and math.min(1.0, waveCost / fullCost) or 0
      reachedSkill = math.min(waveSkillCap, startSkill + math.floor((targetSkill - startSkill) * ratio))
    end
  end

  local waveList = SortShoppingList(waveToBuy)
  local meta = {
    waveCost = waveCost,
    fullCost = fullCost,
    cappedByBudget = cappedByBudget,
    cappedByBags = cappedByBags,
    cappedBySkill = cappedBySkill,
    targetSkillReached = reachedSkill,
    startSkill = startSkill,
    fullTargetSkill = targetSkill,
    budget = budget,
    freeBagSlots = freeBagSlots,
    maxBagSlots = maxBagSlots,
    usedBagSlots = waveSlots,
    fullPath = false,
    items = waveList,
  }
  return waveList, meta
end

local function Api()
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  return api and api.CreateShoppingList and api.ConvertToSearchString and api or nil
end
function ns.CanExportShopping() return Api() ~= nil end

-- Pure: "<profession> (131-175)" when `ranged`, else "<profession>". The Auctionator list is
-- "ComradeCraft: " .. this; a ranged name is only used when the previous list can be deleted.
function ns.ShoppingListLabel(need, rank, ranged)
  if not (ranged and need and rank and need.target) then return need and need.name end
  return ("%s (%d-%d)"):format(need.name, rank, need.target)
end

-- Creates (or replaces) the Auctionator list "ComradeCraft: <profession>". Items whose name
-- the client has not cached yet are skipped. Bounded by default to Rolling Wave 1 (liquidGold - reserve,
-- freeBagSlots - 2, +15 skill); pass opts.fullPath = true for full-path export.
-- Returns exported, skipped, label, waveMeta (nil without Auctionator).
function ns.ExportShopping(key, line, opts)
  local api = Api()
  local c = ns.AllChars()[key]
  local need = c and c.needs and c.needs[line]
  if not (api and need) then return nil end
  local waveItems, waveMeta = ns.BuildRollingWaveShopping(key, line, opts)
  waveItems = waveItems or ns.ShoppingItems(need)
  if waveMeta then
    need.lastWave = waveMeta
    ns.lastShoppingWave = waveMeta
  end
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local strings, skipped = {}, 0
  for _, e in ipairs(waveItems) do
    local name = get(e.item)
    if not name then
      skipped = skipped + 1
    else
      local ok, s = pcall(api.ConvertToSearchString, CALLER, { searchString = name, isExact = true, quantity = e.n })
      if ok and type(s) == "string" then
        strings[#strings + 1] = s
      else
        ns.Log(("shopping: ConvertToSearchString failed for %d: %s"):format(e.item, tostring(s)))
        return nil
      end
    end
  end
  local rank
  for _, p in pairs(c.professions or {}) do if p.skillLine == line then rank = p.rank end end
  local label = ns.ShoppingListLabel(need, rank, api.DeleteShoppingList ~= nil)
  if #strings == 0 then return 0, skipped, label, waveMeta end
  -- With the range in the name, each export would add a list: delete the previous one first.
  ComradeCraftDB.shopLists = ComradeCraftDB.shopLists or {}
  local slot = key .. ":" .. line
  local listName = "ComradeCraft: " .. label
  -- Avoid colliding with another character's list of the same profession/label.
  for otherSlot, otherName in pairs(ComradeCraftDB.shopLists) do
    if otherSlot ~= slot and otherName == listName then
      listName = "ComradeCraft: " .. ns.DisplayName(key) .. " - " .. label
      break
    end
  end
  local prev = ComradeCraftDB.shopLists[slot]
  if prev and prev ~= listName and api.DeleteShoppingList then
    local sharedPrev = false
    for otherSlot, otherName in pairs(ComradeCraftDB.shopLists) do
      if otherSlot ~= slot and otherName == prev then sharedPrev = true break end
    end
    if not sharedPrev then
      local okD, errD = pcall(api.DeleteShoppingList, CALLER, prev)
      if not okD then ns.Log(("shopping: delete %s failed: %s"):format(prev, tostring(errD))) end
    end
  end
  local ok, err = pcall(api.CreateShoppingList, CALLER, listName, strings)
  if ok then ComradeCraftDB.shopLists[slot] = listName end
  ns.Log(("shopping: %s -> %s (%d items, %d skipped)%s"):format(listName, ok and "ok" or "error",
    #strings, skipped, ok and "" or (" " .. tostring(err))))
  if not ok then return nil end
  return #strings, skipped, label, waveMeta
end

-- Pure: TSM Shopping search text, e.g. "Linen Cloth/exact/x124;Wool Cloth/exact/x60" (TSM
-- splits searches on ";", "/xN" = max quantity). TSM has no API to create lists or groups.
-- Returns the text and how many items were skipped (name not cached, or with / or ;).
function ns.TSMSearchString(items, nameOf)
  local parts, skipped = {}, 0
  for _, e in ipairs(items) do
    local name = nameOf(e.item)
    if name and not name:find("[/;]") then
      parts[#parts + 1] = ("%s/exact/x%d"):format(name, e.n)
    else
      skipped = skipped + 1
    end
  end
  return table.concat(parts, ";"), skipped
end

function ns.CanTSMShopping() return TSM_API ~= nil end
function ns.CanShop() return ns.CanExportShopping() or ns.CanTSMShopping() end

-- TSM groups, one per import: "ComradeCraft`<character>`<profession> <from>-<to>" (TSM
-- separates group levels with `), so names never collide and deleting "ComradeCraft" in TSM
-- removes them all. Pure: the text TSM's Groups > Import accepts ("group:<path>,i:1,i:2").
local GROUP_ROOT = "ComradeCraft"
function ns.TSMGroupPath(char, profession, from, to)
  return ("%s`%s`%s %d-%d"):format(GROUP_ROOT, char, profession, from, to)
end
function ns.TSMGroupString(path, items)
  local parts = { "group:" .. path:gsub(",", "``") }
  for _, e in ipairs(items) do parts[#parts + 1] = "i:" .. e.item end
  return table.concat(parts, ",")
end

-- Pure: which of our groups are superfluous. TSM's API is read-only (no delete, no edit),
-- so they are reported. `groups` = { [path] = { itemIDs } }; `needOf(char, prof, item)`.
-- Stale = no item still needed, or a newer import (higher start rank) of the same char+prof.
-- Returns { { path, reason = "done"|"replaced" } }, sorted by path.
function ns.TSMStaleGroups(groups, needOf)
  local latest, parsed = {}, {}
  for path in pairs(groups) do
    local char, prof, from = path:match("^" .. GROUP_ROOT .. "`([^`]+)`(.+) (%d+)%-%d+$")
    if char then
      parsed[path] = { char = char, prof = prof, from = tonumber(from) }
      local k = char .. "`" .. prof
      latest[k] = math.max(latest[k] or 0, tonumber(from))
    end
  end
  local out = {}
  for path, g in pairs(parsed) do
    local useful = false
    for _, id in ipairs(groups[path]) do
      if needOf(g.char, g.prof, id) then useful = true end
    end
    if not useful then
      out[#out + 1] = { path = path, reason = "done" }
    elseif g.from < latest[g.char .. "`" .. g.prof] then
      out[#out + 1] = { path = path, reason = "replaced" }
    end
  end
  table.sort(out, function(x, y) return x.path < y.path end)
  return out
end

-- Our groups as TSM has them now: { [path] = { itemIDs } }.
local function ReadTSMGroups()
  local groups = {}
  if not (TSM_API and TSM_API.GetGroupPaths and TSM_API.GetGroupItems) then return groups end
  local ok, paths = pcall(TSM_API.GetGroupPaths, {})
  for _, path in ipairs(ok and paths or {}) do
    if path:find("^" .. GROUP_ROOT .. "`") then
      local ok2, items = pcall(TSM_API.GetGroupItems, path, false, {})
      local ids = {}
      for _, str in ipairs(ok2 and items or {}) do
        local id = tonumber(str:match("^i:(%d+)"))
        if id then ids[#ids + 1] = id end
      end
      if #ids > 0 then groups[path] = ids end
    end
  end
  return groups
end

local function CharNeeds(char, prof, item)
  local charLow = type(char) == "string" and char:lower() or ""
  local all = ns.AllChars()
  local uniqueFirstKey = nil
  if not charLow:find(" ", 1, true) and charLow ~= "" then
    for key in pairs(all) do
      local short = (key:match("^[^-]+") or key)
      if (short:match("^%S+") or ""):lower() == charLow then
        uniqueFirstKey = (uniqueFirstKey == nil) and key or false
      end
    end
  end
  for key, c in pairs(all) do
    local short = (key:match("^[^-]+") or key)
    local disp = ns.DisplayName and ns.DisplayName(key) or short
    local match = short == char or disp == char or short:lower() == charLow or disp:lower() == charLow
      or (uniqueFirstKey == key)
    if match then
      for _, need in pairs(c.needs or {}) do
        if type(need) == "table" and need.name == prof and type(need.items) == "table" and (need.items[item] or 0) > 0 then
          return true
        end
      end
    end
  end
  return false
end

function ns.StaleTSMGroupsText()
  local lines = {}
  for _, g in ipairs(ns.TSMStaleGroups(ReadTSMGroups(), CharNeeds)) do
    local name = g.path:gsub("`", " > ")
    lines[#lines + 1] = (g.reason == "done" and L["TSM group \"%s\": everything bought, delete it in TSM (Groups, right-click)."]
      or L["TSM group \"%s\": replaced by a newer one, delete it in TSM (Groups, right-click)."]):format(name)
  end
  return lines
end

-- Copy window: TSM search text and group import text, each selected on click.
local copy
local COPY_W = 520

local function CopyLabel(parent)
  local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  fs:SetWidth(COPY_W - 32)
  fs:SetJustifyH("LEFT")
  return fs
end

local function CopyBox(parent)
  local eb = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
  eb:SetSize(COPY_W - 44, 20)
  eb:SetAutoFocus(false)
  eb:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
  eb:SetScript("OnEscapePressed", function() parent:Hide() end)
  eb:SetScript("OnTextChanged", function(self, user) if user then self:SetText(self.value or "") self:HighlightText() end end)
  return eb
end

local function CreateCopy()
  copy = CreateFrame("Frame", "ComradeCraftCopyFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  copy:SetWidth(COPY_W)
  copy:SetPoint("CENTER", 0, 120)
  copy:SetFrameStrata("DIALOG")
  copy:SetToplevel(true)
  copy:EnableMouse(true)
  copy:SetMovable(true)
  copy:RegisterForDrag("LeftButton")
  copy:SetScript("OnDragStart", copy.StartMoving)
  copy:SetScript("OnDragStop", copy.StopMovingOrSizing)
  -- Solid color background (opaque whatever textures exist), gold tooltip border.
  local solid = copy:CreateTexture(nil, "BACKGROUND", nil, -8)
  solid:SetPoint("TOPLEFT", 4, -4)
  solid:SetPoint("BOTTOMRIGHT", -4, 4)
  solid:SetColorTexture(0.06, 0.05, 0.04, 0.97)
  if copy.SetBackdrop then
    copy:SetBackdrop({ edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 16,
      insets = { left = 4, right = 4, top = 4, bottom = 4 } })
    copy:SetBackdropBorderColor(1, 0.82, 0, 1)
  end
  copy.title = copy:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  copy.title:SetPoint("TOPLEFT", 16, -14)
  copy.title:SetText(L["TSM shopping (Ctrl+C to copy)"])
  copy.close = CreateFrame("Button", nil, copy, "UIPanelCloseButton")
  copy.close:SetPoint("TOPRIGHT", -2, -2)
  copy.searchLabel, copy.search = CopyLabel(copy), CopyBox(copy)
  copy.groupLabel, copy.group = CopyLabel(copy), CopyBox(copy)
  copy.searchLabel:SetText(L["Search: paste in the search box of TSM's Shopping tab."])
  copy.groupLabel:SetText(L["Group: TSM, Groups, Import. Quantities are in the search above (recomputed on each click)."])
  copy.warn = copy:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  copy.warn:SetWidth(COPY_W - 32)
  copy.warn:SetJustifyH("LEFT")
  if UISpecialFrames then tinsert(UISpecialFrames, "ComradeCraftCopyFrame") end
end

-- Stacks label, box, label, box, warnings from the top; the height follows the text.
local function LayoutCopy()
  local y = -42
  for _, pair in ipairs({ { copy.searchLabel, copy.search }, { copy.groupLabel, copy.group } }) do
    pair[1]:ClearAllPoints()
    pair[1]:SetPoint("TOPLEFT", 16, y)
    y = y - (pair[1]:GetStringHeight() or 12) - 4
    pair[2]:ClearAllPoints()
    pair[2]:SetPoint("TOPLEFT", 22, y)
    y = y - 28
  end
  copy.warn:ClearAllPoints()
  copy.warn:SetPoint("TOPLEFT", 16, y)
  local wh = (copy.warn:GetText() or "") ~= "" and ((copy.warn:GetStringHeight() or 12) + 8) or 0
  copy:SetHeight(-y + wh + 12)
end

local function ShowCopy(search, group, warnings)
  if not copy then CreateCopy() end
  copy.search.value, copy.group.value = search, group
  copy.search:SetText(search)
  copy.group:SetText(group)
  copy.warn:SetText(#warnings > 0 and ("|cffff9933" .. table.concat(warnings, "\n") .. "|r") or "")
  LayoutCopy()
  copy:Show()
  copy.search:SetFocus()
end

-- The Shopping list button: Auctionator list and/or TSM texts, whichever is loaded.
function ns.ShoppingAction(key, line, opts)
  if ns.CanExportShopping() then ns.ExportShoppingVerbose(key, line, opts) end
  if ns.CanTSMShopping() then
    local c = ns.AllChars()[key]
    local need = c and c.needs and c.needs[line]
    local items, waveMeta = ns.BuildRollingWaveShopping(key, line, opts)
    items = items or ns.ShoppingItems(need)
    if waveMeta and need then
      need.lastWave = waveMeta
      ns.lastShoppingWave = waveMeta
    end
    local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local text, skipped = ns.TSMSearchString(items, function(id) return (get(id)) end)
    ns.Log(("shopping: TSM search text, %d chars, %d skipped"):format(#text, skipped))
    if #items == 0 then
      ns.Print(L["Nothing to buy."])
    else
      local first = need.plan and need.plan[1]
      local fromSkill = (first and first.from) or need.reached or 0
      local toSkill = (waveMeta and waveMeta.targetSkillReached) or need.reached or 0
      local path = ns.TSMGroupPath(ns.DisplayName and ns.DisplayName(key) or (key:match("^[^-]+") or key),
        need.name or "?", fromSkill, toSkill)
      ShowCopy(text, ns.TSMGroupString(path, items), ns.StaleTSMGroupsText())
    end
  end
end

-- Any list of items to buy ({ { item, n } }): Auctionator list "ComradeCraft: <label>"
-- (replaced each time), TSM search text, or the list in chat without either.
function ns.ShopItems(label, items)
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local api = Api()
  if api then
    local strings = {}
    for _, e in ipairs(items) do
      local name = get(e.item)
      local ok, str -- not `name and pcall(...)`: `and` keeps only pcall's first value
      if name then ok, str = pcall(api.ConvertToSearchString, CALLER, { searchString = name, isExact = true, quantity = e.n }) end
      if ok and type(str) == "string" then strings[#strings + 1] = str end
    end
    local listName = "ComradeCraft: " .. label
    if #strings > 0 and api.DeleteShoppingList then pcall(api.DeleteShoppingList, CALLER, listName) end
    local ok = #strings > 0 and pcall(api.CreateShoppingList, CALLER, listName, strings)
    if ok then ns.Print(L["Auctionator shopping list ready: %s (%d items)."]:format(listName, #strings)) end
  end
  if ns.CanTSMShopping() then
    local text = ns.TSMSearchString(items, function(id) return (get(id)) end)
    ShowCopy(text, "", {})
  elseif not api then
    local parts = {}
    for _, e in ipairs(items) do parts[#parts + 1] = ("%dx %s"):format(e.n, get(e.item) or ("#" .. e.item)) end
    ns.Print(("%s: %s"):format(label, table.concat(parts, ", ")))
  end
end

-- At the auction house: one reminder per session about ComradeCraft groups TSM still keeps.
local reminded = false
-- Real deposits: recorded per item when you post (also through TSM or Auctionator, which use
-- the same game functions). Others are estimated (ns.AuctionDeposit).
-- Stored on the 2 h faction-AH basis (duration 1/2/3 = 2/8/24 h = x1/x4/x12, confirmed in game;
-- neutral AH x5), never below 1c.
local DEPOSIT_MULT = { 1, 4, 12 }
local function LearnDeposit(item, deposit, qty, duration, neutral)
  if not (ComradeCraftDB and item and deposit and deposit > 0 and qty and qty > 0) then return end
  if neutral == nil then neutral = ns.IsNeutralAH() end
  local per = math.max(1, math.floor(deposit / (DEPOSIT_MULT[duration] or 1) / (neutral and 5 or 1) / qty))
  ComradeCraftDB.deposits = ComradeCraftDB.deposits or {}
  ComradeCraftDB.deposits[item] = per
  local p = ns.ItemPrices and ns.ItemPrices[item]
  ns.Log(("deposit: item %d x%d -> %d each (merchant %s)"):format(item, qty, per, tostring(p and p[1])))
end
ns.LearnDeposit = LearnDeposit

if hooksecurefunc and C_AuctionHouse then
  if C_AuctionHouse.PostItem and C_AuctionHouse.CalculateItemDeposit then
    hooksecurefunc(C_AuctionHouse, "PostItem", function(loc, duration, qty)
      local ok, dep = pcall(C_AuctionHouse.CalculateItemDeposit, loc, duration, qty)
      local okI, item = pcall(C_Item.GetItemID, loc)
      if ok and okI then LearnDeposit(item, dep, qty, duration) end
    end)
  end
  if C_AuctionHouse.PostCommodity and C_AuctionHouse.CalculateCommodityDeposit then
    hooksecurefunc(C_AuctionHouse, "PostCommodity", function(loc, duration, qty)
      local okI, item = pcall(C_Item.GetItemID, loc)
      local ok, dep = pcall(C_AuctionHouse.CalculateCommodityDeposit, okI and item, duration, qty)
      if ok and okI then LearnDeposit(item, dep, qty, duration) end
    end)
  end
end
if hooksecurefunc and PostAuction and GetAuctionDeposit and GetAuctionSellItemInfo then
  -- Legacy AH: the item sits in the sell slot until the post goes through.
  hooksecurefunc("PostAuction", function(bid, buyout, runTime, stackSize)
    local item = select(10, GetAuctionSellItemInfo())
    local ok, dep = pcall(GetAuctionDeposit, runTime, bid, buyout, stackSize, 1)
    if ok then LearnDeposit(item, dep, stackSize, runTime) end
  end)
end

ns.On("AUCTION_HOUSE_SHOW", function()
  if reminded or not ComradeCraftDB then return end
  reminded = true
  for _, l in ipairs(ns.StaleTSMGroupsText()) do ns.Print(l) end
end)

-- Exports and tells the player what happened.
function ns.ExportShoppingVerbose(key, line, opts)
  local need = ns.AllChars()[key] and ns.AllChars()[key].needs and ns.AllChars()[key].needs[line]
  local n, skipped, label, waveMeta = ns.ExportShopping(key, line, opts)
  if not n then
    ns.Print(L["Could not create the Auctionator list (see /comrade log)."])
  elseif n == 0 and skipped > 0 then
    ns.Print(L["%d not cached yet; try again in a moment."]:format(skipped))
  elseif n == 0 then
    ns.Print(L["Nothing to buy for %s."]:format(need and need.name or "?"))
  else
    ns.Print(L["Auctionator list \"ComradeCraft: %s\" created: %d items. Open the Shopping tab at the auction house."]
      :format(label or need.name, n) .. (skipped > 0 and (" " .. L["%d not cached yet; try again in a moment."]:format(skipped)) or ""))
  end
  return n, skipped, label, waveMeta
end

-- /comrade shop [profession]: lists what to buy (and exports it when Auctionator is loaded).
ns.commands.shop = function(rest)
  local key = ns.CharKey()
  local c = ns.CharData()
  ns.UpdateNeeds(c)
  local filter = (rest or ""):lower()
  local any = false
  for line, need in pairs(c.needs or {}) do
    if filter == "" or need.name:lower():find(filter, 1, true) then
      local items = ns.ShoppingItems(need)
      if #items > 0 then
        any = true
        local parts, total, complete = {}, 0, true
        for _, e in ipairs(items) do
          parts[#parts + 1] = ("%s x%d"):format(ns.ItemName(e.item), e.n)
          local v = ns.BuyCost(e.item, e.n)
          if v then total = total + v else complete = false end
        end
        local cost = ns.PriceSource and (" (" .. ns.CostText(total, complete) .. ")") or ""
        ns.Print(("%s%s: %s"):format(need.name, cost, table.concat(parts, ", ")))
        if ns.CanShop() then ns.ShoppingAction(key, line) end
      end
    end
  end
  if not any then ns.Print(L["Nothing to buy."]) end
end
