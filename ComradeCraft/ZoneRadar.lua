-- ZoneRadar: answers "What is useful for my group in THIS zone or dungeon right now?"
-- Surfaces local vendors/rank books, rare mob drops & unlearned BiS patterns, and farmable
-- group materials in your current map, with drop rates and 1-click TomTom waypoints.
local _, ns = ...
local L = ns.L

local Radar = {}
ns.ZoneRadar = Radar

local ALERT_COOLDOWN = 600 -- seconds per zone before re-toasting on entry
local lastZoneAlert = {}

local G = type(_G) == "table" and _G or {}
local SECONDARY_LINES = { [129] = true, [185] = true, [356] = true } -- First Aid, Cooking, Fishing

function Radar.Enabled()
  local db = G.ComradeCraftDB
  if db and db.settings and db.settings.zoneRadar == false then return false end
  return true
end

function Radar.SetEnabled(on)
  local db = G.ComradeCraftDB
  if not db then return end
  db.settings = db.settings or {}
  db.settings.zoneRadar = on and true or false
  if ns.Alerts and ns.Alerts.Set then ns.Alerts.Set("zone", on and true or false) end
  Radar.Invalidate()
  if ns.RefreshWindow then ns.RefreshWindow() end
end

function Radar.FriendsOn()
  local db = G.ComradeCraftDB
  if db and db.settings and db.settings.zoneRadarFriends == false then return false end
  return true
end

function Radar.SetFriendsOn(on)
  local db = G.ComradeCraftDB
  if not db then return end
  db.settings = db.settings or {}
  db.settings.zoneRadarFriends = on and true or false
  Radar.Invalidate()
  if ns.RefreshWindow then ns.RefreshWindow() end
end

local function GetBus()
  if type(G.LibStub) == "table" and type(G.LibStub.GetLibrary) == "function" then
    local lib = G.LibStub:GetLibrary("LibComradeBus-1.0", true)
    if lib then return lib end
  end
  return type(G.LibComradeBus) == "table" and G.LibComradeBus or nil
end

-- ============================================================================
-- 1. All 39 WoW Forever 1.60.1 Camping Custom Recipes (1229432..1291341)
-- ============================================================================
Radar.CAMPING_RECIPES = {
  [1229432] = { spell = 1229432, line = 165, reqSkill = 20,  outItem = 279978, name = "Camp Tent",                 tier = "apprentice" },
  [1229504] = { spell = 1229504, line = 197, reqSkill = 20,  outItem = 279972, name = "Faction Banner",            tier = "apprentice" },
  [1229517] = { spell = 1229517, line = 393, reqSkill = 20,  outItem = 279979, name = "Camp Chair",                tier = "apprentice" },
  [1229705] = { spell = 1229705, line = 182, reqSkill = 20,  outItem = 279962, name = "Incense Candle",            tier = "apprentice" },
  [1229737] = { spell = 1229737, line = 185, reqSkill = 1,   outItem = 279981, name = "Basic Campfire",            tier = "apprentice" },
  [1229745] = { spell = 1229745, line = 356, reqSkill = 20,  outItem = 279967, name = "Fish Bowl",                 tier = "apprentice" },
  [1230117] = { spell = 1230117, line = 129, reqSkill = 20,  outItem = 279968, name = "First Aid Kit",             tier = "apprentice" },
  [1230161] = { spell = 1230161, line = 186, reqSkill = 20,  outItem = 279960, name = "Lodestone",                 tier = "apprentice" },
  [1230171] = { spell = 1230171, line = 164, reqSkill = 20,  outItem = 279944, name = "Sharpening Wheel",          tier = "apprentice" },
  [1230564] = { spell = 1230564, line = 171, reqSkill = 20,  outItem = 279956, name = "Mana Well",                 tier = "apprentice" },
  [1230643] = { spell = 1230643, line = 333, reqSkill = 20,  outItem = 279976, name = "Enchanted Lute",            tier = "apprentice" },
  [1230656] = { spell = 1230656, line = 202, reqSkill = 20,  outItem = 279950, name = "Reagent Bot",               tier = "apprentice" },
  [1262975] = { spell = 1262975, line = 186, reqSkill = 140, outItem = 279948, name = "Rock Garden",               tier = "journeyman" },
  [1262978] = { spell = 1262978, line = 185, reqSkill = 145, outItem = 279957, name = "Cookie's Feast",            tier = "journeyman" },
  [1262980] = { spell = 1262980, line = 182, reqSkill = 140, outItem = 279964, name = "Greenhouse",                tier = "journeyman" },
  [1262982] = { spell = 1262982, line = 393, reqSkill = 300, outItem = 279938, name = "Trapper's Workbench",       tier = "artisan" },
  [1262985] = { spell = 1262985, line = 393, reqSkill = 140, outItem = 279969, name = "Field Guide",               tier = "journeyman" },
  [1262990] = { spell = 1262990, line = 356, reqSkill = 140, outItem = 279965, name = "Fishing Rack",              tier = "journeyman" },
  [1262996] = { spell = 1262996, line = 129, reqSkill = 140, outItem = 279940, name = "Toxin Study",               tier = "journeyman" },
  [1262998] = { spell = 1262998, line = 356, reqSkill = 300, outItem = 279966, name = "Fishing Hut",               tier = "artisan" },
  [1263001] = { spell = 1263001, line = 129, reqSkill = 300, outItem = 279951, name = "Plague Doctor's Laboratory",tier = "artisan" },
  [1263005] = { spell = 1263005, line = 171, reqSkill = 140, outItem = 279970, name = "Fermenter",                 tier = "journeyman" },
  [1263031] = { spell = 1263031, line = 165, reqSkill = 125, outItem = 279941, name = "Tanning Rack",              tier = "journeyman" },
  [1263032] = { spell = 1263032, line = 197, reqSkill = 140, outItem = 279943, name = "Spinning Wheel",            tier = "journeyman" },
  [1263034] = { spell = 1263034, line = 202, reqSkill = 140, outItem = 279949, name = "Repair Bot",                tier = "journeyman" },
  [1263041] = { spell = 1263041, line = 164, reqSkill = 140, outItem = 279988, name = "Anvil",                     tier = "journeyman" },
  [1263056] = { spell = 1263056, line = 333, reqSkill = 140, outItem = 279985, name = "Arcane Salvager",           tier = "journeyman" },
  [1263067] = { spell = 1263067, line = 185, reqSkill = 300, outItem = 279982, name = "Iron Oven",                 tier = "artisan" },
  [1263070] = { spell = 1263070, line = 182, reqSkill = 300, outItem = 279947, name = "Seed Hybridizer",           tier = "artisan" },
  [1263071] = { spell = 1263071, line = 186, reqSkill = 300, outItem = 279952, name = "Molten Foundry",            tier = "artisan" },
  [1263073] = { spell = 1263073, line = 164, reqSkill = 300, outItem = 279955, name = "Master Forge",              tier = "artisan" },
  [1263078] = { spell = 1263078, line = 171, reqSkill = 300, outItem = 279990, name = "Alchemy Laboratory",        tier = "artisan" },
  [1263079] = { spell = 1263079, line = 165, reqSkill = 300, outItem = 279945, name = "Sewing Machine",            tier = "artisan" },
  [1263080] = { spell = 1263080, line = 197, reqSkill = 300, outItem = 279959, name = "Loom",                      tier = "artisan" },
  [1263082] = { spell = 1263082, line = 333, reqSkill = 300, outItem = 279987, name = "Arcane Forge",              tier = "artisan" },
  [1263083] = { spell = 1263083, line = 202, reqSkill = 300, outItem = 279989, name = "Anarchist's Workbench",     tier = "artisan" },
  [1263425] = { spell = 1263425, line = 197, reqSkill = 20,  outItem = 279973, name = "Faction Banner (Horde)",    tier = "apprentice" },
  [1283400] = { spell = 1283400, line = 185, reqSkill = 95,  outItem = 279961, name = "Journeyman Campfire",       tier = "journeyman" },
  [1291341] = { spell = 1291341, line = 185, reqSkill = 205, outItem = 279974, name = "Expert Campfire",           tier = "artisan" },
}
ns.CAMPING_RECIPES = Radar.CAMPING_RECIPES

