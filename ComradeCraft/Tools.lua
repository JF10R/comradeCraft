-- Tools (Blacksmith Hammer, Runed Rods) and stations (Anvil, Loom) recipes need, from the
-- client tables in Data/Recipes.lua; station spots from Data/Npcs.lua plus in-game sightings.
local _, ns = ...

local function Band(a, b) -- bitwise AND of two 32-bit masks (no bit library in tests)
  a, b = a % 4294967296, b % 4294967296
  local r, p = 0, 1
  while a > 0 and b > 0 do
    if a % 2 == 1 and b % 2 == 1 then r = r + p end
    a, b, p = math.floor(a / 2), math.floor(b / 2), p * 2
  end
  return r
end

-- Does a tool of category `have` do the job of `need`? Same type, and its mask covers need's
-- (a Gnomish Army Knife counts as a hammer; an Arcanite Rod as a Golden Rod).
function ns.ToolFits(have, need)
  if have == need then return true end
  local h, n = ns.ToolCategories and ns.ToolCategories[have], ns.ToolCategories and ns.ToolCategories[need]
  if not (h and n) or h[2] ~= n[2] then return false end
  local nm = n[3] % 4294967296
  return Band(h[3], n[3]) == nm
end

-- Does the character hold a tool for `req` (category id, or -itemID for an exact item)?
-- Bags, bank, mail and equipped items (a Blacksmith Hammer wielded) count.
local function ToolMatches(item, req)
  if req < 0 then return item == -req end
  local cat = ns.ToolItems and ns.ToolItems[item]
  return cat and ns.ToolFits(cat, req) or false
end
function ns.HasTool(c, req)
  for _, src in ipairs({ c and c.bags or {}, c and c.bank or {}, c and c.mail or {} }) do
    for item, n in pairs(src) do
      if n > 0 and ToolMatches(item, req) then return true end
    end
  end
  for _, item in pairs(c and c.equipped or {}) do
    if ToolMatches(item, req) then return true end
  end
  return false
end

-- The basic item for a tool requirement and how to get it:
-- item, "craft", spell (a recipe makes it) or item, "vendor", price (copper or nil).
function ns.ToolSource(req)
  local item = req < 0 and -req or nil
  if not item then
    for id, cat in pairs(ns.ToolItems or {}) do
      if cat == req and (not item or id < item) then item = id end
    end
  end
  if not item then return nil end
  for spell, r in pairs(ns.Recipes or {}) do
    if r[5] == item then return item, "craft", spell end
  end
  local p = ns.ItemPrices and ns.ItemPrices[item]
  return item, "vendor", p and p[2] > 0 and p[2] or nil
end

