-- WorthGetting: "What's Worth Getting Right Now?" Recipe Advisor (323 I6).
-- Scans learned & unlearned recipes (reqSkill <= rank + 15) across 5 filters:
--   [all] [unlearned] [class] [goldmaking] [can_acquire]
-- Computes net profit/craft (LibComradeBus price.netExit@1 / FX9 velocity + local fallback),
-- Pattern Payback (ceil(patternCost / netProfit)), class/spec upgrades & utility consumables,
-- and 1-click acquisition (Trainer/Vendor/Quest-Drop via nav.waypoint@1, AH via intent.shop@1).
-- Pure Lua 5.1, 100% enUS English, standalone-safe.
local _, ns = ...

local WG = {}
ns.WorthGetting = WG

local G = type(_G) == "table" and _G or {}
local pairs, ipairs, type, pcall = pairs, ipairs, type, pcall
local tonumber, tostring = tonumber, tostring
local math_ceil, math_floor, math_max, math_min = math.ceil, math.floor, math.max, math.min
local table_sort, table_concat = table.sort, table.concat

WG.DEFAULT_LOOKAHEAD = 15
WG.DEFAULT_LIMIT = 40
WG.FILTERS = { "all", "unlearned", "class", "goldmaking", "can_acquire" }
WG.FILTER_LABELS = {
  all = "All",
  unlearned = "Unlearned",
  class = "For My Class",
  goldmaking = "Goldmaking",
  can_acquire = "Can Acquire Now",
}

local function GetBus()
  if type(G.LibStub) == "table" and type(G.LibStub.GetLibrary) == "function" then
    local lib = G.LibStub:GetLibrary("LibComradeBus-1.0", true)
    if lib then return lib end
  end
  return type(G.LibComradeBus) == "table" and G.LibComradeBus or nil
end

local function LibProf()
  return G.LibStub and G.LibStub("LibProfessionDB-1.0", true) or nil
end

