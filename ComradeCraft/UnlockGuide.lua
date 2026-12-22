-- UnlockGuide: Complete 75 / 150 / 225 / 300 Profession Unlock & Specialization Map (323 I1).
-- Includes dungeon solo warnings (Annora in Uldaman L48-50 solo), Artisan quests (Clamlette Surprise
-- in Gadgetzan + exact mats, Triage in Theramore/Hammerfall, Nat Pagle in Dustwallow Marsh),
-- all primary/secondary trainers & specializations, cap-15 warning banner, 1-click nav.waypoint@1 /
-- intent.shop@1 actions, and LibComradeBus craft.unlock@1 export for Roadmap Pit-Stop.
-- Pure Lua 5.1, 100% enUS English, standalone-safe.
local _, ns = ...

local UG = {}
ns.UnlockGuide = UG

local G = type(_G) == "table" and _G or {}
local pairs, ipairs, type, pcall = pairs, ipairs, type, pcall
local tonumber, tostring = tonumber, tostring
local math_max, table_concat = math.max, table.concat

UG.WARN_MARGIN = 15

local function GetBus()
  if type(G.LibStub) == "table" and type(G.LibStub.GetLibrary) == "function" then
    local lib = G.LibStub:GetLibrary("LibComradeBus-1.0", true)
    if lib then return lib end
  end
  return type(G.LibComradeBus) == "table" and G.LibComradeBus or nil
end

local PROF_NAMES = {
  [129] = "First Aid",
  [164] = "Blacksmithing",
  [165] = "Leatherworking",
  [171] = "Alchemy",
  [182] = "Herbalism",
  [185] = "Cooking",
  [186] = "Mining",
  [197] = "Tailoring",
  [202] = "Engineering",
  [333] = "Enchanting",
  [356] = "Fishing",
  [393] = "Skinning",
}

local function ProfLabel(line)
  if ns.ProfName then return ns.ProfName(line, PROF_NAMES[line]) end
  return PROF_NAMES[line] or ("#" .. tostring(line))
end

local function PlayerFactionCode(factionOverride)
  local f = factionOverride or (G.UnitFactionGroup and G.UnitFactionGroup("player"))
  if f == "Alliance" or f == "A" then return "A" end
  if f == "Horde" or f == "H" then return "H" end
  return nil
end

local function FactionMatches(entryFac, fcode)
  if not fcode or not entryFac or entryFac == "AH" or entryFac == "N" then return true end
  return entryFac == fcode
end

