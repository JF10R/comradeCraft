-- Sources: where to get a recipe. LibProfessionDB gives the kinds and npc ids (trainer,
-- vendor, drop; from emulator databases, unconfirmed on Forever). With QuestieDB + Questie
-- loaded, npc positions are known; TomTom then places a waypoint on the nearest one.
local _, ns = ...
local L = ns.L

local KINDS = { "trainer", "vendor", "drop", "quest", "container" }
local MAX_LIST = 3

local function Lib() return LibStub and LibStub("LibProfessionDB-1.0", true) end
local function NpcDB() return LibQuestieDB and LibQuestieDB.Npc end

local function ZoneDB()
  local ok, z = pcall(function() return QuestieLoader and QuestieLoader:ImportModule("ZoneDB") end)
  return ok and z and z.GetUiMapIdByAreaId and z or nil
end

local function ZoneName(areaId)
  local info = C_Map and C_Map.GetAreaInfo and C_Map.GetAreaInfo(areaId)
  return type(info) == "string" and info or nil
end

-- Recipe vendors LibProfessionDB misses on Forever (its data is Cata/Wrath, where these were
-- trainer-taught). { npc, faction, uiMap }. Thorium Widget confirmed in game (1g20s); the
-- others from the wow-professions.com Forever guides.
ns.EXTRA_VENDORS = {
  [19791] = { { 3413, "H", 1454 }, { 5175, "A", 1455 } }, -- Thorium Widget: Sovik (Orgrimmar), Gearcutter Cogspinner (Ironforge)
  [19790] = { { 3413, "H", 1454 }, { 5175, "A", 1455 } }, -- Thorium Grenade: same vendors
  [19795] = { { 11185, "N", 1452 } },                     -- Thorium Tube: Xizzer Fizzbolt (Winterspring)
  [17553] = { { 4610, "H", 1458 }, { 4226, "A", 1457 } }, -- Superior Mana Potion: Algernon (Undercity), Ulthir (Darnassus)
  [18417] = { { 11189, "N", 1452 } },                     -- Runecloth Gloves: Qia (Winterspring)
}

-- An npc's faction from our own data: seen in game ("A", "H", "N"), a shared vendor spot, or
-- EXTRA_VENDORS. nil when unknown. Cached and invalidated when ForeverDB/faction updates.
local npcFacCache, npcFacDB, friendlyVendor, friendlyFac = {}, nil, {}, nil
local NIL_FAC = {}
function ns.InvalidateSourceCaches()
  npcFacCache, friendlyVendor, friendlyFac = {}, {}, nil
end
ns.On("PLAYER_LOGIN", ns.InvalidateSourceCaches)
ns.On("PLAYER_ENTERING_WORLD", ns.InvalidateSourceCaches)

function ns.NpcFaction(npc)
  local db = ComradeCraftDB
  if db ~= npcFacDB then npcFacCache, npcFacDB = {}, db end
  local hit = npcFacCache[npc]
  if hit ~= nil then return hit ~= NIL_FAC and hit or nil end
  local f = db and db.npcFaction and db.npcFaction[npc]
  if not f then
    for _, v in pairs(db and db.foreverVendors or {}) do
      if type(v) == "table" and v.npc == npc and v.fac then f = v.fac break end
    end
  end
  if not f then
    for _, p in pairs(db and db.foreverPeers or {}) do
      if type(p) == "table" then
        for _, v in pairs(p.vendors or {}) do
          if type(v) == "table" and v.npc == npc and v.fac then f = v.fac break end
        end
        if f then break end
        local n = p.npcs and p.npcs[npc]
        if type(n) == "table" and n.fac then f = n.fac break end
      end
    end
  end
  if not f then
    for _, list in pairs(ns.EXTRA_VENDORS) do
      for _, e in ipairs(list) do if e[1] == npc then f = e[2] break end end
      if f then break end
    end
  end
  if not f then
    local baked = ns.NpcData and ns.NpcData[npc]
    f = baked and baked[1] or nil
  end
  npcFacCache[npc] = f or NIL_FAC
  return f
end