function Radar.IsCampingRecipe(spellID)
  return spellID and Radar.CAMPING_RECIPES[spellID] or nil
end

function Radar.CampingCount()
  local n = 0
  for _ in pairs(Radar.CAMPING_RECIPES) do n = n + 1 end
  return n
end

function Radar.GetCampingRecipes(skillLine, charData)
  local c = charData
  if not c and ns.CharKey and G.ComradeCraftDB and G.ComradeCraftDB.chars then
    c = G.ComradeCraftDB.chars[ns.CharKey()]
  end
  local out = {}
  for spell, meta in pairs(Radar.CAMPING_RECIPES) do
    if not skillLine or meta.line == skillLine then
      local known = (c and c.known and c.known[meta.line] and c.known[meta.line][spell]) and true or false
      local rank = 0
      for _, p in pairs(c and c.professions or {}) do
        if p.skillLine == meta.line then rank = p.rank or 0 break end
      end
      out[#out + 1] = {
        spell = meta.spell,
        line = meta.line,
        reqSkill = meta.reqSkill,
        outItem = meta.outItem,
        name = meta.name,
        tier = meta.tier,
        known = known,
        canLearn = rank >= meta.reqSkill,
        inRecipesDB = (ns.Recipes and ns.Recipes[spell] ~= nil) and true or false,
      }
    end
  end
  table.sort(out, function(a, b)
    if a.reqSkill ~= b.reqSkill then return a.reqSkill < b.reqSkill end
    return a.spell < b.spell
  end)
  return out
end

-- ============================================================================
-- 2. 40 Verified Quest-Required Craftable Items (323 I4, <= +15% cost override)
-- ============================================================================
Radar.QUEST_CRAFT_MAX_OVERPAY = 0.15

Radar.QUEST_CRAFTS = {
  [4371]  = { item = 4371,  spell = 3938,  line = 202, name = "Bronze Tube",              questName = "Look to the Stars",         questID = 174,  level = 25, faction = "A" },
  [3829]  = { item = 3829,  spell = 3454,  line = 171, name = "Frost Oil",                questName = "Coolant Heads Prevail",     questID = 713,  level = 40, faction = "AH" },
  [4369]  = { item = 4369,  spell = 3936,  line = 202, name = "Deadly Blunderbuss",       questName = "Warsong Saw Blades",        questID = 6581, level = 22, faction = "H" },
  [3825]  = { item = 3825,  spell = 3450,  line = 171, name = "Elixir of Fortitude",      questName = "Klockmort's Essentials",    questID = 2925, level = 32, faction = "A" },
  [3719]  = { item = 3719,  spell = 3760,  line = 165, name = "Hillman's Cloak",          questName = "Elixir of Suffering",       questID = 496,  level = 26, faction = "H" },
  [2868]  = { item = 2868,  spell = 2672,  line = 164, name = "Patterned Bronze Bracers", questName = "Barbaric Battlements",      questID = 1702, level = 24, faction = "H" },
  [4457]  = { item = 4457,  spell = 4094,  line = 185, name = "Barbecued Buzzard Wing",   questName = "Enticing Negolash",         questID = 619,  level = 40, faction = "AH" },
  [3729]  = { item = 3729,  spell = 3413,  line = 185, name = "Soothing Turtle Bisque",   questName = "Soothing Turtle Bisque",    questID = 555,  level = 30, faction = "A" },
  [4389]  = { item = 4389,  spell = 3956,  line = 202, name = "Gyrochronatom",            questName = "Gyro... What?",             questID = 714,  level = 40, faction = "AH" },
  [10561] = { item = 10561, spell = 12603, line = 202, name = "Mithril Casing",           questName = "Waylaid Supplies / Badlands", questID = 715, level = 42, faction = "AH" },
  [15994] = { item = 15994, spell = 19791, line = 202, name = "Thorium Widget",           questName = "Darkmoon Faire / Supplies", questID = 7889, level = 50, faction = "AH" },
  [4364]  = { item = 4364,  spell = 3930,  line = 202, name = "Coarse Blasting Powder",   questName = "Waylaid Supplies",          questID = 0,    level = 18, faction = "AH" },
  [10505] = { item = 10505, spell = 12585, line = 202, name = "Solid Blasting Powder",    questName = "Waylaid Supplies",          questID = 0,    level = 40, faction = "AH" },
  [4404]  = { item = 4404,  spell = 3973,  line = 202, name = "Silver Contact",           questName = "Waylaid Supplies",          questID = 0,    level = 20, faction = "AH" },
  [4360]  = { item = 4360,  spell = 3923,  line = 202, name = "Rough Copper Bomb",        questName = "Waylaid Supplies",          questID = 0,    level = 12, faction = "AH" },
  [4374]  = { item = 4374,  spell = 3941,  line = 202, name = "Small Bronze Bomb",        questName = "Waylaid Supplies",          questID = 0,    level = 24, faction = "AH" },
  [4394]  = { item = 4394,  spell = 3967,  line = 202, name = "Big Iron Bomb",            questName = "Gnomish Engineering",       questID = 3630, level = 35, faction = "AH" },
  [10562] = { item = 10562, spell = 12607, line = 202, name = "Hi-Explosive Bomb",        questName = "Waylaid Supplies",          questID = 0,    level = 45, faction = "AH" },
  [9061]  = { item = 9061,  spell = 11452, line = 171, name = "Goblin Rocket Fuel",       questName = "Goblin Engineering",        questID = 3639, level = 35, faction = "AH" },
  [3824]  = { item = 3824,  spell = 3449,  line = 171, name = "Shadow Oil",               questName = "Elixir of Agony / Supplies",questID = 0,    level = 35, faction = "AH" },
  [5996]  = { item = 5996,  spell = 7179,  line = 171, name = "Elixir of Water Breathing",questName = "Water Breathing Supplies",  questID = 0,    level = 20, faction = "AH" },
  [3391]  = { item = 3391,  spell = 3174,  line = 171, name = "Elixir of Ogre's Strength",questName = "Waylaid Supplies",          questID = 0,    level = 30, faction = "AH" },
  [6372]  = { item = 6372,  spell = 7841,  line = 171, name = "Swim Speed Potion",        questName = "Waylaid Supplies",          questID = 0,    level = 22, faction = "AH" },
  [5634]  = { item = 5634,  spell = 6624,  line = 171, name = "Free Action Potion",       questName = "Waylaid Supplies",          questID = 0,    level = 30, faction = "AH" },
  [118]   = { item = 118,   spell = 2330,  line = 171, name = "Minor Healing Potion",     questName = "Waylaid Supplies",          questID = 0,    level = 5,  faction = "AH" },
  [858]   = { item = 858,   spell = 2337,  line = 171, name = "Lesser Healing Potion",    questName = "Waylaid Supplies",          questID = 0,    level = 12, faction = "AH" },
  [929]   = { item = 929,   spell = 3447,  line = 171, name = "Healing Potion",           questName = "Waylaid Supplies",          questID = 0,    level = 22, faction = "AH" },
  [2840]  = { item = 2840,  spell = 2657,  line = 186, name = "Copper Bar",               questName = "Waylaid Supplies",          questID = 0,    level = 10, faction = "AH" },
  [2841]  = { item = 2841,  spell = 2659,  line = 186, name = "Bronze Bar",               questName = "Waylaid Supplies",          questID = 0,    level = 20, faction = "AH" },
  [2842]  = { item = 2842,  spell = 2658,  line = 186, name = "Silver Bar",               questName = "Waylaid Supplies",          questID = 0,    level = 25, faction = "AH" },
  [3835]  = { item = 3835,  spell = 3471,  line = 164, name = "Green Iron Bracers",       questName = "Green Iron Craft Turn-in",  questID = 0,    level = 32, faction = "AH" },
  [4265]  = { item = 4265,  spell = 3770,  line = 165, name = "Heavy Armor Kit",          questName = "Darkmoon Faire / Supplies", questID = 7883, level = 30, faction = "AH" },
  [4231]  = { item = 4231,  spell = 3816,  line = 165, name = "Cured Light Hide",         questName = "Waylaid Supplies",          questID = 0,    level = 15, faction = "AH" },
  [4246]  = { item = 4246,  spell = 3763,  line = 165, name = "Fine Leather Belt",        questName = "Waylaid Supplies",          questID = 0,    level = 22, faction = "AH" },
  [2307]  = { item = 2307,  spell = 2158,  line = 165, name = "Fine Leather Boots",       questName = "Waylaid Supplies",          questID = 0,    level = 18, faction = "AH" },
  [5739]  = { item = 5739,  spell = 6702,  line = 165, name = "Barbaric Belt",            questName = "Waylaid Supplies",          questID = 0,    level = 32, faction = "AH" },
  [4335]  = { item = 4335,  spell = 3861,  line = 197, name = "Rich Purple Silk Shirt",   questName = "Fashion / Waylaid Supplies",questID = 0,    level = 35, faction = "AH" },
  [10018] = { item = 10018, spell = 12061, line = 197, name = "Red Mageweave Gloves",     questName = "Waylaid Supplies",          questID = 0,    level = 42, faction = "AH" },
  [4328]  = { item = 4328,  spell = 3856,  line = 197, name = "Spider Belt",              questName = "Waylaid Supplies",          questID = 0,    level = 32, faction = "AH" },
  [2581]  = { item = 2581,  spell = 3276,  line = 129, name = "Heavy Linen Bandage",      questName = "Waylaid Supplies",          questID = 0,    level = 10, faction = "AH" },
}