-- Complete Classic / WoW Forever 1.60.1 unlock table keyed by [skillLine][currentCap] -> list of unlocks.
-- currentCap = 75 (unlocks Journeyman 150), 150 (unlocks Expert 225), 225 (unlocks Artisan 300).
UG.UNLOCKS = {
  [164] = { -- Blacksmithing
    [75] = {
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 4258, npcName = "Bengus Deepforge", zone = "Ironforge", uiMap = 1455, x = 51.0, y = 43.0, faction = "A", costCopper = 500,
        note = "Train Journeyman Blacksmithing at any capital Blacksmithing trainer." },
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 3355, npcName = "Saru Steelfury", zone = "Orgrimmar", uiMap = 1454, x = 82.0, y = 23.0, faction = "H", costCopper = 500,
        note = "Train Journeyman Blacksmithing at any capital Blacksmithing trainer." },
    },
    [150] = {
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 20, soloRecLvl = 20,
        kind = "trainer", npcID = 4258, npcName = "Bengus Deepforge", zone = "Ironforge", uiMap = 1455, x = 51.0, y = 43.0, faction = "A", costCopper = 5000,
        note = "Expert Blacksmithing trainer in The Great Forge, Ironforge." },
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 20, soloRecLvl = 20,
        kind = "trainer", npcID = 3355, npcName = "Saru Steelfury", zone = "Orgrimmar", uiMap = 1454, x = 82.0, y = 23.0, faction = "H", costCopper = 5000,
        note = "Expert Blacksmithing trainer in Valley of Honor, Orgrimmar." },
    },
    [225] = {
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 35, soloRecLvl = 35,
        kind = "trainer", npcID = 2836, npcName = "Brikk Keencraft", zone = "Stranglethorn Vale (Booty Bay)", uiMap = 1434, x = 29.0, y = 75.5, faction = "AH", costCopper = 50000,
        note = "Artisan Blacksmithing trainer in Booty Bay (neutral town, both factions)." },
    },
  },
  [165] = { -- Leatherworking
    [75] = {
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 4212, npcName = "Telonis", zone = "Darnassus", uiMap = 1457, x = 64.5, y = 21.6, faction = "A", costCopper = 500,
        note = "Train Journeyman Leatherworking in Darnassus or Stormwind." },
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 3007, npcName = "Una", zone = "Thunder Bluff", uiMap = 1456, x = 41.8, y = 42.6, faction = "H", costCopper = 500,
        note = "Train Journeyman Leatherworking in Thunder Bluff or Orgrimmar." },
    },
    [150] = {
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 20, soloRecLvl = 20,
        kind = "trainer", npcID = 4212, npcName = "Telonis", zone = "Darnassus", uiMap = 1457, x = 64.5, y = 21.6, faction = "A", costCopper = 5000,
        note = "Expert Leatherworking trainer in Craftsmen's Terrace, Darnassus." },
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 20, soloRecLvl = 20,
        kind = "trainer", npcID = 3007, npcName = "Una", zone = "Thunder Bluff", uiMap = 1456, x = 41.8, y = 42.6, faction = "H", costCopper = 5000,
        note = "Expert Leatherworking trainer in Middle Rise, Thunder Bluff." },
    },
    [225] = {
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 35, soloRecLvl = 35,
        kind = "trainer", npcID = 11097, npcName = "Drakk Stonehand", zone = "The Hinterlands (Aerie Peak)", uiMap = 1425, x = 13.4, y = 43.4, faction = "A", costCopper = 50000,
        note = "Artisan Leatherworking trainer at Aerie Peak, The Hinterlands." },
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 35, soloRecLvl = 35,
        kind = "trainer", npcID = 11098, npcName = "Hahrana Ironhide", zone = "Feralas (Camp Mojache)", uiMap = 1444, x = 74.4, y = 43.0, faction = "H", costCopper = 50000,
        note = "Artisan Leatherworking trainer at Camp Mojache, Feralas." },
    },
  },
  [171] = { -- Alchemy
    [75] = {
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 5499, npcName = "Lilyssia Nightbreeze", zone = "Stormwind", uiMap = 1453, x = 55.6, y = 85.8, faction = "A", costCopper = 500,
        note = "Train Journeyman Alchemy in Stormwind or Darnassus." },
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 4611, npcName = "Doctor Herbert Halsey", zone = "Undercity", uiMap = 1458, x = 47.6, y = 73.0, faction = "H", costCopper = 500,
        note = "Train Journeyman Alchemy in Undercity or Orgrimmar." },
    },
    [150] = {
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 20, soloRecLvl = 20,
        kind = "trainer", npcID = 4160, npcName = "Ainethil", zone = "Darnassus", uiMap = 1457, x = 55.0, y = 24.0, faction = "A", costCopper = 5000,
        note = "Expert Alchemy trainer in Craftsmen's Terrace, Darnassus." },
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 20, soloRecLvl = 20,
        kind = "trainer", npcID = 4611, npcName = "Doctor Herbert Halsey", zone = "Undercity", uiMap = 1458, x = 47.6, y = 73.0, faction = "H", costCopper = 5000,
        note = "Expert Alchemy trainer in The Apothecarium, Undercity." },
    },
    [225] = {
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 35, soloRecLvl = 35,
        kind = "trainer", npcID = 7948, npcName = "Kylanna Windwhisper", zone = "Feralas (Feathermoon Stronghold)", uiMap = 1444, x = 32.6, y = 43.8, faction = "A", costCopper = 50000,
        note = "Artisan Alchemy trainer at Feathermoon Stronghold, Feralas." },
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 35, soloRecLvl = 35,
        kind = "trainer", npcID = 1386, npcName = "Rogvar", zone = "Swamp of Sorrows (Stonard)", uiMap = 1435, x = 48.4, y = 55.6, faction = "H", costCopper = 50000,
        note = "Artisan Alchemy trainer in Stonard, Swamp of Sorrows." },
    },
  },
  [197] = { -- Tailoring
    [75] = {
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 1346, npcName = "Georgio Bolero", zone = "Stormwind", uiMap = 1453, x = 43.2, y = 73.6, faction = "A", costCopper = 500,
        note = "Train Journeyman Tailoring in Stormwind or Ironforge." },
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 4576, npcName = "Josef Gregorian", zone = "Undercity", uiMap = 1458, x = 70.6, y = 30.6, faction = "H", costCopper = 500,
        note = "Train Journeyman Tailoring in Undercity or Orgrimmar." },
    },
    [150] = {
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 20, soloRecLvl = 20,
        kind = "trainer", npcID = 1346, npcName = "Georgio Bolero", zone = "Stormwind", uiMap = 1453, x = 43.2, y = 73.6, faction = "A", costCopper = 5000,
        note = "Expert Tailoring trainer in Mage Quarter, Stormwind." },
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 20, soloRecLvl = 20,
        kind = "trainer", npcID = 4576, npcName = "Josef Gregorian", zone = "Undercity", uiMap = 1458, x = 70.6, y = 30.6, faction = "H", costCopper = 5000,
        note = "Expert Tailoring trainer in Magic Quarter, Undercity." },
    },
    [225] = {
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 35, soloRecLvl = 35,
        kind = "trainer", npcID = 11052, npcName = "Timothy Worthington", zone = "Dustwallow Marsh (Theramore)", uiMap = 1445, x = 66.2, y = 51.6, faction = "A", costCopper = 50000,
        note = "Artisan Tailoring trainer inside Theramore tower, Dustwallow Marsh." },
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 35, soloRecLvl = 35,
        kind = "trainer", npcID = 2399, npcName = "Daryl Stack", zone = "Hillsbrad Foothills (Tarren Mill)", uiMap = 1424, x = 63.6, y = 20.8, faction = "H", costCopper = 50000,
        note = "Artisan Tailoring trainer in Tarren Mill, Hillsbrad Foothills." },
    },
  },
  [202] = { -- Engineering
    [75] = {
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 5174, npcName = "Springspindle Fizzlegear", zone = "Ironforge", uiMap = 1455, x = 68.4, y = 44.0, faction = "A", costCopper = 500,
        note = "Train Journeyman Engineering in Tinker Town, Ironforge." },
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 11017, npcName = "Roxxik", zone = "Orgrimmar", uiMap = 1454, x = 76.0, y = 25.0, faction = "H", costCopper = 500,
        note = "Train Journeyman Engineering in Valley of Honor, Orgrimmar." },
    },
    [150] = {
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 20, soloRecLvl = 20,
        kind = "trainer", npcID = 5174, npcName = "Springspindle Fizzlegear", zone = "Ironforge", uiMap = 1455, x = 68.4, y = 44.0, faction = "A", costCopper = 5000,
        note = "Expert Engineering trainer in Tinker Town, Ironforge." },
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 20, soloRecLvl = 20,
        kind = "trainer", npcID = 11017, npcName = "Roxxik", zone = "Orgrimmar", uiMap = 1454, x = 76.0, y = 25.0, faction = "H", costCopper = 5000,
        note = "Expert Engineering trainer in Valley of Honor, Orgrimmar." },
    },
    [225] = {
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 35, soloRecLvl = 35,
        kind = "trainer", npcID = 8736, npcName = "Buzzek Bracketswing", zone = "Tanaris (Gadgetzan)", uiMap = 1446, x = 52.2, y = 27.6, faction = "AH", costCopper = 50000,
        note = "Artisan Engineering trainer in Gadgetzan, Tanaris (neutral town)." },
    },
  },
  [333] = { -- Enchanting
    [75] = {
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 1317, npcName = "Lucan Cordell", zone = "Stormwind", uiMap = 1453, x = 43.0, y = 64.4, faction = "A", costCopper = 500,
        note = "Train Journeyman Enchanting in Stormwind or Ironforge." },
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 3345, npcName = "Godan", zone = "Orgrimmar", uiMap = 1454, x = 53.8, y = 38.4, faction = "H", costCopper = 500,
        note = "Train Journeyman Enchanting in Orgrimmar or Undercity." },
    },
    [150] = {
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 20, soloRecLvl = 20,
        kind = "trainer", npcID = 11072, npcName = "Kitta Firewind", zone = "Elwynn Forest (Tower of Azora)", uiMap = 1429, x = 64.9, y = 70.6, faction = "A", costCopper = 5000,
        note = "Expert Enchanting trainer at Tower of Azora, Elwynn Forest." },
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 20, soloRecLvl = 20,
        kind = "trainer", npcID = 11074, npcName = "Hgarth", zone = "Stonetalon Mountains (Sun Rock Retreat)", uiMap = 1442, x = 49.2, y = 57.2, faction = "H", costCopper = 5000,
        note = "Expert Enchanting trainer at Sun Rock Retreat, Stonetalon Mountains." },
    },
    [225] = {
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 35, soloRecLvl = 48,
        kind = "dungeon_trainer", npcID = 11073, npcName = "Annora", zone = "Uldaman (Badlands)", uiMap = 1418, x = 42.8, y = 13.4, faction = "AH", costCopper = 50000,
        dungeonNote = "Inside Uldaman instance: guarded by L40-42+ elite scorpids and troggs. Clear with a dungeon group or wait until L48-50 to solo safely.",
        note = "Annora spawns inside Uldaman after clearing the scorpid chamber (bring extra dust/essences to train 225-250 recipes in one trip)." },
    },
  },
  [185] = { -- Cooking
    [75] = {
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 1, soloRecLvl = 1,
        kind = "trainer", npcID = 5482, npcName = "Stephen Ryback", zone = "Stormwind", uiMap = 1453, x = 75.8, y = 37.0, faction = "A", costCopper = 500,
        note = "Train Journeyman Cooking at any capital Cooking trainer." },
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 1, soloRecLvl = 1,
        kind = "trainer", npcID = 3399, npcName = "Zamja", zone = "Orgrimmar", uiMap = 1454, x = 57.6, y = 53.6, faction = "H", costCopper = 500,
        note = "Train Journeyman Cooking at any capital Cooking trainer." },
    },
    [150] = {
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 1, soloRecLvl = 1,
        kind = "book", npcID = 3955, npcName = "Shandrina", zone = "Ashenvale (Silverwind Refuge)", uiMap = 1440, x = 49.5, y = 67.1, faction = "A", costCopper = 10000,
        requiredItems = { { id = 16072, qty = 1, name = "Expert Cookbook" } },
        note = "Buy Expert Cookbook (1g) from Shandrina in Ashenvale or on the AH." },
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 1, soloRecLvl = 1,
        kind = "book", npcID = 12033, npcName = "Wulan", zone = "Desolace (Shadowprey Village)", uiMap = 1443, x = 26.2, y = 69.7, faction = "H", costCopper = 10000,
        requiredItems = { { id = 16072, qty = 1, name = "Expert Cookbook" } },
        note = "Buy Expert Cookbook (1g) from Wulan in Desolace or on the AH." },
    },
    [225] = {
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 225, minCharLvl = 35, soloRecLvl = 35,
        kind = "quest", npcID = 8125, npcName = "Dirge Quikcleave", questID = 6610, questName = "Clamlette Surprise",
        zone = "Tanaris (Gadgetzan)", uiMap = 1446, x = 52.6, y = 28.0, faction = "AH", costCopper = 0,
        requiredItems = {
          { id = 12207, qty = 12, name = "Giant Egg" },
          { id = 7974, qty = 10, name = "Zesty Clam Meat" },
          { id = 8932, qty = 20, name = "Alterac Swiss" },
        },
        note = "Complete quest Clamlette Surprise in Gadgetzan (L35+, skill 225). Pre-buy 12 Giant Egg, 10 Zesty Clam Meat, and 20 Alterac Swiss before flying to Tanaris." },
    },
  },
  [129] = { -- First Aid
    [75] = {
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 1, soloRecLvl = 1,
        kind = "trainer", npcID = 2327, npcName = "Shaina Fuller", zone = "Stormwind", uiMap = 1453, x = 43.0, y = 26.2, faction = "A", costCopper = 500,
        note = "Train Journeyman First Aid in any capital city." },
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 1, soloRecLvl = 1,
        kind = "trainer", npcID = 3373, npcName = "Arnok", zone = "Orgrimmar", uiMap = 1454, x = 34.2, y = 84.4, faction = "H", costCopper = 500,
        note = "Train Journeyman First Aid in any capital city." },
    },
    [150] = {
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 1, soloRecLvl = 1,
        kind = "book", npcID = 2805, npcName = "Deneb Walker", zone = "Arathi Highlands (Stromgarde Keep)", uiMap = 1417, x = 27.0, y = 58.8, faction = "A", costCopper = 10000,
        requiredItems = { { id = 16084, qty = 1, name = "Expert First Aid - Under Wraps" } },
        note = "Buy Expert First Aid - Under Wraps (1g) from Deneb Walker in Arathi Highlands or on the AH." },
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 1, soloRecLvl = 1,
        kind = "book", npcID = 13529, npcName = "Balai Lok'Wein", zone = "Dustwallow Marsh (Brackenwall Village)", uiMap = 1445, x = 36.5, y = 30.4, faction = "H", costCopper = 10000,
        requiredItems = { { id = 16084, qty = 1, name = "Expert First Aid - Under Wraps" } },
        note = "Buy Expert First Aid - Under Wraps (1g) from Balai Lok'Wein in Dustwallow Marsh or on the AH." },
    },
    [225] = {
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 225, minCharLvl = 35, soloRecLvl = 35,
        kind = "quest", npcID = 12340, npcName = "Doctor Gustaf VanHowzen", questID = 6624, questName = "Triage",
        zone = "Dustwallow Marsh (Theramore)", uiMap = 1445, x = 67.8, y = 49.0, faction = "A", costCopper = 0,
        note = "Complete quest Triage inside Theramore Keep (L35+, skill 225): save 15 injured soldiers before 6 die (prioritize Critically Injured)." },
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 225, minCharLvl = 35, soloRecLvl = 35,
        kind = "quest", npcID = 12920, npcName = "Doctor Gregory Victor", questID = 6622, questName = "Triage",
        zone = "Arathi Highlands (Hammerfall)", uiMap = 1417, x = 73.4, y = 36.8, faction = "H", costCopper = 0,
        note = "Complete quest Triage in Hammerfall (L35+, skill 225): save 15 injured soldiers before 6 die (prioritize Critically Injured)." },
    },
  },
  [356] = { -- Fishing
    [75] = {
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 1, soloRecLvl = 1,
        kind = "trainer", npcID = 5493, npcName = "Arnold Leland", zone = "Stormwind", uiMap = 1453, x = 45.6, y = 58.6, faction = "A", costCopper = 500,
        note = "Train Journeyman Fishing in any capital city." },
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 1, soloRecLvl = 1,
        kind = "trainer", npcID = 3332, npcName = "Lumak", zone = "Orgrimmar", uiMap = 1454, x = 69.8, y = 29.6, faction = "H", costCopper = 500,
        note = "Train Journeyman Fishing in any capital city." },
    },
    [150] = {
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 20, soloRecLvl = 20,
        kind = "book", npcID = 2626, npcName = "Old Man Heming", zone = "Stranglethorn Vale (Booty Bay)", uiMap = 1434, x = 27.4, y = 77.0, faction = "AH", costCopper = 10000,
        requiredItems = { { id = 16083, qty = 1, name = "Expert Fishing - The Bass and You" } },
        note = "Buy Expert Fishing - The Bass and You (1g) from Old Man Heming in Booty Bay or on the AH." },
    },
    [225] = {
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 225, minCharLvl = 35, soloRecLvl = 35,
        kind = "quest", npcID = 12919, npcName = "Nat Pagle", questID = 6607, questName = "Nat Pagle, Angler Extreme",
        zone = "Dustwallow Marsh (Nat's Landing)", uiMap = 1445, x = 58.6, y = 60.2, faction = "AH", costCopper = 0,
        requiredItems = {
          { id = 16967, qty = 1, name = "Feralas Ahi" },
          { id = 16968, qty = 1, name = "Sar'theris Striker" },
          { id = 16969, qty = 1, name = "Savage Coast Blue Sailfin" },
          { id = 16970, qty = 1, name = "Misty Reed Mahi Mahi" },
        },
        note = "Accept Nat Pagle, Angler Extreme in Dustwallow Marsh (L35+, skill 225) and fish 4 zone fish in Feralas, Desolace, STV, and Swamp of Sorrows." },
    },
  },
  [182] = { -- Herbalism
    [75] = {
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 1, soloRecLvl = 1,
        kind = "trainer", npcID = 4204, npcName = "Firodren Mooncaller", zone = "Darnassus", uiMap = 1457, x = 48.0, y = 68.4, faction = "A", costCopper = 500,
        note = "Train Journeyman Herbalism at any capital trainer." },
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 1, soloRecLvl = 1,
        kind = "trainer", npcID = 4614, npcName = "Martha Alliestar", zone = "Undercity", uiMap = 1458, x = 54.2, y = 49.6, faction = "H", costCopper = 500,
        note = "Train Journeyman Herbalism at any capital trainer." },
    },
    [150] = {
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 4204, npcName = "Firodren Mooncaller", zone = "Darnassus", uiMap = 1457, x = 48.0, y = 68.4, faction = "A", costCopper = 5000,
        note = "Train Expert Herbalism in Darnassus or Stormwind." },
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 4614, npcName = "Martha Alliestar", zone = "Undercity", uiMap = 1458, x = 54.2, y = 49.6, faction = "H", costCopper = 5000,
        note = "Train Expert Herbalism in Undercity or Thunder Bluff." },
    },
    [225] = {
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 25, soloRecLvl = 25,
        kind = "trainer", npcID = 4204, npcName = "Firodren Mooncaller", zone = "Darnassus", uiMap = 1457, x = 48.0, y = 68.4, faction = "A", costCopper = 50000,
        note = "Train Artisan Herbalism in Darnassus." },
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 25, soloRecLvl = 25,
        kind = "trainer", npcID = 4614, npcName = "Martha Alliestar", zone = "Undercity", uiMap = 1458, x = 54.2, y = 49.6, faction = "H", costCopper = 50000,
        note = "Train Artisan Herbalism in Undercity." },
    },
  },
  [186] = { -- Mining
    [75] = {
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 1, soloRecLvl = 1,
        kind = "trainer", npcID = 4254, npcName = "Geofram Bouldertoe", zone = "Ironforge", uiMap = 1455, x = 50.4, y = 26.0, faction = "A", costCopper = 500,
        note = "Train Journeyman Mining in Ironforge or Stormwind." },
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 1, soloRecLvl = 1,
        kind = "trainer", npcID = 3357, npcName = "Makaru", zone = "Orgrimmar", uiMap = 1454, x = 73.0, y = 26.6, faction = "H", costCopper = 500,
        note = "Train Journeyman Mining in Orgrimmar or Thunder Bluff." },
    },
    [150] = {
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 4254, npcName = "Geofram Bouldertoe", zone = "Ironforge", uiMap = 1455, x = 50.4, y = 26.0, faction = "A", costCopper = 5000,
        note = "Train Expert Mining in Ironforge." },
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 3357, npcName = "Makaru", zone = "Orgrimmar", uiMap = 1454, x = 73.0, y = 26.6, faction = "H", costCopper = 5000,
        note = "Train Expert Mining in Orgrimmar." },
    },
    [225] = {
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 25, soloRecLvl = 25,
        kind = "trainer", npcID = 4254, npcName = "Geofram Bouldertoe", zone = "Ironforge", uiMap = 1455, x = 50.4, y = 26.0, faction = "A", costCopper = 50000,
        note = "Train Artisan Mining in Ironforge (or Pikkle in Gadgetzan)." },
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 25, soloRecLvl = 25,
        kind = "trainer", npcID = 3357, npcName = "Makaru", zone = "Orgrimmar", uiMap = 1454, x = 73.0, y = 26.6, faction = "H", costCopper = 50000,
        note = "Train Artisan Mining in Orgrimmar (or Pikkle in Gadgetzan)." },
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 25, soloRecLvl = 25,
        kind = "trainer", npcID = 8128, npcName = "Pikkle", zone = "Tanaris (Gadgetzan)", uiMap = 1446, x = 51.0, y = 28.0, faction = "AH", costCopper = 50000,
        note = "Neutral Artisan Mining trainer in Gadgetzan." },
    },
  },
  [393] = { -- Skinning
    [75] = {
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 1, soloRecLvl = 1,
        kind = "trainer", npcID = 6291, npcName = "Balthus Stoneflayer", zone = "Ironforge", uiMap = 1455, x = 40.0, y = 32.6, faction = "A", costCopper = 500,
        note = "Train Journeyman Skinning in Ironforge or Stormwind." },
      { cap = 75, nextCap = 150, rankName = "Journeyman", minSkill = 50, minCharLvl = 1, soloRecLvl = 1,
        kind = "trainer", npcID = 7088, npcName = "Thuwd", zone = "Orgrimmar", uiMap = 1454, x = 63.2, y = 45.2, faction = "H", costCopper = 500,
        note = "Train Journeyman Skinning in Orgrimmar or Thunder Bluff." },
    },
    [150] = {
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 6292, npcName = "Eladriel", zone = "Darnassus", uiMap = 1457, x = 64.2, y = 21.0, faction = "A", costCopper = 5000,
        note = "Train Expert Skinning in Darnassus or Ironforge." },
      { cap = 150, nextCap = 225, rankName = "Expert", minSkill = 125, minCharLvl = 10, soloRecLvl = 10,
        kind = "trainer", npcID = 7088, npcName = "Thuwd", zone = "Orgrimmar", uiMap = 1454, x = 63.2, y = 45.2, faction = "H", costCopper = 5000,
        note = "Train Expert Skinning in Orgrimmar." },
    },
    [225] = {
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 25, soloRecLvl = 25,
        kind = "trainer", npcID = 6291, npcName = "Balthus Stoneflayer", zone = "Ironforge", uiMap = 1455, x = 40.0, y = 32.6, faction = "A", costCopper = 50000,
        note = "Train Artisan Skinning in Ironforge." },
      { cap = 225, nextCap = 300, rankName = "Artisan", minSkill = 200, minCharLvl = 25, soloRecLvl = 25,
        kind = "trainer", npcID = 7088, npcName = "Thuwd", zone = "Orgrimmar", uiMap = 1454, x = 63.2, y = 45.2, faction = "H", costCopper = 50000,
        note = "Train Artisan Skinning in Orgrimmar." },
    },
  },
}

