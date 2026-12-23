-- Needs: leveling planner (expected reagents to reach a profession cap) and
-- free bidirectional item conversions (3x Lesser <-> 1x Greater Essences).
-- Pure logic over ns.Recipes; no WoW API calls so it is testable offline.
local _, ns = ...

-- Free bidirectional right-click conversions (no profession required):
-- { smallID, bigID, ratio } means ratio x smallID <-> 1 x bigID.
local TRANSFORM_PAIRS = {
  { 10938, 10939, 3 }, -- Lesser <-> Greater Magic Essence
  { 10998, 11082, 3 }, -- Lesser <-> Greater Astral Essence
  { 11134, 11135, 3 }, -- Lesser <-> Greater Mystic Essence
  { 11174, 11175, 3 }, -- Lesser <-> Greater Nether Essence
  { 16202, 16203, 3 }, -- Lesser <-> Greater Eternal Essence
}
ns.ITEM_TRANSFORMS = {}
for _, p in ipairs(TRANSFORM_PAIRS) do
  ns.ITEM_TRANSFORMS[p[1]] = { other = p[2], ratio = p[3], isSmall = true }
  ns.ITEM_TRANSFORMS[p[2]] = { other = p[1], ratio = p[3], isSmall = false }
end

function ns.TransformPartner(itemID)
  local t = itemID and ns.ITEM_TRANSFORMS[itemID]
  if t then return t.other, t.ratio, t.isSmall end
end

-- Exact allocation of a convertible pair (ratio x small <-> 1 x big) with zero double-counting.
-- Direct matches are filled first; spare on either side covers deficits on the other.
-- Returns haveS, missS, spareS, haveB, missB, spareB.
function ns.PairBalance(ownS, ownB, needS, needB, ratio)
  local dS = math.min(ownS, needS)
  local remS, defS = ownS - dS, needS - dS
  local dB = math.min(ownB, needB)
  local remB, defB = ownB - dB, needB - dB
  if defB > 0 and remS >= ratio then
    local conv = math.min(defB, math.floor(remS / ratio))
    remS = remS - conv * ratio
    defB = defB - conv
  elseif defS > 0 and remB > 0 then
    local conv = math.min(remB, math.ceil(defS / ratio))
    remB = remB - conv
    local made = conv * ratio
    if made > defS then
      remS = remS + (made - defS)
      defS = 0
    else
      defS = defS - made
    end
  end
  local reserveS = defB > 0 and math.min(remS, defB * ratio) or 0
  return needS - defS, defS, remS - reserveS, needB - defB, defB, remB
end

