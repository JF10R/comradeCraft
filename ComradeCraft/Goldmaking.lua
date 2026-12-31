-- Goldmaking: what a craft really costs (buy each mat or craft it yourself, recursively), which
-- known recipes earn the most per day at the AH's pace, and unlearned recipes worth buying.
-- Prices: ns.PriceSource (live scans, TSM, Auctionator, ComradeCraftDB.ahPrices); sales per day:
-- ComradeCraftDB.saleRates (open slot any addon may fill) or TSM.
local _, ns = ...
local L = ns.L

ns.GOLD_SHARE = 0.30 -- share of an item's daily AH sales you can expect to take
ns.GOLD_BATCH = 20   -- crafts per day at most, for one recipe
ns.GOLD_TOP = 5

-- Recipe indexes (recipes per product, per skill line). Rebuilt when ns.Recipes or its build
-- changes; code adding recipes at runtime (custom, peer) must call ns.InvalidateProducers().
local index, recipesGen = nil, 0
function ns.InvalidateProducers()
  recipesGen = recipesGen + 1
  if ns.InvalidateNameIndex then ns.InvalidateNameIndex() end
  if ns.Trainer and ns.Trainer.InvalidateNameIndex then ns.Trainer.InvalidateNameIndex() end
end
local function Index()
  if not (index and index.src == ns.Recipes and index.build == ns.RecipesBuild and index.gen == recipesGen) then
    index = { src = ns.Recipes, build = ns.RecipesBuild, gen = recipesGen, producers = {}, byLine = {} }
    for spell, r in pairs(ns.Recipes) do
      if r[5] and r[5] ~= 0 then
        index.producers[r[5]] = index.producers[r[5]] or {}
        table.insert(index.producers[r[5]], spell)
      end
      if r[1] then
        index.byLine[r[1]] = index.byLine[r[1]] or {}
        table.insert(index.byLine[r[1]], spell)
      end
    end
  end
  return index
end
local function ProducersOf(item) return Index().producers[item] end
-- Spell ids of one skill line (may hold ids removed from ns.Recipes since: check them).
function ns.RecipesOfLine(line) return Index().byLine[line] or {} end

-- Cheapest way to get one item: buy it (AH, or merchant for vendor mats) or craft it with a
-- recipe in `can` ({ [spell] = true }), recursively. Returns copper (nil: no price anywhere)
-- and the recipe used (nil = bought). `memo` is shared across calls of one computation.
function ns.UnitCost(item, can, memo, depth, visiting)
  memo = memo or {}
  depth = depth or 0
  visiting = visiting or {}
  if visiting[item] then return nil, nil, true end
  local m = memo[item]
  if m then return m[1], m[2], false end
  visiting[item] = true
  local best, via, truncated = ns.BuyCost(item, 1), nil, depth >= 4
  if depth < 4 then
    local prods = ProducersOf(item)
    if prods then
      for i = 1, #prods do
        local spell = prods[i]
        if can[spell] and not (ns.IsCooldownRecipe and ns.IsCooldownRecipe(spell)) then
          local c, subTrunc = ns.RecipeMatsCost(spell, can, memo, depth + 1, visiting)
          if subTrunc then truncated = true end
          c = c and c / math.max(1, ns.Recipes[spell][6])
          if c and (not best or c < best) then best, via = c, spell end
        end
      end
    end
  end
  visiting[item] = nil
  if not truncated then memo[item] = { best, via } end
  return best, via, truncated
end

-- Mats of one craft at their cheapest (ns.UnitCost); nil when one has no price.
function ns.RecipeMatsCost(spell, can, memo, depth, visiting)
  local r = ns.Recipes[spell]
  if not r then return nil, false end
  local v, truncated = 0, false
  for i = 1, #r[7], 2 do
    local u, _, subTrunc = ns.UnitCost(r[7][i], can, memo, depth, visiting)
    if subTrunc then truncated = true end
    if not u then return nil, truncated end
    v = v + u * r[7][i + 1]
  end
  return v, truncated
end

-- Items sold per day at the AH: saleRates (fresh), else TSM; nil when unknown.
function ns.SalesPerDay(item)
  return ns.RealmSoldPerDay(item)