-- High-impact Classic / Forever class consumables & utility crafts indexed by output itemID.
-- classes = "ALL" or set of class tokens.
local CLASS_UTILITY_ITEMS = {
  -- Engineering gadgets & explosives
  [4378]  = { classes = "ALL", role = "utility", reason = "High-impact AoE explosive (Heavy Dynamite)" },
  [4390]  = { classes = "ALL", role = "utility", reason = "AoE stun bomb (Iron Grenade)" },
  [15993] = { classes = "ALL", role = "utility", reason = "AoE stun bomb (Thorium Grenade)" },
  [18641] = { classes = "ALL", role = "utility", reason = "High-damage AoE (Dense Dynamite)" },
  [10646] = { classes = "ALL", role = "utility", reason = "Instant AoE burst (Goblin Sapper Charge)" },
  [4366]  = { classes = "ALL", role = "utility", reason = "Emergency aggro decoy (Target Dummy)" },
  [4392]  = { classes = "ALL", role = "utility", reason = "Upgraded aggro decoy (Advanced Target Dummy)" },
  [16023] = { classes = "ALL", role = "utility", reason = "Raid/solo aggro decoy (Masterwork Target Dummy)" },
  [7148]  = { classes = "ALL", role = "utility", reason = "Out-of-combat resurrection (Goblin Jumper Cables)" },
  [18587] = { classes = "ALL", role = "utility", reason = "Upgraded resurrection (Goblin Jumper Cables XL)" },
  -- Alchemy potions & elixirs
  [5634]  = { classes = "ALL", role = "pvp_pve", reason = "Stun/root immunity (Free Action Potion)" },
  [2459]  = { classes = "ALL", role = "utility", reason = "50% run speed burst (Swiftness Potion)" },
  [3387]  = { classes = "ALL", role = "utility", reason = "Physical immunity (Limited Invulnerability Potion)" },
  [13446] = { classes = "ALL", role = "sustain", reason = "Top health recovery (Major Healing Potion)" },
  [13444] = { classes = { MAGE = true, PRIEST = true, WARLOCK = true, DRUID = true, PALADIN = true, SHAMAN = true, HUNTER = true }, role = "mana", reason = "Top mana recovery (Major Mana Potion)" },
  [13452] = { classes = { WARRIOR = true, ROGUE = true, HUNTER = true, DRUID = true, SHAMAN = true, PALADIN = true }, role = "dps", reason = "BiS melee/ranged Agi+Crit (Elixir of the Mongoose)" },
  [13454] = { classes = { MAGE = true, WARLOCK = true, PRIEST = true, DRUID = true, SHAMAN = true }, role = "dps", reason = "BiS spell damage (Greater Arcane Elixir)" },
  [20007] = { classes = { MAGE = true, PRIEST = true, WARLOCK = true, DRUID = true, PALADIN = true, SHAMAN = true }, role = "mana", reason = "MP5 sustain (Mageblood Potion)" },
  [3825]  = { classes = "ALL", role = "survival", reason = "HP buff + quest craft (Elixir of Fortitude)" },
  [6049]  = { classes = "ALL", role = "resist", reason = "Fire mitigation (Fire Protection Potion)" },
  [13457] = { classes = "ALL", role = "resist", reason = "Raid Fire shield (Greater Fire Protection Potion)" },
  [13458] = { classes = "ALL", role = "resist", reason = "Raid Nature shield (Greater Nature Protection Potion)" },
  [13459] = { classes = "ALL", role = "resist", reason = "Raid Shadow shield (Greater Shadow Protection Potion)" },
  [3829]  = { classes = { WARRIOR = true, ROGUE = true, SHAMAN = true, PALADIN = true }, role = "proc", reason = "Frostbolt weapon proc (Frost Oil)" },
  [3824]  = { classes = { WARRIOR = true, ROGUE = true, SHAMAN = true, PALADIN = true }, role = "proc", reason = "Shadow Bolt weapon proc (Shadow Oil)" },
  -- Cooking & First Aid
  [13931] = { classes = { MAGE = true, PRIEST = true, WARLOCK = true, DRUID = true, PALADIN = true, SHAMAN = true }, role = "mana", reason = "BiS MP5 food (Nightfin Soup)" },
  [13928] = { classes = { ROGUE = true, HUNTER = true, WARRIOR = true, DRUID = true }, role = "dps", reason = "BiS Agi food (Grilled Squid)" },
  [20452] = { classes = { WARRIOR = true, PALADIN = true, SHAMAN = true, DRUID = true }, role = "dps", reason = "BiS Str food (Smoked Desert Dumplings)" },
  [7676]  = { classes = { ROGUE = true }, role = "dps", reason = "Instant +100 Energy (Thistle Tea)" },
  [14530] = { classes = "ALL", role = "sustain", reason = "Top bandage heal (Heavy Runecloth Bandage)" },
  [14529] = { classes = "ALL", role = "sustain", reason = "Strong bandage heal (Runecloth Bandage)" },
  -- Enchanting weapon oils
  [20749] = { classes = { MAGE = true, WARLOCK = true, PRIEST = true, DRUID = true, SHAMAN = true }, role = "dps", reason = "Spell power weapon oil (Brilliant Wizard Oil)" },
  [20748] = { classes = { PRIEST = true, DRUID = true, PALADIN = true, SHAMAN = true, MAGE = true }, role = "mana", reason = "MP5 + healing weapon oil (Brilliant Mana Oil)" },
}
WG.CLASS_UTILITY_ITEMS = CLASS_UTILITY_ITEMS