Radar.QUEST_CRAFTS_BY_SPELL = {}
for _, qc in pairs(Radar.QUEST_CRAFTS) do
  if qc.spell then Radar.QUEST_CRAFTS_BY_SPELL[qc.spell] = qc end
end

function Radar.GetQuestCraftCount()
  local n = 0
  for _ in pairs(Radar.QUEST_CRAFTS) do n = n + 1 end
  return n
end

-- Resolves whether an itemID or spellID is a quest-required craft (static 40-item table + live Roadmap/Bus).
function Radar.GetQuestCraft(itemOrSpellID)
  if not itemOrSpellID then return nil end
  local hit = Radar.QUEST_CRAFTS[itemOrSpellID] or Radar.QUEST_CRAFTS_BY_SPELL[itemOrSpellID]
  if not hit and ns.Recipes and ns.Recipes[itemOrSpellID] then
    local outItem = ns.Recipes[itemOrSpellID][5]
    if outItem and outItem > 0 then hit = Radar.QUEST_CRAFTS[outItem] end
  end
  if hit then
    local res = {}
    for k, v in pairs(hit) do res[k] = v end
    res.badge = "[Quest]"
    return res
  end
  -- Live check via LibComradeBus quest.forItem@1, when a provider is registered.
  local checkItem = itemOrSpellID
  if ns.Recipes and ns.Recipes[itemOrSpellID] and (ns.Recipes[itemOrSpellID][5] or 0) > 0 then
    checkItem = ns.Recipes[itemOrSpellID][5]
  end
  local bus = GetBus()
  if bus and bus.HasProvider("quest.forItem@1") then
    local qids = bus.Query("quest.forItem@1", "get", checkItem)
    if type(qids) == "table" and qids[1] then
      return {
        item = checkItem,
        spell = (ns.Recipes and ns.Recipes[itemOrSpellID]) and itemOrSpellID or nil,
        name = (ns.ItemName and ns.ItemName(checkItem)) or ("item:" .. tostring(checkItem)),
        questName = "Upcoming Quest #" .. tostring(qids[1]),
        questID = qids[1],
        badge = "[Quest]",
        live = true,
      }
    end
  end
  local rm = nil
  if type(rm) == "table" and type(rm.GetUpcomingCraftableQuestItems) == "function" then
    local ok, list = pcall(rm.GetUpcomingCraftableQuestItems)
    if ok and type(list) == "table" then
      for _, q in ipairs(list) do
        if q.item == checkItem or q.itemID == checkItem then
          return {
            item = checkItem,
            spell = (ns.Recipes and ns.Recipes[itemOrSpellID]) and itemOrSpellID or nil,
            name = q.name or (ns.ItemName and ns.ItemName(checkItem)) or ("item:" .. tostring(checkItem)),
            questName = q.questName or "Upcoming Quest",
            questID = q.questID or 0,
            badge = "[Quest]",
            live = true,
          }
        end
      end
    end
  end
  return nil
end

-- Returns true, "[Quest]", questInfo when `spellID` is a quest-required craft whose step cost is
-- within `<= +15%` (default) of the optimal alternative cost (323 I4 kill-by-default guard).
function Radar.ShouldPrioritizeQuestCraft(spellID, stepCost, optimalCost, maxOverpayPct)
  local q = Radar.GetQuestCraft(spellID)
  if not q then return false, nil, nil end
  local capPct = tonumber(maxOverpayPct) or Radar.QUEST_CRAFT_MAX_OVERPAY
  local sc = tonumber(stepCost) or 0
  local oc = tonumber(optimalCost) or sc
  if oc <= 0 then
    return sc <= 0, q.badge, q
  end
  if sc <= oc * (1.0 + capPct) + 1e-6 then
    return true, q.badge, q
  end
  return false, nil, q