-- Tools a recipe needs that the character lacks (requirements, in order).
function ns.MissingTools(c, spell, had)
  local out = {}
  for _, req in ipairs(ns.RecipeTools and ns.RecipeTools[spell] or {}) do
    if not (had and had[req]) and not ns.HasTool(c, req) then out[#out + 1] = req end
  end
  return out
end

-- Station name in the player's language (common ones translated; others in English).
local L = ns.L
local STATION_L = {
  ["Anvil"] = L["Anvil"], ["Forge"] = L["Forge"], ["Loom"] = L["Loom"], ["Cooking Fire"] = L["Cooking Fire"],
  ["Tanning Rack"] = L["Tanning Rack"], ["Spinning Wheel"] = L["Spinning Wheel"],
  ["Sewing Machine"] = L["Sewing Machine"], ["Master Forge"] = L["Master Forge"],
  ["Alchemy Lab"] = L["Alchemy Lab"], ["Iron Oven"] = L["Iron Oven"], ["Fermenter"] = L["Fermenter"],
  ["Black Anvil"] = L["Black Anvil"], ["Black Forge"] = L["Black Forge"],
}
-- WoW Forever 1.60.1 deployable (consumable single-use) profession stations:
-- [spellFocusObjectID] = consumable itemID. Unlike Anvil (1), Forge (3) and Cooking Fire (4),
-- these are NOT free in every capital; crafting at them requires owning/buying the deployable item
-- (unless a permanent world spot is registered in Data/Npcs.lua `ns.StationData[focus]`).
ns.DEPLOYABLE_STATIONS = {
  [663]  = 279990, -- Alchemy Laboratory
  [2248] = 279970, -- Fermenter
  [2249] = 279941, -- Tanning Rack
  [2250] = 279943, -- Spinning Wheel
  [2257] = 279982, -- Iron Oven
  [2259] = 279952, -- Molten Foundry
  [2261] = 279955, -- Master Forge
  [2264] = 279945, -- Sewing Machine
  [2265] = 279959, -- Loom
  [2266] = 279987, -- Arcane Forge
  [2267] = 279989, -- Anarchist's Workbench
}
ns.DEPLOYABLE_STATION_ITEMS = {}
for fid, itemID in pairs(ns.DEPLOYABLE_STATIONS) do ns.DEPLOYABLE_STATION_ITEMS[itemID] = fid end

-- Returns consumable station itemID if `focus` is a Forever deployable station without a known free fixed spot.
function ns.StationDeployItem(focus)
  local itemID = focus and ns.DEPLOYABLE_STATIONS[focus] or nil
  if not itemID then return nil end
  local fixed = ns.StationData and ns.StationData[focus]
  if type(fixed) == "table" and #fixed > 0 then return nil end
  return itemID
end

-- Does character `c` (or `owned` map) hold the deployable station item for `focus`?
function ns.HasStationItem(c, focus, owned)
  local itemID = ns.StationDeployItem(focus)
  if not itemID then return true end
  if owned and (owned[itemID] or 0) > 0 then return true end
  if c then
    for _, src in ipairs({ c.bags or {}, c.bank or {}, c.mail or {} }) do
      if (src[itemID] or 0) > 0 then return true end
    end
  end
  return false
end

-- Returns missing deployable station `itemID, focus` if `spell` requires one the character does not hold.
function ns.MissingStationItem(c, spell, owned)
  local focus = spell and ns.RecipeFocus and ns.RecipeFocus[spell] or nil
  if not focus then return nil, nil end
  local itemID = ns.StationDeployItem(focus)
  if not itemID then return nil, nil end
  if ns.HasStationItem(c, focus, owned) then return nil, nil end
  return itemID, focus
end

-- Copper cost to acquire one deployable station for `focus` (0 if free/fixed or already held).
-- Conservative 50s fallback when no AH/price data exists so unpriced Forever stations never look free.
local DEFAULT_DEPLOY_STATION_COST = 5000
function ns.StationBuyCost(focus, owned)
  local itemID = ns.StationDeployItem(focus)
  if not itemID then return 0 end
  if owned and (owned[itemID] or 0) > 0 then return 0 end
  local p = ns.PriceSource and ns.PriceSource(itemID)
  if not p and ns.ItemValue then
    local v = ns.ItemValue(itemID)
    if v and v > 0 then p = v end
  end
  return (p and p > 0) and p or DEFAULT_DEPLOY_STATION_COST
end

function ns.StationName(focus)
  local en = ns.FocusNames and ns.FocusNames[focus]
  return en and (STATION_L[en] or en) or ("#" .. tostring(focus))
end

-- Localized name of Basic Campfire (spell 818) from the WoW client.
function ns.CampfireName()
  local name = ns.SpellName and ns.SpellName(818)
  if name and name ~= "" and not name:match("^spell:") then return name end
  return "Basic Campfire"
end

-- Known spots of a station: Data/Npcs.lua, then this account's and peers' sightings.
-- { { uiMap, x, y } } with x, y in 0-100.
function ns.StationSpots(focus)
  local out = {}
  local function Add(m, x, y)
    if not (m and x and y) then return end
    for _, s in ipairs(out) do
      if s.uiMap == m and math.abs(s.x - x) < 3 and math.abs(s.y - y) < 3 then return end
    end
    out[#out + 1] = { uiMap = m, x = x, y = y }
  end
  for _, s in ipairs(ns.StationData and ns.StationData[focus] or {}) do Add(s[1], s[2], s[3]) end
  -- Cooking Fire (4) and Forever deployable stations are temporary player-placed items: never trust SV/peer spots.
  if focus == 4 or ns.DEPLOYABLE_STATIONS[focus] then return out end
  local db = ComradeCraftDB
  for _, s in ipairs(db and db.stations and db.stations[focus] or {}) do Add(s[1], s[2], s[3]) end
  for _, p in pairs(db and db.foreverPeers or {}) do
    for _, s in ipairs(p.stations and p.stations[focus] or {}) do Add(s[1], s[2], s[3]) end
  end
  return out
end

-- A craft needing a station just succeeded: the player stands next to one. Saved once per spot.
local MAX_SPOTS = 40
function ns.ObserveStation(spell)
  local focus = ns.RecipeFocus and ns.RecipeFocus[spell]
  -- Skip Cooking Fire (4) and Forever single-use deployable stations: temporary placements are not permanent spots.
  if not (focus and focus ~= 4 and not ns.DEPLOYABLE_STATIONS[focus] and ComradeCraftDB and C_Map and C_Map.GetBestMapForUnit) then return end
  local map = C_Map.GetBestMapForUnit("player")
  local pos = map and C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(map, "player")
  if not pos then return end
  local x, y
  if pos.GetXY then x, y = pos:GetXY() else x, y = pos.x, pos.y end
  if not (x and y) then return end
  x, y = math.floor(x * 1000 + 0.5) / 10, math.floor(y * 1000 + 0.5) / 10
  ComradeCraftDB.stations = ComradeCraftDB.stations or {}
  local list = ComradeCraftDB.stations[focus] or {}
  ComradeCraftDB.stations[focus] = list
  for _, s in ipairs(list) do
    if s[1] == map and math.abs(s[2] - x) < 3 and math.abs(s[3] - y) < 3 then return end
  end
  if #list < MAX_SPOTS then list[#list + 1] = { map, x, y } end
end

if ns.On then
  ns.On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spell)
    if unit == "player" then ns.ObserveStation(spell) end
  end)
  -- Purge stale Cooking Fire (4) and deployable-station sightings saved by older versions.
  ns.On("PLAYER_LOGIN", function()
    local db = ComradeCraftDB
    if not db then return end
    if db.stations then
      db.stations[4] = nil
      for fid in pairs(ns.DEPLOYABLE_STATIONS) do db.stations[fid] = nil end
    end
    for _, p in pairs(db.foreverPeers or {}) do
      if type(p) == "table" and p.stations then
        p.stations[4] = nil
        for fid in pairs(ns.DEPLOYABLE_STATIONS) do p.stations[fid] = nil end
      end
    end
  end)
end