local function SafeChar(charData)
  if type(charData) == "table" then return charData end
  if ns.CharData then
    local ok, c = pcall(ns.CharData)
    if ok and type(c) == "table" then return c end
  end
  local key = ns.CharKey and ns.CharKey()
  if key and G.ComradeCraftDB and G.ComradeCraftDB.chars then
    return G.ComradeCraftDB.chars[key]
  end
  return {
    class = (G.UnitClass and select(2, G.UnitClass("player"))) or "MAGE",
    level = (G.UnitLevel and tonumber(G.UnitLevel("player"))) or 60,
    professions = {},
    known = {},
  }
end

local function RecipeReqSkill(spellID)
  if ns.Solver and ns.Solver.RecipeReqSkill then
    local req = ns.Solver.RecipeReqSkill(spellID)
    if type(req) == "number" and req > 0 then return req end
  end
  local r = ns.Recipes and ns.Recipes[spellID]
  if not r then return 1 end
  local lib = LibProf()
  local libReq = lib and lib.GetRequiredSkill and lib:GetRequiredSkill(r[1], spellID)
  if type(libReq) == "number" and libReq > 0 then
    return math_max(1, math_min(libReq, r[2] or libReq))
  end
  return math_max(1, (r[2] or 1) - 25)
end

local function GetOutputYield(spellID, r)
  if ns.LoginCanary and ns.LoginCanary.GetYield then
    local y = ns.LoginCanary.GetYield(spellID)
    if type(y) == "table" and type(y.expected) == "number" and y.expected > 0 then
      return y.expected, y.minMade or y.expected, y.maxMade or y.expected
    end
  end
  local q = math_max(1, tonumber(r and r[6]) or 1)
  return q, q, q
end

-- Resolves net exit price (after AH cut + expected deposit) and FX9 daily velocity via LibComradeBus
-- with clean standalone fallback to ns.ResalePrice / ns.SalesPerDay.
local function ResolveExitAndVelocity(itemID)
  if not (itemID and itemID > 0) then return nil, nil, "none" end
  local bus = GetBus()
  local netExit, saleRate, src = nil, nil, nil
  if bus and bus.HasProvider("price.netExit@1") then
    local p, sr, tag = bus.Query("price.netExit@1", "get", itemID)
    if type(p) == "number" and p > 0 then
      netExit = p
      src = tag or "bus.netExit"
    end
    if type(sr) == "number" and sr >= 0 then
      saleRate = sr
    end
  end
  if not netExit then
    local gross = nil
    if ns.ResalePrice then
      gross = ns.ResalePrice(itemID)
    elseif ns.PriceSource then
      gross = ns.PriceSource(itemID)
    elseif bus and bus.HasProvider("price.floor@1") then
      gross = bus.Query("price.floor@1", "get", itemID)
    end
    if type(gross) == "number" and gross > 0 then
      local dep = (ns.AuctionDeposit and ns.AuctionDeposit(itemID) or 0)
        * (ns.DepositLoss and ns.DepositLoss(itemID) or 0)
      netExit = math_max(0, gross * 0.95 - dep)
      src = "local_ah"
    end
  end
  if saleRate == nil and ns.SalesPerDay then
    local sr = ns.SalesPerDay(itemID)
    if type(sr) == "number" and sr >= 0 then saleRate = sr end
  end
  return netExit, saleRate, src or "none"
end

local function ComputeCraftCost(spellID, canMap, memo)
  local r = ns.Recipes and ns.Recipes[spellID]
  if not r then return nil end
  if ns.RecipeMatsCost then
    local c = ns.RecipeMatsCost(spellID, canMap, memo)
    if type(c) == "number" and c >= 0 then return c end
  end
  local bus = GetBus()
  local reag = r[7]
  if type(reag) ~= "table" then return nil end
  local total = 0
  for i = 1, #reag, 2 do
    local matID, qty = reag[i], reag[i + 1] or 1
    local unit = nil
    if ns.BuyCost then
      unit = ns.BuyCost(matID, 1)
    end
    if (not unit) and bus and bus.HasProvider("price.floor@1") then
      unit = bus.Query("price.floor@1", "get", matID)
    end
    if (not unit) and ns.PriceSource then
      unit = ns.PriceSource(matID)
    end
    if not (type(unit) == "number" and unit >= 0) then return nil end
    total = total + unit * qty
  end
  return total