end

-- Annotates a leveling plan's steps in-place with `questBadge = "[Quest]"` and `questInfo`.
function Radar.TagPlanWithQuestBadges(plan)
  if type(plan) ~= "table" then return 0 end
  local tagged = 0
  for _, step in ipairs(plan) do
    local q = step and step.spell and Radar.GetQuestCraft(step.spell)
    if q then
      step.questBadge = q.badge
      step.questInfo = q
      tagged = tagged + 1
    end
  end
  return tagged
end

-- ============================================================================
-- 3. High-Value Limited Vendor Patterns & Rare Enchants Detour Scorer (323 I2)
-- ============================================================================
Radar.HIGH_VALUE_VENDORS = {
  { spell = 6624,  recipeItem = 5642,  outItem = 5634,  npcID = 3348,  npcName = "Kor'geld",          uiMap = 1454, x = 56.0, y = 33.4, faction = "H",  limited = true, buyCopper = 1800,  category = "limited_vendor", label = "Recipe: Free Action Potion" },
  { spell = 6624,  recipeItem = 5642,  outItem = 5634,  npcID = 5178,  npcName = "Soolie Berryfizz",  uiMap = 1455, x = 66.6, y = 55.2, faction = "A",  limited = true, buyCopper = 1800,  category = "limited_vendor", label = "Recipe: Free Action Potion" },
  { spell = 7257,  recipeItem = 6056,  outItem = 6050,  npcID = 5594,  npcName = "Alchemist Pestlezugg", uiMap = 1446, x = 50.8, y = 27.0, faction = "AH", limited = true, buyCopper = 2000,  category = "limited_vendor", label = "Recipe: Frost Protection Potion" },
  { spell = 7258,  recipeItem = 6057,  outItem = 6052,  npcID = 2812,  npcName = "Drovnar Strongbrew", uiMap = 1417, x = 46.4, y = 47.0, faction = "A", limited = true, buyCopper = 2000,  category = "limited_vendor", label = "Recipe: Nature Protection Potion" },
  { spell = 17556, recipeItem = 13480, outItem = 13446, npcID = 11188, npcName = "Evie Whirlbrew",    uiMap = 1452, x = 60.8, y = 37.8, faction = "AH", limited = true, buyCopper = 15000, category = "limited_vendor", label = "Recipe: Major Healing Potion" },
  { spell = 18405, recipeItem = 14468, outItem = 14046, npcID = 11189, npcName = "Qia",               uiMap = 1452, x = 61.2, y = 37.2, faction = "AH", limited = true, buyCopper = 12000, category = "limited_vendor", label = "Pattern: Runecloth Bag" },
  { spell = 18560, recipeItem = 14526, outItem = 14342, npcID = 11189, npcName = "Qia",               uiMap = 1452, x = 61.2, y = 37.2, faction = "AH", limited = true, buyCopper = 20000, category = "limited_vendor", label = "Pattern: Mooncloth" },
  { spell = 18417, recipeItem = 14481, outItem = 13863, npcID = 11189, npcName = "Qia",               uiMap = 1452, x = 61.2, y = 37.2, faction = "AH", limited = true, buyCopper = 16000, category = "limited_vendor", label = "Pattern: Runecloth Gloves" },
  { spell = 19795, recipeItem = 16042, outItem = 16000, npcID = 11185, npcName = "Xizzer Fizzbolt",   uiMap = 1452, x = 60.8, y = 38.6, faction = "AH", limited = true, buyCopper = 16000, category = "limited_vendor", label = "Schematic: Thorium Tube" },
  { spell = 19800, recipeItem = 16046, outItem = 16023, npcID = 11185, npcName = "Xizzer Fizzbolt",   uiMap = 1452, x = 60.8, y = 38.6, faction = "AH", limited = true, buyCopper = 16000, category = "limited_vendor", label = "Schematic: Masterwork Target Dummy" },
  { spell = 20051, recipeItem = 16221, outItem = 16207, npcID = 12022, npcName = "Lorelae Wintersong",uiMap = 1450, x = 48.6, y = 40.2, faction = "AH", limited = true, buyCopper = 22000, category = "rare_enchant",   label = "Formula: Runed Arcanite Rod" },
  { spell = 20010, recipeItem = 16251, outItem = 0,     npcID = 9816,  npcName = "Deadwind Warlock / Rare", uiMap = 1430, x = 45.0, y = 72.0, faction = "AH", limited = false, buyCopper = 0, category = "rare_enchant",   label = "Formula: Enchant Bracer - Superior Strength" },
  { spell = 20034, recipeItem = 16252, outItem = 0,     npcID = 4494,  npcName = "Scarlet Spellbinder", uiMap = 1422, x = 55.0, y = 26.0, faction = "AH", limited = false, buyCopper = 0, category = "rare_enchant",   label = "Formula: Enchant Weapon - Crusader" },
  { spell = 13898, recipeItem = 11207, outItem = 0,     npcID = 9024,  npcName = "Pyromancer Loregrain", uiMap = 1428, x = 35.0, y = 84.0, faction = "AH", limited = false, buyCopper = 0, category = "rare_enchant",  label = "Formula: Enchant Weapon - Fiery Weapon" },
  { spell = 3454,  recipeItem = 3832,  outItem = 3829,  npcID = 2480,  npcName = "Bro'kin",           uiMap = 1424, x = 44.0, y = 21.8, faction = "AH", limited = true, buyCopper = 2500,  category = "limited_vendor", label = "Recipe: Frost Oil" },
  { spell = 3449,  recipeItem = 6068,  outItem = 3824,  npcID = 2481,  npcName = "Bliztik",           uiMap = 1431, x = 18.0, y = 54.4, faction = "AH", limited = true, buyCopper = 1500,  category = "limited_vendor", label = "Recipe: Shadow Oil" },
  { spell = 7845,  recipeItem = 6377,  outItem = 6373,  npcID = 2481,  npcName = "Bliztik",           uiMap = 1431, x = 18.0, y = 54.4, faction = "AH", limited = true, buyCopper = 2500,  category = "limited_vendor", label = "Recipe: Elixir of Greater Firepower" },
}

local function QueryBusOrLocalPrice(itemID)
  if not (itemID and itemID > 0) then return nil end
  local bus = GetBus()
  if bus and bus.HasProvider("price.floor@1") then
    local p = bus.Query("price.floor@1", "get", itemID)
    if type(p) == "number" and p > 0 then return p end
  end
  if ns.PriceSource then
    local p = ns.PriceSource(itemID)
    if type(p) == "number" and p > 0 then return p end
  end
  return nil
end