end

local function Stackable(item)
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local stack = get and select(8, get(item))
  local meta = stack == nil and ns.ItemMeta and ns.ItemMeta[item]
  if meta then stack = meta[5] end -- cold cache: ItemSparse max stack
  if stack == nil then
    if ns.RequestItemData then ns.RequestItemData(item) end -- not cached yet: shown on the next refresh
    return nil
  end
  return stack > 1
end

-- Crafts per day of a cooldown recipe: its length seen in game, else the client's (RecipeCooldowns).
function ns.CooldownCraftsPerDay(spell)
  local len = ComradeCraftDB and ComradeCraftDB.cooldownLength and ComradeCraftDB.cooldownLength[spell]
  len = len or (ns.RecipeCooldowns and ns.RecipeCooldowns[spell])
  return len and len > 0 and 86400 / len or nil
end

-- One recipe as a money maker: { spell, item, cost, net (per craft, after the AH cut and the
-- expected deposit loss), perDay, daily, stackable, subs = { { item, spell, known } } } or nil.
function ns.CraftEconomics(spell, can, mine, memo)
  local r = ns.Recipes[spell]
  -- BoP or bind unknown (not cached yet): no AH sale to count on.
  if not (r and r[5] and r[5] ~= 0 and ns.PriceSource) or ns.IsBoP(r[5]) ~= false then return nil end
  local price = ns.ResalePrice(r[5])
  if not price then return nil end
  local cost = ns.RecipeMatsCost(spell, can, memo)
  if not cost then return nil end
  local q = math.max(1, r[6])
  local keep = (ns.AHCutMultiplier and ns.AHCutMultiplier()) or ((ns.IsNeutralAH and ns.IsNeutralAH()) and 0.85 or 0.95)
  local unit = price * keep - ns.AuctionDeposit(r[5]) * ns.DepositLoss(r[5])
  local e = { spell = spell, item = r[5], cost = cost, net = unit * q - cost, subs = {} }
  for i = 1, #r[7], 2 do
    local _, via = ns.UnitCost(r[7][i], can, memo)
    if via then e.subs[#e.subs + 1] = { item = r[7][i], spell = via, known = mine[via] or false } end
  end
  e.perDay = ns.SalesPerDay(r[5])
  local crafts = e.perDay and math.min(e.perDay * ns.GOLD_SHARE / q, ns.GOLD_BATCH) or nil
  e.cooldown = ns.IsCooldownRecipe and ns.IsCooldownRecipe(spell) or nil
  if e.cooldown then -- one craft per cooldown, whatever the market takes
    local cd = ns.CooldownCraftsPerDay(spell)
    crafts = cd and (crafts and math.min(crafts, cd) or cd) or nil
  end
  e.daily = crafts and e.net * crafts or nil
  e.stackable = Stackable(r[5])
  local hasBook = (ns.HasExternalBookProvider and ns.HasExternalBookProvider())
    or (ComradeCraftDB and type(ComradeCraftDB.ahBook) == "table" and next(ComradeCraftDB.ahBook) ~= nil)
  if ns.Solver and ns.Solver.OptimalBatchQty and hasBook then
    local opt = ns.Solver.OptimalBatchQty(spell, { known = can, knownOnly = false })
    if opt and opt.optimalQty and opt.optimalQty > 0 then
      e.optimalBatch = opt.optimalQty
      e.optimalProfit = opt.maxNetProfit
      e.absorbCap = opt.absorbCap
    end
  end
  return e
end

-- Convex-LOB optimal batch economics via ns.Solver (explicit caller entry point).
function ns.OptimalCraftEconomics(spell, c, opts)
  if not (ns.Solver and ns.Solver.OptimalBatchQty) then return nil end
  local o = {}
  for k, v in pairs(opts or {}) do o[k] = v end
  if c and c.known and o.known == nil then
    local can = {}
    for _, set in pairs(c.known) do for s in pairs(set) do can[s] = true end end
    o.known = can
  end
  return ns.Solver.OptimalBatchQty(spell, o)
end

-- True when buying intermediate `item` on the AH beats crafting `subSpell` by >=8% (Make-vs-Buy).
function ns.ShouldBuyIntermediate(item, subSpell, canMap)
  if not (ns.PriceSource and item and subSpell and ns.Recipes and ns.Recipes[subSpell]) then return false end
  local buyU = ns.BuyCost(item, 1)
  if not (buyU and buyU > 0) then return false end
  local can = canMap or { [subSpell] = true }
  local subCost = ns.RecipeMatsCost(subSpell, can, {})
  local subYield = math.max(1, ns.Recipes[subSpell][6] or 1)
  if not subCost then return false end
  local craftU = subCost / subYield
  return buyU < craftU * 0.92
end

-- Checks if a craft is strictly dominated by buying the item directly on the AH OR by an equal/larger
-- plain container bag on the AH/craft (e.g. Red Mageweave Bag 1g80s vs Runecloth Bag 4g94s).
function ns.EvaluateSmartAlternative(spell, c)
  local r = spell and ns.Recipes and ns.Recipes[spell]
  if not (r and r[5] and r[5] ~= 0 and ns.PriceSource) then return nil end
  local item = r[5]
  local can = { [spell] = true }
  for _, set in pairs(c and c.known or {}) do for s in pairs(set) do can[s] = true end end
  local memo = {}
  local cost = ns.RecipeMatsCost(spell, can, memo)
  if not (cost and cost > 0) then return nil end
  local craftU = math.floor(cost / math.max(1, r[6] or 1) + 0.5)
  -- 1. Direct AH purchase of the exact same tradeable item saves >=10% and >=5s
  if ns.IsBoP(item) == false then
    local buyU = ns.BuyCost(item, 1)
    if buyU and buyU > 0 and buyU <= craftU * 0.90 and (craftU - buyU) >= 500 then
      return { kind = "buy_self", item = item, buy = buyU, craft = craftU, save = craftU - buyU }
    end
  end
  -- 2. Cheaper equal-or-larger plain bag (e.g. 14-slot Red Mageweave Bag / Traveler's Backpack vs Runecloth Bag)
  local slots = ns.Audit and ns.Audit.BagSize and ns.Audit.BagSize(item)
  local bagTbl = ns.Audit and ns.Audit.BAG_SLOTS
  if slots and slots >= 10 and bagTbl then
    local bestItem, bestSlots, bestCost
    for altId, altSlots in pairs(bagTbl) do
      if altId ~= item and type(altSlots) == "number" and altSlots >= slots and ns.IsBoP(altId) == false then
        local altU = ns.UnitCost(altId, can, memo)
        if altU and altU > 0 and altU <= craftU * 0.75 and (craftU - altU) >= 1500 then
          if not bestCost or altU < bestCost or (altU == bestCost and altSlots > bestSlots) then
            bestItem, bestSlots, bestCost = altId, altSlots, math.floor(altU + 0.5)
          end
        end
      end
    end
    if bestItem then
      return { kind = "cheaper_bag", item = bestItem, slots = bestSlots, buy = bestCost, craft = craftU, save = craftU - bestCost }
    end
  end
  return nil
end

function ns.FormatSmartAlternative(alt)
  if not alt then return nil end
  local nm = (ns.ItemName and ns.ItemName(alt.item)) or ("item:" .. tostring(alt.item))
  if alt.kind == "cheaper_bag" then
    return L["Cheaper %d-slot bag: %s (%s vs %s)"]:format(alt.slots, nm, ns.Money(alt.buy), ns.Money(alt.craft))
  end
  return L["Cheaper on AH: %s (%s vs %s craft)"]:format(nm, ns.Money(alt.buy), ns.Money(alt.craft))
end

local function Better(a, b)
  if (a.daily ~= nil) ~= (b.daily ~= nil) then return a.daily ~= nil end -- known volume first
  if a.daily and a.daily ~= b.daily then return a.daily > b.daily end
  return a.net > b.net
end

-- Best repeatable crafts of one profession: known recipes (or, for a profession the character
-- does not have, what a trainer, merchant or the AH teaches: `whatIf`), net > 0, best first.
-- Sub-components can be crafted with any recipe the character knows, or would learn.
-- cooldowns = true: only recipes with a cooldown (transmutes, Mooncloth); else only the others.
function ns.Goldmakers(c, line, whatIf, cooldowns)
  local known, can, mine = {}, {}, {}
  for _, set in pairs(c and c.known or {}) do for s in pairs(set) do can[s], mine[s] = true, true end end
  if whatIf then
    -- known[spell] = required skill (what the trainer, merchant or AH lists say)
    for _, list in ipairs({ ns.TrainerRecipes(line, ns.MAX_SKILL, {}), ns.VendorRecipes(line, ns.MAX_SKILL, {}, c),
      ns.AuctionRecipes(line, ns.MAX_SKILL, {}) }) do
      for s, req in pairs(list) do if known[s] == nil then known[s] = req end end
    end
  else
    for s in pairs(c and c.known and c.known[line] or {}) do known[s] = true end
  end
  for s in pairs(known) do can[s] = true end
  local memo, out = {}, {}
  for spell in pairs(known) do
    local e = ns.Recipes[spell] and ns.Recipes[spell][1] == line and ns.CraftEconomics(spell, can, mine, memo)
    if e and e.net > 0 and (e.cooldown or false) == (cooldowns or false) then
      if whatIf then e.req = type(known[spell]) == "number" and known[spell] or nil end
      out[#out + 1] = e
    end
  end
  table.sort(out, Better)
  while #out > ns.GOLD_TOP do out[#out] = nil end
  return out
end

-- Unlearned recipes of a profession the character has, bought from a merchant or the AH, whose
-- crafts make money: each with its price and payback (crafts to earn it back), best first.
function ns.ProfitableRecipes(c, line, rank)
  local can, mine, known = {}, {}, c and c.known and c.known[line] or {}
  for _, set in pairs(c and c.known or {}) do for s in pairs(set) do can[s], mine[s] = true, true end end
  local cands = {}
  for s, req in pairs(ns.VendorRecipes(line, ns.MAX_SKILL, known, c)) do cands[s] = req end
  for s, req in pairs(ns.AuctionRecipes(line, ns.MAX_SKILL, known)) do cands[s] = cands[s] or req end
  local memo, out = {}, {}
  for spell, req in pairs(cands) do
    local price = ns.RecipeLearnCost and ns.RecipeLearnCost(spell)
    -- Sub-components only use recipes already known (never free unlearned candidates).
    local e = price and price > 0 and ns.CraftEconomics(spell, can, mine, memo)
    if e and e.net > 0 then
      e.price, e.req, e.canLearn = price, req, (rank or 0) >= (req or 0)
      e.payback = math.ceil(price / e.net)
      out[#out + 1] = e
    end
  end
  table.sort(out, function(a, b)
    if a.canLearn ~= b.canLearn then return a.canLearn end
    return Better(a, b)
  end)
  while #out > ns.GOLD_TOP do out[#out] = nil end
  return out
end

local function AllKnown(c)
  local can = {}
  for _, set in pairs(c and c.known or {}) do for s in pairs(set) do can[s] = true end end
  return can
end

-- No-risk crafts: mats cost less than what a merchant pays for the product (no AH cut, no
-- deposit, no market limit). Works without AH prices (merchant mats only then). Best first.
function ns.VendorShuffles(c, line)
  local can, memo, out = AllKnown(c), {}, {}
  for spell in pairs(c and c.known and c.known[line] or {}) do
    local r = ns.Recipes[spell]
    local p = r and r[5] ~= 0 and ns.ItemPrices and ns.ItemPrices[r[5]]
    if p and p[1] > 0 and not (ns.IsCooldownRecipe and ns.IsCooldownRecipe(spell)) then
      local cost = ns.RecipeMatsCost(spell, can, memo)
      local back = p[1] * math.max(1, r[6])
      if cost and back > cost then
        local e = { spell = spell, item = r[5], cost = cost, net = back - cost, vendor = true, subs = {} }
        for i = 1, #r[7], 2 do
          local _, via = ns.UnitCost(r[7][i], can, memo)
          if via then e.subs[#e.subs + 1] = { item = r[7][i], spell = via, known = true } end
        end
        out[#out + 1] = e
      end
    end
  end
  table.sort(out, function(a, b) return a.net > b.net end)
  while #out > ns.GOLD_TOP do out[#out] = nil end
  return out
end

-- Raw mats to buy for `crafts` crafts of a recipe (sub-components crafted when cheaper), minus
-- what the group already holds (ns.GroupStock, including intermediates & essence conversions);
-- merchant mats left out. { { item, n } }, biggest first.
function ns.RestockItems(c, spell, crafts)
  if not ns.Recipes[spell] then return {} end
  local can, memo, raw = AllKnown(c), {}, {}
  local have = {}
  for item, n in pairs(ns.GroupStock and ns.GroupStock(c) or {}) do have[item] = n end
  local function TakeStock(item, want)
    local direct = math.min(have[item] or 0, want)
    if direct > 0 then
      have[item] = have[item] - direct
      want = want - direct
    end
    local t = want > 1e-9 and ns.ITEM_TRANSFORMS and ns.ITEM_TRANSFORMS[item]
    if t then
      local ph = have[t.other] or 0
      if ph > 0 then
        if t.isSmall then
          local useB = math.min(ph, math.ceil(want / t.ratio - 1e-9))
          if useB > 0 then
            have[t.other] = ph - useB
            local made = useB * t.ratio
            if made > want then
              have[item] = (have[item] or 0) + (made - want)
              want = 0
            else
              want = want - made
            end
          end
        else
          local conv = math.min(math.floor(ph / t.ratio), math.ceil(want - 1e-9))
          if conv > 0 then
            have[t.other] = ph - conv * t.ratio
            want = math.max(0, want - conv)
          end
        end
      end
    end
    return want
  end
  local function Walk(sp, mult, depth)
    local r = ns.Recipes[sp]
    for i = 1, #r[7], 2 do
      local item, n = r[7][i], r[7][i + 1] * mult
      local rem = TakeStock(item, n)
      if rem > 1e-9 then
        local _, via = ns.UnitCost(item, can, memo)
        if via and depth < 4 then Walk(via, rem / math.max(1, ns.Recipes[via][6]), depth + 1)
        else raw[item] = (raw[item] or 0) + rem end
      end
    end
  end
  Walk(spell, crafts, 0)
  local out = {}
  for item, n in pairs(raw) do
    local miss = math.ceil(n - 1e-9)
    if miss > 0 and not ns.IsVendorItem(item) then out[#out + 1] = { item = item, n = miss } end
  end
  table.sort(out, function(a, b) return a.n ~= b.n and a.n > b.n or a.item < b.item end)
  return out
end

-- Crafts per click of the Queue and Restock buttons: convex LOB optimum q* when known,
-- else 20 for a stackable product or 5 for gear.
function ns.GoldBatch(e)
  if e and type(e.optimalBatch) == "number" and e.optimalBatch > 0 then return e.optimalBatch end
  return e.stackable and 20 or 5
end

-- Queue button: the craft goes to the Wishlist; the step panel's Orders mode (beside the
-- profession window) then crafts the sub-components first, one click per batch.
function ns.QueueGoldCraft(e)
  if not (ns.Wishlist and ns.Wishlist.Add) then return end
  local n = ns.GoldBatch(e)
  ns.Wishlist.Add(e.spell, n)
  ComradeCraftDB.settings = ComradeCraftDB.settings or {}
  ComradeCraftDB.settings.trackerMode = "orders"
  if ns.RefreshTracker then ns.RefreshTracker() end
  ns.Print(ns.L["Queued %dx %s: open the profession window and click Craft next."]:format(n, ns.SpellName(e.spell)))
end

-- Restock button: what is missing for a batch, as a shopping list (Auctionator, TSM, or chat).
function ns.RestockGoldCraft(key, e)
  local c = ns.AllChars()[key]
  if not c then return end
  local items = ns.RestockItems(c, e.spell, ns.GoldBatch(e))
  if #items == 0 then
    ns.Print(ns.L["Nothing to buy."])
    return
  end
  ns.ShopItems(ns.L["Restock: %s"]:format(ns.SpellName(e.spell)), items)
end