end

local function ResolvePatternCost(spellID, recipeItem)
  if ns.RecipeLearnCost then
    local c = ns.RecipeLearnCost(spellID)
    if type(c) == "number" and c > 0 then return c end
  end
  if recipeItem and recipeItem > 0 then
    local bus = GetBus()
    if bus and bus.HasProvider("price.floor@1") then
      local p = bus.Query("price.floor@1", "get", recipeItem)
      if type(p) == "number" and p > 0 then return p end
    end
    if ns.PriceSource then
      local p = ns.PriceSource(recipeItem)
      if type(p) == "number" and p > 0 then return p end
    end
  end
  local tr = G.ComradeCraftDB and G.ComradeCraftDB.trainer and G.ComradeCraftDB.trainer[spellID]
  if type(tr) == "table" and type(tr.cost) == "number" and tr.cost > 0 then
    return tr.cost
  end
  return nil
end

local function ClassifyAcquisition(spellID, isKnown, recipeItem, patternCost)
  if isKnown then
    return "learned", { kind = "learned", label = "Already Known", actionable = true }
  end
  local src = ns.RecipeSources and ns.RecipeSources(spellID) or nil
  local isVendor = (ns.IsVendorRecipe and ns.IsVendorRecipe(spellID)) or (src and src.vendor ~= nil)
  local hasTrainer = (src and src.trainer ~= nil) or (ns.HasEligibleTrainer and ns.HasEligibleTrainer(spellID) == true)

  if hasTrainer and not (ns.TaughtByItem and ns.TaughtByItem(spellID)) then
    local first = src and src.trainer and src.trainer.list and src.trainer.list[1] or nil
    local place = first and first.place or nil
    return "trainer", {
      kind = "trainer",
      label = first and ("Trainer: " .. tostring(first.name or "Trainer")) or "Profession Trainer",
      npc = first and first.id or nil,
      npcName = first and first.name or nil,
      uiMap = place and place.uiMap or nil,
      x = place and place.x or nil,
      y = place and place.y or nil,
      cost = patternCost,
      actionable = true,
    }
  end

  if isVendor then
    local first = src and src.vendor and src.vendor.list and src.vendor.list[1] or nil
    local place = first and first.place or nil
    return "vendor", {
      kind = "vendor",
      label = first and ("Vendor: " .. tostring(first.name or "Vendor")) or "Recipe Vendor",
      npc = first and first.id or nil,
      npcName = first and first.name or nil,
      uiMap = place and place.uiMap or nil,
      x = place and place.x or nil,
      y = place and place.y or nil,
      patternItem = recipeItem,
      cost = patternCost,
      limited = (recipeItem and ns.LIMITED_VENDOR_SCROLLS and ns.LIMITED_VENDOR_SCROLLS[recipeItem]) and true or false,
      actionable = true,
    }
  end

  if recipeItem and recipeItem > 0 and patternCost and patternCost > 0 then
    return "ah", {
      kind = "ah",
      label = "AH Pattern",
      patternItem = recipeItem,
      cost = patternCost,
      actionable = true,
    }
  end

  if src and src.quest and src.quest.list and src.quest.list[1] then
    local q = src.quest.list[1]
    return "quest", {
      kind = "quest",
      label = "Quest: " .. tostring(q.name or ("#" .. tostring(q.id or "?"))),
      questID = q.id,
      patternItem = recipeItem,
      actionable = true,
    }
  end

  if src and src.drop and src.drop.list and src.drop.list[1] then
    local d = src.drop.list[1]
    local place = d.place
    local rate = ns.DropRateText and ns.DropRateText(recipeItem, spellID) or nil
    return "drop", {
      kind = "drop",
      label = "Drop: " .. tostring(d.name or "Mob") .. (rate and (" (~" .. rate .. ")") or ""),
      npc = d.id,
      npcName = d.name,
      uiMap = place and place.uiMap or nil,
      x = place and place.x or nil,
      y = place and place.y or nil,
      dropRate = rate,
      patternItem = recipeItem,
      actionable = (place and place.uiMap ~= nil) and true or false,
    }
  end

  if recipeItem and recipeItem > 0 then
    return "ah", {
      kind = "ah",
      label = "AH / World Pattern",
      patternItem = recipeItem,
      cost = patternCost,
      actionable = true,
    }
  end

  return "unknown", { kind = "unknown", label = "Unknown Source", actionable = false }