-- Scores a high-value vendor pattern or rare enchant with 3 independent signals:
--   1. patternFlipProfit = patternAH * 0.95 - buyCopper
--   2. outputDemand = crafted output net profit * velocity (via price.netExit@1 / local fallback)
--   3. scarcityBonus (limited 1-stock vendor / rare_enchant)
function Radar.ScorePatternValue(entry)
  if type(entry) ~= "table" then return nil end
  local patAH = QueryBusOrLocalPrice(entry.recipeItem)
  local buy = tonumber(entry.buyCopper) or 0
  local patProfit = patAH and math.floor(patAH * 0.95 - buy + 0.5) or 0

  local outProfit, velocity = 0, 0
  if entry.outItem and entry.outItem > 0 then
    local bus = GetBus()
    local netExit = nil
    if bus and bus.HasProvider("price.netExit@1") then
      local p, sr = bus.Query("price.netExit@1", "get", entry.outItem)
      if type(p) == "number" and p > 0 then netExit = p end
      if type(sr) == "number" and sr > 0 then velocity = sr end
    end
    if not netExit then
      local gp = QueryBusOrLocalPrice(entry.outItem)
      if gp and gp > 0 then netExit = math.floor(gp * 0.95) end
    end
    if velocity == 0 and ns.SalesPerDay then
      velocity = ns.SalesPerDay(entry.outItem) or 0
    end
    local craftCost = (entry.spell and ns.RecipeMatsCost and ns.RecipeMatsCost(entry.spell, {}, {})) or nil
    if netExit and craftCost then
      local qty = (entry.spell and ns.Recipes and ns.Recipes[entry.spell] and ns.Recipes[entry.spell][6]) or 1
      outProfit = math.max(0, math.floor(netExit * math.max(1, qty) - craftCost + 0.5))
    end
  end

  local scarcityBonus = 0
  if entry.limited then scarcityBonus = scarcityBonus + 5000 end
  if entry.category == "rare_enchant" then scarcityBonus = scarcityBonus + 7500 end
  local outputDemandScore = math.floor(outProfit * math.max(1, math.min(10, velocity)))
  local estProfit = math.max(patProfit, outProfit)
  local score = math.max(0, patProfit) + outputDemandScore + scarcityBonus
  return {
    patternAH = patAH,
    patternProfit = patProfit,
    outputProfit = outProfit,
    velocity = velocity,
    scarcityBonus = scarcityBonus,
    estProfit = estProfit,
    score = score,
  }
end

local function IsTradeableToOthers(itemID)
  if not (itemID and itemID > 0) then return false end
  if not ns.IsBoP then return true end
  -- Strictly require confirmed non-BoP (`false`). BoP (`true`) or cold-cache (`nil`, triggers RequestItemData)
  -- must NEVER trigger a "buy/farm for friend" toast!
  return ns.IsBoP(itemID) == false
end

local function IsMeKey(ckey, meKey)
  if not (ckey and meKey) then return false end
  return ckey == meKey or (ns.IsSameChar and ns.IsSameChar(ckey, meKey)) or false
end

-- Anti-spam relevance gate for friends & idle secondary professions (Cooking/First Aid/Fishing):
-- prevents low-level vendor/drop spam when a friend (or bank alt) has unlevelled Cooking/First Aid
-- or an unknown recipe far outside their current skill window.
local function IsRelevantRadarTarget(ckey, charData, line, rank, reqSkill, curCharKey, isRareOrBiS)
  local isMe = IsMeKey(ckey, curCharKey)
  if isMe then return true end
  local isPeer = charData and charData.peer and true or false
  if isPeer and not Radar.FriendsOn() then return false end
  rank = tonumber(rank) or 0
  reqSkill = tonumber(reqSkill) or 0
  local clvl = tonumber(charData and charData.level) or 0
  if line and SECONDARY_LINES[line] then
    local hasPlan = charData and charData.needs and charData.needs[line] ~= nil
    if (rank <= 20 and clvl >= 15) or (isPeer and not hasPlan and rank < 125) then
      return false
    end
  end
  if isPeer and (not isRareOrBiS) and reqSkill > 0 then
    if reqSkill < rank - 40 or reqSkill > rank + 40 then
      return false
    end
  end
  return true
end

local function FormatRadarWho(names, includesMe, profName, isVendor)
  if #names == 0 then return "" end
  local tag = table.concat(names, ", ")
  local profSuffix = (profName and profName ~= "") and (" (" .. profName .. ")") or ""
  if includesMe and #names == 1 then
    return L["For you"] .. profSuffix
  elseif not includesMe then
    return (isVendor and L["Buy for %s"] or L["For %s"]):format(tag) .. profSuffix
  end
  return tag .. profSuffix
end

-- Returns scored high-value detour candidates in `uiMap` (or across all maps if uiMap == nil).
function Radar.GetHighValueDetours(uiMap, opts)
  opts = type(opts) == "table" and opts or {}
  local mineFaction = opts.faction or (UnitFactionGroup and UnitFactionGroup("player"))
  local fcode = (mineFaction == "Alliance" or mineFaction == "A") and "A"
    or ((mineFaction == "Horde" or mineFaction == "H") and "H" or nil)
  local minProfit = tonumber(opts.minProfit) or 0
  local meKey = ns.CharKey and ns.CharKey()
  local out = {}
  for _, v in ipairs(Radar.HIGH_VALUE_VENDORS) do
    local mapMatch = (not uiMap) or (v.uiMap == uiMap)
    local facMatch = (not fcode) or v.faction == "AH" or v.faction == fcode
    local bopBlocked = false
    if mapMatch and facMatch and v.recipeItem and v.recipeItem > 0 and ns.IsBoP and ns.IsBoP(v.recipeItem) == true then
      -- BoP recipe cannot be flipped on AH or traded to friends: only show if current char can learn it.
      local st = ns.Loot and ns.Loot.RecipeStatus and ns.Loot.RecipeStatus(v.recipeItem)
      local selfNeeds = false
      if st and st.unknown then
        for _, u in ipairs(st.unknown) do
          if IsMeKey(u.key, meKey) then selfNeeds = true; break end
        end
      end
      bopBlocked = not selfNeeds
    end
    if mapMatch and facMatch and not bopBlocked then
      local sc = Radar.ScorePatternValue(v)
      if sc and (sc.estProfit >= minProfit or sc.score > 0) then
        out[#out + 1] = {
          kind = v.limited and "vendor" or "rare",
          category = v.category,
          detour = true,
          limited = v.limited,
          prio = v.limited and 1 or 2,
          spell = v.spell,
          item = v.recipeItem,
          outItem = v.outItem,
          npc = v.npcID,
          npcName = v.npcName,
          uiMap = v.uiMap,
          x = v.x,
          y = v.y,
          label = v.label,
          buyCopper = v.buyCopper,
          patternAH = sc.patternAH,
          patternProfit = sc.patternProfit,
          outputProfit = sc.outputProfit,
          velocity = sc.velocity,
          estProfit = sc.estProfit,
          score = sc.score,
          who = v.limited and "Limited Vendor" or "Rare Enchant",
        }
      end
    end
  end
  table.sort(out, function(a, b)
    if a.score ~= b.score then return a.score > b.score end
    return (a.label or "") < (b.label or "")
  end)
  return out
end