-- An npc's spot from our own data (seen in game, a peer, Data/Npcs.lua): { uiMap, x, y } or nil.
function ns.NpcSpot(npc)
  local db = ComradeCraftDB
  local s = db and db.npcSpots and db.npcSpots[npc]
  if s and s[1] then return { uiMap = s[1], x = s[2], y = s[3] } end
  for _, p in pairs(db and db.foreverPeers or {}) do
    local n = p.npcs and p.npcs[npc]
    if n and n.map then return { uiMap = n.map, x = n.x, y = n.y } end
  end
  local baked = ns.NpcData and ns.NpcData[npc]
  if baked and baked[2] then return { uiMap = baked[2], x = baked[3], y = baked[4] } end
end

-- Trainers and vendors must be friendly to the player; nil = unknown (kept).
local function Friendly(npc)
  local own = ns.NpcFaction(npc)
  if own then
    local mine = UnitFactionGroup and UnitFactionGroup("player")
    return own == "N" or (own == "A" and mine == "Alliance") or (own == "H" and mine == "Horde")
  end
  local db = NpcDB()
  if not (db and db.friendlyToFaction) then return true end
  if db.name and not db.name(npc) then return true end -- not in Questie: keep, unknown
  local f = db.friendlyToFaction(npc)
  if not f then return false end
  local mine = UnitFactionGroup and UnitFactionGroup("player")
  return f == "AH" or (f == "A" and mine == "Alliance") or (f == "H" and mine == "Horde")
end

local function FriendlyFactionLetter(fac)
  if not fac then return true end
  local mine = UnitFactionGroup and UnitFactionGroup("player")
  if not mine then return true end
  return fac == "N" or fac == "AH" or (fac == "A" and mine == "Alliance") or (fac == "H" and mine == "Horde")
end

local function FriendlyVendorObj(fv)
  if not fv then return false end
  if fv.fac and not FriendlyFactionLetter(fv.fac) then return false end
  if fv.npc and fv.npc > 0 and not Friendly(fv.npc) then return false end
  return true
end

local function PlayerPos()
  local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
  local pos = map and C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(map, "player")
  local x, y
  if pos then
    if pos.GetXY then x, y = pos:GetXY() else x, y = pos.x, pos.y end
  end
  return map, x and x * 100, y and y * 100
end

-- Distance in yards between the player and a place (uiMap, x, y in 0-100) through
-- HereBeDragons (embedded by TomTom): works across zones of a continent; nil if unknown.
local function HBD() return LibStub and LibStub("HereBeDragons-2.0", true) end
local function Distance(place, map, px, py)
  local hbd = HBD()
  if hbd and place.uiMap then
    local ok, wx, wy, inst = pcall(hbd.GetWorldCoordinatesFromZone, hbd, place.x / 100, place.y / 100, place.uiMap)
    local ok2, ox, oy, pinst = pcall(hbd.GetPlayerWorldPosition, hbd)
    if ok and ok2 and wx and ox and inst == pinst then return ((wx - ox) ^ 2 + (wy - oy) ^ 2) ^ 0.5 end
    if ok and ok2 and wx and ox then return 1e8 end -- other continent
  end
  if place.uiMap == map and px then return ((place.x - px) ^ 2 + (place.y - py) ^ 2) ^ 0.5 end
  return 1e9
end