-- Returns { { fromItem, fromQty, toItem, toQty }, ... } when crafting `qty` of `spell`
-- relies on right-clicking a convertible essence pair (3x Lesser <-> 1x Greater) in `stock`.
function ns.ConversionHints(spell, qty, stock)
  local r = ns.Recipes and ns.Recipes[spell]
  local reag = r and r[7]
  if not (reag and #reag > 0 and stock) then return {} end
  qty = math.max(1, qty or 1)
  local pairsReq, order = {}, {}
  for i = 1, #reag, 2 do
    local item, req = reag[i], reag[i + 1] * qty
    local t = ns.ITEM_TRANSFORMS[item]
    if t then
      local small = t.isSmall and item or t.other
      local e = pairsReq[small]
      if not e then
        e = { small = small, big = t.isSmall and t.other or item, ratio = t.ratio, reqS = 0, reqB = 0 }
        pairsReq[small] = e
        order[#order + 1] = e
      end
      if t.isSmall then e.reqS = e.reqS + req else e.reqB = e.reqB + req end
    end
  end
  local out = {}
  for _, e in ipairs(order) do
    local ownS, ownB = stock[e.small] or 0, stock[e.big] or 0
    local defB = e.reqB - ownB
    local defS = e.reqS - ownS
    if defB > 0 and (ownS - e.reqS) >= e.ratio then
      local conv = math.min(defB, math.floor((ownS - e.reqS) / e.ratio))
      if conv > 0 then
        out[#out + 1] = { fromItem = e.small, fromQty = conv * e.ratio, toItem = e.big, toQty = conv }
      end
    elseif defS > 0 and (ownB - e.reqB) > 0 then
      local conv = math.min(ownB - e.reqB, math.ceil(defS / e.ratio))
      if conv > 0 then
        out[#out + 1] = { fromItem = e.big, fromQty = conv, toItem = e.small, toQty = conv * e.ratio }
      end
    end
  end
  return out
end

function ns.FormatConversionHints(hints)
  if not (hints and #hints > 0) then return nil end
  local nameOf = ns.ItemName or function(id) return "item:" .. id end
  local parts = {}
  for _, h in ipairs(hints) do
    parts[#parts + 1] = ns.L["Right-click: %dx %s -> %dx %s"]:format(
      h.fromQty, nameOf(h.fromItem), h.toQty, nameOf(h.toItem))
  end
  return table.concat(parts, " | ")
end

-- Classic formula: orange 1, yellow/green (grey-rank)/(grey-yellow), grey 0. Unverified on Forever.
function ns.FormulaChance(spell, rank)
  local r = ns.Recipes[spell]
  if not r then return 0 end
  local yellow, grey = r[2], r[3]
  if rank >= grey then return 0 end
  if rank < yellow then return 1 end
  return (grey - rank) / (grey - yellow)
end

-- Formula scaled by the measured factor of the recipe's color (SkillLog), capped at 1.
function ns.SkillUpChance(spell, rank)
  local p = ns.FormulaChance(spell, rank)
  local f = p > 0 and ns.Calibration and ns.Calibration(ns.RecipeColor(spell, rank))
  return f and math.min(1, p * f) or p
end

-- An "action" is one craft of a recipe plus every intermediate the character makes
-- himself (Bolt of Linen for a vest, Copper Bar via smelting). Expands recursively.
-- Returns raw { [itemID] = count } and subs { [spellID] = crafts } per action.
local function Expand(spell, producers, depth, raw, subs, mult)
  local reag = ns.Recipes[spell][7]
  for i = 1, #reag, 2 do
    local item, count = reag[i], reag[i + 1] * mult
    local sub = producers[item]
    if sub and sub ~= spell and depth < 4 then
      local crafts = count / math.max(1, ns.Recipes[sub][6])
      subs[sub] = (subs[sub] or 0) + crafts
      Expand(sub, producers, depth + 1, raw, subs, crafts)
    else
      raw[item] = (raw[item] or 0) + count
    end
  end
end



-- Route types: "cheap" = least spent on mats; "simple" = cheap, but fewer recipe switches,
-- fewer different mats and fewer recipes to fetch; "profit" = least spent once the products
-- are sold back (mats - resale), so recipes whose products sell well win.
ns.ROUTES = { "cheap", "simple", "profit" }
local ROUTE_OK = { simple = true, profit = true } -- "cheap" is stored as nil
ns.MILESTONE = 75 -- cost comparison per bracket of 75 points (1-75, 75-150, ...)
ns.PROFIT_SPEED = 0.5 -- profit route: only recipes at least this fraction as fast as the best
-- Simple route: virtual surcharges on a point's cost, used only to pick the recipe (costs shown
-- stay real). Share of the point's gross cost, at least the copper floor. Judgment calls:
-- higher = fewer steps and mats, more gold.
ns.SIMPLE_SWITCH, ns.SIMPLE_SWITCH_MIN = 0.30, 20 -- leaving the current recipe while it still levels
ns.SIMPLE_NEW_MAT, ns.SIMPLE_NEW_MAT_MIN = 0.10, 10 -- per mat not held nor bought yet (merchant mats free)
ns.SIMPLE_LEARN = { trainer = 0.10, vendor = 0.40, ah = 0.60 } -- recipe to fetch, until bought
ns.SIMPLE_LEARN_MIN = 20

local function Total(reag)
  local n = 0
  for item, c in pairs(reag) do n = n + c * ns.ItemValue(item) end
  return n
end

-- Expected skill points of one action at a rank. Only crafts of this profession's
-- skill line count; a smelted bar levels Mining, not Blacksmithing.
local function ActionGain(a, line, rank)
  local r = ns.Recipes[a.spell]
  local g = ns.SkillUpChance(a.spell, rank) * math.max(1, r[4])
  for sub, crafts in pairs(a.subs) do
    local s = ns.Recipes[sub]
    if s[1] == line then g = g + crafts * ns.SkillUpChance(sub, rank) * math.max(1, s[4]) end
  end
  return g
end

-- known: recipes of this profession { [spellID] = true }. allKnown (optional): every
-- recipe the character knows, any profession, used to expand intermediates.
-- Below this many expected points per craft, a recipe is not worth grinding: the
-- route stops and tells the player to learn a new recipe (0.25 = 1 point per 4 crafts).
ns.MIN_GAIN = 0.25
ns.LAST_GAIN = 0.15 -- the least accepted when that is only cheaper, not the only way on

-- owned (optional): { [itemID] = count } the character has; owned intermediates
-- (e.g. 27 Bolts of Woolen Cloth) replace the raw mats that would have made them.
-- Returns needs { [itemID] = count }, the rank reached, the plan
-- { { spell, from, to, crafts, subs = { [spellID] = crafts } } } (expected values), and
-- info { reason = nil | "grey" | "lowgain", bestGain, used = { [itemID] = count } }.
-- learnable (optional): { [spellID] = requiredSkill } recipes not known yet but buyable at
-- a trainer; each becomes an option from its required skill on (plan steps get .learn = true).
-- stock (optional, "group" objective): { [itemID] = count } free to use; a step's cost counts
-- only the raw mats beyond what is left of it, and the chosen action uses it up.
-- breaks (optional): { [rank] = true } where a new step starts (rank caps crossed on the way).
-- Ephemeral per-PriceMemo prep cache: DropCostlyBuys / DropShortSteps / AHFallbacks reuse
-- immutable `producers` + `actions` when banning a non-intermediate spell (zero rebuild / zero GC).
local lastPrep = nil

-- True when the prices at hand can tell that a mat is not for sale: TSM, Auctionator, or any source
-- that prices at least PRICE_COVERAGE of the mats these recipes use (a partial AH scan does not).
ns.PRICE_COVERAGE = 0.9
-- "profit" trusts only TSM/Auctionator here: with other sources its routes came out dearer.
local function PricesCover(mode, ...)
  if not ns.PriceSource then return false end
  if not ns.PriceSourceIsComplete or ns.PriceSourceIsComplete() then return true end
  if mode == "profit" then return false end
  local seen, all, priced = {}, 0, 0
  for i = 1, select("#", ...) do
    for spell in pairs(select(i, ...) or {}) do
      local reag = ns.Recipes[spell] and ns.Recipes[spell][7] or {}
      for j = 1, #reag, 2 do
        local item = reag[j]
        if not seen[item] and not ns.IsVendorItem(item) then
          seen[item], all = true, all + 1
          if ns.PriceSource(item) then priced = priced + 1 end
        end
      end
    end
  end
  return all >= 10 and priced >= all * ns.PRICE_COVERAGE
end

local function CanReusePrep(rank, target, known, allKnown, owned, learnable, mode, stock, dropSpell)
  local pm = ns.GetPriceMemo and ns.GetPriceMemo()
  local p = lastPrep
  if not (pm and p and p.pm == pm and p.rank == rank and p.target == target and p.known == known
    and p.allKnown == allKnown and p.owned == owned and p.learnable == learnable
    and p.mode == mode and p.stock == stock) then
    return nil
  end
  if dropSpell then
    if p.prodSpells[dropSpell] then return nil end
    local r = ns.Recipes[dropSpell]
    local outItem = r and r[5]
    if outItem and outItem ~= 0 and p.reagSet[outItem] then return nil end
  end
  return p
end

-- opts (optional, from PickRecipes): closed = recipes left out, open = recipes whose price is settled
-- (not spread again), pick = { [rank] = spell } to use there, flat = ignore the merchant buy-back.
function ns.ComputeNeeds(rank, target, known, allKnown, owned, learnable, mode, stock, breaks, prepReuse, opts)
  -- A recipe makes an intermediate only when its mats are worth no more than the item
  -- (Bolt of Woolen Cloth 100c <= 3 Wool 99c: craft it; Light Leather 15c < 3 Ruined
  -- Leather Scraps 21c: gather or buy it instead). Values: ns.ItemValue, or the mat's own craft
  -- cost when cheaper (Fireproof Fuse 2s83 crafted vs 18s64 at the AH), recursively.
  local pm = ns.GetPriceMemo and ns.GetPriceMemo()
  local ivTbl = pm and pm.iv or nil
  local ban = ns.routeBan -- spells left out of the route (simple route: merged short steps)
  local producers, line, actions
  local noSale -- { [item] = true }: mats nobody sells (nil when the prices cannot tell)
  if prepReuse then
    producers, line, actions, noSale = prepReuse.producers, prepReuse.line, prepReuse.actions, prepReuse.noSale
  else
    producers = {}
    if PricesCover(mode, known, learnable) then noSale = {} end
    local function NotForSale(item)
      if not noSale then return false end
      local v = noSale[item]
      if v == nil then
        v = not (ns.IsVendorItem(item) or ns.PriceSource(item))
        noSale[item] = v
      end
      return v
    end
    local reagSet = {}
    local can, costMemo, costVisit = {}, {}, {}
    for _, set in ipairs({ allKnown or known, learnable or {} }) do for s in pairs(set) do can[s] = true end end
    local function MatValue(item)
      local v = (ivTbl and ivTbl[item]) or ns.ItemValue(item)
      local c = ns.UnitCost and ns.UnitCost(item, can, costMemo, 0, costVisit)
      return c and c < v and c or v
    end
    local function AddProducers(set)
      local unit = {} -- cheapest unit cost per item within this set; earlier sets are kept
      for spell in pairs(set) do
        local r = ns.Recipes[spell]
        local item = r and r[5]
        if r and r[7] then
          for i = 1, #r[7], 2 do reagSet[r[7][i]] = true end
        end
        if r and item ~= 0 and (not producers[item] or unit[item])
          and not (ns.IsCooldownRecipe and ns.IsCooldownRecipe(spell)) then
          local mats = 0
          for i = 1, #r[7], 2 do mats = mats + r[7][i + 1] * MatValue(r[7][i]) end
          local u = mats / math.max(1, r[6])
          local ivItem = NotForSale(item) and math.huge or (ivTbl and ivTbl[item]) or ns.ItemValue(item)
          if u <= ivItem and (not unit[item] or u < unit[item]
            or (u == unit[item] and spell < producers[item])) then
            producers[item], unit[item] = spell, u
          end
        end
      end
    end
    AddProducers(allKnown or known)
    -- Learnable recipes can make intermediates too (Bolt of Silk Cloth), but only for items
    -- no known recipe makes; an action using one is available from its required skill on.
    AddProducers(learnable or {})
    actions = {}
    local function AddAction(spell, minRank)
      local r = ns.Recipes[spell]
      if not r or (ns.IsCooldownRecipe and ns.IsCooldownRecipe(spell)) or (ban and ban[spell]) then return end
      line = line or r[1]
      if (minRank or 0) >= target then return end
      local alreadyGrey = (r[3] or 0) <= rank
      if alreadyGrey then
        local reag, hasProd = r[7], false
        if reag then
          for j = 1, #reag, 2 do
            if producers[reag[j]] then hasProd = true break end
          end
        end
        if not hasProd then return end
      end
      local a = { spell = spell, raw = {}, subs = {}, minRank = minRank or 0, learn = minRank ~= nil }
      Expand(spell, producers, 0, a.raw, a.subs, 1)
      if alreadyGrey then
        local liveSub = false
        for sub in pairs(a.subs) do
          local sr = ns.Recipes[sub]
          if sr and sr[1] == r[1] and (sr[3] or 0) > rank then liveSub = true break end
        end
        if not liveSub then return end
      end
      -- A mat nobody sells: only what is held can be used (a.scarce), nothing held = not a route.
      if noSale then
        for item in pairs(a.raw) do
          if NotForSale(item) then
            if math.max(owned and owned[item] or 0, stock and stock[item] or 0) <= 0 then return end
            a.scarce = a.scarce or {}
            a.scarce[#a.scarce + 1] = item
          end
        end
      end
      a.learnSubs = {} -- intermediates' recipes to buy first (paid once, in Outlay)
      for sub in pairs(a.subs) do
        local req = learnable and learnable[sub]
        if req and not (allKnown or known)[sub] then
          a.minRank = math.max(a.minRank, req)
          a.learnSubs[#a.learnSubs + 1] = sub
        end
      end
      a.mats = Total(a.raw)
      local q = math.max(1, r[6])
      local o = ns.ResaleOptions(r[5])
      a.back = { vendor = o.vendor * q, de = o.de and o.de * q, ah = o.ah and o.ah * q }
      a.unit = { item = r[5], q = q, vendor = o.vendor, de = o.de, ah = o.ah }
      a.resale = ns.BestResale(a.back)
      -- A recipe bought from a merchant or the AH: its price spread over its orange + yellow points.
      -- a.fixed is per skill point; a.cost (mats, net of resale in "profit") is per craft.
      local price = minRank and ns.RecipeLearnCost and ns.RecipeLearnCost(spell)
      a.fixed = price and price / math.max(5, (r[2] or minRank + 25) - minRank) or 0
      local focus = ns.RecipeFocus and ns.RecipeFocus[spell]
      a.stationFocus = focus
      a.stationItem = focus and ns.StationDeployItem and ns.StationDeployItem(focus) or nil
      a.stationPrice = a.stationItem and (ns.StationBuyCost and ns.StationBuyCost(focus) or 0) or 0
      a.r = r
      a.pts = math.max(1, r[4])
      -- cheap/simple: a merchant always buys the product back (counted only against real mat prices,
      -- not against the merchant-price stand-in of ItemValue). Never below 1c: no craft is "free gold".
      if mode == "profit" then a.cost = a.mats - a.resale
      else
        a.priced = ns.PriceSource ~= nil
        for item in pairs(a.raw) do
          if not ns.BuyCost(item, 1) then a.priced = false break end
        end
        a.cost = a.priced and math.max(math.min(1, a.mats), a.mats - a.back.vendor) or a.mats
      end
      if mode == "simple" then
        a.buyMats = {} -- mats the shopping list would gain (not sold by a merchant)
        for item in pairs(a.raw) do
          if not ns.IsVendorItem(item) then a.buyMats[#a.buyMats + 1] = item end
        end
        if a.learn then
          a.learnKind = ns.IsVendorRecipe(spell) and "vendor"
            or (ns.TaughtByItem(spell) and "ah") or "trainer"
        end
      end
      a.hasSubs = next(a.subs) ~= nil
      if a.hasSubs then
        local sls = nil
        for sub, crafts in pairs(a.subs) do
          local sr = ns.Recipes[sub]
          if sr and sr[1] == line then
            if not sls then sls = {} end
            sls[#sls + 1] = { r = sr, crafts = crafts, outItem = sr[5], needUnits = crafts * math.max(1, sr[6]), pts = math.max(1, sr[4]) }
          end
        end
        a.sameLineSubs = sls
      end
      if stock then
        -- Flat arrays for the inner loop: raw item ids, counts and values.
        a.ids, a.cnt, a.val = {}, {}, {}
        for item, c in pairs(a.raw) do
          a.ids[#a.ids + 1], a.cnt[#a.cnt + 1], a.val[#a.val + 1] = item, c, (ivTbl and ivTbl[item]) or ns.ItemValue(item)
        end
      end
      actions[#actions + 1] = a
    end
    for spell in pairs(known) do AddAction(spell) end
    for spell, req in pairs(learnable or {}) do
      if not known[spell] then AddAction(spell, req) end
    end
    if pm and learnable and not ban then
      local prodSpells = {}
      for _, sp in pairs(producers) do prodSpells[sp] = true end
      lastPrep = {
        pm = pm, rank = rank, target = target, known = known, allKnown = allKnown,
        owned = owned, learnable = learnable, mode = mode, stock = stock,
        producers = producers, prodSpells = prodSpells, reagSet = reagSet, noSale = noSale,
        actions = actions, line = line,
      }
    end
  end

  local acc, plan = {}, {}
  -- milestones[start] = { mats, points, vendor, de, ah, deMissing, ahMissing }: expected copper
  -- per bracket of the route; *Missing = some products had no such value (sum is partial).
  local info = { used = {}, milestones = {}, sales = {}, noSale = noSale }
  -- Resale unit by unit: the AH takes SaleCap units of an item over the whole route; the rest
  -- goes to the merchant or, when one of your characters can (ns.resaleCtx), the disenchanter.
  local ctx, soldAH, capOf = ns.resaleCtx, {}, {}
  -- Treasury: what the route has spent on mats and recipes, what earlier crafts sold back.
  -- With a budget, a recipe is only taken when the gold at hand covers its next point.
  local budget = ctx and ctx.budget
  if type(opts) == "table" then
    if opts.unlimited == true or opts.fullPath == true then
      budget = nil
    elseif opts.budget ~= nil then
      budget = opts.budget
    end
  end
  local spent, income, bought, stationPaid, short = 0, 0, {}, {}, nil
  -- Mats already held (bags, bank, mail, group stock) cost nothing; used up along the route.
  local have = {}
  -- Group stock already counts your own bags/bank/mail (GroupStock): take the larger, not the sum.
  for item, c in pairs(owned or {}) do have[item] = c end
  for item, c in pairs(stock or {}) do have[item] = math.max(have[item] or 0, c) end
  local function Outlay(a, crafts, consume)
    local v = 0
    for item, c in pairs(a.raw) do
      local need, h = c * crafts, have[item] or 0
      local use = need < h and need or h
      v = v + (need - use) * ns.ItemValue(item)
      if consume then have[item] = h - use end
    end
    if a.learn and not bought[a.spell] then v = v + (ns.RecipeLearnCost and ns.RecipeLearnCost(a.spell) or 0) end
    for _, s in ipairs(a.learnSubs) do
      if not bought[s] then v = v + (ns.RecipeLearnCost and ns.RecipeLearnCost(s) or 0) end
    end
    if a.stationItem and not stationPaid[a.stationFocus] and (have[a.stationItem] or 0) <= 0 then
      v = v + (ns.StationBuyCost and ns.StationBuyCost(a.stationFocus, have) or 0)
      if consume then stationPaid[a.stationFocus] = true end
    end
    return v
  end
  -- Disenchant value per unit of `units` products for enchanter deBy: the mats it still lacks at
  -- their buy price (what disenchanting saves), the surplus at what they sell for. nil: unknown.
  local deLeft, matBuy, matSell = {}, {}, {}
  local function DEValue(item, units, deBy, commit)
    local needOf = ctx and ctx.deNeed and ctx.deNeed(deBy)
    local y = needOf and units > 0 and ns.DisenchantYield(item)
    if not y then return nil end
    local left = deLeft[deBy] or {}
    deLeft[deBy] = left
    local v = 0
    for mat, per in pairs(y) do
      if matBuy[mat] == nil then
        matBuy[mat] = ns.BuyCost(mat, 1) or false
        local o = ns.ResaleOptions(mat)
        matSell[mat] = math.max(o.vendor or 0, o.ah or 0)
      end
      if not matBuy[mat] then return nil end
      local l = left[mat]
      if l == nil then l = needOf(mat) end
      local made = units * per
      local cov = made < l and made or l
      v = v + cov * matBuy[mat] + (made - cov) * matSell[mat]
      if commit then left[mat] = l - cov end
    end
    return v / units
  end
  -- commit: the units are really sold (the route takes them): the enchanter's need shrinks.
  local function Marginal(a, crafts, commit)
    local u = a.unit
    if not (u and u.item and u.item ~= 0) then return 0, 0, 0, 0 end
    local units = crafts * u.q
    local de, deBy = nil, nil
    if u.de then
      if ctx then
        deBy = ctx.deBy(u.item)
        if deBy then de = DEValue(u.item, units, deBy) or u.de end
      else
        de = u.de
      end
    end
    local other = math.max(u.vendor or 0, de or 0)
    local ahUnits = 0
    if u.ah and u.ah > other * ns.AH_MARGIN then
      local cap = capOf[u.item]
      if cap == nil then cap = ns.SaleCap(u.item) capOf[u.item] = cap end
      ahUnits = math.min(units, math.max(0, cap - (soldAH[u.item] or 0)))
    end
    local rest = units - ahUnits
    if deBy and rest > 0 and ahUnits > 0 then -- fewer units left to disenchant: their own value
      local d2 = DEValue(u.item, rest, deBy)
      if d2 then de = d2 other = math.max(u.vendor or 0, de) end
    end
    local useDE = de ~= nil and de > (u.vendor or 0)
    if commit and useDE and deBy then DEValue(u.item, rest, deBy, true) end
    return ahUnits * (u.ah or 0) + rest * other, ahUnits, useDE and rest or 0, useDE and 0 or rest, deBy
  end
  local left -- stock not used yet by earlier points
  if stock then
    left = {}
    for item, n in pairs(stock) do left[item] = n end
  end
  local interUnitCostMemo = {}
  local function InterUnitCost(item)
    local v = interUnitCostMemo[item]
    if v ~= nil then return v end
    local sub = producers[item]
    if not sub then interUnitCostMemo[item] = ns.ItemValue(item) return interUnitCostMemo[item] end
    local rawI = {}
    Expand(sub, producers, 1, rawI, {}, 1 / math.max(1, ns.Recipes[sub][6]))
    v = Total(rawI)
    interUnitCostMemo[item] = v
    return v
  end
  -- Walks a recipe tree against `left`, crediting owned intermediates (e.g. crafted Whirring Bronze Gizmos)
  -- BEFORE expanding into raw mats so crafting an intermediate preserves 100% of its free-stock value!
  -- Hoisted closure + reusable wiped scratch tables eliminate ~18 MB GC churn per UpdateNeeds pass.
  local wtSpent, wtUncov = {}, {}
  local wtSaved, wtConsume, wtRawAcc, wtUsedOut = 0, false, nil, nil
  local function WalkRecurse(sp, m, depth)
    local reag = ns.Recipes[sp] and ns.Recipes[sp][7]
    if not reag then return end
    for j = 1, #reag, 2 do
      local item, reqAmt = reag[j], reag[j + 1] * m
      local sub = producers[item]
      if sub and sub ~= sp and depth < 4 then
        local avail = math.max(0, (left[item] or 0) - (not wtConsume and (wtSpent[item] or 0) or 0))
        local take = avail > 0 and (reqAmt < avail and reqAmt or avail) or 0
        if take > 0 then
          wtSaved = wtSaved + take * InterUnitCost(item)
          if wtConsume then
            left[item] = math.max(0, (left[item] or 0) - take)
            if wtUsedOut then wtUsedOut[item] = (wtUsedOut[item] or 0) + take end
          else
            wtSpent[item] = (wtSpent[item] or 0) + take
          end
        end
        local rem = reqAmt - take
        if rem > 1e-9 then
          WalkRecurse(sub, rem / math.max(1, ns.Recipes[sub][6]), depth + 1)
        end
      else
        if wtConsume and wtRawAcc then wtRawAcc[item] = (wtRawAcc[item] or 0) + reqAmt end
        local avail = math.max(0, (left[item] or 0) - (not wtConsume and (wtSpent[item] or 0) or 0))
        local direct = avail > 0 and (reqAmt < avail and reqAmt or avail) or 0
        if direct > 0 then
          wtSaved = wtSaved + direct * ((ivTbl and ivTbl[item]) or ns.ItemValue(item))
          if wtConsume then
            left[item] = math.max(0, (left[item] or 0) - direct)
          else
            wtSpent[item] = (wtSpent[item] or 0) + direct
          end
        end
        local rem = reqAmt - direct
        if rem > 1e-9 then
          local t = ns.ITEM_TRANSFORMS[item]
          local ol = t and math.max(0, (left[t.other] or 0) - (not wtConsume and (wtSpent[t.other] or 0) or 0)) or 0
          if ol > 0 then
            local availOther = t.isSmall and (ol * t.ratio) or (ol / t.ratio)
            local conv = rem < availOther and rem or availOther
            if conv > 0 then
              wtSaved = wtSaved + conv * ((ivTbl and ivTbl[item]) or ns.ItemValue(item))
              local usedOther = t.isSmall and (conv / t.ratio) or (conv * t.ratio)
              if wtConsume then
                left[t.other] = math.max(0, (left[t.other] or 0) - usedOther)
              else
                wtSpent[t.other] = (wtSpent[t.other] or 0) + usedOther
              end
              rem = rem - conv
            end
          end
        end
        if not wtConsume and rem > 1e-9 then wtUncov[item] = true end
      end
    end
  end
  local function WalkStockTree(spell, mult, consume, rawAcc, usedOut)
    wtSaved = 0
    wtConsume = consume and true or false
    wtRawAcc = rawAcc
    wtUsedOut = usedOut
    if not wtConsume then
      for k in pairs(wtSpent) do wtSpent[k] = nil end
      for k in pairs(wtUncov) do wtUncov[k] = nil end
    end
    WalkRecurse(spell, mult, 0)
    return wtSaved, not wtConsume and wtUncov or nil
  end
  local calFn = ns.Calibration
  local calO = calFn and calFn("orange") or nil
  local calY = calFn and calFn("yellow") or nil
  local calG = calFn and calFn("green") or nil
  local hasCal = calO ~= nil or calY ~= nil or calG ~= nil
  local mfloor = math.floor
  local function FastSkillUp(r, rankNow)
    local y, g = r[2], r[3]
    if rankNow >= g then return 0 end
    if rankNow < y then
      if calO then return calO < 1 and calO or 1 end
      return 1
    end
    local p = (g - rankNow) / (g - y)
    if hasCal then
      local f = (rankNow < mfloor((y + g) * 0.5)) and calY or calG
      if f then local pf = p * f; return pf < 1 and pf or 1 end
    end
    return p
  end
  local function ActionGainLive(a, rankNow)
    local g = FastSkillUp(a.r, rankNow) * a.pts
    local sls = a.sameLineSubs
    if not sls then return g end
    if left then
      for j = 1, #sls do
        local s = sls[j]
        local needUnits = s.needUnits
        local ownedUnits = left[s.outItem] or 0
        local uncovFrac = needUnits > 0 and (1 - ownedUnits / needUnits) or 1
        if uncovFrac > 1e-6 then
          g = g + s.crafts * uncovFrac * FastSkillUp(s.r, rankNow) * s.pts
        end
      end
    else
      for j = 1, #sls do
        local s = sls[j]
        g = g + s.crafts * FastSkillUp(s.r, rankNow) * s.pts
      end
    end
    return g
  end
  local cur = rank
  local producedStep = {} -- [itemID] = { { step = planStep, avail = units } } for cross-step intermediate reuse
  local preOwned = {}
  for item, c in pairs(owned or {}) do preOwned[item] = c end
  for item, c in pairs(stock or {}) do preOwned[item] = math.max(preOwned[item] or 0, c) end
  local function TrimStepSales(stepTbl, item, units)
    if units <= 1e-9 then return end
    if stepTbl then stepTbl.reused = (stepTbl.reused or 0) + units end
    local rem = units
    local function cut(tbl)
      if not tbl then return end
      for _, k in ipairs({ "ah", "de", "vendor" }) do
        local v = tbl[k] or 0
        if v > 0 and rem > 0 then
          local take = v < rem and v or rem
          tbl[k] = v - take
          rem = rem - take
        end
      end
    end
    if stepTbl and stepTbl.sales then
      local prevTot = (stepTbl.sales.ah or 0) + (stepTbl.sales.de or 0) + (stepTbl.sales.vendor or 0)
      cut(stepTbl.sales)
      if prevTot > 0 and stepTbl.back then
        local newTot = (stepTbl.sales.ah or 0) + (stepTbl.sales.de or 0) + (stepTbl.sales.vendor or 0)
        stepTbl.back = stepTbl.back * (newTot / prevTot)
      end
    end
    local rem2 = units
    local is = info.sales[item]
    if is then
      for _, k in ipairs({ "ah", "de", "vendor" }) do
        local v = is[k] or 0
        if v > 0 and rem2 > 0 then
          local take = v < rem2 and v or rem2
          is[k] = v - take
          rem2 = rem2 - take
        end
      end
    end
  end
  local gains = {}
  local nActions = #actions
  local closed, open, pick = opts and opts.closed, opts and opts.open, opts and opts.pick
  local flat = opts and opts.flat
  while cur < target do
    local best, bestCost, bestN, topGain = nil, nil, nil, 0
    for i = 1, nActions do
      local a = actions[i]
      gains[i] = (not (ban and ban[a.spell]) and not (closed and closed[a.spell]) and cur >= a.minRank)
        and ActionGainLive(a, cur) or 0
      if a.scarce and gains[i] > 0 then
        for j = 1, #a.scarce do
          local item = a.scarce[j]
          if (have[item] or 0) < a.raw[item] / gains[i] - 1e-9 then gains[i] = 0 break end
        end
      end
      if gains[i] > topGain then topGain = gains[i] end
    end
    -- "profit" only keeps recipes at least half as fast as the fastest one: a slow recipe
    -- that sells well would otherwise win and multiply the crafts (and the mats). Not "simple":
    -- on real recipes it pushed it to more recipes and mats (Engineering 1-300: +74% gold).
    local floor = mode == "profit" and math.max(ns.MIN_GAIN, topGain * ns.PROFIT_SPEED)
      or opts and opts.floor or ns.MIN_GAIN
    -- "simple": the recipe of the last step, while it still levels well enough to stay on.
    local stay
    if mode == "simple" and plan[#plan] then
      local sp = plan[#plan].spell
      for i = 1, nActions do
        if actions[i].spell == sp then
          if gains[i] >= floor then stay = sp end
          break
        end
      end
    end
    for i = 1, nActions do
      local a = actions[i]
      local gain = gains[i]
      local affordable = true
      if budget and gain >= floor then
        local over = Outlay(a, 1 / gain) - (budget - spent + income)
        if over > 0 then
          affordable = false
          if not short or over < short then short = over end
        end
      end
      if gain >= floor and affordable then
        local n = 1 / gain -- actions for one expected point
        local stationPerPt = 0
        if a.stationItem and not stationPaid[a.stationFocus] and (have[a.stationItem] or 0) <= 0 then
          local stPrice = a.stationPrice or 0
          if stPrice > 0 then
            local greyRank = a.r and a.r[3] or target
            local span = math.max(1, math.min(target - cur, math.max(1, greyRank - cur)))
            stationPerPt = stPrice / span
          end
        end
        local cost = (flat and a.mats or a.cost) * n + (open and open[a.spell] and 0 or a.fixed) + stationPerPt
        if mode == "profit" then cost = a.mats * n + a.fixed + stationPerPt - (Marginal(a, n)) end
        local uncovRaw = nil
        if left then
          if a.hasSubs then
            local savedS
            savedS, uncovRaw = WalkStockTree(a.spell, n, false)
            cost = cost - savedS
          else
            for j = 1, #a.ids do
              local id = a.ids[j]
              local need = a.cnt[j] * n
              local l = left[id] or 0
              local direct = l > 0 and (need < l and need or l) or 0
              if direct > 0 then cost = cost - direct * a.val[j] end
              local rem = need - direct
              if rem > 0 then
                local t = ns.ITEM_TRANSFORMS[id]
                local ol = t and left[t.other]
                if ol and ol > 0 then
                  local avail = t.isSmall and (ol * t.ratio) or (ol / t.ratio)
                  local conv = rem < avail and rem or avail
                  if conv > 0 then cost = cost - conv * a.val[j] end
                end
              end
            end
          end
        end
        if mode == "simple" then
          local ref = a.mats * n + a.fixed -- the point's gross cost: free stock does not hide it
          if stay and a.spell ~= stay then
            cost = cost + math.max(ns.SIMPLE_SWITCH * ref, ns.SIMPLE_SWITCH_MIN)
          end
          for j = 1, #a.buyMats do
            local item = a.buyMats[j]
            local stillNeeded = (not uncovRaw) or uncovRaw[item]
            if stillNeeded and not acc[item] and (have[item] or 0) <= 0 then
              cost = cost + math.max(ns.SIMPLE_NEW_MAT * ref, ns.SIMPLE_NEW_MAT_MIN)
            end
          end
          if a.stationItem and not stationPaid[a.stationFocus] and not acc[a.stationItem] and (have[a.stationItem] or 0) <= 0 then
            cost = cost + math.max(ns.SIMPLE_NEW_MAT * ref, ns.SIMPLE_NEW_MAT_MIN)
          end
          if a.learnKind and not bought[a.spell] then
            cost = cost + math.max(ns.SIMPLE_LEARN[a.learnKind] * ref, ns.SIMPLE_LEARN_MIN)
          end
        end
        local better
        if pick and pick[cur] == a.spell then best, bestCost, bestN = a, cost, n break end
        if left then -- free stock: near-equal costs go to the faster recipe
          better = not best or cost < bestCost - 1e-6
            or (cost <= bestCost + 1e-6 and (n < bestN or (n == bestN and a.spell < best.spell)))
        else
          better = not best or cost < bestCost or (cost == bestCost and a.spell < best.spell)
        end
        if better then
          best, bestCost, bestN = a, cost, n
        end
      end
    end
    if not best then
      if short then info.reason, info.short = "budget", short
      else info.reason = topGain > 0 and "lowgain" or "grey" end
      info.bestGain = topGain
      break
    end
    short = nil
    local needStationAcc = best.stationItem and not stationPaid[best.stationFocus] and (have[best.stationItem] or 0) <= 0
    spent = spent + Outlay(best, bestN, true)
    if needStationAcc then
      acc[best.stationItem] = (acc[best.stationItem] or 0) + 1
      stationPaid[best.stationFocus] = true
    end
    -- Mats are paid before this point's crafts sell: peak taken before its income.
    if spent - income > (info.peak or 0) then info.peak = spent - income end
    bought[best.spell] = true
    for _, s in ipairs(best.learnSubs) do bought[s] = true end
    if left and best.hasSubs then
      WalkStockTree(best.spell, bestN, true, acc, info.used)
    else
      for item, c in pairs(best.raw) do
        local need = c * bestN
        acc[item] = (acc[item] or 0) + need
        if left then
          local l = left[item] or 0
          local direct = l > 0 and (need < l and need or l) or 0
          if direct > 0 then left[item] = l - direct end
          local rem = need - direct
          if rem > 0 then
            local t = ns.ITEM_TRANSFORMS[item]
            local ol = t and left[t.other]
            if ol and ol > 0 then
              local usedOther = t.isSmall and (rem / t.ratio) or (rem * t.ratio)
              left[t.other] = math.max(0, ol - usedOther)
            end
          end
        end
      end
    end
    local b = math.floor(cur / ns.MILESTONE) * ns.MILESTONE
    local m = info.milestones[b] or { mats = 0, points = 0, vendor = 0, de = 0, ah = 0, best = 0 }
    info.milestones[b] = m
    local value, ahU, deU, venU, deBy = Marginal(best, bestN, true)
    local pItem = best.unit and best.unit.item
    if pItem and pItem ~= 0 then
      soldAH[pItem] = (soldAH[pItem] or 0) + ahU
      local s = info.sales[pItem] or { ah = 0, de = 0, vendor = 0 }
      s.ah, s.de, s.vendor, s.deBy = s.ah + ahU, s.de + deU, s.vendor + venU, s.deBy or deBy
      info.sales[pItem] = s
    end
    m.mats, m.points, m.best = m.mats + best.mats * bestN, m.points + 1, m.best + value
    income = income + value
    m.vendor = m.vendor + best.back.vendor * bestN
    for _, k in ipairs({ "de", "ah" }) do
      if best.back[k] then m[k] = m[k] + best.back[k] * bestN else m[k .. "Missing"] = true end
    end
    local last = plan[#plan]
    if not (last and last.spell == best.spell and not (breaks and breaks[cur])) then
      last = { spell = best.spell, from = cur, crafts = 0, subs = {},
        learn = best.learn or nil, req = best.learn and best.minRank or nil, unpriced = best.priced == false or nil }
      plan[#plan + 1] = last
    end
    last.to, last.crafts = cur + 1, last.crafts + bestN
    last.back = (last.back or 0) + value -- what this step's crafts sell back (AH / disenchant / merchant)
    local ss = last.sales or { ah = 0, de = 0, vendor = 0 } -- how: units per way, for the step's hint
    ss.ah, ss.de, ss.vendor, ss.deBy = ss.ah + ahU, ss.de + deU, ss.vendor + venU, ss.deBy or deBy
    last.sales = ss
    for sub, crafts in pairs(best.subs) do last.subs[sub] = (last.subs[sub] or 0) + crafts * bestN end
    -- Cross-step intermediate carry-over: if this standalone step crafts an intermediate item
    -- (e.g. Fire Oil #6371 at 150-157 before Elixir of Fire Power at 157-196), feed its output
    -- into `left`/`have` so later steps reuse it instead of buying raw mats twice!
    if pItem and pItem ~= 0 and producers[pItem] == best.spell then
      local madeUnits = bestN * math.max(1, ns.Recipes[best.spell][6] or 1)
      if madeUnits > 1e-9 then
        local list = producedStep[pItem]
        if not list then list = {}; producedStep[pItem] = list end
        local tail = list[#list]
        if tail and tail.step == last then
          tail.avail = tail.avail + madeUnits
        else
          list[#list + 1] = { step = last, avail = madeUnits }
        end
        if left then
          left[pItem] = (left[pItem] or 0) + madeUnits
          have[pItem] = (have[pItem] or 0) + madeUnits
        end
      end
    end
    cur = cur + 1
  end

  -- Reconcile self-produced intermediates consumed by later steps:
  -- (a) When `left` was active, WalkStockTree already avoided double-buying raw mats; cap `info.used`
  --     at pre-existing stock and trim self-consumed units out of the earlier step's resale count.
  -- (b) When `left` was nil, deduct self-produced intermediates from later steps' `acc` & `sales`.
  if next(producedStep) then
    if left then
      for item, list in pairs(producedStep) do
        local totalUsed = info.used[item] or 0
        local baseOwn = preOwned[item] or 0
        local selfUsed = math.max(0, totalUsed - baseOwn)
        if baseOwn > 0 then
          info.used[item] = math.min(totalUsed, baseOwn)
        else
          info.used[item] = nil
        end
        if selfUsed > 1e-9 then
          local rem = selfUsed
          for _, src in ipairs(list) do
            if rem <= 1e-9 then break end
            local take = src.avail < rem and src.avail or rem
            src.avail = src.avail - take
            rem = rem - take
            TrimStepSales(src.step, item, take)
          end
        end
      end
    else
      local carry = {}
      local function Points(sp, at) return ns.Recipes[sp][1] == line and ns.SkillUpChance(sp, at) > 0 end
      for _, step in ipairs(plan) do
        for sub, crafts in pairs(step.subs) do
          local s = ns.Recipes[sub]
          local sItem = s and s[5]
          local list = sItem and carry[sItem]
          if list and #list > 0 and not Points(sub, step.to) then
            local needU = crafts * math.max(1, s[6] or 1)
            local usedU = 0
            for _, src in ipairs(list) do
              if needU <= 1e-9 then break end
              if src.avail > 1e-9 then
                local take = src.avail < needU and src.avail or needU
                src.avail = src.avail - take
                needU = needU - take
                usedU = usedU + take
                TrimStepSales(src.step, sItem, take)
              end
            end
            if usedU > 1e-9 then
              local raw, _ = {}, {}
              Expand(sub, producers, 1, raw, {}, usedU / math.max(1, s[6] or 1))
              for rItem, rCnt in pairs(raw) do acc[rItem] = math.max(0, (acc[rItem] or 0) - rCnt) end
            end
          end
        end
        local mr = ns.Recipes[step.spell]
        local mItem = mr and mr[5]
        if mItem and mItem ~= 0 and producers[mItem] == step.spell then
          local madeU = step.crafts * math.max(1, mr[6] or 1)
          if madeU > 1e-9 then
            carry[mItem] = carry[mItem] or {}
            carry[mItem][#carry[mItem] + 1] = { step = step, avail = madeU }
          end
        end
      end
    end
  end

  -- Owned intermediates replace the raw mats of their craft, only where that craft (and its own
  -- subs) gives no point at that step; outer ones first so nested subs are not removed twice.
  -- (When `left` is active, owned intermediates were already credited and deducted in `WalkStockTree`!)
  if owned and not left then
    local inter, tree = {}, {}
    local function Points(sp, at) return ns.Recipes[sp][1] == line and ns.SkillUpChance(sp, at) > 0 end
    for _, step in ipairs(plan) do
      for sub, crafts in pairs(step.subs) do
        local s = ns.Recipes[sub]
        if not tree[s[5]] then
          tree[s[5]] = {}
          Expand(sub, producers, 1, {}, tree[s[5]], 1 / math.max(1, s[6]))
        end
        local free = not Points(sub, step.from)
        for x in pairs(tree[s[5]]) do if Points(x, step.from) then free = false end end
        if free then inter[s[5]] = (inter[s[5]] or 0) + crafts * math.max(1, s[6]) end
      end
    end
    local done = {}
    repeat
      local pick
      for item in pairs(inter) do
        if not done[item] then
          pick = item
          for o in pairs(inter) do
            if not done[o] and o ~= item and tree[o][producers[item]] then pick = nil break end
          end
          if pick then break end
        end
      end
      if pick then
        done[pick] = true
        local use = math.min(owned[pick] or 0, math.floor(inter[pick] + 1e-9))
        if use > 0 then
          info.used[pick] = use
          local raw, subs, sub = {}, {}, producers[pick]
          Expand(sub, producers, 1, raw, subs, use / math.max(1, ns.Recipes[sub][6]))
          for r, c in pairs(raw) do acc[r] = math.max(0, (acc[r] or 0) - c) end
          for sp, c in pairs(subs) do
            local it = ns.Recipes[sp][5]
            if inter[it] then inter[it] = math.max(0, inter[it] - c * math.max(1, ns.Recipes[sp][6])) end
          end
        end
      end
    until not pick
  end

  for item, u in pairs(info.used) do
    local rounded = math.floor(u + 0.5)
    info.used[item] = rounded > 0 and rounded or nil
  end
  local needs = {}
  for item, c in pairs(acc) do
    local n = math.ceil(c - 1e-9)
    if n > 0 then needs[item] = n end
  end
  return needs, cur, plan, info
end

-- [itemID] = index of the first plan step whose crafts (main recipe or intermediates) use it.
local function FirstStepOf(plan)
  local when = {}
  for i, step in ipairs(plan or {}) do
    local spells = { step.spell }
    for sub in pairs(step.subs or {}) do spells[#spells + 1] = sub end
    for _, spell in ipairs(spells) do
      local reag = ns.Recipes[spell] and ns.Recipes[spell][7] or {}
      for j = 1, #reag, 2 do
        if not when[reag[j]] then when[reag[j]] = i end
      end
    end
  end
  return when
end
ns.FirstStepOf = FirstStepOf

-- Gathering professions level by gathering, not crafting: no needs computed.
ns.GATHERING = { [356] = "Fishing", [182] = "Herbalism", [393] = "Skinning", [186] = "Mining" }

-- What a trainer window showed for a recipe ({ cost, req, t }), recorded by Scan.lua.
function ns.TrainerSeen(spell)
  return ComradeCraftDB and ComradeCraftDB.trainer and ComradeCraftDB.trainer[spell]
end

-- Skill needed to learn a recipe: seen at a trainer, else LibProfessionDB's value capped at the
-- Forever client's yellow rank (the lib carries later-expansion values: Bolt of Runecloth 250
-- while it turns yellow at 210 on Forever). Second value: true when it is a guess.
function ns.RequiredSkill(spell, libReq)
  local seen = ns.TrainerSeen(spell)
  if seen and seen.req then return seen.req, false end
  local r = ns.Recipes[spell]
  if libReq and r and r[2] and r[2] > 0 and libReq > r[2] then return r[2], true end
  return libReq, false
end

-- True when a recipe comes from a teaching item (scroll, schematic...) and no trainer on Forever
-- was seen teaching it. LibProfessionDB's trainer lists are Cata/Wrath, where many such recipes
-- had become trainable (Thorium Widget, Superior Mana Potion...).
function ns.TaughtByItem(spell)
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  local item, isBook = nil, false
  if lib and lib.GetRecipeItem then item, isBook = lib:GetRecipeItem(spell) end
  if not item or isBook or ns.TrainerSeen(spell) then return false end
  for _, t in pairs(ComradeCraftDB and ComradeCraftDB.trainerSpots or {}) do
    if t.spells and t.spells[spell] then return false end
  end
  return true
end

-- Trainer recipes of a skill line not known yet: { [spellID] = requiredSkill } up to maxRank.
-- Recipes seen at a real trainer win over LibProfessionDB (whose values are partly Classic's).
-- Skips recipes the user skipped, recipes absent from a scanned trainer of that skill tier,
-- or recipes with no eligible friendly trainer left (e.g. refused at current rank).
-- rank (optional): the planned character's skill, for trainer refusals (else the logged-in one's).
function ns.TrainerRecipes(line, maxRank, known, rank)
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  local all = lib and lib.GetRecipes and lib:GetRecipes(line)
  local out = {}
  for spell, e in pairs(all or {}) do
    local req = ns.RequiredSkill(spell, e.requiredSkill)
    if req and not known[spell] and ns.Recipes[spell]
      and not (lib.IsHiddenRecipe and lib:IsHiddenRecipe(spell)) then
      local kinds = lib.GetRecipeSourceKinds and lib:GetRecipeSourceKinds(spell)
      if kinds and kinds.trainer and not ns.TaughtByItem(spell) then out[spell] = req end
    end
  end
  for spell, seen in pairs(ComradeCraftDB and ComradeCraftDB.trainer or {}) do
    local r = ns.Recipes[spell]
    if r and r[1] == line and not known[spell] and seen.req then out[spell] = seen.req end
  end
  local skipped = ComradeCraftDB and ComradeCraftDB.skippedLearn or {}
  local spots = ComradeCraftDB and ComradeCraftDB.trainerSpots or {}
  local refused = ComradeCraftDB and ComradeCraftDB.trainerRefused or {}
  -- Recipes offered on scanned trainers of this profession, and skill ranges actually covered
  -- (Artisan-only 200-300 trainers do not cover 1-199 recipes).
  local scannedRanges, seenOnTrainer = {}, {}
  for _, t in pairs(spots) do
    if t.scanned and t.line == line and (t.maxReq or 0) > 0 then
      local lo = t.minReq or (t.maxReq <= 150 and 0 or t.maxReq)
      scannedRanges[#scannedRanges + 1] = { lo, t.maxReq }
      for sp in pairs(t.spells or {}) do seenOnTrainer[sp] = true end
    end
  end
  local function CoveredByScanned(req)
    for _, rng in ipairs(scannedRanges) do
      if req >= rng[1] and req <= rng[2] then return true end
    end
    return false
  end
  -- If a trainer of this profession refused us ("You'll need more training...") at `refRank`,
  -- unconfirmed recipes with req <= refRank cannot be learned yet: only apply to characters at
  -- or above that refusal rank so a high-skill refusal never blocks a lower-rank alt.
  local deferUntil = 0
  for _, rf in pairs(refused) do
    if rf.line == line and (rf.rank or 0) > 0 and (rank == nil or rank >= rf.rank) then
      local nextTier = (rf.rank < 50 and 50) or (rf.rank < 125 and 125)
        or (rf.rank < 200 and 200) or (rf.rank < 275 and 275) or (rf.rank + 10)
      if nextTier > deferUntil then deferUntil = nextTier end
    end
  end
  for spell, req in pairs(out) do
    if req > maxRank or skipped[spell] then
      out[spell] = nil
    elseif CoveredByScanned(req) and not seenOnTrainer[spell] then
      -- A scanned trainer covering this skill tier didn't offer it on Forever.
      out[spell] = nil
    elseif ns.HasEligibleTrainer and ns.HasEligibleTrainer(spell, rank) == false then
      out[spell] = nil
    elseif deferUntil > 0 and not seenOnTrainer[spell] and req < deferUntil then
      if deferUntil <= maxRank then out[spell] = deferUntil else out[spell] = nil end
    end
  end
  return out
end

-- Recipes on a long cooldown (transmutes, Mooncloth): never a leveling step. Classic ids, plus
-- any recipe the addon saw on a long cooldown on one of your characters (Alerts.ScanCooldowns).
ns.COOLDOWN_RECIPES = { [11479] = true, [11480] = true, [17187] = true, [17559] = true, [17560] = true,
  [17561] = true, [17562] = true, [17563] = true, [17564] = true, [17565] = true, [17566] = true,
  [25146] = true, [18560] = true, [19566] = true, [1317279] = true } -- 19566 Salt Shaker (71h item use), 1317279 Legionite (47h)
-- Item-use profession cooldowns not present in RecipeCooldowns (e.g. Salt Shaker itemID 15846 -> spell 19566, 71h).
ns.ITEM_COOLDOWNS = {
  [15846] = { item = 15846, spell = 19566, length = 255600, line = 165, reqSkill = 250, label = "Salt Shaker" },
}
ns.ITEM_COOLDOWN_BY_SPELL = { [19566] = 15846 }
ns.MIN_COOLDOWN = 600 -- from 10 min on (Elemental Fire), a recipe cannot be ground; Campfire (5 min) can
local cooldownMemo
function ns.IsCooldownRecipe(spell)
  if ns.COOLDOWN_RECIPES[spell] then return true end
  local cd = ns.RecipeCooldowns and ns.RecipeCooldowns[spell]
  if cd and cd >= ns.MIN_COOLDOWN then return true end
  if cooldownMemo then
    local v = cooldownMemo[spell]
    if v ~= nil then return v end
  end
  local found = false
  for _, c in pairs(ComradeCraftDB and ComradeCraftDB.chars or {}) do
    if type(c) == "table" and c.cooldowns and c.cooldowns[spell] then found = true break end
  end
  if cooldownMemo then cooldownMemo[spell] = found end
  return found
end

-- Price of a recipe bought from a merchant: as seen on one (yours or a group member's), else the
-- game data's list price (before reputation discounts). Second value: true when seen.
function ns.RecipeBuyPrice(spell)
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  local item = lib and lib.GetRecipeItem and lib:GetRecipeItem(spell)
  local v = item and ns.ForeverDB and ns.ForeverDB.Vendor and ns.ForeverDB.Vendor(item)
  local p = item and ns.ItemPrices and ns.ItemPrices[item]
  local npcCost = (v and v.cost and v.cost > 0 and v.cost) or (p and p[2] and p[2] > 0 and p[2]) or nil
  if item and ((v and v.limited) or (ns.LIMITED_VENDOR_SCROLLS and ns.LIMITED_VENDOR_SCROLLS[item])) then
    local ahP = ns.AuctionRecipePrice and ns.AuctionRecipePrice(spell)
    if ahP and npcCost and ahP > npcCost * 2 then return ahP, false end
  end
  if v and v.cost and v.cost > 0 then return v.cost, true end
  if p and p[2] and p[2] > 0 then return p[2], false end
  return nil
end

-- Recipe items a route may buy at the AH: { [item] = spell }. Scan.lua watches AH searches for them.
ns.ahRecipeItems = ns.ahRecipeItems or {}
ns.AH_MISSING_TTL = 86400 -- searched at the AH and not listed: out of the routes for a day

-- True while a recipe item was searched at the AH and not listed (ComradeCraftDB.ahMissing).
function ns.AHRecipeMissing(item)
  local t = item and ComradeCraftDB and ComradeCraftDB.ahMissing and ComradeCraftDB.ahMissing[item]
  return t ~= nil and time() - t < ns.AH_MISSING_TTL
end

-- AH price of a recipe's teaching item (a looted pattern someone sells); nil without one, or
-- while a search found it unlisted.
function ns.AuctionRecipePrice(spell)
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  local item, isBook = nil, false
  if lib and lib.GetRecipeItem then item, isBook = lib:GetRecipeItem(spell) end
  if not item or isBook or ns.AHRecipeMissing(item) then return nil end
  local v = ns.PriceSource and ns.PriceSource(item)
  return v and v > 0 and v or nil
end

-- What learning a bought recipe costs: merchant price, else its AH price. nil if unknown.
local RLC_NIL = {}
function ns.RecipeLearnCost(spell)
  local m = ns.GetPriceMemo and ns.GetPriceMemo()
  if m and m.rlc then
    local c = m.rlc[spell]
    if c ~= nil then return c ~= RLC_NIL and c or nil end
  end
  local v
  if ns.IsVendorRecipe(spell) then v = ns.RecipeBuyPrice(spell)
  else v = ns.TaughtByItem(spell) and ns.AuctionRecipePrice(spell) or nil end
  if m and m.rlc then m.rlc[spell] = v ~= nil and v or RLC_NIL end
  return v
end

-- Looted recipes (no merchant, no trainer) whose pattern is on the AH, up to maxRank:
-- { [spell] = requiredSkill }. Its AH price counts in the route.
function ns.AuctionRecipes(line, maxRank, known)
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  local out = {}
  if not (lib and lib.GetRecipes and ns.PriceSource) then return out end
  local skipped = ComradeCraftDB and ComradeCraftDB.skippedLearn or {}
  for spell, e in pairs(lib:GetRecipes(line) or {}) do
    local req = ns.RequiredSkill(spell, e.requiredSkill)
    if req and req <= maxRank and not known[spell] and not skipped[spell] and ns.Recipes[spell]
      and not (lib.IsHiddenRecipe and lib:IsHiddenRecipe(spell)) and ns.TaughtByItem(spell)
      and not ns.IsVendorRecipe(spell) then
      local item = lib.GetRecipeItem and lib:GetRecipeItem(spell)
      if item then ns.ahRecipeItems[item] = spell end
      if ns.AuctionRecipePrice(spell) then out[spell] = req end
    end
  end
  return out
end

-- True for a recipe you buy from a merchant (no trainer teaches it on Forever).
function ns.IsVendorRecipe(spell)
  if ns.EXTRA_VENDORS and ns.EXTRA_VENDORS[spell] then return true end
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  local item = lib and lib.GetRecipeItem and lib:GetRecipeItem(spell)
  if item and ns.ForeverDB and ns.ForeverDB.Vendor and ns.ForeverDB.Vendor(item) then return true end
  local kinds = lib and lib.GetRecipeSourceKinds and lib:GetRecipeSourceKinds(spell)
  return kinds and kinds.vendor and (not kinds.trainer or ns.TaughtByItem(spell)) or false
end

-- True when character `c` may buy the recipe: no reputation needed, or its saved standing
-- (Scan.lua) is high enough. Unknown standing (a friend's character) = no.
function ns.RecipeRepOK(spell, c)
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  local item = lib and lib.GetRecipeItem and lib:GetRecipeItem(spell)
  local rep = item and ns.ItemReputation and ns.ItemReputation[item]
  if not rep then return true end
  local have = c and c.reps and c.reps[rep[1]]
  return have ~= nil and have >= rep[2]
end

-- Merchant-only recipes of `line` up to maxRank that a merchant of your faction sells and
-- character `c` may buy (reputation): { [spell] = requiredSkill }, like TrainerRecipes.
function ns.VendorRecipes(line, maxRank, known, c)
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  local out = {}
  if not (lib and lib.GetRecipes and ns.HasFriendlyVendor) then return out end
  local skipped = ComradeCraftDB and ComradeCraftDB.skippedLearn or {}
  for spell, e in pairs(lib:GetRecipes(line) or {}) do
    local req = ns.RequiredSkill(spell, e.requiredSkill)
    if req and req <= maxRank and not known[spell] and not skipped[spell] and ns.Recipes[spell]
      and not (lib.IsHiddenRecipe and lib:IsHiddenRecipe(spell)) and ns.IsVendorRecipe(spell)
      and ns.HasFriendlyVendor(spell) and ns.RecipeRepOK(spell, c) then
      out[spell] = req
    end
  end
  return out
end

-- Up to 3 recipes to learn next, from LibProfessionDB: not known, not hidden, with a
-- required skill, sorted learnable-now first (by grey rank, desc), then soonest.
function ns.NextRecipes(line, rank, known)
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  local all = lib and lib.GetRecipes and lib:GetRecipes(line)
  if not all then return {} end
  local now, soon = {}, {}
  for spell, e in pairs(all) do
    local req, capped = ns.RequiredSkill(spell, e.requiredSkill)
    local r = ns.Recipes[spell]
    local hidden = lib.IsHiddenRecipe and lib:IsHiddenRecipe(spell)
    if r and req and not known[spell] and not hidden and rank < r[3] then
      local kinds = lib.GetRecipeSourceKinds and lib:GetRecipeSourceKinds(spell) or {}
      local x = { spell = spell, req = req, grey = r[3], kinds = kinds,
        borrowed = capped or (lib.IsBorrowed and lib:IsBorrowed(spell, "requiredSkill")) }
      if req <= rank then
        if ns.FormulaChance(spell, rank) >= 0.5 then now[#now + 1] = x end
      elseif req <= rank + 25 then
        soon[#soon + 1] = x
      end
    end
  end
  -- Reliable sources first: trainer, vendor, quest, then drops/containers.
  local function rank_(x)
    local k = x.kinds
    return k.trainer and 1 or k.vendor and 2 or k.quest and 3 or 4
  end
  table.sort(now, function(a, b)
    if rank_(a) ~= rank_(b) then return rank_(a) < rank_(b) end
    return a.grey > b.grey or (a.grey == b.grey and a.spell < b.spell)
  end)
  table.sort(soon, function(a, b)
    if rank_(a) ~= rank_(b) then return rank_(a) < rank_(b) end
    return a.req < b.req or (a.req == b.req and a.spell < b.spell)
  end)
  local out = {}
  for _, list in ipairs({ now, soon }) do
    for _, x in ipairs(list) do
      if #out < 3 then out[#out + 1] = x end
    end
  end
  return out
end

-- Route type of a character, chosen by its owner in the Plan tab and synced with its record,
-- so every viewer (tooltips, give list, mail, shopping) follows the same choice.
function ns.RouteMode(c)
  return c and ROUTE_OK[c.route] and c.route or "cheap"
end

-- Sets the route of one of this account's characters and recomputes it.
function ns.SetRouteMode(key, mode)
  local c = ComradeCraftDB.chars and ComradeCraftDB.chars[key]
  if not c then return end
  c.route = ROUTE_OK[mode] and mode or nil
  c.updated = time() -- peers pick up the change with the next sync
  ns.UpdateNeeds(c)
  ns.RequestRefresh()
end

-- Skill to plan for in a profession: your local target for a friend (kit), else the character's
-- own target (synced), while above the current rank; else the current cap. Max ns.MAX_SKILL.
ns.MAX_SKILL = 300
function ns.TargetFor(c, p)
  local line = p and p.skillLine
  local t = c and line and (c.localTargets and c.localTargets[line] or c.targets and c.targets[line])
  if t and p.rank and t > p.rank then return math.min(t, ns.MAX_SKILL) end
  return p and p.max
end

-- Rank caps a plan from `cap` to `target` crosses: { 150, 225 } for 150 -> 260.
function ns.RankCaps(cap, target)
  local out = {}
  if not (cap and target) or cap < 75 then return out end
  local c = cap
  while c < target and c < ns.MAX_SKILL do out[#out + 1] = c c = c + 75 end
  return out
end

-- Sets a target (nil = back to the current cap). A friend's target stays on your side only.
function ns.SetTarget(key, line, value)
  local c = ComradeCraftDB.chars and ComradeCraftDB.chars[key]
  local field = "targets"
  if not c then
    c = ComradeCraftDB.remote and ComradeCraftDB.remote[key]
    field = "localTargets"
  end
  if not (c and line) then return end
  local p
  for _, x in pairs(c.professions or {}) do if x.skillLine == line then p = x end end
  if not p then return end
  value = tonumber(value)
  value = value and math.min(math.floor(value), ns.MAX_SKILL)
  if value and value <= (p.rank or 0) then value = nil end
  c[field] = c[field] or {}
  c[field][line] = value
  if not next(c[field]) then c[field] = nil end
  if field == "targets" then c.updated = time() end -- peers pick up the change with the next sync
  ns.UpdateNeeds(c)
  ns.RequestRefresh()
end

-- Group plan objective, chosen in Manage group > Options: "group" (default) = least gold spent
-- by the group, stock already held in the group is free; "solo" = market value for everything.
function ns.GroupObjective()
  local s = ComradeCraftDB and ComradeCraftDB.settings
  return s and s.groupObjective == "solo" and "solo" or "group"
end

-- Stores the objective and recomputes every character's needs.
function ns.SetGroupObjective(v)
  ComradeCraftDB.settings = ComradeCraftDB.settings or {}
  ComradeCraftDB.settings.groupObjective = v == "solo" and "solo" or "group"
  if ns.InvalidateNeedsCache then ns.InvalidateNeedsCache() end
  local all, keys = ns.AllChars(), {}
  for k in pairs(all) do keys[#keys + 1] = k end
  table.sort(keys) -- GroupStock's claim order: earlier keys' needs are fresh when later ones plan
  for _, k in ipairs(keys) do ns.UpdateNeeds(all[k], true) end
  ns.RequestRefresh()
end

-- Free stock for c under the "group" objective: its own bags + bank, plus what every other
-- character can spare (ns.Surplus). Vendor items left out. { [itemID] = count }.
function ns.GroupStock(c)
  local stock = {}
  local function Add(item, n)
    if n > 0 and not ns.IsVendorItem(item) then stock[item] = (stock[item] or 0) + n end
  end
  for _, src in ipairs({ c.bags or {}, c.bank or {}, c.mail or {} }) do
    for item, n in pairs(src) do Add(item, n) end
  end
  local selfKey = nil
  for k, ch in pairs(ns.AllChars and ns.AllChars() or {}) do
    if ch == c then selfKey = k break end
  end
  for item, rv in pairs(c.reserved or {}) do
    local isSelfRes = selfKey and type(rv) == "table" and rv.to
      and (rv.to == selfKey or (ns.IsSameChar and ns.IsSameChar(rv.to, selfKey)))
    local rq = (not isSelfRes and type(rv) == "table") and (rv.qty or 0) or 0
    if rq > 0 and stock[item] then
      stock[item] = stock[item] > rq and (stock[item] - rq) or nil
    end
  end
  local all = ns.AllChars()
  -- Others' spare goes first to characters sorted before c (by key), up to their missing mats.
  -- Deterministic, but favors lower keys and uses their last computed needs.
  local keys, claim = {}, {}
  for k in pairs(all) do keys[#keys + 1] = k end
  table.sort(keys)
  for _, k in ipairs(keys) do
    if all[k] == c then break end
    for _, need in pairs(all[k].needs or {}) do
      for item, n in pairs(need.items or {}) do claim[item] = (claim[item] or 0) + n end
    end
  end
  local bop = {} -- IsBoP once per item, not once per character holding it
  for _, o in pairs(all) do
    if o ~= c then
      local seen = {}
      for _, src in ipairs({ o.bags or {}, o.bank or {}, o.mail or {} }) do
        for item in pairs(src) do
          if not seen[item] then
            seen[item] = true
            if bop[item] == nil then bop[item] = ns.IsBoP(item) ~= false end -- unknown bind: not counted
            if not bop[item] then
              local spare = ns.Surplus(o, item)
              local taken = math.min(spare, claim[item] or 0)
              claim[item] = (claim[item] or 0) - taken
              Add(item, spare - taken)
            end
          end
        end
      end
    end
  end
  return stock
end

-- Leveling budget for a character, in copper (nil = no limit). Stored on your side, also for a
-- friend's character (a kit is paid with your gold). When unset/nil and liquid gold is known,
-- defaults to max(0, liquidGold - reserveFloor) where reserveFloor = db.reserveCopper or
-- min(10g, 25% liquid). Pass opts.unlimited == true (or store -1) for full-path preview.
function ns.BudgetFor(key, profOrOpts, maybeOpts)
  local profName, opts
  if type(profOrOpts) == "table" then
    opts = profOrOpts
    profName = opts.profName or opts.profession
  else
    profName = profOrOpts
    opts = type(maybeOpts) == "table" and maybeOpts or {}
  end
  if opts.unlimited == true or opts.fullPath == true then return nil end
  local db = ComradeCraftDB
  local stored
  if db and type(db.budgets) == "table" then
    if key and profName and db.budgets[key .. ":" .. tostring(profName)] ~= nil then
      stored = db.budgets[key .. ":" .. tostring(profName)]
    elseif profName and db.budgets[profName] ~= nil then
      stored = db.budgets[profName]
    elseif key and db.budgets[key] ~= nil then
      stored = db.budgets[key]
    end
  end
  if stored == -1 then return nil end
  if type(stored) == "number" and stored >= 0 then return stored end
  local liquidGold = opts.liquidGold ~= nil and tonumber(opts.liquidGold) or nil
  if liquidGold == nil and type(GetMoney) == "function" then
    local ok, m = pcall(GetMoney)
    if ok and type(m) == "number" then liquidGold = m end
  end
  if liquidGold == nil then return nil end
  local reserveFloor = (opts.reserveCopper ~= nil and tonumber(opts.reserveCopper))
    or (opts.reserveFloor ~= nil and tonumber(opts.reserveFloor))
    or (db and tonumber(db.reserveCopper))
  if reserveFloor == nil then
    reserveFloor = math.min(100000, math.floor(liquidGold * 0.25))
  end
  return math.max(0, math.floor(liquidGold - reserveFloor))
end
function ns.SetBudget(key, gold)
  if not (key and ComradeCraftDB) then return end
  gold = tonumber(gold)
  ComradeCraftDB.budgets = ComradeCraftDB.budgets or {}
  if gold == -1 then
    ComradeCraftDB.budgets[key] = -1
  else
    ComradeCraftDB.budgets[key] = gold and gold > 0 and math.floor(gold * 10000) or nil
  end
  local c = ns.AllChars()[key]
  if c then ns.UpdateNeeds(c) end
  ns.RequestRefresh()
end

-- Who can disenchant for character `c`: itself or a character of the same account (yours, or
-- the friend's own synced alts), the one with the most Enchanting. { deBy(item) -> key|nil }.
-- Dust/essences the other characters' plans disenchant for enchanter `key` (need.sales: units
-- whose deBy is key) come off its shopping list `net`. Returns { [mat] = { n, by = { [key] = n } } }.
function ns.ApplyIncomingDE(net, key)
  local inc = {}
  for k, x in pairs(ns.AllChars and ns.AllChars() or {}) do
    for _, n in pairs(x.needs or {}) do
      for item, s in pairs(n.sales or {}) do
        local matchDe = s.deBy == key or (s.deBy and ns.IsSameChar and ns.IsSameChar(s.deBy, key))
        if matchDe and (s.de or 0) > 0 then
          for mat, per in pairs(ns.DisenchantYield(item) or {}) do
            local t = inc[mat] or { n = 0, by = {} }
            inc[mat] = t
            t.n, t.by[k] = t.n + s.de * per, (t.by[k] or 0) + s.de * per
          end
        end
      end
    end
  end
  local out
  local function Credit(targetMat, cov, t, scale)
    if cov <= 0 then return end
    local m = net[targetMat] or 0
    net[targetMat] = m - cov > 0 and m - cov or nil
    out = out or {}
    local entry = out[targetMat] or { n = 0, by = {} }
    out[targetMat] = entry
    entry.n = entry.n + cov
    local denom = t.n > 0 and t.n or 1
    for k, v in pairs(t.by) do
      entry.by[k] = (entry.by[k] or 0) + (v * scale) * cov / (denom * scale)
    end
  end
  local rem = {}
  for mat, t in pairs(inc) do
    local avail = math.floor(t.n)
    local m = net[mat] or 0
    local cov = math.min(m, avail)
    if cov > 0 then Credit(mat, cov, t, 1) end
    rem[mat] = avail - cov
  end
  -- Second pass: apply leftover incoming essences to their convertible partner tier.
  for mat, left in pairs(rem) do
    local tr = left > 0 and ns.ITEM_TRANSFORMS[mat]
    if tr and (net[tr.other] or 0) > 0 then
      local prod = tr.isSmall and math.floor(left / tr.ratio) or (left * tr.ratio)
      local cov = math.min(net[tr.other] or 0, prod)
      if cov > 0 then Credit(tr.other, cov, inc[mat], tr.isSmall and (1 / tr.ratio) or tr.ratio) end
    end
  end
  return out
end

-- What enchanter character `ec` still lacks of `mat` for crafter `key`: its shopping list plus
-- the share already counted as coming from key's own disenchanting (so it is not counted twice).
function ns.DENeedFor(ec, mat, key)
  local n = ns.NeedOf(ec, mat)
  local inc = ec.needs and ec.needs[ns.ENCHANTING] and ec.needs[ns.ENCHANTING].incoming
  local t = inc and inc[mat]
  return n + (t and t.by and t.by[key] or 0)
end

-- prevNeeds: c's needs before this pass (its own Enchanting need until recomputed).
function ns.ResaleContext(c, key, prevNeeds, opts)
  local pool, list = {}, {}
  if c.peer then
    for k, x in pairs(ns.AllChars and ns.AllChars() or {}) do if x.peer == c.peer then pool[k] = x end end
  else
    for k, x in pairs(ComradeCraftDB and ComradeCraftDB.chars or {}) do pool[k] = x end
  end
  for k, x in pairs(pool) do
    for _, p in pairs(x.professions or {}) do
      if p.skillLine == ns.ENCHANTING and p.rank then list[#list + 1] = { key = k, rank = p.rank } end
    end
  end
  table.sort(list, function(a, b) return a.rank > b.rank end)
  -- deNeed(enchanter): mat -> count it still lacks for its Enchanting plan, nil when unknown.
  local needs = {}
  local function DENeed(k)
    if needs[k] ~= nil then return needs[k] or nil end
    local x = pool[k]
    local n = x and x.needs
    if not (n and n[ns.ENCHANTING]) and k == key then n = prevNeeds end
    local f
    if n and n[ns.ENCHANTING] then
      local holder, memo = { needs = n }, {}
      f = function(mat)
        local v = memo[mat]
        if v == nil then v = ns.DENeedFor(holder, mat, key) memo[mat] = v end
        return v
      end
    elseif x then
      -- Maxed enchanter (300/300): needs 0 mats, so DE still values mats at net resale (not gross BuyCost).
      f = function() return 0 end
    else
      f = false
    end
    needs[k] = f
    return f or nil
  end
  return { budget = ns.BudgetFor(key, opts), deNeed = DENeed, deBy = function(item)
    local req = ns.DisenchantSkill and ns.DisenchantSkill(item)
    if not req then return nil end
    for _, e in ipairs(list) do if e.rank >= req then return e.key end end
  end }
end

-- Recomputes c.needs[skillLine] for one character record (rank -> target, minus owned).
-- Shared bank alts never reserve materials for leveling: all of their stock is group surplus.
-- Deducts consumed stock across multiple professions on the same character so shared mats
-- (e.g. Tailoring + First Aid cloth, Blacksmithing + Engineering bars) are never double-counted.
-- Copper to learn a recipe: merchant or AH pattern, else the price seen at a trainer.
local function LearnPrice(spell)
  local v = ns.RecipeLearnCost and ns.RecipeLearnCost(spell)
  if v then return v end
  local t = ComradeCraftDB and ComradeCraftDB.trainer and ComradeCraftDB.trainer[spell]
  return type(t) == "table" and type(t.cost) == "number" and t.cost or 0
end

-- Which recipes to learn, and which to use at each point, chosen together: a recipe's price counts
-- once against all the points it would serve (the point-by-point pass can only spread it on a guess).
-- Starts from what costs nothing to learn, then adds, drops or swaps a recipe while that saves gold.
-- "simple" also counts the friction of each recipe, and of each switch. Returns opts for ComputeNeeds.
local PICK_TRIES = 12
-- skip (optional): { [spell] = true } recipes to do without.
local function PickRecipes(prep, rank, target, mode, floor, skip)
  local simple = mode == "simple"
  local acts, base, opened = {}, {}, {}
  for _, a in ipairs(prep.actions) do
    if not a.scarce and not (skip and skip[a.spell]) then
      local price = a.learn and LearnPrice(a.spell) or 0
      for _, s in ipairs(a.learnSubs) do price = price + LearnPrice(s) end
      price = price + (a.stationPrice or 0)
      local w, lo, hi = {}, math.max(rank, a.minRank), nil
      for cur = lo, target - 1 do
        local g = ActionGain(a, prep.line, cur)
        if g < floor then break end
        w[cur], hi = a.cost / g, cur
      end
      if hi then
        local x = { spell = a.spell, w = w, lo = lo, hi = hi, price = price, hop = 0 }
        if simple then
          local ref = a.mats
          x.hop = math.max(ns.SIMPLE_SWITCH * ref, ns.SIMPLE_SWITCH_MIN)
          local fetch = #(a.buyMats or {}) * math.max(ns.SIMPLE_NEW_MAT * ref, ns.SIMPLE_NEW_MAT_MIN)
          if a.learnKind then fetch = fetch + math.max(ns.SIMPLE_LEARN[a.learnKind] * ref, ns.SIMPLE_LEARN_MIN) end
          x.price = price + x.hop + fetch
        end
        acts[#acts + 1] = x
        if x.price <= 0 then
          x.open = true
          for cur = lo, hi do if not base[cur] or w[cur] < base[cur] then base[cur] = w[cur] end end
        end
      end
    end
  end
  -- Recipes to pay that can win somewhere; the others are never worth their price.
  local paid = {}
  for _, x in ipairs(acts) do
    if not x.open then
      for cur = x.lo, x.hi do
        if not base[cur] or x.w[cur] < base[cur] then paid[#paid + 1] = x break end
      end
    end
  end
  table.sort(paid, function(a, b) return a.spell < b.spell end)
  -- A point no open recipe gives counts as three times its fairest price: enough to be filled first.
  local hole = {}
  for _, x in ipairs(acts) do
    local share = x.price / (x.hi - x.lo + 1)
    for cur = x.lo, x.hi do
      local v = 3 * (x.w[cur] + share) + 1
      if not hole[cur] or v < hole[cur] then hole[cur] = v end
    end
  end
  local best, second, owner = {}, {}, {}
  local function Scan() -- the cheapest and next open recipe per point; returns the route's cost
    local sum = 0
    for cur = rank, target - 1 do
      best[cur], second[cur], owner[cur] = math.min(base[cur] or math.huge, hole[cur] or 0), hole[cur] or 0, false
    end
    for _, x in ipairs(paid) do
      if x.open then
        sum = sum + x.price
        local w = x.w
        for cur = x.lo, x.hi do
          local v = w[cur]
          if v < best[cur] then best[cur], second[cur], owner[cur] = v, best[cur], x
          elseif v < second[cur] then second[cur] = v end
        end
      end
    end
    for cur = rank, target - 1 do sum = sum + best[cur] end
    return sum
  end
  local function Gain(x) -- what opening x saves
    local v, w = -x.price, x.w
    for cur = x.lo, x.hi do if w[cur] < best[cur] then v = v + best[cur] - w[cur] end end
    return v
  end
  local function Settle(locked) -- add the best, then drop the useless, until neither helps
    local sum = Scan()
    for _ = 1, 80 do
      local bx, bg = nil, 1
      for _, x in ipairs(paid) do
        if x ~= locked then
          local g
          if x.open then
            g = x.price
            for cur = x.lo, x.hi do if owner[cur] == x then g = g - (second[cur] - best[cur]) end end
          else g = Gain(x) end
          if g > bg then bx, bg = x, g end
        end
      end
      if not bx then break end
      bx.open = not bx.open
      sum = Scan()
    end
    return sum
  end
  local total = Settle()
  local function Save() local t = {} for i, x in ipairs(paid) do t[i] = x.open end return t end
  local function Load(t) for i, x in ipairs(paid) do x.open = t[i] end end
  -- Then try the route without each of its dearest recipes, and with each one left out.
  local keep = Save()
  local tries = {}
  for _, x in ipairs(paid) do
    if x.open then tries[#tries + 1] = { x, x.price * 1e6 }
    else tries[#tries + 1] = { x, Gain(x) } end
  end
  table.sort(tries, function(a, b) if a[2] ~= b[2] then return a[2] > b[2] end return a[1].spell < b[1].spell end)
  for i = 1, math.min(#tries, PICK_TRIES) do
    local x = tries[i][1]
    x.open = not x.open
    local t = Settle(x)
    if t < total - 1 then total, keep = t, Save() else Load(keep) end
  end
  Scan()
  for cur = rank, target - 1 do -- no hole left where some recipe can give the point
    if not base[cur] and not owner[cur] then
      local bx, bv
      for _, x in ipairs(paid) do
        local v = x.w[cur] and x.w[cur] + x.price / (x.hi - x.lo + 1)
        if v and (not bv or v < bv) then bx, bv = x, v end
      end
      if bx then
        bx.open = true
        Scan()
      end
    end
  end
  local closed = {}
  for _, x in ipairs(paid) do if x.open then opened[x.spell] = true end end
  for _, x in ipairs(acts) do if not x.open then closed[x.spell] = true end end
  if not simple then return { open = opened, closed = closed, floor = floor } end
  -- Simple: the cheapest chain through the open recipes, each switch counted.
  local set = {}
  for _, x in ipairs(acts) do if x.open then set[#set + 1] = x end end
  local cost, from = {}, {}
  for i = 1, #set do cost[i] = 0 end
  local prevBest, prevI = 0, 0
  for cur = rank, target - 1 do
    local row, nb, ni = {}, math.huge, 0
    local nc = {}
    for i, x in ipairs(set) do
      local w = x.w[cur]
      local v = math.huge
      if w then
        if cur > rank and cost[i] <= prevBest + x.hop then v, row[i] = cost[i] + w, i
        else v, row[i] = prevBest + (cur > rank and x.hop or 0) + w, prevI end
      end
      nc[i] = v
      if v < nb then nb, ni = v, i end
    end
    if ni == 0 then break end
    cost, from[cur], prevBest, prevI = nc, row, nb, ni
  end
  local pick, i, last = {}, prevI, target - 1
  while last >= rank and not from[last] do last = last - 1 end
  for cur = last, rank, -1 do
    pick[cur] = set[i].spell
    i = from[cur][i]
  end
  return { open = opened, closed = closed, floor = floor, pick = pick }
end

-- What a merchant pays for a step's crafts (units a later step uses are not sold).
local function MerchantBack(st)
  local r = ns.Recipes[st.spell]
  local item = r and r[5]
  if not item or item == 0 or not st.crafts or st.unpriced or not ns.PriceSource then return 0 end
  return math.max(0, st.crafts * math.max(1, r[6]) - (st.reused or 0)) * ns.ResaleOptions(item).vendor
end

-- Gold a route costs: mats at their value plus recipes to learn, minus what its crafts sell back:
-- the best way in "profit" mode, to a merchant in the others.
-- all: every recipe the character knows (any profession: Mining smelts too).
function ns.RouteNetCost(gross, plan, all, mode)
  local v = 0
  for item, k in pairs(gross or {}) do
    local uv = ns.ItemValue(item) or 0
    if uv <= 0 and ns.DEPLOYABLE_STATION_ITEMS and ns.DEPLOYABLE_STATION_ITEMS[item] and ns.StationBuyCost then
      uv = ns.StationBuyCost(ns.DEPLOYABLE_STATION_ITEMS[item])
    end
    v = v + k * uv
  end
  local seen = {}
  for _, st in ipairs(plan or {}) do
    local spells = { st.spell }
    for x in pairs(st.subs or {}) do spells[#spells + 1] = x end
    for _, s in ipairs(spells) do
      if not all[s] and not seen[s] then
        seen[s] = true
        v = v + LearnPrice(s)
      end
    end
    v = v - (mode == "profit" and (st.back or 0) or MerchantBack(st))
  end
  return v
end

-- Quest-reward recipes are never part of the route (the quest may be out of reach), but one
-- that would make it clearly cheaper is offered as an alternative: { spell, quest, save }.
local MAX_ALT_TRIES, MAX_ALTS = 4, 2
function ns.QuestAlternatives(p, target, known, all, owned, learnable, mode, stock, breaks, base, opts)
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  if not (lib and lib.GetRecipeSources and ns.PriceSource) then return nil end
  local cands = {}
  for _, spell in ipairs(ns.RecipesOfLine(p.skillLine)) do
    local r = ns.Recipes[spell]
    if r and r[1] == p.skillLine and not known[spell] and not learnable[spell] and r[2] > p.rank then
      local src = lib:GetRecipeSources(spell)
      local q = src and src.quest and src.quest[1]
      local req = ns.RequiredSkill(spell, lib.GetRequiredSkill and lib:GetRequiredSkill(p.skillLine, spell))
      if q and (req or 0) < target then cands[#cands + 1] = { spell = spell, quest = q.id or q, req = req or 0 } end
    end
  end
  table.sort(cands, function(a, b) return a.req < b.req end)
  local out = {}
  for i = 1, math.min(MAX_ALT_TRIES, #cands) do
    local a = cands[i]
    local l2 = {}
    for s, rq in pairs(learnable) do l2[s] = rq end
    l2[a.spell] = a.req
    local g2, r2, p2 = ns.ComputeNeeds(p.rank, target, known, all, owned, l2, mode, stock, breaks, nil, opts)
    local uses = false
    for _, st in ipairs(p2) do if st.spell == a.spell or (st.subs and st.subs[a.spell]) then uses = true end end
    if uses and r2 >= base.reached then
      local save = base.cost - ns.RouteNetCost(g2, p2, all or known, mode)
      if save >= math.max(10000, base.cost * 0.05) then
        out[#out + 1] = { spell = a.spell, quest = a.quest, save = save }
      end
    end
  end
  table.sort(out, function(x, y) return x.save > y.save end)
  while #out > MAX_ALTS do out[#out] = nil end
  return #out > 0 and out or nil
end

-- The greedy spreads a bought recipe's price over its points, so it may buy one used for only a
-- few: retry without each (dearest per point first) and keep a cheaper route that reaches as far.
local MAX_DROP_TRIES = 6
function ns.DropCostlyBuys(rank, target, known, all, owned, learnable, mode, stock, breaks, gross, reached, plan, info, opts)
  local function Cost(g, pl) return ns.RouteNetCost(g, pl, all or known, mode) end
  local cost, tried, tries, dropped = Cost(gross, plan), {}, 0, nil
  local baseLearn, droppedBan = learnable, nil
  while tries < MAX_DROP_TRIES do
    local pts, cands = {}, {}
    for _, st in ipairs(plan) do
      local s = st.spell
      if st.learn and not tried[s] then
        if not pts[s] then
          local price = ns.RecipeLearnCost and ns.RecipeLearnCost(s)
          if price and price > 0 then cands[#cands + 1] = { spell = s, price = price } pts[s] = 0 end
        end
        if pts[s] then pts[s] = pts[s] + (st.to - st.from) end
      end
    end
    if #cands == 0 then break end
    table.sort(cands, function(a, b)
      local x, y = a.price / math.max(1, pts[a.spell]), b.price / math.max(1, pts[b.spell])
      if x ~= y then return x > y end
      return a.spell < b.spell
    end)
    local adopted = false
    for _, cd in ipairs(cands) do
      if tries >= MAX_DROP_TRIES then break end
      tried[cd.spell], tries = true, tries + 1
      local prep = CanReusePrep(rank, target, known, all, owned, baseLearn, mode, stock, cd.spell)
      local g2, r2, p2, i2, l2
      if prep then
        local savedBan = ns.routeBan
        local tBan = {}
        if savedBan then for x in pairs(savedBan) do tBan[x] = true end end
        if droppedBan then for x in pairs(droppedBan) do tBan[x] = true end end
        tBan[cd.spell] = true
        ns.routeBan = tBan
        g2, r2, p2, i2 = ns.ComputeNeeds(rank, target, known, all, owned, baseLearn, mode, stock, breaks, prep, opts)
        ns.routeBan = savedBan
      else
        l2 = {}
        for s, rq in pairs(learnable) do if s ~= cd.spell then l2[s] = rq end end
        g2, r2, p2, i2 = ns.ComputeNeeds(rank, target, known, all, owned, l2, mode, stock, breaks, nil, opts)
      end
      local c2 = Cost(g2, p2)
      if r2 >= reached and c2 < cost then
        if not l2 then
          l2 = {}
          for s, rq in pairs(learnable) do if s ~= cd.spell then l2[s] = rq end end
        end
        if prep then
          droppedBan = droppedBan or {}
          droppedBan[cd.spell] = true
        else
          baseLearn, droppedBan = l2, nil
        end
        learnable, gross, reached, plan, info, cost = l2, g2, r2, p2, i2, c2
        dropped = dropped or {}
        dropped[#dropped + 1] = cd.spell
        adopted = true
        break
      end
    end
    if not adopted then break end
  end
  if droppedBan and lastPrep and lastPrep.learnable == baseLearn then
    lastPrep.learnable = learnable
    lastPrep.baseBan = droppedBan
  end
  return gross, reached, plan, info, learnable, dropped
end

-- The other route types of a need, for the comparison: computed on first use, kept on the need
-- until it is recomputed (no one-by-one recipe dropping: a cheaper summary). need.alt: saved by v0.5.0.
-- Inputs kept outside the need (never saved: functions, stock copies), dropped with it.
local altArgsOf = setmetatable({}, { __mode = "k" })
function ns.NeedAlts(need)
  if need.alts then return need.alts end
  local a = altArgsOf[need]
  if not a then return need.alt and { need.alt } or {} end
  local sCtx, sBan = ns.resaleCtx, ns.routeBan
  ns.resaleCtx, ns.routeBan = a.ctx, nil
  if ns.BeginPriceMemo then ns.BeginPriceMemo() end
  local ok, res = pcall(function()
    local out = {}
    for _, om in ipairs(ns.ROUTES) do
      if om ~= need.mode then
        local g, r, pl, info = ns.BestRoute(a.rank, a.target, a.known, a.all, a.owned, a.learnable, om,
          a.stock, a.breaks, true)
        -- Missing mats against the stock before this route's share (no Lesser/Greater conversion).
        local items = {}
        for item, n in pairs(g) do
          local m = n - (a.owned[item] or 0)
          if m > 0 then items[item] = m end
        end
        out[#out + 1] = { mode = om, reached = r, milestones = info.milestones, gross = g, steps = #pl, items = items }
      end
    end
    return out
  end)
  if ns.EndPriceMemo then ns.EndPriceMemo() end
  ns.resaleCtx, ns.routeBan = sCtx, sBan
  if not ok then error(res, 0) end
  need.alts, altArgsOf[need] = res, nil
  return res
end

-- Strip computed route comparisons before SavedVariables flush so they never bloat or freeze across reloads.
ns.On("PLAYER_LOGOUT", function()
  if not ComradeCraftDB then return end
  for _, store in ipairs({ ComradeCraftDB.chars or {}, ComradeCraftDB.remote or {} }) do
    for _, c in pairs(store) do
      if type(c) == "table" and type(c.needs) == "table" then
        for _, n in pairs(c.needs) do
          if type(n) == "table" then n.alts = nil end
        end
      end
    end
  end
end)

-- Simple route: a recipe used for only a few points (in all) is left out when the route still
-- reaches as far, with fewer steps, for at most SIMPLE_MERGE more (share of the cost, floor).
-- Returns the route and the ban (ns.routeBan) the later recomputes of this route must keep.
ns.SIMPLE_MERGE_POINTS, ns.SIMPLE_MERGE, ns.SIMPLE_MERGE_MIN = 4, 0.12, 2000
local MAX_MERGE_TRIES = 4
function ns.DropShortSteps(rank, target, known, all, owned, learnable, mode, stock, breaks, gross, reached, plan, info, opts)
  -- Real outlay (toBuy): mats already held cost nothing, so a step running on them is not merged
  -- away for a route that has to buy new mats.
  local function Cost(g, pl)
    local toBuy = {}
    for item, k in pairs(g or {}) do
      local h = math.max(owned and owned[item] or 0, stock and stock[item] or 0)
      if k > h then toBuy[item] = k - h end
    end
    return ns.RouteNetCost(toBuy, pl, all or known, mode)
  end
  local base = Cost(gross, plan)
  local allow = base + math.max(ns.SIMPLE_MERGE_MIN, math.abs(base) * ns.SIMPLE_MERGE)
  local ban, tried, tries, saved = nil, {}, 0, ns.routeBan
  while tries < MAX_MERGE_TRIES and #plan > 1 do
    local pts, cands = {}, {}
    for _, st in ipairs(plan) do pts[st.spell] = (pts[st.spell] or 0) + (st.to - st.from) end
    for s, n in pairs(pts) do
      if n <= ns.SIMPLE_MERGE_POINTS and not tried[s] then cands[#cands + 1] = s end
    end
    if #cands == 0 then break end
    table.sort(cands, function(a, b) if pts[a] ~= pts[b] then return pts[a] < pts[b] end return a < b end)
    local adopted = false
    for _, s in ipairs(cands) do
      if tries >= MAX_MERGE_TRIES then break end
      tried[s], tries = true, tries + 1
      local b2 = {}
      for x in pairs(ban or {}) do b2[x] = true end
      b2[s] = true
      local prep = CanReusePrep(rank, target, known, all, owned, learnable, mode, stock, nil)
      if prep and prep.baseBan then
        local tBan = {}
        for x in pairs(b2) do tBan[x] = true end
        for x in pairs(prep.baseBan) do tBan[x] = true end
        ns.routeBan = tBan
      else
        ns.routeBan = b2
      end
      local g2, r2, p2, i2 = ns.ComputeNeeds(rank, target, known, all, owned, learnable, mode, stock, breaks, prep, opts)
      ns.routeBan = saved
      -- A step whose mats are all already held is dropped only if the replacement outlay is no higher.
      local covered, crafts = true, 0
      for _, st in ipairs(plan) do if st.spell == s then crafts = crafts + (st.crafts or 0) end end
      local reag = ns.Recipes[s] and ns.Recipes[s][7] or {}
      for j = 1, #reag, 2 do
        local h = math.max(owned and owned[reag[j]] or 0, stock and stock[reag[j]] or 0)
        if reag[j + 1] * crafts - 1e-9 > h then covered = false break end
      end
      if covered then
        local stFocus = ns.RecipeFocus and ns.RecipeFocus[s]
        local stItem = stFocus and ns.StationDeployItem and ns.StationDeployItem(stFocus)
        if stItem and math.max(owned and owned[stItem] or 0, stock and stock[stItem] or 0) <= 0 then
          covered = false
        end
      end
      if r2 >= reached and #p2 < #plan and Cost(g2, p2) <= (covered and base or allow) then
        gross, reached, plan, info, ban = g2, r2, p2, i2, b2
        adopted = true
        break
      end
    end
    if not adopted then break end
  end
  return gross, reached, plan, info, ban
end

-- The route shown: the point-by-point route and the one built on PickRecipes, whichever needs less
-- gold for what is not held yet ("simple": without more than SIMPLE_MORE_STEPS extra steps).
-- quick: without retrying the bought recipes and short steps one by one (route comparison).
-- Returns gross, reached, plan, info, learnable, skipped recipes, ban of the merged steps.
local function MergeRouteOpts(baseOpts, extraOpts)
  if type(baseOpts) ~= "table" then return extraOpts end
  if type(extraOpts) ~= "table" then return baseOpts end
  local m = {}
  for k, v in pairs(baseOpts) do m[k] = v end
  for k, v in pairs(extraOpts) do m[k] = v end
  return m
end

ns.SIMPLE_MORE_STEPS = 2
function ns.BestRoute(rank, target, known, all, owned, learnable, mode, stock, breaks, quick, routeOpts)
  local gross, reached, plan, info = ns.ComputeNeeds(rank, target, known, all, owned, learnable, mode, stock, breaks, nil, routeOpts)
  local opts = routeOpts
  -- A slow recipe may finish a route that gets there anyway: a few more crafts can cost far less
  -- than a pattern bought for the last point.
  local floor = reached >= target and math.min(ns.LAST_GAIN, ns.MIN_GAIN) or ns.MIN_GAIN
  local prep = mode ~= "profit" and ns.PriceSource and CanReusePrep(rank, target, known, all, owned, learnable, mode, stock)
  if prep then
    local function Outlay(g, pl)
      local toBuy = {}
      for item, k in pairs(g) do
        local h = math.max(owned and owned[item] or 0, stock and stock[item] or 0)
        if k > h then toBuy[item] = k - h end
      end
      return ns.RouteNetCost(toBuy, pl, all or known, mode)
    end
    local cost, steps = Outlay(gross, plan), #plan
    local function Try(o)
      local merged = MergeRouteOpts(routeOpts, o)
      local g2, r2, p2, i2 = ns.ComputeNeeds(rank, target, known, all, owned, learnable, mode, stock, breaks, prep, merged)
      local c2 = Outlay(g2, p2)
      if r2 > reached or (r2 == reached and c2 < cost and (mode ~= "simple" or #p2 <= steps + ns.SIMPLE_MORE_STEPS)) then
        gross, reached, plan, info, cost, opts = g2, r2, p2, i2, c2, merged
      end
    end
    if mode == "simple" then Try({ flat = true }) end
    Try(PickRecipes(prep, rank, target, mode, floor))
  end
  if quick then return gross, reached, plan, info, learnable end
  opts = MergeRouteOpts(routeOpts, opts or { floor = floor })
  local skipped, ban
  gross, reached, plan, info, learnable, skipped = ns.DropCostlyBuys(rank, target, known, all, owned,
    learnable, mode, stock, breaks, gross, reached, plan, info, opts)
  if mode == "simple" then
    gross, reached, plan, info, ban = ns.DropShortSteps(rank, target, known, all, owned,
      learnable, mode, stock, breaks, gross, reached, plan, info, opts)
  end
  return gross, reached, plan, info, learnable, skipped, ban
end

-- AH-bought recipes of the route (the pattern may not be listed): the route without each, so
-- the step can name what replaces it. { [spell] = { spell = replacement|nil, extra = copper, reached } }
local MAX_AH_FALLBACKS = 2
function ns.AHFallbacks(rank, target, known, all, owned, learnable, mode, stock, breaks, gross, plan, routeOpts)
  local out, n = nil, 0
  local cost = ns.RouteNetCost(gross, plan, all or known, mode)
  for _, st in ipairs(plan) do
    local s = st.spell
    if n >= MAX_AH_FALLBACKS then break end
    if st.learn and not (out and out[s]) and ns.TaughtByItem(s) and not ns.IsVendorRecipe(s)
      and ns.AuctionRecipePrice(s) then
      n = n + 1
      local prep = CanReusePrep(rank, target, known, all, owned, learnable, mode, stock, s)
      local g2, r2, p2
      if prep then
        local savedBan = ns.routeBan
        local tBan = {}
        if savedBan then for x in pairs(savedBan) do tBan[x] = true end end
        if prep.baseBan then for x in pairs(prep.baseBan) do tBan[x] = true end end
        tBan[s] = true
        ns.routeBan = tBan
        local pickOpts = mode ~= "profit" and PickRecipes(prep, rank, target, mode, math.min(ns.LAST_GAIN, ns.MIN_GAIN), tBan) or nil
        local merged = MergeRouteOpts(routeOpts, pickOpts)
        g2, r2, p2 = ns.ComputeNeeds(rank, target, known, all, owned, learnable, mode, stock, breaks, prep, merged)
        ns.routeBan = savedBan
      else
        local l2 = {}
        for sp, rq in pairs(learnable) do if sp ~= s then l2[sp] = rq end end
        g2, r2, p2 = ns.ComputeNeeds(rank, target, known, all, owned, l2, mode, stock, breaks, nil, routeOpts)
      end
      local repl
      for _, s2 in ipairs(p2) do
        if s2.spell ~= s and s2.from < st.to and s2.to > st.from then repl = s2.spell break end
      end
      out = out or {}
      out[s] = { spell = repl, extra = ns.RouteNetCost(g2, p2, all or known, mode) - cost, reached = r2 }
    end
  end
  return out
end

-- Weak-keyed reagent-signature cache (never persisted to SavedVariables!):
-- Skips 6-12x ComputeNeeds DP passes (~650-850ms & +2.5MB GC churn in live WoW) whenever
-- bags/mail change on non-craft items (e.g. Turtle Meat, greys, quest items, empty Mail open!).
local needsCache = setmetatable({}, { __mode = "k" })
local needsCacheEpoch = 1
function ns.InvalidateNeedsCache()
  needsCacheEpoch = needsCacheEpoch + 1
  lastPrep = nil
end

local function BuildNeedsSig(c, watchItems, owned, remStock, mode, groupObj, budget, charKey)
  local db = ComradeCraftDB
  local ahSkipN = 0
  if db and type(db.ahSkip) == "table" then for _ in pairs(db.ahSkip) do ahSkipN = ahSkipN + 1 end end
  -- This character's wishlist (what InjectNeeds reads), in list order: spell x qty, pinned.
  local wl = {}
  local entries
  if c.peer then entries = c.wishlist else entries = db and db.wishlist end
  for _, e in ipairs(type(entries) == "table" and entries or {}) do
    if type(e) == "table" and (c.peer or e.char == charKey) then
      wl[#wl + 1] = tostring(e.spell) .. "x" .. tostring(e.qty) .. (e.pinned and "p" or "")
    end
  end
  local parts = {
    tostring(needsCacheEpoch),
    tostring(mode or ""),
    tostring(groupObj or ""),
    tostring(budget or 0),
    tostring(c.level or 0),
    tostring(ns.PriceSourceName or ""),
    tostring(ns.PriceSource or ""),
    tostring(ahSkipN) .. ":" .. table.concat(wl, ","),
  }
  local pkeys = {}
  for name, p in pairs(c.professions or {}) do
    if type(p) == "table" and p.skillLine then pkeys[#pkeys + 1] = name end
  end
  table.sort(pkeys)
  for i = 1, #pkeys do
    local p = c.professions[pkeys[i]]
    local sl = p.skillLine
    local kn = c.known and c.known[sl]
    local kc = 0
    if type(kn) == "table" then for _ in pairs(kn) do kc = kc + 1 end end
    local tgt = ns.TargetFor and ns.TargetFor(c, p) or (p.max or 0)
    parts[#parts + 1] = tostring(sl) .. ":" .. tostring(p.rank or 0) .. ":" .. tostring(p.max or 0) .. ":" .. tostring(tgt or 0) .. ":" .. tostring(kc)
  end
  local wids = {}
  for iid in pairs(watchItems) do wids[#wids + 1] = iid end
  table.sort(wids)
  for i = 1, #wids do
    local iid = wids[i]
    local oq = owned[iid] or 0
    local sq = (remStock and remStock[iid]) or 0
    if oq > 0 or sq > 0 then
      parts[#parts + 1] = tostring(iid) .. "=" .. tostring(oq) .. "/" .. tostring(sq)
    end
  end
  return table.concat(parts, ";")
end

function ns.UpdateNeeds(c, force, updateOpts)
  local prevNeeds = c.needs
  if c.bankAlt then
    c.needs = {}
    if ns.ClearGiveCache then ns.ClearGiveCache() end
    return
  end
  local foundKey
  for key, ch in pairs(ns.AllChars and ns.AllChars() or {}) do
    if ch == c then foundKey = key break end
  end
  local owned = {}
  for _, src in ipairs({ c.bags or {}, c.bank or {}, c.mail or {} }) do
    for item, n in pairs(src) do owned[item] = (owned[item] or 0) + n end
  end
  for item, rv in pairs(c.reserved or {}) do
    local isSelfRes = foundKey and type(rv) == "table" and rv.to
      and (rv.to == foundKey or (ns.IsSameChar and ns.IsSameChar(rv.to, foundKey)))
    local rq = (not isSelfRes and type(rv) == "table") and (rv.qty or 0) or 0
    if rq > 0 and owned[item] then
      owned[item] = owned[item] > rq and (owned[item] - rq) or nil
    end
  end
  -- Count active incoming peer mail (1h delay) as owned so nobody double-farms/double-mails.
  if foundKey and ns.InTransitFor then
    local _, tlist = ns.InTransitFor(foundKey)
    for _, tr in ipairs(tlist or {}) do
      owned[tr.item] = (owned[tr.item] or 0) + (tr.qty or 0)
    end
  end
  if not (c.professions and c.known) then
    c.needs = {}
    if ns.Wishlist and ns.Wishlist.InjectNeeds and foundKey then
      ns.Wishlist.InjectNeeds(c, foundKey, owned)
    end
    if ns.ClearGiveCache then ns.ClearGiveCache() end
    return
  end

  local modeNow = ns.RouteMode(c)
  local groupObjNow = ns.GroupObjective()
  local budgetNow = foundKey and ns.BudgetFor and ns.BudgetFor(foundKey, updateOpts) or nil
  local baseStock = groupObjNow == "group" and ns.GroupStock(c) or nil
  local remOwned, remStock = {}, nil
  for item, n in pairs(owned) do remOwned[item] = n end
  if baseStock then
    remStock = {}
    for item, n in pairs(baseStock) do remStock[item] = n end
  end
  -- Simplest route: mats already in bags/bank/mail cost 0c when choosing recipes, in solo mode too
  -- (Simple Poultice mats held must beat buying Heavy Wool Bandage mats). Merged with group stock
  -- by max (GroupStock already counts the character's own mats). Cheapest/Profitable unchanged.
  if modeNow == "simple" then
    remStock = remStock or {}
    for item, n in pairs(remOwned) do
      if n > (remStock[item] or 0) then remStock[item] = n end
    end
  end

  -- Fast-path: if no relevant crafting reagent, profession rank/target/known, route mode, or price epoch changed,
  -- reuse prevNeeds in <0.1ms with 0 heap churn instead of re-running 6-12x ComputeNeeds DP passes!
  local cached = (not force) and needsCache[c] or nil
  if cached and type(prevNeeds) == "table" and next(prevNeeds) ~= nil then
    local curSig = BuildNeedsSig(c, cached.watchItems, owned, remStock, modeNow, groupObjNow, budgetNow, foundKey)
    if curSig == cached.sig then
      return
    end
  end

  c.needs = {}
  local watchItems = {}
  ns.calibrationMemo = {} -- skill-up calibration read once per pass (SkillLog)
  cooldownMemo = {}
  ns.routeBan = nil -- never left over from an aborted pass
  if ns.BeginPriceMemo then ns.BeginPriceMemo() end
  local ok, err = pcall(function()
  local all = {}
  for _, set in pairs(c.known) do
    for spell in pairs(set) do all[spell] = true end
  end
  local profList = {}
  for name, p in pairs(c.professions) do
    local known = p.skillLine and c.known[p.skillLine]
    -- A target the rank has caught up with goes back to the default (the cap).
    for _, f in ipairs({ "targets", "localTargets" }) do
      local t = c[f]
      if t and p.skillLine and t[p.skillLine] and p.rank and t[p.skillLine] <= p.rank then
        t[p.skillLine] = nil
        if not next(t) then c[f] = nil end
      end
    end
    local target = ns.TargetFor(c, p)
    if known and p.rank and target and p.rank < target and not ns.GATHERING[p.skillLine] then
      profList[#profList + 1] = { name = name, p = p, known = known }
    end
  end
  table.sort(profList, function(a, b) return (a.p.skillLine or 0) < (b.p.skillLine or 0) end)
  for _, entry in ipairs(profList) do
    local name, p, known = entry.name, entry.p, entry.known
    -- Route "with what you know" (kept as a summary) and route "optimal" (also learns
    -- trainer recipes on the way, like leveling guides do). Needs follow the optimal one.
    local target = ns.TargetFor(c, p)
    local caps = ns.RankCaps(p.max, target)
    local breaks
    for _, cap in ipairs(caps) do breaks = breaks or {} breaks[cap] = true end
    local learnable = ns.TrainerRecipes(p.skillLine, target, known, p.rank)
    for spell, req in pairs(ns.VendorRecipes(p.skillLine, target, known, c)) do
      if not learnable[spell] then learnable[spell] = req end
    end
    for spell, req in pairs(ns.AuctionRecipes(p.skillLine, target, known)) do
      if not learnable[spell] then learnable[spell] = req end
    end
    local unprunedLearnable = {}
    for s, rq in pairs(learnable) do unprunedLearnable[s] = rq end
    local mode = ns.RouteMode(c)
    local profOpts = MergeRouteOpts(updateOpts, { profName = name })
    ns.resaleCtx = ns.ResaleContext(c, foundKey, prevNeeds, profOpts)
    local routeOpts = MergeRouteOpts(profOpts, { budget = ns.resaleCtx and ns.resaleCtx.budget or nil })
    local _, kReached, _, kInfo = ns.ComputeNeeds(p.rank, target, known, all, remOwned, nil, mode, remStock, breaks, nil, routeOpts)
    -- routeBan (simple route, short steps merged): the later recomputes of this route keep it.
    local gross, reached, plan, info, skippedBuys, routeBan
    gross, reached, plan, info, learnable, skippedBuys, routeBan = ns.BestRoute(p.rank, target, known, all, remOwned,
      learnable, mode, remStock, breaks, false, routeOpts)
    -- Monotonicity guard: while shopping/looting mail at the same rank, target, route, known set,
    -- group objective, and budget, never mutate to a different recipe chain unless it strictly cuts
    -- personal remaining buy outlay by >= 5% (prevents buying mats from moving the goalposts!).
    local knownCount = 0
    for _ in pairs(known) do knownCount = knownCount + 1 end
    local curGroupObj = ns.GroupObjective and ns.GroupObjective() or "solo"
    local curBudget = ns.resaleCtx and ns.resaleCtx.budget or nil
    local prev = prevNeeds and prevNeeds[p.skillLine]
    if type(prev) == "table" and type(prev.plan) == "table" and type(prev.gross) == "table"
      and prev.rank == p.rank and prev.target == target and prev.mode == mode
      and prev.knownCount == knownCount and prev.groupObj == curGroupObj and prev.budget == curBudget
      and (prev.reached or 0) >= (reached or 0) then
      local prevUsedOk = true
      for iid, u in pairs(prev.used or {}) do
        if (remOwned[iid] or 0) < (u or 0) then prevUsedOk = false break end
      end
      -- A saved route that needs a mat nobody sells is never kept.
      for iid, q in pairs(info.noSale and prev.gross or {}) do
        if info.noSale[iid] and q > (remOwned[iid] or 0) then prevUsedOk = false break end
      end
      if prevUsedOk then
        local function PlanSig(pl)
          local t = {}
          for _, st in ipairs(pl or {}) do
            t[#t + 1] = tostring(st.from or 0) .. "-" .. tostring(st.to or 0) .. ":" .. tostring(st.spell or 0)
          end
          return table.concat(t, ",")
        end
        local function MissingBuyCost(g)
          local tot = 0
          for iid, q in pairs(g or {}) do
            local miss = math.max(0, (q or 0) - (remOwned[iid] or 0))
            if miss > 0 then tot = tot + miss * (ns.ItemValue(iid) or 0) end
          end
          return tot
        end
        local prevMissCost = MissingBuyCost(prev.gross)
        local newMissCost = MissingBuyCost(gross)
        local least = prevMissCost * 0.05 -- what a switch must save
        if mode ~= "profit" then -- net of the merchant's buy-back and of the recipes to buy, as when choosing
          prevMissCost = prevMissCost + ns.RouteNetCost(nil, prev.plan, all, mode)
          newMissCost = newMissCost + ns.RouteNetCost(nil, plan, all, mode)
        end
        local sameExactSteps = (PlanSig(plan) == PlanSig(prev.plan))
        if (not sameExactSteps and newMissCost >= prevMissCost - least) or (newMissCost > prevMissCost + 1) then
          gross = prev.gross
          reached = prev.reached
          plan = prev.plan
          info = {
            reason = prev.reason, bestGain = prev.bestGain, used = prev.used or {},
            milestones = prev.milestones, sales = prev.sales, peak = prev.peak, short = prev.short,
          }
        end
      end
    end
    ns.routeBan = routeBan
    -- Budget too small: the rest of the way without a limit, shown greyed (recipes the budget
    -- route learns count as known).
    local overPlan, overReached
    if info.reason == "budget" and ns.resaleCtx then
      local saved = ns.resaleCtx
      ns.resaleCtx = { deBy = saved.deBy }
      local kp = {}
      for s in pairs(known) do kp[s] = true end
      for _, st in ipairs(plan) do
        kp[st.spell] = true
        for sub in pairs(st.subs or {}) do kp[sub] = true end
      end
      local _, r2, p2 = ns.ComputeNeeds(reached, target, kp, all, {}, learnable, mode, nil, breaks, nil, { unlimited = true })
      ns.resaleCtx = saved
      for _, st in ipairs(p2) do st.over = true end
      if #p2 > 0 then overPlan, overReached = p2, r2 end
    end
    -- The other route types are computed only when the comparison is shown (ns.NeedAlts):
    -- what they need, with the stock as it is before this route takes its share.
    local function Copy(t)
      if not t then return nil end
      local o = {}
      for k, v in pairs(t) do o[k] = v end
      return o
    end
    local altArgs = { rank = p.rank, target = target, known = known, all = all, owned = Copy(remOwned),
      learnable = unprunedLearnable, stock = Copy(remStock), breaks = breaks, ctx = ns.resaleCtx }
    local alternatives = ns.QuestAlternatives(p, target, known, all, remOwned, learnable, mode, remStock, breaks,
      { reached = reached, cost = ns.RouteNetCost(gross, plan, all, mode) }, routeOpts)
    local ahFallback = ns.AHFallbacks(p.rank, target, known, all, remOwned, learnable, mode, remStock, breaks,
      gross, plan, routeOpts)
    -- Other routes' missing mats, against what is left before this route takes its share
    -- (no Lesser/Greater conversion: close enough for the comparison).
    ns.resaleCtx, ns.routeBan = nil, nil
    local net, vendor, have, handled = {}, {}, {}, {}
    for item, n in pairs(gross) do
      if not handled[item] then
        local t = ns.ITEM_TRANSFORMS[item]
        if t then
          local small = t.isSmall and item or t.other
          local big = t.isSmall and t.other or item
          handled[small], handled[big] = true, true
          local nS, nB = gross[small] or 0, gross[big] or 0
          local hS, mS, spS, hB, mB, spB = ns.PairBalance(remOwned[small] or 0, remOwned[big] or 0, nS, nB, t.ratio)
          remOwned[small], remOwned[big] = spS, spB
          if remStock then
            local _, _, rsS, _, _, rsB = ns.PairBalance(remStock[small] or 0, remStock[big] or 0, nS, nB, t.ratio)
            remStock[small], remStock[big] = rsS, rsB
          end
          if nS > 0 then
            have[small] = hS
            if mS > 0 then
              if ns.IsVendorItem(small) then vendor[small] = mS else net[small] = mS end
            end
          end
          if nB > 0 then
            have[big] = hB
            if mB > 0 then
              if ns.IsVendorItem(big) then vendor[big] = mB else net[big] = mB end
            end
          end
        else
          local avail = remOwned[item] or 0
          have[item] = avail
          remOwned[item] = math.max(0, avail - n)
          if remStock then remStock[item] = math.max(0, (remStock[item] or 0) - n) end
          if n > avail then
            if ns.IsVendorItem(item) then vendor[item] = n - avail else net[item] = n - avail end
          end
        end
      end
    end
    local incoming = p.skillLine == ns.ENCHANTING and foundKey and ns.ApplyIncomingDE(net, foundKey) or nil
    for item, u in pairs(info.used or {}) do
      remOwned[item] = math.max(0, (remOwned[item] or 0) - u)
      if remStock then remStock[item] = math.max(0, (remStock[item] or 0) - u) end
    end
    c.needs[p.skillLine] = { name = name, items = net, vendor = vendor, gross = gross, have = have,
      reached = reached, target = target, cap = p.max, rankCaps = caps, plan = plan, reason = info.reason,
      bestGain = info.bestGain, used = info.used, when = FirstStepOf(plan),
      knownOnly = { reached = kReached, reason = kInfo.reason },
      mode = mode, milestones = info.milestones, sales = info.sales, peak = info.peak, short = info.short,
      overPlan = overPlan, overReached = overReached, alternatives = alternatives, skippedBuys = skippedBuys,
      ahFallback = ahFallback, incoming = incoming,
      rank = p.rank, knownCount = knownCount, groupObj = curGroupObj, budget = curBudget,
    }
    altArgsOf[c.needs[p.skillLine]] = altArgs
    -- Record all reagents relevant to this leveling profession so unrelated loot skips full DP!
    for item in pairs(gross or {}) do watchItems[item] = true end
    for item in pairs(info.used or {}) do watchItems[item] = true end
    for _, spSet in ipairs({ known, unprunedLearnable }) do
      for sp in pairs(spSet or {}) do
        local r = ns.Recipes and ns.Recipes[sp]
        if r and type(r[7]) == "table" then
          for ri = 1, #r[7], 2 do watchItems[r[7][ri]] = true end
        end
        if r and r[5] and r[5] > 0 then watchItems[r[5]] = true end
      end
    end
  end
  if ns.Wishlist and ns.Wishlist.InjectNeeds and foundKey then
    ns.Wishlist.InjectNeeds(c, foundKey, remOwned)
    local wl = c.needs and c.needs[0]
    if wl and type(wl.gross) == "table" then
      for item in pairs(wl.gross) do watchItems[item] = true end
    end
  end
  end)
  if ns.EndPriceMemo then ns.EndPriceMemo() end
  lastPrep = nil
  ns.calibrationMemo = nil
  cooldownMemo = nil
  ns.resaleCtx, ns.routeBan = nil, nil
  if ok then
    -- Rebuild stock snapshot pre-deduction for cache signature match
    local stockPre = nil
    if baseStock then
      stockPre = {}
      for item, n in pairs(baseStock) do stockPre[item] = n end
    end
    if modeNow == "simple" then
      stockPre = stockPre or {}
      for item, n in pairs(owned) do
        if n > (stockPre[item] or 0) then stockPre[item] = n end
      end
    end
    needsCache[c] = {
      watchItems = watchItems,
      sig = BuildNeedsSig(c, watchItems, owned, stockPre, modeNow, groupObjNow, budgetNow, foundKey),
    }
  end
  if ns.ClearGiveCache then ns.ClearGiveCache() end
  if not ok then error(err, 0) end
end

-- =========================================================================
-- Non-destructive Shopping List Simulator (Public API for AH Terminals / Alts / Friends)
-- Never mutates c.route, c.targets, or c.needs - safe to preview & fund any route for peers!
-- =========================================================================
function ns.ListShoppingTargets()
  local out = {}
  local allChars = (ns.AllChars and ns.AllChars()) or {}
  local me = (ns.CharKey and ns.CharKey()) or nil
  local ownChars = (ComradeCraftDB and ComradeCraftDB.chars) or {}
  local keys = {}
  for ck, ch in pairs(allChars) do
    if type(ch) == "table" and not ch.bankAlt then keys[#keys + 1] = ck end
  end
  table.sort(keys, function(a, b)
    if a == me then return true end
    if b == me then return false end
    local aOwn = ownChars[a] ~= nil
    local bOwn = ownChars[b] ~= nil
    if aOwn ~= bOwn then return aOwn end
    return tostring(a) < tostring(b)
  end)
  for _, ck in ipairs(keys) do
    local ch = allChars[ck]
    local profs = {}
    local hasWishlist = type(ch.needs) == "table" and type(ch.needs[0]) == "table" and type(ch.needs[0].items) == "table" and next(ch.needs[0].items) ~= nil
    if hasWishlist then
      profs[#profs + 1] = { skillLine = 0, name = "Wishlist", rank = 0, max = 0, target = 0 }
    end
    local pTmp = {}
    for pname, p in pairs(ch.professions or {}) do
      if type(p) == "table" and p.skillLine and not ns.GATHERING[p.skillLine] then
        pTmp[#pTmp + 1] = {
          skillLine = p.skillLine,
          name = pname,
          rank = tonumber(p.rank) or 0,
          max = tonumber(p.max) or 75,
          target = ns.TargetFor(ch, p) or tonumber(p.max) or 75,
        }
      end
    end
    table.sort(pTmp, function(a, b) return (a.skillLine or 0) < (b.skillLine or 0) end)
    for _, pt in ipairs(pTmp) do profs[#profs + 1] = pt end
    if #profs > 0 then
      out[#out + 1] = {
        key = ck,
        displayName = (ns.DisplayName and ns.DisplayName(ck)) or tostring(ck):gsub("%-.*$", ""),
        class = ch.class,
        isSelf = (ck == me),
        isOwn = (ownChars[ck] ~= nil),
        isPeer = (ownChars[ck] == nil),
        route = ns.RouteMode(ch),
        profs = profs,
      }
    end
  end
  return out
end

function ns.SimulateShoppingPlan(charKey, profLine, targetOverride, routeOverride, opts)
  local allChars = (ns.AllChars and ns.AllChars()) or {}
  local c = charKey and allChars[charKey] or nil
  if type(c) ~= "table" then return nil end
  opts = type(opts) == "table" and opts or {}
  local me = (ns.CharKey and ns.CharKey()) or nil
  local isSelfChar = (me ~= nil) and (charKey == me or (ns.IsSameChar and ns.IsSameChar(charKey, me)))
  local ownChars = (ComradeCraftDB and ComradeCraftDB.chars) or {}
  local dispName = (ns.DisplayName and ns.DisplayName(charKey)) or tostring(charKey):gsub("%-.*$", "")
  local mode = (routeOverride == "simple" or routeOverride == "profit" or routeOverride == "cheap")
    and routeOverride or ns.RouteMode(c)
  local creditMap = (ns.Reserve and ns.Reserve.IncomingCreditMap and ns.Reserve.IncomingCreditMap(charKey)) or {}

  -- Wishlist (profLine == 0)
  if profLine == 0 then
    local nd = c.needs and c.needs[0]
    local entries, buyTotal, vendorTotal, doneCount = {}, 0, 0, 0
    if type(nd) == "table" then
      for iid, rawQ in pairs(nd.items or {}) do
        local cred = creditMap[iid] or 0
        local q = math.max(0, (rawQ or 0) - cred)
        if rawQ > 0 and q <= 0 then
          doneCount = doneCount + 1
        elseif q > 0 then
          local u = (ns.PriceSource and ns.PriceSource(iid)) or 0
          local tot = math.floor((u or 0) * q + 0.5)
          buyTotal = buyTotal + tot
          entries[#entries + 1] = {
            item_id = iid, qty = q, unitCost = u or 0, totalCost = tot,
            boughtQty = cred > 0 and math.min(rawQ, cred) or 0,
            name = (ns.ItemName and ns.ItemName(iid)) or ("item:" .. tostring(iid)),
            isVendor = false, isPattern = false,
          }
        end
      end
      for iid, q in pairs(nd.vendor or {}) do
        if q > 0 then
          local u = (ns.VendorPrice and ns.VendorPrice(iid)) or 0
          local tot = math.floor((u or 0) * q + 0.5)
          vendorTotal = vendorTotal + tot
          entries[#entries + 1] = {
            item_id = iid, qty = q, unitCost = u or 0, totalCost = tot,
            name = (ns.ItemName and ns.ItemName(iid)) or ("item:" .. tostring(iid)),
            isVendor = true, isPattern = false,
          }
        end
      end
    end
    table.sort(entries, function(a, b)
      if a.isVendor ~= b.isVendor then return not a.isVendor end
      if a.totalCost ~= b.totalCost then return a.totalCost > b.totalCost end
      return a.item_id < b.item_id
    end)
    return {
      charKey = charKey, displayName = dispName, isSelf = isSelfChar, isPeer = (ownChars[charKey] == nil),
      profLine = 0, profName = "Wishlist", routeMode = mode,
      fromSkill = 0, toSkill = 0, reachedSkill = 0,
      entries = entries, buyTotal = buyTotal, vendorTotal = vendorTotal,
      resaleTotal = 0, estProfit = -(buyTotal + vendorTotal), doneCount = doneCount,
    }
  end

  -- Build character owned stock (net of reservations for OTHERS, plus in-transit mail & pending/active craft reserves for `charKey`)
  local owned = {}
  for _, src in ipairs({ c.bags or {}, c.bank or {}, c.mail or {} }) do
    for item, n in pairs(src) do owned[item] = (owned[item] or 0) + n end
  end
  for item, rv in pairs(c.reserved or {}) do
    local isSelfRes = type(rv) == "table" and rv.to
      and (rv.to == charKey or (ns.IsSameChar and ns.IsSameChar(rv.to, charKey)))
    local rq = (not isSelfRes and type(rv) == "table") and (rv.qty or 0) or 0
    if rq > 0 and owned[item] then
      owned[item] = owned[item] > rq and (owned[item] - rq) or nil
    end
  end
  -- Exclude active non-craft flip FIFO lots in self bags so flipping an item never hides craft shopping needs!
  if isSelfChar and type(opts.excludeFlipQty) == "table" then
    for iid, flipQ in pairs(opts.excludeFlipQty) do
      if (flipQ or 0) > 0 and (owned[iid] or 0) > 0 then
        local rvSelf = c.reserved and c.reserved[iid]
        local selfResQ = (type(rvSelf) == "table" and rvSelf.to
          and (rvSelf.to == charKey or (ns.IsSameChar and ns.IsSameChar(rvSelf.to, charKey))))
          and (rvSelf.qty or 0) or 0
        local unresBags = math.max(0, ((c.bags or {})[iid] or 0) - selfResQ)
        local deduct = math.min(unresBags, flipQ)
        if deduct > 0 then
          owned[iid] = owned[iid] > deduct and (owned[iid] - deduct) or nil
        end
      end
    end
  end
  for item, cred in pairs(creditMap) do
    if cred > 0 then owned[item] = (owned[item] or 0) + cred end
  end
  if ns.InTransitFor then
    local _, tlist = ns.InTransitFor(charKey)
    for _, tr in ipairs(tlist or {}) do
      owned[tr.item] = (owned[tr.item] or 0) + (tr.qty or 0)
    end
  end

  -- Fast-path: when Target & Route match `c`'s active plan (`c.needs`), read `c.needs` directly
  -- (net of just-bought `creditMap`) so Goblin's `* ComradeCraft` list matches ComradeCraft's Plan window 100%!
  local activeMode = ns.RouteMode(c)
  local profEntriesAll = {}
  for pname, p in pairs(c.professions or {}) do
    if type(p) == "table" and p.skillLine and not ns.GATHERING[p.skillLine] then
      local known = c.known and c.known[p.skillLine] or {}
      local defT = ns.TargetFor(c, p) or p.max or 75
      local tVal = (profLine ~= nil and p.skillLine == profLine and tonumber(targetOverride)) or defT
      tVal = math.min(math.floor(tVal), ns.MAX_SKILL)
      if p.rank and tVal > p.rank then
        profEntriesAll[#profEntriesAll + 1] = { name = pname, p = p, known = known, target = tVal, defTarget = math.min(math.floor(defT), ns.MAX_SKILL) }
      end
    end
  end
  table.sort(profEntriesAll, function(a, b) return (a.p.skillLine or 0) < (b.p.skillLine or 0) end)

  local selectedEntries = {}
  local matchesActiveNeeds = (mode == activeMode) and type(c.needs) == "table"
    and (opts.fullPath ~= true) and (opts.unlimited ~= true) and (opts.budget == nil) and (opts.liquidGold == nil)
  for _, e in ipairs(profEntriesAll) do
    if profLine == nil or e.p.skillLine == profLine then
      selectedEntries[#selectedEntries + 1] = e
      local nd = c.needs and c.needs[e.p.skillLine]
      if e.target ~= e.defTarget or type(nd) ~= "table" or type(nd.items) ~= "table" then
        matchesActiveNeeds = false
      end
    end
  end

  local aggNet, aggVendor, aggPatterns, boughtByItem = {}, {}, {}, {}
  local resaleTotal = 0
  local fromSkill, toSkill, reachedSkill, profName = 0, 0, 0, "All Professions"

  if matchesActiveNeeds and #selectedEntries > 0 then
    local remCredit = {}
    for iid, cq in pairs(creditMap) do if (cq or 0) > 0 then remCredit[iid] = cq end end
    for _, entry in ipairs(selectedEntries) do
      local p = entry.p
      local nd = c.needs[p.skillLine]
      if #selectedEntries == 1 then
        profName = entry.name
        fromSkill, toSkill = p.rank or 0, entry.target
        reachedSkill = nd.reached or (p.rank or 0)
      end
      for _, st in ipairs(nd.plan or {}) do
        resaleTotal = resaleTotal + (st.back or 0)
        if st.learn and st.spell and ns.TaughtByItem and ns.TaughtByItem(st.spell) and not ns.IsVendorRecipe(st.spell) then
          local libP = LibStub and LibStub("LibProfessionDB-1.0", true)
          local rawPat = libP and libP.GetRecipeItem and libP:GetRecipeItem(st.spell) or nil
          local patItem = tonumber(rawPat)
          if patItem and patItem > 0 and not aggPatterns[patItem] then
            if ((owned[patItem] or 0) <= 0) then
              aggPatterns[patItem] = st.spell
            end
          end
        end
      end
      for iid, rawQ in pairs(nd.items or {}) do
        if (rawQ or 0) > 0 then
          local cred = math.min(rawQ, remCredit[iid] or 0)
          if cred > 0 then
            remCredit[iid] = (remCredit[iid] or 0) - cred
            boughtByItem[iid] = (boughtByItem[iid] or 0) + cred
          end
          local remQ = rawQ - cred
          if remQ > 0 then aggNet[iid] = (aggNet[iid] or 0) + remQ end
        end
      end
      for iid, q in pairs(nd.vendor or {}) do
        if (q or 0) > 0 then aggVendor[iid] = (aggVendor[iid] or 0) + q end
      end
    end
    resaleTotal = math.floor(resaleTotal + 0.5)
  else
    local allKnown = {}
    for _, set in pairs(c.known or {}) do
      for spell in pairs(set) do allKnown[spell] = true end
    end

    local baseStock = (ns.GroupObjective and ns.GroupObjective() == "group" and ns.GroupStock) and ns.GroupStock(c) or nil
    local remOwned, remStock = {}, nil
    for item, n in pairs(owned) do remOwned[item] = n end
    if baseStock then
      remStock = {}
      for item, n in pairs(baseStock) do remStock[item] = n end
    end
    if mode == "simple" then
      remStock = remStock or {}
      for item, n in pairs(remOwned) do
        if n > (remStock[item] or 0) then remStock[item] = n end
      end
    end

    local prevCal, prevCd, prevResale, prevBan = ns.calibrationMemo, cooldownMemo, ns.resaleCtx, ns.routeBan
    ns.calibrationMemo = {}
    cooldownMemo = {}
    ns.routeBan = nil
    if ns.BeginPriceMemo then ns.BeginPriceMemo() end

    local okSim, errSim = pcall(function()
      for _, entry in ipairs(profEntriesAll) do
        local p, known, target = entry.p, entry.known, entry.target
        local includeEntry = (profLine == nil or p.skillLine == profLine)
        if includeEntry and #selectedEntries == 1 then
          profName = entry.name
          fromSkill, toSkill = p.rank or 0, target
        end
        local caps = ns.RankCaps(p.max, target)
        local breaks
        for _, cap in ipairs(caps) do breaks = breaks or {}; breaks[cap] = true end
        local learnable = ns.TrainerRecipes(p.skillLine, target, known, p.rank)
        for spell, req in pairs(ns.VendorRecipes(p.skillLine, target, known, c)) do
          if not learnable[spell] then learnable[spell] = req end
        end
        for spell, req in pairs(ns.AuctionRecipes(p.skillLine, target, known)) do
          if not learnable[spell] then learnable[spell] = req end
        end
        local simOpts = MergeRouteOpts(opts, { profName = entry.name })
        ns.resaleCtx = ns.ResaleContext(c, charKey, c.needs, simOpts)
        local gross, reached, plan, info
        gross, reached, plan, info, learnable = ns.BestRoute(p.rank, target, known, allKnown, remOwned, learnable, mode, remStock, breaks, false, simOpts)
        if includeEntry and #selectedEntries == 1 then reachedSkill = reached or (p.rank or 0) end

        if includeEntry then
          -- Exact estimated resale of crafted outputs across ALL routes (`Cheap`, `Simple`, `Profit`)
          local stepResale = 0
          for _, st in ipairs(plan or {}) do
            stepResale = stepResale + (st.back or 0)
            if st.learn and st.spell and ns.TaughtByItem and ns.TaughtByItem(st.spell) and not ns.IsVendorRecipe(st.spell) then
              local libP = LibStub and LibStub("LibProfessionDB-1.0", true)
              local rawPat = libP and libP.GetRecipeItem and libP:GetRecipeItem(st.spell) or nil
              local patItem = tonumber(rawPat)
              if patItem and patItem > 0 and not aggPatterns[patItem] then
                if (remOwned[patItem] or 0) <= 0 then
                  aggPatterns[patItem] = st.spell
                end
              end
            end
          end
          resaleTotal = resaleTotal + math.floor(stepResale + 0.5)
        end

        -- Subtract owned stock cleanly (preserving Lesser/Greater transforms)
        local handled = {}
        for item, n in pairs(gross or {}) do
          if not handled[item] then
            local t = ns.ITEM_TRANSFORMS[item]
            if t then
              local small = t.isSmall and item or t.other
              local big = t.isSmall and t.other or item
              handled[small], handled[big] = true, true
              local nS, nB = gross[small] or 0, gross[big] or 0
              local _, mS, spS, _, mB, spB = ns.PairBalance(remOwned[small] or 0, remOwned[big] or 0, nS, nB, t.ratio)
              remOwned[small], remOwned[big] = spS, spB
              if remStock then
                local _, _, rsS, _, _, rsB = ns.PairBalance(remStock[small] or 0, remStock[big] or 0, nS, nB, t.ratio)
                remStock[small], remStock[big] = rsS, rsB
              end
              if includeEntry then
                if mS > 0 then
                  if ns.IsVendorItem(small) then aggVendor[small] = (aggVendor[small] or 0) + mS else aggNet[small] = (aggNet[small] or 0) + mS end
                end
                if mB > 0 then
                  if ns.IsVendorItem(big) then aggVendor[big] = (aggVendor[big] or 0) + mB else aggNet[big] = (aggNet[big] or 0) + mB end
                end
              end
            else
              local avail = remOwned[item] or 0
              remOwned[item] = math.max(0, avail - n)
              if remStock then remStock[item] = math.max(0, (remStock[item] or 0) - n) end
              if includeEntry and n > avail then
                local miss = n - avail
                if ns.IsVendorItem(item) then aggVendor[item] = (aggVendor[item] or 0) + miss else aggNet[item] = (aggNet[item] or 0) + miss end
              end
            end
          end
        end
        for item, u in pairs((info and info.used) or {}) do
          remOwned[item] = math.max(0, (remOwned[item] or 0) - u)
          if remStock then remStock[item] = math.max(0, (remStock[item] or 0) - u) end
        end
      end
    end)

    if ns.EndPriceMemo then ns.EndPriceMemo() end
    ns.calibrationMemo, cooldownMemo, ns.resaleCtx, ns.routeBan = prevCal, prevCd, prevResale, prevBan
    if not okSim then return nil, errSim end
    for iid, cq in pairs(creditMap) do
      if (cq or 0) > 0 then boughtByItem[iid] = cq end
    end
  end

  local entries, buyTotal, vendorTotal = {}, 0, 0
  for patItem, sp in pairs(aggPatterns) do
    local u = (ns.PriceSource and ns.PriceSource(patItem)) or 0
    local tot = math.floor(u + 0.5)
    buyTotal = buyTotal + tot
    entries[#entries + 1] = {
      item_id = patItem, qty = 1, unitCost = u, totalCost = tot,
      name = (ns.ItemName and ns.ItemName(patItem)) or ("item:" .. tostring(patItem)),
      isVendor = false, isPattern = true, recipeSpell = sp,
    }
  end
  for iid, q in pairs(aggNet) do
    if q > 0 then
      local u = (ns.PriceSource and ns.PriceSource(iid)) or 0
      local tot = math.floor(u * q + 0.5)
      buyTotal = buyTotal + tot
      entries[#entries + 1] = {
        item_id = iid, qty = q, unitCost = u, totalCost = tot,
        boughtQty = boughtByItem[iid] or 0,
        name = (ns.ItemName and ns.ItemName(iid)) or ("item:" .. tostring(iid)),
        isVendor = false, isPattern = false,
      }
    end
  end
  for iid, q in pairs(aggVendor) do
    if q > 0 then
      local u = (ns.VendorPrice and ns.VendorPrice(iid)) or 0
      local tot = math.floor(u * q + 0.5)
      vendorTotal = vendorTotal + tot
      entries[#entries + 1] = {
        item_id = iid, qty = q, unitCost = u, totalCost = tot,
        name = (ns.ItemName and ns.ItemName(iid)) or ("item:" .. tostring(iid)),
        isVendor = true, isPattern = false,
      }
    end
  end
  table.sort(entries, function(a, b)
    if a.isVendor ~= b.isVendor then return not a.isVendor end
    if a.isPattern ~= b.isPattern then return a.isPattern end
    if a.totalCost ~= b.totalCost then return a.totalCost > b.totalCost end
    return a.item_id < b.item_id
  end)

  local inFlightCount = 0
  for _, cred in pairs(creditMap) do
    if (cred or 0) > 0 then inFlightCount = inFlightCount + 1 end
  end

  return {
    charKey = charKey,
    displayName = dispName,
    isSelf = isSelfChar,
    isPeer = (ownChars[charKey] == nil),
    profLine = profLine,
    profName = profName,
    routeMode = mode,
    fromSkill = fromSkill,
    toSkill = toSkill,
    reachedSkill = reachedSkill,
    entries = entries,
    buyTotal = buyTotal,
    vendorTotal = vendorTotal,
    resaleTotal = resaleTotal,
    estProfit = resaleTotal - (buyTotal + vendorTotal),
    inFlightCount = inFlightCount,
  }
end

if type(_G) == "table" then
  _G.ComradeCraftAPI = _G.ComradeCraftAPI or {}
  _G.ComradeCraftAPI.ListShoppingTargets = ns.ListShoppingTargets
  _G.ComradeCraftAPI.SimulateShoppingPlan = ns.SimulateShoppingPlan
end