-- Emits a 1-click detour waypoint via LibComradeBus nav.waypoint@1 (with estimated profit in title)
-- and publishes a nav.detour@1 event, falling back to Radar.Waypoint.
function Radar.EmitDetourWaypoint(entry)
  if type(entry) ~= "table" or not (entry.uiMap and entry.x and entry.y) then
    return false, "invalid_detour"
  end
  local profitTxt = ""
  if type(entry.estProfit) == "number" and entry.estProfit > 0 then
    local money = ns.Money and ns.Money(entry.estProfit) or (tostring(entry.estProfit) .. "c")
    profitTxt = " [+" .. money .. "]"
  end
  local title = ("%s: %s%s"):format(entry.npcName or "Vendor", entry.label or "Pattern", profitTxt)
  local bus = GetBus()
  if bus then
    bus.Publish("nav.detour@1", {
      source = "ComradeCraft.ZoneRadar",
      uiMap = entry.uiMap,
      x = entry.x,
      y = entry.y,
      title = title,
      estProfit = entry.estProfit or 0,
      item = entry.item,
      spell = entry.spell,
      npc = entry.npc,
    })
    if bus.HasProvider("nav.waypoint@1") then
      local ok = bus.Query("nav.waypoint@1", "set", entry.uiMap, entry.x, entry.y, title, entry.zone)
      if ok then return true, "bus_waypoint" end
    end
  end
  local ok = Radar.Waypoint(entry)
  return ok, ok and "radar_waypoint" or "no_nav"
end

local function NpcDB() return LibQuestieDB and LibQuestieDB.Npc end
local function ItemDB() return LibQuestieDB and LibQuestieDB.Item end
local function ZoneDB()
  local ok, z = pcall(function() return QuestieLoader and QuestieLoader:ImportModule("ZoneDB") end)
  return ok and z and z.GetUiMapIdByAreaId and z or nil
end

local function MapName(uiMap)
  if uiMap and C_Map and C_Map.GetMapInfo then
    local info = C_Map.GetMapInfo(uiMap)
    if info and info.name then return info.name end
  end
  return GetZoneText and GetZoneText() or ("Zone " .. tostring(uiMap or "?"))
end

-- Returns { x, y } for `npcID` inside `uiMap` (or nil if this NPC does not spawn in `uiMap`),
-- plus `isRare` (true when QuestieDB marks the mob as Rare=2 or Rare-Elite=4).
-- `ndb`/`zdb`: NpcDB()/ZoneDB(), resolved once per scan by the caller.
local function SpawnInMap(npcID, uiMap, ndb, zdb)
  if not (ndb and ndb.spawns and zdb) then return nil end
  local spawns = ndb.spawns(npcID)
  if type(spawns) ~= "table" then return nil end
  for areaId, pts in pairs(spawns) do
    local ui = zdb:GetUiMapIdByAreaId(areaId)
    if ui == uiMap and type(pts) == "table" and pts[1] and pts[1][1] and pts[1][1] >= 0 then
      local rank = ndb.rank and ndb.rank(npcID)
      local isRare = (rank == 2 or rank == 4) and true or false
      local name = ndb.name and ndb.name(npcID) or ("#" .. tostring(npcID))
      return { x = pts[1][1], y = pts[1][2], name = name, rare = isRare }
    end
  end
end

local function FriendlyNpc(npcID)
  local ndb = NpcDB()
  if not (ndb and ndb.friendlyToFaction) then return true end
  local f = ndb.friendlyToFaction(npcID)
  if not f then return true end
  local mine = UnitFactionGroup and UnitFactionGroup("player")
  return f == "AH" or (f == "A" and mine == "Alliance") or (f == "H" and mine == "Horde")
end

local radarCache, radarCacheKey, radarGen = nil, nil, 0
function Radar.Invalidate()
  radarGen = radarGen + 1
  radarCache, radarCacheKey = nil, nil
end
if ns.On then
  ns.On("ZONE_CHANGED_NEW_AREA", Radar.Invalidate)
end