-- Places of one npc: { { areaId, uiMap, x, y } } (x, y in 0-100), or {} without QuestieDB.
local function Places(npc)
  local db, zdb = NpcDB(), ZoneDB()
  local spawns = db and db.spawns and db.spawns(npc)
  local out = {}
  for areaId, list in pairs(type(spawns) == "table" and spawns or {}) do
    local ui = zdb and zdb:GetUiMapIdByAreaId(areaId)
    for _, p in ipairs(list) do
      if p[1] and p[1] >= 0 then out[#out + 1] = { areaId = areaId, uiMap = ui, x = p[1], y = p[2] } end
    end
  end
  if #out == 0 then out[1] = ns.NpcSpot(npc) end -- our own data when Questie lacks it
  return out
end

-- Common town/portable stations should never suggest a spot in a distant zone or another continent.
-- Max range in yards (when HereBeDragons is available); without HBD, same-zone only.
local LOCAL_STATION_MAX = { [1] = 1500, [3] = 1500, [4] = 600 }

-- Nearest known spot of a station: place, distance (nil when none is known or none is nearby).
function ns.NearestStation(focus)
  local map, px, py = PlayerPos()
  local maxDist = map and LOCAL_STATION_MAX[focus] or nil
  local best, bd
  for _, s in ipairs(ns.StationSpots(focus)) do
    local d = Distance(s, map, px, py)
    local ok = true
    if maxDist then
      if d >= 1e8 then
        ok = false -- other continent (1e8) or other zone without HBD (1e9)
      elseif s.uiMap ~= map and d > maxDist then
        ok = false
      end
    end
    if ok and (not bd or d < bd) then best, bd = s, d end
  end
  return best, bd
end

function ns.StationPlaceText(place)
  local info = place and C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(place.uiMap)
  return ("%s %d, %d"):format(info and info.name or "?", place.x, place.y)
end

-- Unified navigation helper: uses any registered LibComradeBus nav.waypoint@1 provider when active,
-- falling back cleanly to TomTom when absent.
local function GetNavBus()
  if type(_G.LibStub) == "table" and type(_G.LibStub.GetLibrary) == "function" then
    local b = _G.LibStub:GetLibrary("LibComradeBus-1.0", true)
    if b then return b end
  end
  return type(_G.LibComradeBus) == "table" and _G.LibComradeBus or nil
end

function ns.HasWaypointNav()
  local bus = GetNavBus()
  if bus and type(bus.HasProvider) == "function" and bus.HasProvider("nav.waypoint@1") then
    return true
  end
  return (TomTom and TomTom.AddWaypoint) and true or false
end

function ns.SetWaypoint(uiMap, x, y, title)
  if not (uiMap and type(x) == "number" and type(y) == "number") then return false, nil end
  local bus = GetNavBus()
  if bus and type(bus.HasProvider) == "function" and bus.HasProvider("nav.waypoint@1") then
    local ok, set = pcall(bus.Query, "nav.waypoint@1", "set", uiMap, x, y, title)
    if ok and set then return true, "bus" end
  end
  if TomTom and TomTom.AddWaypoint then
    local ok = pcall(TomTom.AddWaypoint, TomTom, uiMap, x / 100, y / 100,
      { title = title, persistent = false, from = "ComradeCraft" })
    if ok then return true, "tomtom" end
  end
  return false, nil
end

-- Waypoint to the nearest known station (external quest guide arrow+path or TomTom), or the place in chat.
function ns.WaypointStation(focus)
  local place = ns.NearestStation(focus)
  local name = ns.StationName(focus)
  if not (place and place.uiMap and type(place.x) == "number" and type(place.y) == "number") then
    if focus == 4 and ns.CampfireName then
      ns.Print(("%s: %s"):format(name, ns.CampfireName()))
    elseif ns.StationDeployItem and ns.StationDeployItem(focus) then
      ns.Print(L["%s is a single-use deployable station (no fixed map spot)."]:format(name))
    else
      ns.Print(L["No known location for %s."]:format(name))
    end
    return false
  end
  local where = ns.StationPlaceText(place)
  if not ns.HasWaypointNav() then
    ns.Print(L["%s: %s. Install TomTom for a waypoint."]:format(name, where))
    return false
  end
  local ok = ns.SetWaypoint(place.uiMap, place.x, place.y, name)
  if ok then ns.Print(L["Waypoint: %s"]:format(name .. " (" .. where .. ")")) end
  return ok
end

local function CurrentSkillRank(line)
  local c = ComradeCraftDB and ComradeCraftDB.chars and ComradeCraftDB.chars[ns.CharKey()]
  for _, p in pairs(c and c.professions or {}) do
    if p.skillLine == line then return p.rank or 0 end
  end
end

local function TrainerDisqualified(npc, spell, line, forRank)
  if not ComradeCraftDB then return false end
  -- Visited trainer whose services were scanned: exclude if they didn't offer this recipe.
  local spot = ComradeCraftDB.trainerSpots and ComradeCraftDB.trainerSpots[npc]
  if spot and spot.scanned and spot.spells and not spot.spells[spell] then return true end
  -- Trainer who refused us ("You'll need more training...") at or above our current rank.
  local ref = ComradeCraftDB.trainerRefused and ComradeCraftDB.trainerRefused[npc]
  if ref and ref.line == line then
    local rank = forRank or CurrentSkillRank(line)
    if rank and rank <= (ref.rank or 0) then return true end
  end
  return false
end

-- True if at least one friendly trainer can teach `spell` right now; false if every known
-- friendly trainer was refused at current rank or scanned without offering it; nil if unknown.
-- rank (optional): skill of the character planned for, instead of the logged-in one.
function ns.HasEligibleTrainer(spell, rank)
  local r = ns.Recipes[spell]
  if not r then return nil end
  for npc, t in pairs(ComradeCraftDB and ComradeCraftDB.trainerSpots or {}) do
    if t.scanned and t.spells and t.spells[spell] and Friendly(npc) and not TrainerDisqualified(npc, spell, r[1], rank) then
      return true
    end
  end
  local lib = Lib()
  local src = lib and lib.GetRecipeSources and lib:GetRecipeSources(spell)
  local list = src and src.trainer
  if not (list and #list > 0) then return nil end
  local friendlySeen = 0
  for _, e in ipairs(list) do
    if Friendly(e.id) then
      friendlySeen = friendlySeen + 1
      if not TrainerDisqualified(e.id, spell, r[1], rank) then return true end
    end
  end
  if friendlySeen > 0 then return false end
  return nil
end

-- Polluted CMaNGOS world-loot template / TBC NPC IDs that do not actually drop targeted Classic/Forever recipes.
local BOGUS_DROP_NPCS = {
  [193] = true, [1045] = true, [1060] = true, [1200] = true, [1492] = true, [1493] = true, [1494] = true,
  [16577] = true, [16591] = true, [16810] = true, [16855] = true, [17102] = true,
}
-- Recipes whose authoritative Classic/Forever source is a seasonal/event or dungeon container, NOT a mob drop
-- (protects against external LibProfessionDB-1.0 versions that carry scraped bogus 0.02% mob drops).
local CONTAINER_ONLY_SPELLS = {
  [21913] = 17726, [21923] = 17726, [21943] = 17726, -- Winter Veil (Edge of Winter, Elixir of Frost Power, Gloves of the Greatfather)
  [24901] = 20469,                                   -- Runed Stygian Leggings (Silithus Twilight Text)
  [22866] = 18789, [22867] = 18789, [22868] = 18789, [22869] = 18789, [22870] = 18789, -- Dire Maul Knot Thimblejack's Cache
  [22921] = 18789, [22922] = 18789, [22923] = 18789, [22926] = 18789, [22927] = 18789, [22928] = 18789, [23079] = 18789,
}
-- Curated labels for iconic event/dungeon containers (avoids NPC ID collisions in SourceNames, e.g. 17726).
local CONTAINER_LABELS = {
  [17726] = { name = "Winter Veil (Smokywood Pastures Gift)", event = true },
  [20469] = { name = "Decoded True Believer Clippings (Silithus)" },
  [18789] = { name = "Knot Thimblejack's Cache (Dire Maul)" },
  [15699] = { name = "Small Brown-Wrapped Package (Un'Goro)" },
  [21740] = { name = "Lunar Festival", event = true },
  [21741] = { name = "Lunar Festival", event = true },
  [21742] = { name = "Lunar Festival", event = true },
  [21743] = { name = "Lunar Festival", event = true },
}

-- Where a recipe comes from: { kind = { total, list = { { npc, name, place } } } }, each list
-- sorted nearest first (same map as the player, by distance). nil when nothing is known.
function ns.RecipeSources(spell)
  local lib = Lib()
  local src = lib and lib.GetRecipeSources and lib:GetRecipeSources(spell)
  local contOverride = CONTAINER_ONLY_SPELLS[spell]
  if contOverride then
    src = { container = { { id = contOverride, name = CONTAINER_LABELS[contOverride] and CONTAINER_LABELS[contOverride].name or nil }, total = 1 } }
  end
  local r = ns.Recipes[spell]
  -- Trainers you visited who actually offered this recipe (exact Forever positions) join the list.
  local visited = {}
  if r and (src and src.trainer or ns.TrainerSeen(spell)) then
    for npc, t in pairs(ComradeCraftDB and ComradeCraftDB.trainerSpots or {}) do
      local teaches = t.scanned and (t.spells and t.spells[spell]) or (not t.scanned and t.line == r[1])
      if teaches and t.map and Friendly(npc) and not TrainerDisqualified(npc, spell, r[1]) then
        visited[#visited + 1] = { id = npc, name = t.name, visited = true,
          place = { uiMap = t.map, x = t.x, y = t.y } }
      end
    end
  end
  local extra = ns.EXTRA_VENDORS[spell]
  -- In-game observed vendor of the teaching item: shown even when the lib knows no vendor.
  local rid = lib and lib.GetRecipeItem and lib:GetRecipeItem(spell)
  local fv = rid and ns.ForeverDB and ns.ForeverDB.Vendor and ns.ForeverDB.Vendor(rid)
  if not (fv and fv.map and FriendlyVendorObj(fv)) then fv = nil end
  if not src and #visited == 0 and not extra and not fv then return nil end
  src = src or {}
  -- A recipe with a teaching item is bought or looted on Forever, not trained (unless a
  -- trainer was seen teaching it); merge the extra vendors in.
  if src.trainer and ns.TaughtByItem and ns.TaughtByItem(spell) then
    local copy = {}
    for k, v in pairs(src) do copy[k] = v end
    copy.trainer = nil
    src = copy
  end
  if extra then
    local copy, list = {}, {}
    for k, v in pairs(src) do copy[k] = v end
    for _, e in ipairs(src.vendor or {}) do list[#list + 1] = e end
    for _, e in ipairs(extra) do
      local dup = false
      for _, x in ipairs(list) do if x.id == e[1] then dup = true end end
      if not dup then list[#list + 1] = { id = e[1], name = lib and lib.GetSourceName and lib:GetSourceName(e[1]), zoneMap = e[3] } end
    end
    list.total = #list
    copy.vendor = list
    src = copy
  end
  local map, px, py = PlayerPos()
  local out = {}
  for _, kind in ipairs(KINDS) do
    local list = src[kind] or (kind == "trainer" and #visited > 0 and {} or nil)
      or (kind == "vendor" and fv and {} or nil)
    if list then
      local entries, droppedBogus = {}, 0
      for _, e in ipairs(list) do
        local x = { id = e.id, name = e.name }
        if kind == "container" then -- ids are items (lockboxes, clams, holiday gifts): no spawn place
          local cl = CONTAINER_LABELS[e.id]
          if cl then
            x.name = cl.name
            x.event = cl.event and true or nil
          else
            local iname = ns.ItemName and ns.ItemName(e.id) or nil
            x.name = (iname and not iname:find("^Item%d+$")) and iname or ("#" .. tostring(e.id))
          end
        elseif kind ~= "quest" then
          if kind == "drop" and BOGUS_DROP_NPCS[e.id] then
            x = nil
            droppedBogus = droppedBogus + 1
          end
          if x and (kind == "trainer" or kind == "vendor") and not Friendly(e.id) then x = nil end
          if x and kind == "trainer" and r and TrainerDisqualified(e.id, spell, r[1]) then x = nil end
          if x then
            local best, bestD
            for _, p in ipairs(Places(e.id)) do
              local d = Distance(p, map, px, py)
              if not best or d < bestD then best, bestD = p, d end
            end
            if not best and e.zoneMap then best = { uiMap = e.zoneMap } end -- zone only
            x.place, x.dist = best, bestD or 2e9
          end
        else
          local q = LibQuestieDB and LibQuestieDB.Quest and LibQuestieDB.Quest.name
          x.name = q and q(e.id) or x.name
        end
        if x then entries[#entries + 1] = x end
      end
      if kind == "trainer" then
        local seen = {}
        for _, e in ipairs(entries) do seen[e.id] = e end
        for _, v in ipairs(visited) do
          v.dist = Distance(v.place, map, px, py)
          if seen[v.id] then seen[v.id].visited, seen[v.id].place, seen[v.id].dist = true, v.place, v.dist
          else entries[#entries + 1] = v end
        end
      elseif kind == "vendor" then
        if fv then
          local fp = { uiMap = fv.map, x = fv.x or 50, y = fv.y or 50 }
          local fd = Distance(fp, map, px, py)
          local hit = false
          for _, e in ipairs(entries) do
            if e.id == fv.npc then e.visited, e.place, e.dist = true, fp, fd hit = true break end
          end
          if not hit then
            entries[#entries + 1] = { id = fv.npc or 0, name = fv.name, visited = true, place = fp, dist = fd }
          end
        end
      end
      table.sort(entries, function(a, b) return (a.dist or 0) < (b.dist or 0) end)
      if #entries > 0 then
        local adjTotal = math.max(0, (list.total or #entries) - droppedBogus)
        out[kind] = { total = math.max(adjTotal, #entries), list = entries }
      end
    end
  end
  return next(out) and out or nil
end

local function PlaceText(x)
  if not (x.place) then return x.name or ("#" .. x.id) end
  if not x.place.x then -- zone known, not the spot
    local info = x.place.uiMap and C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(x.place.uiMap)
    return info and info.name and ("%s (%s)"):format(x.name or ("#" .. x.id), info.name) or (x.name or ("#" .. x.id))
  end
  local zone = x.place.areaId and ZoneName(x.place.areaId)
  if not zone and x.place.uiMap and C_Map and C_Map.GetMapInfo then
    local info = C_Map.GetMapInfo(x.place.uiMap)
    zone = info and info.name
  end
  if x.visited then zone = (zone or "?") .. ", " .. L["visited"] end
  return ("%s (%s %d, %d)"):format(x.name or ("#" .. x.id), zone or "?", x.place.x, x.place.y)
end

-- Tooltip lines for a recipe's sources (nearest first, "and N more").
function ns.AddSourceLines(tooltip, spell)
  local src = ns.RecipeSources(spell)
  tooltip:AddLine(" ")
  if not src then
    tooltip:AddLine(L["Where to get it: unknown."], 0.6, 0.6, 0.6)
    return
  end
  tooltip:AddLine(L["Where to get it:"], 1, 0.82, 0)
  local lib = Lib()
  local recipeItem = lib and lib.GetRecipeItem and lib:GetRecipeItem(spell)
  for _, kind in ipairs(KINDS) do
    local s = src[kind]
    if s then
      local names = {}
      for i = 1, math.min(MAX_LIST, #s.list) do names[#names + 1] = PlaceText(s.list[i]) end
      local more = s.total - #names
      local right = table.concat(names, ", ") .. (more > 0 and (" " .. L["and %d more"]:format(more)) or "")
      if kind == "drop" and ns.DropRateText then
        local rate = ns.DropRateText(recipeItem, spell)
        if rate then right = right .. (" (~%s)"):format(rate) end
      end
      tooltip:AddDoubleLine(L[kind], right, 0.8, 0.8, 0.8, 1, 1, 1)
    end
  end
  if not NpcDB() then
    tooltip:AddLine(L["Install Questie for locations; TomTom for waypoints."], 0.6, 0.6, 0.6, true)
  elseif ns.HasWaypointNav() then
    tooltip:AddLine(L["Click: waypoint to the nearest one."], 0.5, 0.8, 1)
  end
end

-- Waypoint to the nearest known trainer/vendor/drop of a recipe (TomTom). Returns true if set.
function ns.WaypointRecipe(spell)
  local src = ns.RecipeSources(spell)
  local pick, zonePick
  for _, kind in ipairs(KINDS) do
    local s = src and src[kind]
    for _, x in ipairs(s and s.list or {}) do
      if x.place and x.place.uiMap then
        if type(x.place.x) == "number" and type(x.place.y) == "number" then
          if not pick or x.dist < pick.dist then pick = x end
        elseif not zonePick or x.dist < zonePick.dist then
          zonePick = x
        end
      end
    end
    if pick then break end -- trainer first, then vendor, then drop
  end
  if not pick then
    if zonePick then
      ns.Print(("%s: %s"):format(ns.SpellName(spell), PlaceText(zonePick)))
    else
      ns.Print(L["No known location for %s."]:format(ns.SpellName(spell)))
    end
    return false
  end
  if not ns.HasWaypointNav() then
    ns.Print(L["%s: %s. Install TomTom for a waypoint."]:format(ns.SpellName(spell), PlaceText(pick)))
    return false
  end
  local ok, via = ns.SetWaypoint(pick.place.uiMap, pick.place.x, pick.place.y, ("%s: %s"):format(ns.SpellName(spell), pick.name or ""))
  ns.Log(("waypoint: spell %d npc %d map %s via %s -> %s"):format(spell, pick.id, tostring(pick.place.uiMap), tostring(via or "none"), ok and "ok" or "error"))
  if ok then ns.Print(L["Waypoint: %s"]:format(PlaceText(pick))) end
  return ok
end

-- Quests that require a profession skill (QuestieDB): the Artisan quest of Cooking, First Aid
-- and Fishing requires 225 in it. One pass over every quest, in small batches across frames
-- (first call returns nil while it runs, then refreshes the window), indexed by "line:value".
local skillIndex, scanning = nil, false
local function ScanSkillQuests()
  local Q = LibQuestieDB and LibQuestieDB.Quest
  if scanning or not (Q and Q.GetAllIds and Q.requiredSkill) then return end
  scanning = true
  local ok, ids = pcall(Q.GetAllIds)
  ids = ok and ids or {}
  local index, i = {}, 1
  local function Step()
    local stop = math.min(#ids, i + 399)
    for k = i, stop do
      local okS, rs = pcall(Q.requiredSkill, ids[k])
      if okS and type(rs) == "table" and rs[1] and rs[2] then
        local key = rs[1] .. ":" .. rs[2]
        index[key] = index[key] or {}
        table.insert(index[key], ids[k])
      end
    end
    i = stop + 1
    if i <= #ids and C_Timer then
      C_Timer.After(0, Step)
    else
      skillIndex, scanning = index, false
      ns.Log(("quests: %d quest ids scanned for skill requirements"):format(#ids))
      ns.RequestRefresh()
    end
  end
  Step()
end

local function Band(a, b)
  if bit and bit.band then return bit.band(a, b) end
  local r, v = 0, 1
  while a > 0 and b > 0 do
    if a % 2 == 1 and b % 2 == 1 then r = r + v end
    a, b, v = math.floor(a / 2), math.floor(b / 2), v * 2
  end
  return r
end

-- Quests for the player's faction that need `value` in skill `line`: { { id, name, level,
-- npc, npcName, place, dist } }, nearest giver first. {} without Questie; nil while scanning.
function ns.SkillQuests(line, value)
  local Q = LibQuestieDB and LibQuestieDB.Quest
  if not (Q and Q.GetAllIds) then return {} end
  if not skillIndex then
    ScanSkillQuests()
    if not skillIndex then return nil end
  end
  local faction = UnitFactionGroup and UnitFactionGroup("player")
  local masks = LibQuestieDB.Enum and LibQuestieDB.Enum.factionRaceMasks
  local mine = masks and faction and masks[faction]
  local map, px, py = PlayerPos()
  local out = {}
  for _, id in ipairs(skillIndex[line .. ":" .. value] or {}) do
    local races = Q.requiredRaces and Q.requiredRaces(id)
    if not (mine and races and races ~= 0 and Band(races, mine) == 0) then
      local q = { id = id, name = Q.name and Q.name(id) or ("#" .. id), level = Q.requiredLevel and Q.requiredLevel(id) }
      local by = Q.startedBy and Q.startedBy(id)
      for _, npc in ipairs(type(by) == "table" and by[1] or {}) do
        if Friendly(npc) then
          for _, p in ipairs(Places(npc)) do
            local d = Distance(p, map, px, py)
            if not q.dist or d < q.dist then
              q.npc, q.place, q.dist = npc, p, d
              q.npcName = NpcDB() and NpcDB().name and NpcDB().name(npc)
            end
          end
        end
      end
      out[#out + 1] = q
    end
  end
  table.sort(out, function(a, b) return (a.dist or 2e9) < (b.dist or 2e9) end)
  return out
end

-- Waypoint to a specific NPC ID (used for Expert/Artisan rank trainers), via QuestieDB + TomTom.
function ns.NpcPlace(npcId)
  if not npcId then return nil end
  local map, px, py = PlayerPos()
  local best, bestD
  for _, p in ipairs(Places(npcId)) do
    local d = Distance(p, map, px, py)
    if not best or d < bestD then best, bestD = p, d end
  end
  return best
end

function ns.WaypointNpc(npcId, label, fallbackZone, fallbackPlace)
  local place = ns.NpcPlace(npcId) or fallbackPlace
  if not (place and place.uiMap and type(place.x) == "number" and type(place.y) == "number") then
    ns.Print(("%s (%s)"):format(label or ("#" .. tostring(npcId)), fallbackZone or "?"))
    return false
  end
  local where = PlaceText({ id = npcId, name = label, place = place })
  if not ns.HasWaypointNav() then
    ns.Print(L["%s: %s. Install TomTom for a waypoint."]:format(label or "?", where))
    return false
  end
  local ok = ns.SetWaypoint(place.uiMap, place.x, place.y, label or where)
  if ok then ns.Print(L["Waypoint: %s"]:format(where)) end
  return ok
end

-- Waypoint to a quest giver found by ns.SkillQuests.
function ns.WaypointQuest(q)
  if not (q and q.place and q.place.uiMap and type(q.place.x) == "number" and type(q.place.y) == "number") then
    ns.Print(L["No known location for %s."]:format(q and q.name or "?"))
    return false
  end
  local where = PlaceText({ id = q.npc, name = q.npcName, place = q.place })
  if not ns.HasWaypointNav() then
    ns.Print(L["%s: %s. Install TomTom for a waypoint."]:format(q.name, where))
    return false
  end
  local ok, via = ns.SetWaypoint(q.place.uiMap, q.place.x, q.place.y, ("%s: %s"):format(q.name, q.npcName or ""))
  ns.Log(("waypoint: quest %d npc %s via %s -> %s"):format(q.id, tostring(q.npc), tostring(via or "none"), ok and "ok" or "error"))
  if ok then ns.Print(L["Waypoint: %s"]:format(where)) end
  return ok
end
ns.SourcePlaceText = PlaceText

-- True when a merchant of your faction (or one seen on Forever) sells the recipe. Cached per
-- faction and invalidated when ForeverDB vendors/NPCs update.
function ns.HasFriendlyVendor(spell)
  local fac = (UnitFactionGroup and UnitFactionGroup("player")) or "?"
  if friendlyFac ~= fac then friendlyVendor, friendlyFac = {}, fac end
  local hit = friendlyVendor[spell]
  if hit ~= nil then return hit end
  hit = false
  local lib = Lib()
  local rid = lib and lib.GetRecipeItem and lib:GetRecipeItem(spell)
  local fv = rid and ns.ForeverDB and ns.ForeverDB.Vendor and ns.ForeverDB.Vendor(rid)
  if fv and FriendlyVendorObj(fv) then hit = true end
  local src = not hit and lib and lib.GetRecipeSources and lib:GetRecipeSources(spell)
  for _, e in ipairs(src and src.vendor or {}) do
    if Friendly(e.id) then hit = true break end
  end
  for _, e in ipairs(not hit and ns.EXTRA_VENDORS[spell] or {}) do
    if Friendly(e[1]) then hit = true break end
  end
  friendlyVendor[spell] = hit
  return hit
end