end

local function EvaluateClassRelevance(spellID, outItem, line, charData)
  local cls = charData and charData.class
  -- 1. Curated high-impact class consumables & gadgets
  local util = outItem and outItem > 0 and CLASS_UTILITY_ITEMS[outItem] or nil
  if util then
    if util.classes == "ALL" or (cls and type(util.classes) == "table" and util.classes[cls]) then
      return true, util.reason, 40
    end
  end
  -- 2. Bus item.upgrade@1 (external gear advisor live scorer when installed)
  local bus = GetBus()
  if outItem and outItem > 0 and bus and bus.HasProvider("item.upgrade@1") then
    local up, gain, pct = bus.Query("item.upgrade@1", "eval", outItem, charData)
    if type(up) == "table" and up.isUpgrade then
      local g = tonumber(up.deltaPct or up.delta or up.gain) or 10
      return true, ("Gear upgrade (+%.1f%%)"):format(g), 60 + math_min(40, g)
    elseif up == true and (tonumber(gain) or 0) > 0 then
      local g = tonumber(pct) or tonumber(gain) or 10
      return true, ("Gear upgrade (+%.1f)"):format(g), 60 + math_min(40, g)
    end
  end
  -- 3. Standalone ns.UpgradeFor / GearScore
  if outItem and outItem > 0 and ns.UpgradeFor then
    local up, gain, how = ns.UpgradeFor(outItem, charData)
    if up then
      local g = tonumber(gain) or 1
      local tag = how and (" via " .. tostring(how)) or ""
      return true, ("Gear upgrade (+%d%s)"):format(math_floor(g + 0.5), tag), 55 + math_min(35, g)
    end
  end
  -- 4. Enchants matching character class/spec
  if line == 333 and ns.GearScore and ns.GearScore.ScoreEnchant then
    local sc = ns.GearScore.ScoreEnchant(spellID, charData)
    if type(sc) == "number" and sc > 0 then
      return true, ("Spec enchant (score %d)"):format(math_floor(sc + 0.5)), 45 + math_min(30, sc)
    end
  end
  return false, nil, 0
end

local function NormalizeFilter(filter)
  if type(filter) ~= "string" then return "all" end
  local f = filter:lower():gsub("[%s%-]+", "_")
  if f == "unlearned_only" then return "unlearned" end
  if f == "for_my_class" or f == "my_class" then return "class" end
  if f == "gold" or f == "profit" then return "goldmaking" end
  if f == "acquire" or f == "can_acquire_now" or f == "now" then return "can_acquire" end
  if WG.FILTER_LABELS[f] then return f end
  return "all"
end