-- Profession Specializations (Blacksmithing, Leatherworking, Engineering)
UG.SPECIALIZATIONS = {
  [164] = {
    { id = "armorsmith", name = "Armorsmith", minSkill = 200, minCharLvl = 40, faction = "A",
      npcID = 5164, npcName = "Grumnus Steelshaper", questID = 5283, questName = "The Art of the Armorsmith",
      zone = "Ironforge", uiMap = 1455, x = 50.2, y = 42.8,
      note = "Requires crafting Ornate Mithril pieces via Galvan in Stranglethorn Vale." },
    { id = "armorsmith", name = "Armorsmith", minSkill = 200, minCharLvl = 40, faction = "H",
      npcID = 11177, npcName = "Okothos Ironrager", questID = 5301, questName = "The Art of the Armorsmith",
      zone = "Orgrimmar", uiMap = 1454, x = 79.8, y = 23.8,
      note = "Requires crafting Ornate Mithril pieces via Galvan in Stranglethorn Vale." },
    { id = "weaponsmith", name = "Weaponsmith", minSkill = 200, minCharLvl = 40, faction = "A",
      npcID = 11146, npcName = "Ironus Coldsteel", questID = 5284, questName = "The Way of the Weaponsmith",
      zone = "Ironforge", uiMap = 1455, x = 50.5, y = 43.3,
      note = "Unlocks Master Axesmith / Hammersmith / Swordsmith questlines at L50." },
    { id = "weaponsmith", name = "Weaponsmith", minSkill = 200, minCharLvl = 40, faction = "H",
      npcID = 11178, npcName = "Borgosh Corebender", questID = 5302, questName = "The Way of the Weaponsmith",
      zone = "Orgrimmar", uiMap = 1454, x = 79.6, y = 23.6,
      note = "Unlocks Master Axesmith / Hammersmith / Swordsmith questlines at L50." },
  },
  [165] = {
    { id = "elemental", name = "Elemental Leatherworking", minSkill = 225, minCharLvl = 40, faction = "A",
      npcID = 7868, npcName = "Sarah Tanner", questID = 5144, questName = "Elemental Leatherworking",
      zone = "Searing Gorge", uiMap = 1427, x = 63.6, y = 75.6,
      note = "Best for Rogue / Feral Druid melee leather crafts." },
    { id = "elemental", name = "Elemental Leatherworking", minSkill = 225, minCharLvl = 40, faction = "H",
      npcID = 7869, npcName = "Brumn Winterhoof", questID = 5146, questName = "Elemental Leatherworking",
      zone = "Arathi Highlands", uiMap = 1417, x = 28.2, y = 45.0,
      note = "Best for Rogue / Feral Druid melee leather crafts." },
    { id = "dragonscale", name = "Dragonscale Leatherworking", minSkill = 225, minCharLvl = 40, faction = "A",
      npcID = 7866, npcName = "Peter Galen", questID = 5141, questName = "Dragonscale Leatherworking",
      zone = "Azshara", uiMap = 1447, x = 37.6, y = 65.4,
      note = "Best for Hunter / Shaman mail crafts." },
    { id = "dragonscale", name = "Dragonscale Leatherworking", minSkill = 225, minCharLvl = 40, faction = "H",
      npcID = 7867, npcName = "Thorkaf Dragoneye", questID = 5145, questName = "Dragonscale Leatherworking",
      zone = "Badlands", uiMap = 1418, x = 62.6, y = 57.6,
      note = "Best for Hunter / Shaman mail crafts." },
    { id = "tribal", name = "Tribal Leatherworking", minSkill = 225, minCharLvl = 40, faction = "A",
      npcID = 7870, npcName = "Caryssia Moonhunter", questID = 5143, questName = "Tribal Leatherworking",
      zone = "Feralas", uiMap = 1444, x = 89.4, y = 46.5,
      note = "Best for Devilsaur Gauntlets / Leggings & Hide of the Wild." },
    { id = "tribal", name = "Tribal Leatherworking", minSkill = 225, minCharLvl = 40, faction = "H",
      npcID = 7871, npcName = "Se'Jib", questID = 5148, questName = "Tribal Leatherworking",
      zone = "Stranglethorn Vale", uiMap = 1434, x = 36.6, y = 34.2,
      note = "Best for Devilsaur Gauntlets / Leggings & Hide of the Wild." },
  },
  [202] = {
    { id = "gnomish", name = "Gnomish Engineering", minSkill = 200, minCharLvl = 30, faction = "A",
      npcID = 7944, npcName = "Tinkmaster Overspark", questID = 3630, questName = "Gnome Engineering",
      zone = "Ironforge", uiMap = 1455, x = 69.8, y = 50.2,
      note = "Unlocks Battle Chicken, Death Ray, Shrink Ray, and Gadgetzan Transporter." },
    { id = "gnomish", name = "Gnomish Engineering", minSkill = 200, minCharLvl = 30, faction = "H",
      npcID = 7406, npcName = "Oglethorpe Obnoticus", questID = 3526, questName = "Gnome Engineering",
      zone = "Stranglethorn Vale (Booty Bay)", uiMap = 1434, x = 28.2, y = 76.4,
      note = "Unlocks Battle Chicken, Death Ray, Shrink Ray, and Gadgetzan Transporter." },
    { id = "goblin", name = "Goblin Engineering", minSkill = 200, minCharLvl = 30, faction = "AH",
      npcID = 8126, npcName = "Nixx Sprocketspring", questID = 3639, questName = "Goblin Engineering",
      zone = "Tanaris (Gadgetzan)", uiMap = 1446, x = 52.4, y = 27.2,
      note = "Unlocks Goblin Sapper Charge, Rocket Boots, and Everlook Transporter." },
  },
}