-- Pure: scans `uiMap` (defaults to current player map) for everything useful to the group:
--   kind = "rare" | "vendor" | "pattern" | "mat"
-- Returns list sorted by priority (rare -> vendor -> pattern -> mat), and zone name.
function Radar.Scan(uiMap)
  uiMap = uiMap or (C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player"))
  if not uiMap then return {}, nil end
  local now = time and time() or 0
  local ckey = tostring(uiMap) .. "|" .. tostring(radarGen) .. "|" .. tostring(ComradeCraftDB)
    .. "|" .. tostring(Radar.FriendsOn())
    .. "|" .. tostring(LibQuestieDB) .. "|" .. tostring(UnitFactionGroup and UnitFactionGroup("player"))
  if radarCache and radarCacheKey == ckey and (now - radarCache.t) <= 3 then
    return radarCache.out, radarCache.zoneName
  end
  local zoneName = MapName(uiMap)
  local out, seen = {}, {}
  local chars = ns.AllChars and ns.AllChars() or {}
  local mineFaction = UnitFactionGroup and UnitFactionGroup("player")
  local ndb, zdb = NpcDB(), ZoneDB()

  local function Push(key, entry)
    if seen[key] then return end
    seen[key] = true
    entry.uiMap = uiMap
    entry.zone = zoneName
    out[#out + 1] = entry
  end

  -- 1. Expert/Artisan rank book vendors & trainers in this zone needed by someone in the group.
  -- Classic rank minimum character levels: Journeyman (150) >= L10, Expert (225) >= L20, Artisan (300) >= L35.
  local RANK_MIN_LEVEL = { [75] = 10, [150] = 20, [225] = 35 }
  local curCharKey = ns.CharKey and ns.CharKey()
  if type(ns.RANK_TRAINERS) == "table" then
    local fcode = mineFaction == "Alliance" and "A" or (mineFaction == "Horde" and "H" or nil)
    for cap, byLine in pairs(ns.RANK_TRAINERS) do
      local nextCap = cap + 75
      local reqLvl = RANK_MIN_LEVEL[cap] or 1
      for line, npcs in pairs(byLine) do
        local who, includesMe = {}, false
        for ckey, c in pairs(chars) do
          local clvl = tonumber(c.level) or (ckey == curCharKey and UnitLevel and tonumber(UnitLevel("player"))) or 60
          if clvl >= reqLvl then
            for _, p in pairs(c.professions or {}) do
              if p.skillLine == line and (p.max or 0) <= cap and (p.rank or 0) >= cap - 25
                and IsRelevantRadarTarget(ckey, c, line, p.rank, cap, curCharKey, true) then
                who[#who + 1] = ns.DisplayName(ckey)
                if ckey == curCharKey then includesMe = true end
              end
            end
          end
        end
        if #who > 0 then
          for _, t in ipairs(npcs) do
            local place = t[5]
            if place and place.uiMap == uiMap and (t[4] == "AH" or not fcode or t[4] == fcode) then
              local label = (ns.ProfName and ns.ProfName(line) or tostring(line)) .. " (" .. nextCap .. ")"
              Push("rt:" .. tostring(t[1] or t[2]) .. ":" .. line .. ":" .. nextCap, {
                kind = "vendor", prio = 2, item = 0, npc = t[1], npcName = t[2],
                x = place.x, y = place.y, label = label, who = table.concat(who, ", "),
                forOtherAltOnly = not includesMe,
              })
            end
          end
        end
      end
    end
  end

  -- 2. Verified ForeverDB vendors in this zone selling recipes unknown by someone in the group.
  -- Strictly filter out BoP (or uncached-bind) recipes unless the CURRENT character needs them!
  if ns.ForeverDB and ns.ForeverDB.AllVendors and ns.Loot and ns.Loot.RecipeStatus then
    for itemID, v in pairs(ns.ForeverDB.AllVendors()) do
      if v.map == uiMap then
        local st = ns.Loot.RecipeStatus(itemID)
        if st and st.unknown and #st.unknown > 0 then
          local tradeable = IsTradeableToOthers(itemID)
          local who, includesMe = {}, false
          local profName = (st.line and ns.ProfName and ns.ProfName(st.line)) or (st.unknown[1] and st.unknown[1].prof) or ""
          for i = 1, #st.unknown do
            local u = st.unknown[i]
            local isMe = IsMeKey(u.key, curCharKey)
            local chData = chars[u.key]
            if (tradeable or isMe) and IsRelevantRadarTarget(u.key, chData, st.line, u.rank, st.req, curCharKey, st.isRankBook) then
              who[#who + 1] = ns.DisplayName(u.key)
              if isMe then includesMe = true end
              if #who >= 3 then break end
            end
          end
          if #who > 0 then
            Push("fv:" .. itemID, {
              kind = "vendor", prio = 2, item = itemID, npc = v.npc, npcName = v.name,
              x = v.x, y = v.y, label = ns.ItemName and ns.ItemName(itemID) or ("item:" .. itemID),
              who = FormatRadarWho(who, includesMe, profName, true),
            })
          end
        end
      end
    end
  end

  -- 3. Unlearned BiS patterns (for self or group) whose vendor, rare mob, or targeted drop is in `uiMap`.
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  local patSpells = {}
  local meKey = curCharKey
  if meKey and ns.Audit and ns.Audit.PatternsForCrafter then
    for _, p in ipairs(ns.Audit.PatternsForCrafter(meKey)) do
      patSpells[p.spell] = {
        spell = p.spell, item = p.item, recipeItem = p.recipeItem,
        forList = p.forList, crafter = meKey,
      }
    end
  end
  if ns.Audit and ns.Audit.Run then
    for _, grp in ipairs(ns.Audit.Run()) do
      for _, p in ipairs(grp.patterns or {}) do
        if not patSpells[p.spell] then
          patSpells[p.spell] = {
            spell = p.spell, item = p.item, recipeItem = p.recipeItem,
            forList = { { key = grp.targetKey } }, crafter = p.crafter,
          }
        end
      end
    end
  end
  for spell, p in pairs(patSpells) do
    local recItem = p.recipeItem or 0
    local canLearnSelf = IsMeKey(p.crafter, meKey)
    local rec = ns.Recipes and ns.Recipes[spell]
    local patLine = rec and rec[1] or nil
    local patReq = rec and rec[2] or 0
    local crafterCh = p.crafter and chars[p.crafter] or nil
    local crafterRank = 0
    if crafterCh and patLine then
      for _, pr in pairs(crafterCh.professions or {}) do
        if pr.skillLine == patLine then crafterRank = pr.rank or 0; break end
      end
    end
    local recAllowed = (canLearnSelf or (recItem > 0 and IsTradeableToOthers(recItem)))
      and IsRelevantRadarTarget(p.crafter, crafterCh, patLine, crafterRank, patReq, meKey, true)
    local src = recAllowed and lib and lib.GetRecipeSources and lib:GetRecipeSources(spell) or nil
    if src then
      local who, includesMe = {}, false
      for i = 1, math.min(3, #(p.forList or {})) do
        local fk = p.forList[i].key
        if IsMeKey(fk, meKey) or Radar.FriendsOn() or not (chars[fk] and chars[fk].peer) then
          who[#who + 1] = ns.DisplayName(fk)
          if IsMeKey(fk, meKey) then includesMe = true end
        end
      end
      local profName = patLine and ns.ProfName and ns.ProfName(patLine) or ""
      local whoVend = FormatRadarWho(who, includesMe, profName, true)
      local whoDrop = FormatRadarWho(who, includesMe, profName, false)
      local patLabel = (p.item and p.item ~= 0 and ns.ItemName and ns.ItemName(p.item)) or ns.SpellName(spell)
      -- Vendors in this zone
      for _, e in ipairs(src.vendor or {}) do
        if #who > 0 and FriendlyNpc(e.id) then
          local sp = SpawnInMap(e.id, uiMap, ndb, zdb)
          if sp then
            Push("pv:" .. spell .. ":" .. e.id, {
              kind = "vendor", prio = 2, spell = spell, item = p.recipeItem or p.item or 0,
              npc = e.id, npcName = sp.name, x = sp.x, y = sp.y, label = patLabel, who = whoVend,
            })
          end
        end
      end
      -- Rare mobs or targeted drops (<= 30 mobs) in this zone
      local drops = src.drop
      if #who > 0 and drops and #drops > 0 and (drops.total or #drops) <= 30 then
        local rate = ns.DropRateText and ns.DropRateText(p.recipeItem, spell)
        for _, e in ipairs(drops) do
          local sp = SpawnInMap(e.id, uiMap, ndb, zdb)
          if sp then
            Push("pd:" .. spell .. ":" .. e.id, {
              kind = sp.rare and "rare" or "pattern", prio = sp.rare and 1 or 3,
              spell = spell, item = p.recipeItem or p.item or 0,
              npc = e.id, npcName = sp.name, rare = sp.rare,
              x = sp.x, y = sp.y, rate = rate, label = patLabel, who = whoDrop,
            })
            break -- one representative spawn per pattern in this zone
          end
        end
      end
    end
  end

  -- 4. Peer/local observed Forever rare drops in this zone (skip BoP drops unless current char needs the recipe).
  if ns.ForeverDB and ns.ForeverDB.ObservedDropsInMap then
    for _, d in ipairs(ns.ForeverDB.ObservedDropsInMap(uiMap)) do
      if d.rare then
        local okDrop = IsTradeableToOthers(d.item)
        if not okDrop and ns.Loot and ns.Loot.RecipeStatus then
          local st = ns.Loot.RecipeStatus(d.item)
          if st and st.unknown then
            for _, u in ipairs(st.unknown) do
              if IsMeKey(u.key, curCharKey) then okDrop = true; break end
            end
          end
        end
        if okDrop then
          local pct = ns.ForeverDB.DropRate(d.item) -- post-discovery estimate, not raw d/k
          local rate = pct and ("%.1f%%"):format(pct) or nil
          Push("fd:" .. d.item .. ":" .. (d.npc or 0), {
            kind = "rare", prio = 1, item = d.item, npc = d.npc, npcName = d.name or "Rare",
            rare = true, x = d.x, y = d.y, rate = rate,
            label = ns.ItemName and ns.ItemName(d.item) or ("item:" .. d.item),
            who = L["Group"],
          })
        end
      end
    end
  end

  -- 5. Group-needed non-vendor materials dropped by mobs in this zone (including Rare bonus drops).
  local idb = ItemDB()
  if idb and idb.npcDrops and ns.GroupPlan then
    local plan = ns.GroupPlan()
    local matHits = 0
    for _, row in ipairs(plan) do
      if matHits >= 6 then break end
      if (row.toGet or 0) > 0 and not (ns.IsVendorItem and ns.IsVendorItem(row.item)) then
        local tradeable = IsTradeableToOthers(row.item)
        local who, includesMe = {}, false
        for i = 1, #(row.by or {}) do
          local b = row.by[i]
          local isMe = IsMeKey(b.key, curCharKey)
          local chData = chars[b.key]
          if (tradeable or isMe) and (isMe or Radar.FriendsOn() or not (chData and chData.peer)) then
            who[#who + 1] = ns.DisplayName(b.key)
            if isMe then includesMe = true end
            if #who >= 2 then break end
          end
        end
        if #who > 0 then
          local npcs = idb.npcDrops(row.item)
          if type(npcs) == "table" then
            local best
            for i = 1, math.min(#npcs, 40) do
              local sp = SpawnInMap(npcs[i], uiMap, ndb, zdb)
              if sp then
                if not best or (sp.rare and not best.rare) then best = { id = npcs[i], sp = sp } end
                if sp.rare then break end
              end
            end
            if best then
              Push("mat:" .. row.item, {
                kind = best.sp.rare and "rare" or "mat", prio = best.sp.rare and 1 or 4,
                item = row.item, n = row.toGet, npc = best.id, npcName = best.sp.name,
                rare = best.sp.rare, x = best.sp.x, y = best.sp.y,
                label = ("%dx %s"):format(row.toGet, ns.ItemName and ns.ItemName(row.item) or ("item:" .. row.item)),
                who = table.concat(who, ", "),
              })
              matHits = matHits + 1
            end
          end
        end
      end
    end
  end

  -- 5b. High-value limited vendor patterns & rare enchants in this zone (323 I2).
  for _, hv in ipairs(Radar.GetHighValueDetours(uiMap, { faction = mineFaction })) do
    Push("hv:" .. tostring(hv.item or hv.spell) .. ":" .. tostring(hv.npc or 0), hv)
  end

  table.sort(out, function(a, b)
    if a.prio ~= b.prio then return a.prio < b.prio end
    if (a.score or 0) ~= (b.score or 0) then return (a.score or 0) > (b.score or 0) end
    return (a.label or "") < (b.label or "")
  end)
  radarCache, radarCacheKey = { out = out, zoneName = zoneName, t = now }, ckey
  return out, zoneName
end

-- Places a waypoint (external quest guide arrow+path or TomTom) on a ZoneRadar entry.
function Radar.Waypoint(e)
  if not (e and e.uiMap and e.x and e.y) then return false end
  local title = ("%s (%s)"):format(e.npcName or "?", e.label or "ComradeCraft")
  local ok = false
  if ns.SetWaypoint then
    ok = ns.SetWaypoint(e.uiMap, e.x, e.y, title)
  elseif TomTom and TomTom.AddWaypoint then
    ok = pcall(TomTom.AddWaypoint, TomTom, e.uiMap, e.x / 100, e.y / 100,
      { title = title, persistent = false, from = "ComradeCraft" })
  end
  if ok then
    ns.Print(L["Waypoint: %s"]:format(("%s (%s %d, %d)"):format(e.npcName or "?", e.zone or "?", e.x, e.y)))
    return true
  end
  ns.Print(L["%s: %s. Install TomTom for a waypoint."]:format(
    e.label or "ComradeCraft", ("%s (%s %d, %d)"):format(e.npcName or "?", e.zone or "?", e.x, e.y)))
  return false
end

local function OnZoneChanged()
  if not ComradeCraftDB then return end
  if not Radar.Enabled() then return end
  if ns.Alerts and ns.Alerts.On and not ns.Alerts.On("zone") then return end
  local uiMap = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
  if not uiMap then return end
  local now = time()
  if now - (lastZoneAlert[uiMap] or 0) < ALERT_COOLDOWN then return end
  local ok, hits, zoneName = pcall(Radar.Scan, uiMap) -- a Questie DB error must not escape the timer
  if not ok then return ns.Log and ns.Log("zoneradar: scan failed: " .. tostring(hits)) end
  ComradeCraftDB.alerts = ComradeCraftDB.alerts or {}
  ComradeCraftDB.alerts.zoneSeen = ComradeCraftDB.alerts.zoneSeen or {}
  local zoneSeen = ComradeCraftDB.alerts.zoneSeen
  -- Only toast automatically for high-value hits not already shown in the last 24h (or 7d if [X] dismissed),
  -- and never nag an alt about another alt's non-transferable NPC trainer!
  local top, topKey
  for _, h in ipairs(hits) do
    if (h.kind == "rare" or h.kind == "vendor" or h.kind == "pattern") and not h.forOtherAltOnly then
      local hk = ("%s:%s:%s"):format(tostring(uiMap), tostring(h.npc or 0), tostring(h.label or ""))
      if now >= (tonumber(zoneSeen[hk]) or 0) then
        top, topKey = h, hk
        break
      end
    end
  end
  if not top then return end
  lastZoneAlert[uiMap] = now
  zoneSeen[topKey] = now + 86400 -- at most once per 24h across logins & /reloads
  if ns.Alerts and ns.Alerts.Notify then
    local tag = top.rare and "[Rare] " or ""
    local rate = top.rate and (" (~" .. top.rate .. ")") or ""
    ns.Alerts.Notify({
      title = L["In %s: %s"]:format(zoneName or "?", top.label or ""),
      text = ("%s%s (%d, %d)%s - %s"):format(tag, top.npcName or "?", top.x or 0, top.y or 0, rate, top.who or ""),
      item = top.item and top.item > 0 and top.item or nil,
      onDismiss = function() zoneSeen[topKey] = time() + 7 * 86400 end,
      buttons = { { L["Waypoint"], function() Radar.Waypoint(top) end } },
    })
  end
end

ns.On("ZONE_CHANGED_NEW_AREA", function()
  if C_Timer and C_Timer.After then C_Timer.After(2, OnZoneChanged) else OnZoneChanged() end
end)

ns.commands.zone = function()
  local hits, zoneName = Radar.Scan()
  if #hits == 0 then
    ns.Print(L["Nothing specific for your group found in %s."]:format(zoneName or "?"))
    return
  end
  ns.Print(L["In %s (%d finds):"]:format(zoneName or "?", #hits))
  for i = 1, math.min(8, #hits) do
    local h = hits[i]
    local tag = h.rare and "[Rare] " or ""
    local rate = h.rate and (" (~" .. h.rate .. ")") or ""
    ns.Print(("  %s%s: %s (%d, %d)%s -> %s"):format(tag, h.label or "", h.npcName or "?", h.x or 0, h.y or 0, rate, h.who or ""))
  end
end

-- Expose ZoneRadar v2 public APIs on ComradeCraftAPI
G.ComradeCraftAPI = G.ComradeCraftAPI or {}
G.ComradeCraftAPI.GetZoneHighValuePatterns = Radar.GetHighValueDetours
G.ComradeCraftAPI.EmitZoneDetourWaypoint = Radar.EmitDetourWaypoint
G.ComradeCraftAPI.GetCampingRecipes = Radar.GetCampingRecipes
G.ComradeCraftAPI.GetQuestCraft = Radar.GetQuestCraft
G.ComradeCraftAPI.ShouldPrioritizeQuestCraft = Radar.ShouldPrioritizeQuestCraft