-- Scans ALL learned & unlearned recipes (reqSkill <= rank + lookahead) for `charData` (or current player).
-- opts: { filter = "all"|"unlearned"|"class"|"goldmaking"|"can_acquire", skillLine = number|nil,
--         rank = number|nil, lookahead = 15, limit = 40, includeGrey = true }
function WG.Scan(opts)
  opts = type(opts) == "table" and opts or {}
  local c = SafeChar(opts.char)
  local filter = NormalizeFilter(opts.filter)
  local lookahead = tonumber(opts.lookahead) or WG.DEFAULT_LOOKAHEAD
  local limit = tonumber(opts.limit) or WG.DEFAULT_LIMIT
  local lib = LibProf()

  -- Resolve target professions + current skill ranks.
  local profs = {}
  if opts.skillLine then
    local r = tonumber(opts.rank)
    if not r then
      for _, p in pairs(c.professions or {}) do
        if p.skillLine == opts.skillLine then r = p.rank break end
      end
    end
    profs[#profs + 1] = { line = opts.skillLine, rank = r or 1 }
  else
    for _, p in pairs(c.professions or {}) do
      if p.skillLine and not (ns.GATHERING and ns.GATHERING[p.skillLine]) then
        profs[#profs + 1] = { line = p.skillLine, rank = tonumber(p.rank) or 1 }
      end
    end
  end
  table_sort(profs, function(a, b) return a.line < b.line end)

  -- All spells currently known across character's professions (for sub-component costing).
  local canMap = {}
  for _, set in pairs(c.known or {}) do
    for sp in pairs(set) do canMap[sp] = true end
  end

  local memo = {}
  local out = {}
  local seen = {}

  for _, pr in ipairs(profs) do
    local line, rank = pr.line, pr.rank
    local knownSet = (c.known and c.known[line]) or {}
    local maxReq = rank + lookahead
    local spells = ns.RecipesOfLine and ns.RecipesOfLine(line) or {}
    if #spells == 0 and ns.Recipes then
      spells = {}
      for sp, rec in pairs(ns.Recipes) do
        if rec[1] == line then spells[#spells + 1] = sp end
      end
    end

    for _, spellID in ipairs(spells) do
      if not seen[spellID] then
        local rec = ns.Recipes and ns.Recipes[spellID]
        if rec and rec[1] == line then
          local isKnown = knownSet[spellID] and true or false
          local isHidden = (not isKnown) and lib and lib.IsHiddenRecipe and lib:IsHiddenRecipe(spellID)
          local reqSkill = RecipeReqSkill(spellID)
          if (not isHidden) and reqSkill <= maxReq then
            seen[spellID] = true
            local outItem = rec[5] or 0
            local expYield, minYield, maxYield = GetOutputYield(spellID, rec)
            local craftCost = ComputeCraftCost(spellID, canMap, memo)
            local netExit, velocity, priceSrc = ResolveExitAndVelocity(outItem)
            local isBoP = (outItem > 0 and ns.IsBoP and ns.IsBoP(outItem) == true) and true or false
            local netProfit = nil
            local worstCaseProfit = nil
            if (not isBoP) and netExit and craftCost then
              netProfit = math_floor(netExit * expYield - craftCost + 0.5)
              worstCaseProfit = math_floor(netExit * minYield - craftCost + 0.5)
            end
            local share = ns.GOLD_SHARE or 0.30
            local maxBatch = ns.GOLD_BATCH or 20
            local dailyCrafts = (velocity and velocity > 0) and math_min(velocity * share / math_max(1, expYield), maxBatch) or nil
            -- A cooldown recipe (Mooncloth, transmutes): never more crafts than its cooldown allows.
            local cdPerDay = ns.IsCooldownRecipe and ns.IsCooldownRecipe(spellID)
              and ns.CooldownCraftsPerDay and ns.CooldownCraftsPerDay(spellID)
            if dailyCrafts and cdPerDay then dailyCrafts = math_min(dailyCrafts, cdPerDay) end
            local dailyProfit = (netProfit and netProfit > 0 and dailyCrafts) and math_floor(netProfit * dailyCrafts + 0.5) or nil

            local recipeItem = lib and lib.GetRecipeItem and lib:GetRecipeItem(spellID) or nil
            local patternCost = (not isKnown) and ResolvePatternCost(spellID, recipeItem) or 0
            local paybackCrafts = nil
            local paybackDays = nil
            if (not isKnown) and patternCost and patternCost > 0 and netProfit and netProfit > 0 then
              paybackCrafts = math_ceil(patternCost / netProfit)
              if dailyCrafts and dailyCrafts > 0 then
                paybackDays = paybackCrafts / dailyCrafts
              end
            end

            local classMatch, classReason, classScore = EvaluateClassRelevance(spellID, outItem, line, c)
            local acqKind, acqInfo = ClassifyAcquisition(spellID, isKnown, recipeItem, patternCost)
            local repOK = (not ns.RecipeRepOK) or ns.RecipeRepOK(spellID, c)
            local canLearnNow = (rank >= reqSkill) and repOK
            local canAcquireNow = isKnown or (canLearnNow and acqInfo.actionable == true)

            local isGold = (netProfit ~= nil and netProfit > 0) and true or false
            local keep = false
            if filter == "all" then
              keep = isGold or classMatch or (not isKnown and canLearnNow and acqInfo.actionable)
            elseif filter == "unlearned" then
              keep = (not isKnown) and (isGold or classMatch or acqInfo.actionable)
            elseif filter == "class" then
              keep = classMatch
            elseif filter == "goldmaking" then
              keep = isGold
            elseif filter == "can_acquire" then
              keep = canAcquireNow and (isGold or classMatch or not isKnown)
            end

            if keep then
              local score = 0
              if classMatch then score = score + classScore * 100 end
              if dailyProfit and dailyProfit > 0 then
                score = score + dailyProfit
              elseif netProfit and netProfit > 0 then
                score = score + netProfit * 2
              end
              if (not isKnown) and paybackCrafts and paybackCrafts > 0 then
                score = score * (1.0 / (1.0 + paybackCrafts * 0.03))
              end
              if canLearnNow then score = score + 250 end

              local name = (outItem > 0 and ns.ItemName and ns.ItemName(outItem))
                or (ns.SpellName and ns.SpellName(spellID))
                or ("spell:" .. tostring(spellID))

              out[#out + 1] = {
                spell = spellID,
                skillLine = line,
                item = outItem,
                name = name,
                reqSkill = reqSkill,
                rank = rank,
                known = isKnown,
                canLearnNow = canLearnNow,
                canAcquireNow = canAcquireNow,
                craftCost = craftCost,
                netExit = netExit,
                netProfit = netProfit,
                worstCaseProfit = worstCaseProfit,
                yieldExpected = expYield,
                yieldMin = minYield,
                yieldMax = maxYield,
                velocity = velocity,
                dailyProfit = dailyProfit,
                priceSource = priceSrc,
                patternItem = recipeItem,
                patternCost = patternCost,
                paybackCrafts = paybackCrafts,
                paybackDays = paybackDays,
                forClass = classMatch,
                classReason = classReason,
                acquireKind = acqKind,
                acquire = acqInfo,
                score = score,
              }
            end
          end
        end
      end
    end
  end

  table_sort(out, function(a, b)
    if filter == "goldmaking" then
      local ad, bd = a.dailyProfit or (a.netProfit or -1), b.dailyProfit or (b.netProfit or -1)
      if ad ~= bd then return ad > bd end
    end
    if a.score ~= b.score then return a.score > b.score end
    if a.reqSkill ~= b.reqSkill then return a.reqSkill < b.reqSkill end
    return a.spell < b.spell
  end)

  if limit > 0 and #out > limit then
    for i = #out, limit + 1, -1 do out[i] = nil end
  end
  return out
end

-- 1-Click Acquisition Action:
--   Trainer / Vendor / Quest / Drop -> LibComradeBus nav.waypoint@1 (fallback ns.SetWaypoint / ns.WaypointRecipe)
--   AH Pattern -> LibComradeBus intent.shop@1 (fallback ns.SearchAHExternal / Auctionator)
function WG.Acquire(entry)
  if type(entry) ~= "table" then return false, "invalid_entry" end
  local acq = entry.acquire or {}
  local kind = entry.acquireKind or acq.kind or "unknown"
  if kind == "learned" then
    return true, "already_known"
  end

  local bus = GetBus()
  if kind == "ah" then
    local patItem = entry.patternItem or acq.patternItem
    local patName = (patItem and ns.ItemName and ns.ItemName(patItem)) or entry.name or ("spell:" .. tostring(entry.spell))
    local listItems = {
      {
        itemID = patItem,
        name = patName,
        qty = 1,
        maxPrice = entry.patternCost or acq.cost,
        isExact = true,
      },
    }
    if bus and bus.HasProvider("intent.shop@1") then
      local ok, res = bus.Query("intent.shop@1", "pushList", "Comrade: Missing Patterns", listItems)
      if ok then return true, "bus_shop:" .. tostring(res or "ok") end
    end
    if patItem and ns.SearchAHExternal and ns.SearchAHExternal(patItem, patName) then
      return true, "external_ah"
    end
    if ns.Print then
      ns.Print(("Pattern shopping: %s (%s)"):format(patName, entry.patternCost and ns.Money and ns.Money(entry.patternCost) or "check AH"))
    end
    return false, "no_shop_provider"
  end

  -- Trainer / Vendor / Quest / Drop -> waypoint
  local title = ("%s (%s)"):format(entry.name or ("spell:" .. tostring(entry.spell)), acq.label or kind)
  if acq.uiMap and type(acq.x) == "number" and type(acq.y) == "number" then
    if bus and bus.HasProvider("nav.waypoint@1") then
      local ok = bus.Query("nav.waypoint@1", "set", acq.uiMap, acq.x, acq.y, title, acq.zone)
      if ok then return true, "bus_waypoint" end
    end
    if ns.SetWaypoint then
      local ok, via = ns.SetWaypoint(acq.uiMap, acq.x, acq.y, title)
      if ok then return true, via or "waypoint" end
    end
  end
  if entry.spell and ns.WaypointRecipe then
    local ok = ns.WaypointRecipe(entry.spell)
    if ok then return true, "recipe_waypoint" end
  end
  return false, "no_location"
end

function WG.FormatSummaryLine(e)
  if type(e) ~= "table" then return "" end
  local money = ns.Money or function(v) return tostring(math_floor(v or 0)) .. "c" end
  local tags = {}
  tags[#tags + 1] = e.known and "[Known]" or "[Unlearned]"
  if e.forClass then tags[#tags + 1] = "[Class]" end
  if e.netProfit and e.netProfit > 0 then
    tags[#tags + 1] = ("+%s/craft"):format(money(e.netProfit))
  end
  if e.paybackCrafts then
    tags[#tags + 1] = ("Payback: %d crafts"):format(e.paybackCrafts)
  end
  if not e.known and e.acquire and e.acquire.label then
    tags[#tags + 1] = e.acquire.label
  end
  return ("%s (req %d) %s"):format(e.name or "?", e.reqSkill or 1, table_concat(tags, " | "))
end

-- Expose public APIs
G.ComradeCraftAPI = G.ComradeCraftAPI or {}
G.ComradeCraftAPI.GetWorthGetting = WG.Scan
G.ComradeCraftAPI.AcquireWorthGetting = WG.Acquire

if type(ns.commands) == "table" then
  ns.commands.worth = function(arg)
    local filter = NormalizeFilter(arg)
    local list = WG.Scan({ filter = filter, limit = 10 })
    if not ns.Print then return end
    if #list == 0 then
      ns.Print(("WorthGetting [%s]: no matching recipes within +%d skill."):format(WG.FILTER_LABELS[filter] or filter, WG.DEFAULT_LOOKAHEAD))
      return
    end
    ns.Print(("WorthGetting [%s] (%d shown):"):format(WG.FILTER_LABELS[filter] or filter, #list))
    for i = 1, #list do
      ns.Print("  " .. WG.FormatSummaryLine(list[i]))
    end
  end
end

return WG