local function OwnedCount(itemID, charData)
  local c = charData
  if not c then
    local key = ns.CharKey and ns.CharKey()
    c = key and G.ComradeCraftDB and G.ComradeCraftDB.chars and G.ComradeCraftDB.chars[key] or nil
  end
  if not c then return 0 end
  return (c.bags and c.bags[itemID] or 0) + (c.bank and c.bank[itemID] or 0) + (c.mail and c.mail[itemID] or 0)
end

-- Returns all unlock records for `skillLine` matching faction (or all factions if faction == "ALL").
function UG.GetUnlocksForLine(skillLine, faction)
  local byCap = UG.UNLOCKS[skillLine]
  if not byCap then return {} end
  local fcode = (faction == "ALL") and nil or PlayerFactionCode(faction)
  local out = {}
  for _, cap in ipairs({ 75, 150, 225 }) do
    for _, entry in ipairs(byCap[cap] or {}) do
      if FactionMatches(entry.faction, fcode) then
        out[#out + 1] = entry
      end
    end
  end
  return out
end

function UG.GetSpecializations(skillLine, faction)
  local list = UG.SPECIALIZATIONS[skillLine]
  if not list then return {} end
  local fcode = (faction == "ALL") and nil or PlayerFactionCode(faction)
  local out = {}
  for _, s in ipairs(list) do
    if FactionMatches(s.faction, fcode) then out[#out + 1] = s end
  end
  return out
end

-- Returns the next unlock entry for `skillLine` given current `cap` (75, 150, 225) and optional
-- `rank`, `playerLevel`, `faction`, `charData`. Annotates missing required items & level readiness.
function UG.GetNextUnlock(skillLine, rank, cap, playerLevel, faction, charData)
  if not skillLine then return nil end
  local c = charData
  if not c and ns.CharKey and G.ComradeCraftDB and G.ComradeCraftDB.chars then
    c = G.ComradeCraftDB.chars[ns.CharKey()]
  end
  if (not rank or not cap) and c and c.professions then
    for _, p in pairs(c.professions) do
      if p.skillLine == skillLine then
        rank = rank or p.rank or 0
        cap = cap or p.max or 75
        break
      end
    end
  end
  cap = tonumber(cap) or 75
  rank = tonumber(rank) or 0
  if cap >= 300 then return nil end
  local byCap = UG.UNLOCKS[skillLine]
  local cands = byCap and byCap[cap]
  if not cands then return nil end
  local fcode = PlayerFactionCode(faction)
  local pick = nil
  for _, e in ipairs(cands) do
    if FactionMatches(e.faction, fcode) then
      pick = e
      break
    end
  end
  if not pick then pick = cands[1] end
  if not pick then return nil end

  local plvl = tonumber(playerLevel) or (c and tonumber(c.level)) or (G.UnitLevel and tonumber(G.UnitLevel("player"))) or 60
  local missing = {}
  local allMatsReady = true
  for _, req in ipairs(pick.requiredItems or {}) do
    local have = OwnedCount(req.id, c)
    local need = math_max(0, (req.qty or 1) - have)
    if need > 0 then
      allMatsReady = false
      missing[#missing + 1] = { id = req.id, qty = need, total = req.qty, have = have, name = req.name }
    end
  end

  local res = {}
  for k, v in pairs(pick) do res[k] = v end
  res.skillLine = skillLine
  res.profName = ProfLabel(skillLine)
  res.currentRank = rank
  res.currentCap = cap
  res.playerLevel = plvl
  res.pointsToCap = math_max(0, cap - rank)
  res.meetsLevel = plvl >= (pick.minCharLvl or 1)
  res.meetsSoloRec = plvl >= (pick.soloRecLvl or pick.minCharLvl or 1)
  res.meetsSkill = rank >= (pick.minSkill or 1)
  res.allMatsReady = allMatsReady
  res.missingItems = missing
  return res
end

-- Cap - 15 warning banner helper (323 I1).
-- Triggered when `target > cap` OR `rank >= cap - margin` (default margin = 15).
-- Returns nil if no warning needed, or { show=true, severity="red"|"amber"|"info", headline, detail, unlock }.
function UG.GetWarningBanner(skillLine, opts)
  opts = type(opts) == "table" and opts or {}
  local unlock = UG.GetNextUnlock(skillLine, opts.rank, opts.cap, opts.playerLevel, opts.faction, opts.char)
  if not unlock then return nil end
  local margin = tonumber(opts.margin) or UG.WARN_MARGIN
  local target = tonumber(opts.target) or unlock.currentCap
  local approaching = unlock.currentRank >= (unlock.currentCap - margin)
  local exceedsCap = target > unlock.currentCap
  if not (approaching or exceedsCap) then return nil end

  local severity = "info"
  local warnings = {}
  if not unlock.meetsLevel then
    severity = "red"
    warnings[#warnings + 1] = ("Requires level %d (you are L%d)"):format(unlock.minCharLvl, unlock.playerLevel)
  elseif unlock.kind == "dungeon_trainer" and not unlock.meetsSoloRec then
    severity = "red"
    warnings[#warnings + 1] = ("Dungeon trainer: L%d+ recommended to solo (group needed at L%d)"):format(unlock.soloRecLvl, unlock.playerLevel)
  elseif approaching then
    severity = "amber"
  end

  if #unlock.missingItems > 0 then
    if severity == "info" then severity = "amber" end
    local parts = {}
    for _, m in ipairs(unlock.missingItems) do
      parts[#parts + 1] = ("%dx %s"):format(m.qty, m.name or ("item:" .. tostring(m.id)))
    end
    warnings[#warnings + 1] = "Missing mats: " .. table_concat(parts, ", ")
  end

  local headline = ("%s %d/%d -> %s (%d): %s in %s"):format(
    unlock.profName, unlock.currentRank, unlock.currentCap,
    unlock.rankName, unlock.nextCap, unlock.npcName, unlock.zone
  )
  local detail = (#warnings > 0 and table_concat(warnings, " | ") or unlock.note or "")
  if unlock.dungeonNote then
    detail = (detail ~= "" and (detail .. " | ") or "") .. unlock.dungeonNote
  end
  return {
    show = true,
    severity = severity,
    headline = headline,
    detail = detail,
    unlock = unlock,
  }
end

-- Returns all upcoming profession unlocks for Pit-Stop (consumed by Roadmap via LibComradeBus craft.unlock@1).
function UG.GetUpcomingPitStopUnlocks(charData, opts)
  opts = type(opts) == "table" and opts or {}
  local margin = tonumber(opts.margin) or 25
  local c = charData
  if not c and ns.CharKey and G.ComradeCraftDB and G.ComradeCraftDB.chars then
    c = G.ComradeCraftDB.chars[ns.CharKey()]
  end
  if not (c and c.professions) then return {} end
  local out = {}
  for _, p in pairs(c.professions) do
    if p.skillLine and (p.max or 0) < 300 then
      local target = (ns.TargetFor and ns.TargetFor(c, p)) or p.max or 75
      local banner = UG.GetWarningBanner(p.skillLine, {
        rank = p.rank,
        cap = p.max,
        target = target,
        playerLevel = opts.playerLevel or c.level,
        faction = opts.faction,
        margin = margin,
        char = c,
      })
      if banner then
        local mats = {} -- what is still missing for the unlock, as other addons read it
        for _, m in ipairs(banner.unlock.missingItems or {}) do
          mats[#mats + 1] = { itemID = m.id, name = m.name, qty = m.qty,
            fallbackAH = ns.BuyCost and ns.BuyCost(m.id, 1) or nil }
        end
        out[#out + 1] = {
          skillLine = p.skillLine,
          profName = banner.unlock.profName,
          profession = banner.unlock.profName,
          mats = mats,
          severity = banner.severity,
          headline = banner.headline,
          detail = banner.detail,
          npcID = banner.unlock.npcID,
          npcName = banner.unlock.npcName,
          questID = banner.unlock.questID,
          questName = banner.unlock.questName,
          zone = banner.unlock.zone,
          uiMap = banner.unlock.uiMap,
          x = banner.unlock.x,
          y = banner.unlock.y,
          minCharLvl = banner.unlock.minCharLvl,
          soloRecLvl = banner.unlock.soloRecLvl,
          costCopper = banner.unlock.costCopper or 0,
          requiredItems = banner.unlock.requiredItems or {},
          missingItems = banner.unlock.missingItems or {},
          dungeonNote = banner.unlock.dungeonNote,
        }
      end
    end
  end
  return out
end

-- 1-click Waypoint to unlock trainer/quest giver via LibComradeBus nav.waypoint@1 (fallback ns.SetWaypoint).
function UG.WaypointUnlock(unlock)
  if type(unlock) ~= "table" or not unlock.uiMap then return false, "no_location" end
  local title = ("%s (%s %d)"):format(unlock.npcName or "Trainer", unlock.profName or "Profession", unlock.nextCap or 300)
  local bus = GetBus()
  if bus and bus.HasProvider("nav.waypoint@1") then
    local ok = bus.Query("nav.waypoint@1", "set", unlock.uiMap, unlock.x, unlock.y, title, unlock.zone)
    if ok then return true, "bus_waypoint" end
  end
  if ns.SetWaypoint then
    local ok, via = ns.SetWaypoint(unlock.uiMap, unlock.x, unlock.y, title)
    if ok then return true, via or "waypoint" end
  end
  return false, "no_nav_provider"
end

-- 1-click Shopping List export for missing unlock quest/book items via LibComradeBus intent.shop@1.
function UG.PushUnlockMats(unlock)
  if type(unlock) ~= "table" then return false, "invalid_unlock" end
  local list = unlock.missingItems
  if not (type(list) == "table" and #list > 0) then
    list = unlock.requiredItems
  end
  if not (type(list) == "table" and #list > 0) then return false, "no_mats_required" end
  local items = {}
  for _, m in ipairs(list) do
    items[#items + 1] = {
      itemID = m.id,
      name = m.name or (ns.ItemName and ns.ItemName(m.id)) or ("item:" .. tostring(m.id)),
      qty = m.qty or 1,
      isExact = true,
    }
  end
  local bus = GetBus()
  if bus and bus.HasProvider("intent.shop@1") then
    local ok, res = bus.Query("intent.shop@1", "pushPreset", "pitstop", items)
    if ok then return true, "bus_shop:" .. tostring(res or "ok") end
  end
  return false, "no_shop_provider"
end

-- =========================================================================
-- Human-Capital Milestone Planner (v10.0.0 WP5)
-- Strictly resolves requiredSkill from LibProfessionDB-1.0 (difficulty[1] /
-- requiredSkill) - NEVER confusing Recipes.lua r[2] (yellowSkill) for reqSkill!
-- Checks ComradeCraftDB.chars[ck].known + cooldowns FIRST and excludes any
-- already-known spell from locked unlock targets.
-- =========================================================================
local math_min, math_floor, math_ceil, table_sort = math.min, math.floor, math.ceil, table.sort

local CANONICAL_MILESTONE_SPELLS = {
  [18560] = { profId = 197, reqSkill = 230, yellowSkill = 270, greySkill = 300, outItem = 14342, outQty = 1, scrollItem = 14526, cdSec = 342000, reagents = { [14256] = 2 }, name = "Mooncloth" },
  [17187] = { profId = 171, reqSkill = 275, yellowSkill = 278, greySkill = 290, outItem = 12360, outQty = 1, scrollItem = 12958, cdSec = 169200, reagents = { [12359] = 1, [12363] = 1 }, name = "Transmute: Arcanite" },
  [19566] = { profId = 165, reqSkill = 250, yellowSkill = 250, greySkill = 300, outItem = 15407, outQty = 2, cdSec = 255600, reagents = { [8150] = 1, [8171] = 1 }, name = "Salt Shaker" },
  [17561] = { profId = 171, reqSkill = 275, yellowSkill = 275, greySkill = 295, outItem = 7082, outQty = 1, scrollItem = 13484, cdSec = 82800, reagents = { [7079] = 1 }, name = "Transmute: Water to Air" },
  [17566] = { profId = 171, reqSkill = 275, yellowSkill = 275, greySkill = 295, outItem = 7079, outQty = 1, scrollItem = 13485, cdSec = 82800, reagents = { [12808] = 1 }, name = "Transmute: Undeath to Water" },
  [18405] = { profId = 197, reqSkill = 215, yellowSkill = 230, greySkill = 260, outItem = 14046, outQty = 1, scrollItem = 14468, reagents = { [14048] = 5, [8170] = 2, [14341] = 1 }, dailyUnits = 3, name = "Runecloth Bag" },
  [18445] = { profId = 197, reqSkill = 255, yellowSkill = 275, greySkill = 300, outItem = 14155, outQty = 1, dailyUnits = 1, name = "Mooncloth Vest" },
  [13941] = { profId = 333, reqSkill = 250, yellowSkill = 270, greySkill = 290, outItem = 16204, outQty = 1, reagents = { [11176] = 4, [11175] = 2 }, dailyUnits = 2, name = "Artisan Enchanting 250 (DE / Mid-Tier)" },
  [20034] = { profId = 333, reqSkill = 300, yellowSkill = 300, greySkill = 315, outItem = 16203, outQty = 1, reagents = { [14344] = 4, [12803] = 2 }, dailyUnits = 2, name = "Enchant Weapon - Crusader" },
  [19790] = { profId = 202, reqSkill = 300, yellowSkill = 300, greySkill = 315, outItem = 15993, outQty = 1, reagents = { [12359] = 4, [15992] = 4 }, dailyUnits = 4, name = "Engineering 300 Artisan Crafts" },
}

local function GetLibProfessionDB()
  local ls = G.LibStub
  if type(ls) == "table" and type(ls.GetLibrary) == "function" then
    local ok, lib = pcall(ls.GetLibrary, ls, "LibProfessionDB-1.0", true)
    if ok and type(lib) == "table" then return lib end
  elseif type(ls) == "function" then
    local ok, lib = pcall(ls, "LibProfessionDB-1.0", true)
    if ok and type(lib) == "table" then return lib end
  end
  return nil
end

-- Exact requiredSkill resolver: strictly reads LibProfessionDB-1.0 (requiredSkill / difficulty[1])
-- first and NEVER confuses ComradeCraft/Data/Recipes.lua r[2] (yellowSkill) for reqSkill.
function UG.GetExactRequiredSkill(profId, spellID)
  spellID = tonumber(spellID)
  if not spellID then return nil, nil, nil end
  local lib = GetLibProfessionDB()
  local rec = nil
  if lib and type(lib.GetRecipe) == "function" then
    if profId then
      rec = lib:GetRecipe(profId, spellID)
    elseif type(lib.recipes) == "table" then
      for pid, slot in pairs(lib.recipes) do
        if type(slot) == "table" and slot[spellID] then
          rec = slot[spellID]
          profId = pid
          break
        end
      end
    end
  end
  if type(rec) == "table" then
    local d = type(rec.difficulty) == "table" and rec.difficulty or nil
    local req = tonumber(rec.requiredSkill)
    local d1 = d and tonumber(d[1]) or nil
    local yellow = d and tonumber(d[2]) or nil
    local grey = d and tonumber(d[4]) or nil
    if (not req or req <= 0) and d1 and d1 > 0 then req = d1 end
    if req and req > 0 then
      return req, yellow, grey
    end
  end
  local canon = CANONICAL_MILESTONE_SPELLS[spellID]
  if canon then
    return canon.reqSkill, canon.yellowSkill, canon.greySkill
  end
  local seen = G.ComradeCraftDB and G.ComradeCraftDB.trainer and G.ComradeCraftDB.trainer[spellID]
  if type(seen) == "table" and tonumber(seen.req) and tonumber(seen.req) > 0 then
    local r = ns.Recipes and ns.Recipes[spellID]
    return tonumber(seen.req), r and tonumber(r[2]) or nil, r and tonumber(r[3]) or nil
  end
  if ns.Solver and type(ns.Solver.RecipeReqSkill) == "function" then
    local req = ns.Solver.RecipeReqSkill(spellID)
    local r = ns.Recipes and ns.Recipes[spellID]
    if tonumber(req) and tonumber(req) > 0 then
      return tonumber(req), r and tonumber(r[2]) or nil, r and tonumber(r[3]) or nil
    end
  end
  return nil, nil, nil
end

local function ResolveCharData(charKey, opts)
  if type(opts) == "table" and type(opts.charData) == "table" then
    return opts.charData, charKey or "player"
  end
  local db = (type(opts) == "table" and type(opts.db) == "table" and opts.db) or G.ComradeCraftDB
  local chars = type(db) == "table" and type(db.chars) == "table" and db.chars or nil
  if not chars then return nil, charKey end
  if charKey and type(chars[charKey]) == "table" then
    return chars[charKey], charKey
  end
  if type(charKey) == "string" and charKey ~= "" then
    local short = charKey:gsub("%-.*$", "")
    for k, v in pairs(chars) do
      if type(v) == "table" and (k == charKey or tostring(k):gsub("%-.*$", "") == short) then
        return v, k
      end
    end
  end
  local defKey = ns.CharKey and ns.CharKey() or nil
  if defKey and type(chars[defKey]) == "table" then
    return chars[defKey], defKey
  end
  return nil, charKey
end

local function IsCharSpellKnown(ch, profId, spellID)
  if type(ch) ~= "table" or not spellID then return false end
  if type(ch.known) == "table" then
    local byProf = profId and ch.known[profId] or nil
    if type(byProf) == "table" and byProf[spellID] == true then return true end
    if ch.known[spellID] == true then return true end
  end
  if type(ch.cooldowns) == "table" and ch.cooldowns[spellID] ~= nil then
    return true
  end
  return false
end

local function RequiredLevelAndTrainerFees(profId, curCap, targetRank, faction)
  local reqLvl = 1
  local soloRecLvl = 1
  local trainerFee = 0
  local fcode = PlayerFactionCode(faction)
  local byCap = UG.UNLOCKS[profId]
  local caps = { 75, 150, 225 }
  for i = 1, #caps do
    local cap = caps[i]
    if targetRank > cap then
      local cands = byCap and byCap[cap]
      local pick = nil
      if type(cands) == "table" then
        for j = 1, #cands do
          if FactionMatches(cands[j].faction, fcode) then
            pick = cands[j]
            break
          end
        end
        pick = pick or cands[1]
      end
      if pick then
        reqLvl = math_max(reqLvl, tonumber(pick.minCharLvl) or 1)
        soloRecLvl = math_max(soloRecLvl, tonumber(pick.soloRecLvl) or tonumber(pick.minCharLvl) or 1)
        if curCap <= cap then
          trainerFee = trainerFee + (tonumber(pick.costCopper) or 0)
        end
      else
        if cap == 75 then reqLvl = math_max(reqLvl, 10)
        elseif cap == 150 then reqLvl = math_max(reqLvl, 20)
        elseif cap == 225 then reqLvl = math_max(reqLvl, 35) end
      end
    end
  end
  return reqLvl, soloRecLvl, trainerFee
end

local function DefaultPriceLookup(itemID, priceFn)
  if type(priceFn) == "function" then
    local ok, p = pcall(priceFn, itemID)
    if ok and type(p) == "number" and p > 0 then return p end
  elseif type(priceFn) == "table" then
    local p = tonumber(priceFn[itemID])
    if p and p > 0 then return p end
  end
  local bus = GetBus()
  if bus and type(bus.HasProvider) == "function" and bus.HasProvider("price.floor@1") then
    local p = bus.Query("price.floor@1", "get", itemID)
    if type(p) == "number" and p > 0 then return p end
  end
  if ns.PriceSource then
    local ok, p = pcall(ns.PriceSource, itemID)
    if ok and type(p) == "number" and p > 0 then return p end
  end
  local vp = ns.ItemPrices and ns.ItemPrices[itemID]
  if type(vp) == "table" and tonumber(vp[2]) and tonumber(vp[2]) > 0 then
    return tonumber(vp[2])
  end
  return nil
end

local function SkillUpProbExact(s, reqSkill, yellow, grey)
  if s < reqSkill or s >= grey then return 0.0 end
  if s < yellow then return 1.0 end
  local denom = math_max(1, grey - yellow)
  local p = (grey - s) / denom
  if p < 0.05 then p = 0.05 elseif p > 0.99 then p = 0.99 end
  return p
end

-- Self-contained backward Bellman skill-up DP over LibProfessionDB recipes when Solver is absent
-- or returns nil/incomplete; guarantees accurate minimum-cost path using exact LibProfessionDB reqSkill.
local function SolveLiteBellman(profId, sStart, sTarget, priceFn, ch)
  local lib = GetLibProfessionDB()
  local rawRecipes = lib and type(lib.GetRecipes) == "function" and lib:GetRecipes(profId) or nil
  local cands = {}
  if type(rawRecipes) == "table" then
    for sid, r in pairs(rawRecipes) do
      if type(r) == "table" and type(r.reagents) == "table"
        and not (lib.IsHiddenRecipe and lib:IsHiddenRecipe(sid))
        and not (CANONICAL_MILESTONE_SPELLS[sid] and CANONICAL_MILESTONE_SPELLS[sid].cdSec) then
        local req, y, g = UG.GetExactRequiredSkill(profId, sid)
        req = tonumber(req) or 1
        y = tonumber(y) or (req + 20)
        g = tonumber(g) or (y + 25)
        if req <= sTarget and g > sStart then
          local matCost, ok = 0, true
          local nReag = 0
          for mid, cnt in pairs(r.reagents) do
            if tonumber(cnt) and cnt > 0 then
              nReag = nReag + 1
              local u = DefaultPriceLookup(mid, priceFn)
              if not u then ok = false break end
              matCost = matCost + u * cnt
            end
          end
          if ok and nReag > 0 then
            -- Minimize gross material outlay directly (immune to illiquid BoE AH mirage prices)
            cands[#cands + 1] = {
              spell = sid, req = req, yellow = y, grey = g,
              matCost = matCost, netUnit = math_max(1, matCost), reagents = r.reagents,
              name = r.name or ("Spell#" .. tostring(sid)),
            }
          end
        end
      end
    end
  end
  table_sort(cands, function(a, b) return a.spell < b.spell end)

  local INF = 1e18
  local V, pol = {}, {}
  for s = sStart, sTarget do V[s] = INF end
  V[sTarget] = 0
  for s = sTarget - 1, sStart, -1 do
    local bestV, bestC = INF, nil
    for i = 1, #cands do
      local c = cands[i]
      if s >= c.req and s < c.grey then
        local p = SkillUpProbExact(s, c.req, c.yellow, c.grey)
        if p >= 0.20 then
          local expCrafts = 1.0 / p
          local candV = expCrafts * c.netUnit + V[s + 1]
          if candV < bestV then
            bestV, bestC = candV, c
          end
        end
      end
    end
    V[s], pol[s] = bestV, bestC
  end

  local rawNeed, steps = {}, {}
  local totalMatCost, totalCrafts = 0, 0
  if V[sStart] < INF then
    local s = sStart
    while s < sTarget do
      local c = pol[s]
      if not c then break end
      local p = SkillUpProbExact(s, c.req, c.yellow, c.grey)
      local crafts = 1.0 / math_max(0.05, p)
      totalCrafts = totalCrafts + crafts
      local last = steps[#steps]
      if last and last.spell == c.spell and last.to == s then
        last.to = s + 1
        last.crafts = last.crafts + crafts
      else
        steps[#steps + 1] = { spell = c.spell, name = c.name, from = s, to = s + 1, crafts = crafts, reagents = c.reagents }
      end
      s = s + 1
    end
    for i = 1, #steps do
      local st = steps[i]
      st.crafts = math_ceil(st.crafts - 1e-9)
      for mid, cnt in pairs(st.reagents or {}) do
        local qty = cnt * st.crafts
        rawNeed[mid] = (rawNeed[mid] or 0) + qty
      end
    end
    local shopping = {}
    for mid, need in pairs(rawNeed) do
      local have = OwnedCount(mid, ch)
      local buyQty = math_max(0, need - have)
      local unit = DefaultPriceLookup(mid, priceFn) or 2500
      if buyQty > 0 then
        totalMatCost = totalMatCost + buyQty * unit
        shopping[#shopping + 1] = {
          item_id = mid,
          itemID = mid,
          qty = buyQty,
          totalNeed = need,
          have = have,
          unitCostC = unit,
          totalCostC = buyQty * unit,
          name = (ns.ItemName and ns.ItemName(mid)) or ("Item#" .. tostring(mid)),
        }
      end
    end
    table_sort(shopping, function(a, b) return a.itemID < b.itemID end)
    local estMin = math_max(1.0, (totalCrafts * 2.5) / 60.0 + 3.0)
    return totalMatCost, estMin, shopping, steps, true
  end
  return nil, nil, {}, {}, false
end

-- Computes minimum-cost skill-up milestone plan for (charKey, profId, targetRank, priceFn).
-- Strictly uses LibProfessionDB requiredSkill (NEVER Recipes.lua r[2] yellowSkill) and
-- strictly excludes spells already in ComradeCraftDB.chars[ck].known[profId] or cooldowns!
function UG.EstimateMilestonePlan(charKey, profId, targetRank, priceFn, opts)
  opts = type(opts) == "table" and opts or {}
  profId = tonumber(profId)
  targetRank = math_min(300, math_max(1, math_floor(tonumber(targetRank) or 300)))
  if not profId then return nil, "invalid_prof_id" end

  local ch, resolvedKey = ResolveCharData(charKey, opts)
  local curRank, curCap = 0, 75
  if type(ch) == "table" and type(ch.professions) == "table" then
    for _, p in pairs(ch.professions) do
      if type(p) == "table" and tonumber(p.skillLine) == profId then
        curRank = tonumber(p.rank) or 0
        curCap = tonumber(p.max) or 75
        break
      end
    end
  end
  if tonumber(opts.curRank) then curRank = tonumber(opts.curRank) end
  if tonumber(opts.curCap) then curCap = tonumber(opts.curCap) end

  local requiredLevel, soloRecLvl, trainerCostC = RequiredLevelAndTrainerFees(profId, curCap, targetRank, opts.faction)
  local nowTs = tonumber(opts.nowTs) or (type(G.time) == "function" and G.time()) or 0

  -- 1) Scan genuinely locked spells vs already-known spells (check known + cooldowns FIRST!)
  local newlyUnlockedSpells = {}
  local excludedKnownSpells = {}
  local knownCooldowns = {}
  local unlockedDailyRentC = 0
  local seenSpell = {}

  local function inspectSpell(sid, recMeta)
    if seenSpell[sid] then return end
    seenSpell[sid] = true
    local req, yellow, grey = UG.GetExactRequiredSkill(profId, sid)
    if not req then return end
    local isKnown = IsCharSpellKnown(ch, profId, sid)
    local cdReadyAt = (type(ch) == "table" and type(ch.cooldowns) == "table") and tonumber(ch.cooldowns[sid]) or nil
    local canon = CANONICAL_MILESTONE_SPELLS[sid]

    if isKnown then
      excludedKnownSpells[sid] = {
        spellID = sid,
        reqSkill = req,
        yellowSkill = yellow,
        greySkill = grey,
        reason = "already_known",
      }
      if cdReadyAt or (canon and canon.cdSec) then
        local remSec = cdReadyAt and math_max(0, cdReadyAt - nowTs) or 0
        knownCooldowns[#knownCooldowns + 1] = {
          spellID = sid,
          profId = profId,
          name = (recMeta and recMeta.name) or (canon and canon.name) or ("Spell#" .. tostring(sid)),
          reqSkill = req,
          yellowSkill = yellow,
          readyAt = cdReadyAt or 0,
          remainingSec = remSec,
          resettingSoon = (remSec > 0 and remSec <= 43200) or false,
          reagents = (recMeta and recMeta.reagents) or (canon and canon.reagents) or {},
        }
      end
      return
    end

    -- Only genuinely unlearned AND skill-locked (req > curRank and req <= targetRank)
    if req > curRank and req <= targetRank then
      local outID = (recMeta and tonumber(recMeta.craftedItemId)) or (canon and canon.outItem) or 0
      local outQty = (canon and canon.outQty) or 1
      local reagMap = (recMeta and recMeta.reagents) or (canon and canon.reagents) or nil
      local matCost = 0
      local pricedMats = true
      if type(reagMap) == "table" then
        for mid, cnt in pairs(reagMap) do
          local u = DefaultPriceLookup(mid, priceFn)
          if u then matCost = matCost + u * cnt else pricedMats = false end
        end
      end
      local dailyRent = 0
      if type(opts.dailyRentBySpell) == "table" and tonumber(opts.dailyRentBySpell[sid]) then
        dailyRent = math_max(0, math_floor(tonumber(opts.dailyRentBySpell[sid]) + 0.5))
      elseif canon and canon.cdSec then
        local outP = (outID > 0) and DefaultPriceLookup(outID, priceFn) or nil
        if outP and pricedMats then
          local netCast = math_floor(outP * outQty * 0.95) - matCost
          if netCast > 0 then
            dailyRent = math_floor(netCast * (86400.0 / canon.cdSec) + 0.5)
          end
        end
      elseif canon and canon.dailyUnits then
        local outP = (outID > 0) and DefaultPriceLookup(outID, priceFn) or nil
        if outP and pricedMats then
          local netCraft = math_floor(outP * outQty * 0.95) - matCost
          if netCraft > 0 then
            dailyRent = math_floor(netCraft * canon.dailyUnits + 0.5)
          end
        end
      end
      if canon or dailyRent > 0 then
        newlyUnlockedSpells[#newlyUnlockedSpells + 1] = {
          spellID = sid,
          profId = profId,
          name = (recMeta and recMeta.name) or (canon and canon.name) or ("Spell#" .. tostring(sid)),
          reqSkill = req,
          yellowSkill = yellow,
          greySkill = grey,
          outItemID = outID,
          cdSec = canon and canon.cdSec or nil,
          dailyRentC = dailyRent,
        }
        unlockedDailyRentC = unlockedDailyRentC + dailyRent
      end
    end
  end

  -- First inspect canonical milestone spells for this profession
  for sid, meta in pairs(CANONICAL_MILESTONE_SPELLS) do
    if meta.profId == profId then
      local lib = GetLibProfessionDB()
      local lrec = lib and lib.GetRecipe and lib:GetRecipe(profId, sid) or nil
      inspectSpell(sid, lrec or meta)
    end
  end
  -- Also inspect any tracked cooldowns on the character for this profession
  if type(ch) == "table" and type(ch.cooldowns) == "table" then
    for sid in pairs(ch.cooldowns) do
      local lib = GetLibProfessionDB()
      local lrec = lib and lib.GetRecipe and lib:GetRecipe(profId, sid) or nil
      if lrec then inspectSpell(sid, lrec) end
    end
  end
  table_sort(newlyUnlockedSpells, function(a, b)
    if a.dailyRentC ~= b.dailyRentC then return a.dailyRentC > b.dailyRentC end
    return a.spellID < b.spellID
  end)

  -- 2) Minimum-cost craft path (curRank -> targetRank)
  local totalMatCostC, estMinutes, shoppingList, steps = 0, 0, {}, {}
  local pointsNeeded = math_max(0, targetRank - curRank)
  if pointsNeeded > 0 then
    local solved = false
    if ns.Solver and type(ns.Solver.SolveSkillPath) == "function" and type(ns.Recipes) == "table" then
      local knownFlat = {}
      if type(ch) == "table" and type(ch.known) == "table" and type(ch.known[profId]) == "table" then
        for sp, v in pairs(ch.known[profId]) do if v then knownFlat[sp] = true end end
      end
      local priceProxy = nil
      if type(priceFn) == "function" then
        priceProxy = setmetatable({}, {
          __index = function(t, id)
            local p = DefaultPriceLookup(id, priceFn)
            rawset(t, id, p or false)
            return p
          end,
        })
      elseif type(priceFn) == "table" then
        priceProxy = priceFn
      end
      local okS, sp = pcall(ns.Solver.SolveSkillPath, profId, math_max(1, curRank), targetRank, {
        known = knownFlat,
        prices = priceProxy,
      })
      if okS and type(sp) == "table" and (sp.reached or 0) >= targetRank and (sp.totalGrossMatCost or 0) >= 0 then
        totalMatCostC = math_floor((sp.totalNetCost or sp.totalGrossMatCost or 0) + 0.5)
        if totalMatCostC < 0 then totalMatCostC = math_floor((sp.totalGrossMatCost or 0) + 0.5) end
        estMinutes = math_max(1.0, ((sp.totalCraftTimeSec or (pointsNeeded * 12)) / 60.0) + 3.0)
        steps = sp.steps or {}
        for _, sh in ipairs(sp.shopping or {}) do
          local mid = sh.item or sh.itemID or sh.item_id
          local qty = math_max(0, math_ceil((sh.qty or 0) - OwnedCount(mid, ch)))
          if mid and qty > 0 then
            local u = DefaultPriceLookup(mid, priceFn) or math_floor((sh.totalCost or 0) / math_max(1, sh.qty or 1))
            shoppingList[#shoppingList + 1] = {
              item_id = mid,
              itemID = mid,
              qty = qty,
              unitCostC = u,
              totalCostC = u * qty,
              name = (ns.ItemName and ns.ItemName(mid)) or ("Item#" .. tostring(mid)),
            }
          end
        end
        solved = true
      end
    end
    if not solved then
      local lCost, lMin, lShop, lSteps, lOk = SolveLiteBellman(profId, math_max(1, curRank), targetRank, priceFn, ch)
      if lOk and lCost then
        totalMatCostC, estMinutes, shoppingList, steps = lCost, lMin, lShop, lSteps
        solved = true
      end
    end
    if not solved then
      -- Deterministic parametric fallback when recipe prices are sparse
      local avgTierCopper = (targetRank > 250 and 12000) or (targetRank > 200 and 7500) or (targetRank > 125 and 3500) or 1200
      totalMatCostC = math_floor(pointsNeeded * avgTierCopper)
      estMinutes = math_max(2.0, pointsNeeded * 0.45 + 3.0)
    end
  end

  local netUpgradeCostC = totalMatCostC + trainerCostC
  return {
    charKey = resolvedKey or charKey,
    profId = profId,
    profName = ProfLabel(profId),
    curRank = curRank,
    curCap = curCap,
    targetRank = targetRank,
    pointsNeeded = pointsNeeded,
    totalMatCostC = math_floor(totalMatCostC + 0.5),
    trainerCostC = math_floor(trainerCostC + 0.5),
    netUpgradeCostC = math_floor(netUpgradeCostC + 0.5),
    estMinutes = estMinutes,
    requiredLevel = requiredLevel,
    soloRecLvl = soloRecLvl,
    newlyUnlockedSpells = newlyUnlockedSpells,
    excludedKnownSpells = excludedKnownSpells,
    knownCooldowns = knownCooldowns,
    unlockedDailyRentC = math_floor(unlockedDailyRentC + 0.5),
    shoppingList = shoppingList,
    steps = steps,
  }
end

-- Register rich craft.unlock@1 provider on LibComradeBus (priority 85 > baseline 80, preserving baseline methods).
function UG.RegisterBus()
  local bus = GetBus()
  if not (bus and type(bus.Provide) == "function") then return false end
  bus.Provide("craft.unlock@1", "ComradeCraft_UnlockGuide", {
    reqSkill = function(spellID, profId)
      local exact = UG.GetExactRequiredSkill(profId, spellID)
      if exact then return exact end
      return ns.Solver and ns.Solver.RecipeReqSkill and ns.Solver.RecipeReqSkill(spellID) or nil
    end,
    getExactRequiredSkill = function(profId, spellID)
      return UG.GetExactRequiredSkill(profId, spellID)
    end,
    estimateMilestonePlan = function(charKey, profId, targetRank, priceFn, opts)
      return UG.EstimateMilestonePlan(charKey, profId, targetRank, priceFn, opts)
    end,
    recipeStatus = function(itemID)
      return ns.Loot and ns.Loot.RecipeStatus and ns.Loot.RecipeStatus(itemID) or nil
    end,
    trainerHighlights = function()
      return ns.Trainer and ns.Trainer.Highlights and ns.Trainer.Highlights() or {}
    end,
    getNextUnlock = function(skillLine, rank, cap, playerLevel, faction)
      return UG.GetNextUnlock(skillLine, rank, cap, playerLevel, faction)
    end,
    getBanner = function(skillLine, opts)
      return UG.GetWarningBanner(skillLine, opts)
    end,
    getPitStopUnlocks = function(charData, opts)
      return UG.GetUpcomingPitStopUnlocks(charData, opts)
    end,
    getUpcoming = function(level)
      return UG.GetUpcomingPitStopUnlocks(nil, { playerLevel = tonumber(level) })
    end,
    getSpecializations = function(skillLine, faction)
      return UG.GetSpecializations(skillLine, faction)
    end,
    waypoint = function(unlock)
      return UG.WaypointUnlock(unlock)
    end,
  }, { priority = 85 })
  return true
end

-- Expose public APIs
G.ComradeCraftAPI = G.ComradeCraftAPI or {}
G.ComradeCraftAPI.GetNextProfessionUnlock = UG.GetNextUnlock
G.ComradeCraftAPI.GetAllProfessionUnlocks = UG.GetUnlocksForLine
G.ComradeCraftAPI.GetUnlockWarningBanner = UG.GetWarningBanner
G.ComradeCraftAPI.GetUpcomingPitStopUnlocks = UG.GetUpcomingPitStopUnlocks
G.ComradeCraftAPI.GetProfessionSpecializations = UG.GetSpecializations
G.ComradeCraftAPI.GetExactRequiredSkill = UG.GetExactRequiredSkill
G.ComradeCraftAPI.EstimateMilestonePlan = UG.EstimateMilestonePlan

UG.RegisterBus()
if type(ns.On) == "function" then
  ns.On("PLAYER_LOGIN", UG.RegisterBus)
end

if type(ns.commands) == "table" then
  ns.commands.unlocks = function()
    local list = UG.GetUpcomingPitStopUnlocks(nil, { margin = 75 })
    if not ns.Print then return end
    if #list == 0 then
      ns.Print("UnlockGuide: all professions are at 300 or no professions scanned yet.")
      return
    end
    ns.Print(("UnlockGuide (%d upcoming profession caps):"):format(#list))
    for _, u in ipairs(list) do
      ns.Print(("  [%s] %s - %s"):format(u.severity:upper(), u.headline, u.detail or ""))
    end
  end
end

return UG
