-- Scan: profession skills, bags, bank. Defensive: API presence on 16001 is unverified.
local _, ns = ...
local Print = ns.Print

local ALL_PROF_LINES = { 164, 165, 171, 182, 185, 186, 197, 202, 333, 356, 393, 129 }
local function ProfLineByName(name)
  if not (name and ns.ProfName) then return nil end
  for _, line in ipairs(ALL_PROF_LINES) do
    if ns.ProfName(line) == name then return line end
  end
end

local function ScanProfessions()
  local out = {}
  if GetProfessions and GetProfessionInfo then
    for _, idx in pairs({ GetProfessions() }) do
      if idx then
        local name, icon, rank, maxRank, _, _, skillLine = GetProfessionInfo(idx)
        if name then out[name] = { rank = rank, max = maxRank, skillLine = skillLine, icon = icon } end
      end
    end
  elseif GetNumSkillLines and GetSkillLineInfo then
    -- Classic Era / TBC fallback: resolve localized profession name back to its skillLine ID.
    for i = 1, GetNumSkillLines() do
      local name, isHeader, _, rank, _, _, maxRank = GetSkillLineInfo(i)
      if not isHeader and name then
        local sl = ProfLineByName(name)
        out[name] = { rank = rank, max = maxRank, skillLine = sl }
      end
    end
  end
  return out
end

local function GetSlots(bag)
  if C_Container and C_Container.GetContainerNumSlots then
    return C_Container.GetContainerNumSlots(bag)
  end
  return GetContainerNumSlots and GetContainerNumSlots(bag) or 0
end

local function GetItem(bag, slot)
  if C_Container and C_Container.GetContainerItemInfo then
    local info = C_Container.GetContainerItemInfo(bag, slot)
    if info then return info.itemID, info.stackCount, info.isBound end
    return nil
  end
  if GetContainerItemInfo then
    local _, count, _, _, _, _, link = GetContainerItemInfo(bag, slot)
    if link then return tonumber(link:match("item:(%d+)")), count end
  end
end

-- Sums itemID -> count over a list of bag indexes; also returns { [itemID] = true }
-- for items whose every stack in those bags is already soulbound.
local function ScanBags(bags)
  local out, boundAny, unbound = {}, {}, {}
  for _, bag in ipairs(bags) do
    for slot = 1, GetSlots(bag) or 0 do
      local id, count, isBound = GetItem(bag, slot)
      if id then
        out[id] = (out[id] or 0) + (count or 1)
        if isBound then boundAny[id] = true else unbound[id] = true end
      end
    end
  end
  local bound = {}
  for id in pairs(boundAny) do
    if not unbound[id] then bound[id] = true end
  end
  return out, bound
end

local function BagIndexes()
  local list = {}
  local maxBag = ns.GetMaxPlayerBag and ns.GetMaxPlayerBag()
    or ((NUM_BAG_SLOTS or 4) + ((NUM_REAGENTBAG_SLOTS and NUM_REAGENTBAG_SLOTS > 0) and 1 or 0))
  for b = 0, maxBag do list[#list + 1] = b end
  return list
end

local function BankIndexes()
  local list = { BANK_CONTAINER or -1 }
  local rCount = ns.GetReagentBagCount and ns.GetReagentBagCount() or (NUM_REAGENTBAG_SLOTS or 0)
  local first = (Enum and Enum.BagIndex and Enum.BagIndex.BankBag_1)
    or ((NUM_BAG_SLOTS or 4) + rCount + 1)
  for b = first, first + (NUM_BANKBAGSLOTS or 6) - 1 do list[#list + 1] = b end
  return list
end

-- Specialization: modern API, else Classic talent tabs, else signature talent spells (Forever).
function ns.ScanSpec()
  if GetSpecialization and GetSpecializationInfo then
    local i = GetSpecialization()
    if i then
      local _, name, _, icon = GetSpecializationInfo(i)
      if name then return name, icon, i end
    end
  end
  if GetNumTalentTabs and GetTalentTabInfo then
    local bestName, bestIcon, bestPoints, bestIdx = nil, nil, 0, nil
    for t = 1, GetNumTalentTabs() or 0 do
      local r = { GetTalentTabInfo(t) }
      local name, icon, points
      if type(r[1]) == "string" then
        name, icon, points = r[1], r[2], r[3]       -- name, icon, pointsSpent, ...
      else
        name, icon, points = r[2], r[4], r[5]       -- id, name, description, icon, pointsSpent, ...
      end
      if type(points) == "number" and points > bestPoints then
        bestName, bestIcon, bestPoints, bestIdx = name, icon, points, t
      end
    end
    if bestName then return bestName, bestIcon, bestIdx end
  end
  if ns.GearScore and ns.GearScore.DetectSpecFromSpells and UnitClass then
    local _, class = UnitClass("player")
    local key = ns.GearScore.DetectSpecFromSpells(class)
    if key then return ns.GearScore.SpecLabel(key), nil, nil end
  end
end

-- Equipped items { [slot 1-19] = itemID } and links { [slot] = itemLink } (for random suffixes).
function ns.ScanEquipped()
  local out, links = {}, {}
  if not GetInventoryItemID then return out, links end
  for slot = 1, 19 do
    local id = GetInventoryItemID("player", slot)
    if id then
      out[slot] = id
      local link = GetInventoryItemLink and GetInventoryItemLink("player", slot)
      if link then links[slot] = link end
    end
  end
  return out, links
end

-- Current bag contents { [itemID] = count } (bank excluded).
function ns.ScanBagContents()
  local out = ScanBags(BagIndexes())
  return out
end

-- Equipped enchant IDs { [slot] = enchantID (0 = unenchanted) } for enchantable slots (incl. Neck on Forever).
local ENCHANT_SLOTS = { 2, 5, 8, 9, 10, 15, 16, 17 }
function ns.ScanEnchants()
  local out = {}
  if not GetInventoryItemLink then return out end
  for _, slot in ipairs(ENCHANT_SLOTS) do
    local link = GetInventoryItemLink("player", slot)
    if link then
      local ench = tonumber(link:match("item:%d+:(%d+)")) or 0
      out[slot] = ench
    end
  end
  return out
end

-- Equipped bag slot sizes { s1, s2, s3, s4 } (0 = empty bag slot).
function ns.ScanBagSizes()
  local out = {}
  for b = 1, (NUM_BAG_SLOTS or 4) do
    local family = C_Container and C_Container.GetContainerNumFreeSlots
      and select(2, C_Container.GetContainerNumFreeSlots(b))
    if (family or 0) == 0 then out[b] = GetSlots(b) or 0 end -- skip quivers, soul/profession bags
  end
  return out
end

function ns.ScanAll()
  if not (ComradeCraftDB and ComradeCraftDB.chars) then return end
  local c = ns.CharData()
  c.spec, c.specIcon, c.specIdx = ns.ScanSpec()
  c.equipped, c.equippedLinks = ns.ScanEquipped()
  c.enchants = ns.ScanEnchants()
  c.bagSizes = ns.ScanBagSizes()
  c.professions = ScanProfessions()
  c.bags, c.bound = ScanBags(BagIndexes())
  c.updated = time()
  ns.RequestRefresh()
end

-- Restores dynamically discovered Forever custom recipes into ns.Recipes on load.
local function LoadCustomRecipes()
  if not (ComradeCraftDB and ComradeCraftDB.customRecipes and ns.Recipes) then return end
  for id, r in pairs(ComradeCraftDB.customRecipes) do
    if not ns.Recipes[id] and type(r) == "table" and r[1] and r[7] then ns.Recipes[id] = r end
  end
  if ns.InvalidateProducers then ns.InvalidateProducers() end
end
ns.LoadCustomRecipes = LoadCustomRecipes

local function OpenProfessionLineAndRank()
  local T = C_TradeSkillUI
  if not T then return nil, nil end
  for _, fn in ipairs({ "GetChildProfessionInfo", "GetBaseProfessionInfo" }) do
    if T[fn] then
      local ok, info = pcall(T[fn])
      if ok and info and (info.professionID or info.parentProfessionID) then
        local line = info.parentProfessionID or info.professionID
        if info.skillLevel and info.skillLevel > 0 then return line, info.skillLevel end
      end
    end
  end
end

-- Discovers a custom/new Forever recipe via C_TradeSkillUI.GetRecipeSchematic and saves it.
local function DiscoverRecipe(id, info, line, rank)
  local T = C_TradeSkillUI
  if not (T and T.GetRecipeSchematic and line) then return nil end
  local ok, sch = pcall(T.GetRecipeSchematic, id, false)
  if not (ok and type(sch) == "table") then return nil end
  local reag = {}
  for _, slot in ipairs(sch.reagentSlotSchematics or {}) do
    local first = slot.reagents and slot.reagents[1]
    if slot.required ~= false and first and first.itemID and (slot.quantityRequired or 0) > 0 then
      reag[#reag + 1] = first.itemID
      reag[#reag + 1] = slot.quantityRequired
    end
  end
  if #reag == 0 then return nil end
  rank = rank or 1
  local diff = info and info.relativeDifficulty
  local yellow, grey
  if diff == 0 then yellow, grey = rank + 15, rank + 35
  elseif diff == 1 then yellow, grey = math.max(1, rank - 5), rank + 20
  elseif diff == 2 then yellow, grey = math.max(1, rank - 15), rank + 10
  elseif diff == 3 then yellow, grey = 1, rank
  else yellow, grey = rank + 10, rank + 25 end
  local row = { line, yellow, grey, 1, sch.outputItemID or 0, math.max(1, sch.quantityMin or 1), reag }
  ComradeCraftDB.customRecipes = ComradeCraftDB.customRecipes or {}
  ComradeCraftDB.customRecipes[id] = row
  ns.Recipes[id] = row
  if ns.InvalidateProducers then ns.InvalidateProducers() end
  return row
end

-- Applies saved live-observed Forever recipe difficulty bounds ({ y, g } or legacy { [1], [2] }) on startup/sync.
-- Client build number now, and the build Data/Recipes.lua was generated from.
function ns.ClientBuild()
  return GetBuildInfo and tonumber((select(2, GetBuildInfo()))) or nil
end
function ns.DataBuild()
  return tonumber(tostring(ns.RecipesBuild or ""):match("(%d+)$"))
end

-- A bound seen in game counts only if seen on a build at least as new as our data: a hotfix
-- (Coarse Grinding Stone grey 75 -> 90) must not be undone by an older observation.
function ns.BoundIsCurrent(b)
  local data = ns.DataBuild()
  return not data or (type(b) == "table" and tonumber(b.b) and tonumber(b.b) >= data) or false
end

-- Keep the source thresholds/reagents for rollback. For custom recipes the source row
-- is also a SavedVariable sent to other players, so never write an overlay into it.
local calibrated = {}
local function EnsureCalibratedView(id, r)
  if calibrated[id] ~= r then
    local view = { baseRecipe = r }
    for k, v in pairs(r) do view[k] = v end
    calibrated[id], ns.Recipes[id] = view, view
    return view
  end
  return r
end

local function SetLiveBounds(id, r, y, g)
  r = EnsureCalibratedView(id, r)
  r[2], r[3] = y, g
end

local function ExtractSchematicReagents(sch)
  local byId, ids = {}, {}
  for _, slot in ipairs(type(sch) == "table" and sch.reagentSlotSchematics or {}) do
    local first = slot.reagents and slot.reagents[1]
    if slot.required ~= false and first and first.itemID and (slot.quantityRequired or 0) > 0 then
      local rid = tonumber(first.itemID)
      local rq = math.floor(tonumber(slot.quantityRequired) or 0)
      if rid and rid > 0 and rq > 0 then
        if not byId[rid] then ids[#ids + 1] = rid end
        byId[rid] = (byId[rid] or 0) + rq
      end
    end
  end
  table.sort(ids)
  local reag = {}
  for i = 1, #ids do
    reag[#reag + 1] = ids[i]
    reag[#reag + 1] = byId[ids[i]]
  end
  return reag, byId
end

local function ReagentsMatch(existing, liveById)
  local exById, nEx, nLive = {}, 0, 0
  if type(existing) == "table" then
    for i = 1, #existing, 2 do
      local rid, rq = tonumber(existing[i]), tonumber(existing[i + 1])
      if rid and rid > 0 and rq and rq > 0 then
        if not exById[rid] then nEx = nEx + 1 end
        exById[rid] = (exById[rid] or 0) + rq
      end
    end
  end
  for rid, rq in pairs(liveById or {}) do
    nLive = nLive + 1
    if exById[rid] ~= rq then return false end
  end
  return nEx == nLive
end

local function ApplyPatchToView(id, r, patch)
  if not (r and type(patch) == "table") then return end
  local view = EnsureCalibratedView(id, r)
  local outChanged = false
  if type(patch.reagents) == "table" and #patch.reagents >= 2 then
    view[7] = patch.reagents
  end
  if tonumber(patch.qMin) and tonumber(patch.qMin) > 0 then
    view[6] = math.floor(tonumber(patch.qMin))
    view.qMin = view[6]
  end
  if tonumber(patch.qMax) and tonumber(patch.qMax) > 0 then
    view.qMax = math.max(view[6] or 1, math.floor(tonumber(patch.qMax)))
  end
  if tonumber(patch.outItem) and tonumber(patch.outItem) > 0 and view[5] ~= math.floor(tonumber(patch.outItem)) then
    view[5] = math.floor(tonumber(patch.outItem))
    outChanged = true
  end
  return outChanged
end

local function ApplyForeverRecipePatches()
  if not (ComradeCraftDB and ns.Recipes) then return 0 end
  local patches = ComradeCraftDB.foreverRecipePatches
  if type(patches) ~= "table" then return 0 end
  local nApplied, outChanged = 0, false
  for id, patch in pairs(patches) do
    local r = ns.Recipes[id]
    if r and type(patch) == "table" and ns.BoundIsCurrent(patch) then
      if ApplyPatchToView(id, r, patch) then outChanged = true end
      nApplied = nApplied + 1
    end
  end
  if outChanged and ns.InvalidateProducers then ns.InvalidateProducers() end
  return nApplied
end
ns.ApplyForeverRecipePatches = ApplyForeverRecipePatches

-- Live schematic verification for EVERY known recipe (even when already in ns.Recipes[id]):
-- captures WoW Forever 1.60.1 reagent or quantityMin/quantityMax diffs into ComradeCraftDB.foreverRecipePatches[id].
local function VerifyRecipeSchematic(id, r)
  local T = C_TradeSkillUI
  if not (T and T.GetRecipeSchematic and r and id) then return false end
  local ok, sch = pcall(T.GetRecipeSchematic, id, false)
  if not (ok and type(sch) == "table") then return false end
  local liveReag, liveById = ExtractSchematicReagents(sch)
  local qMin = tonumber(sch.quantityMin)
  local qMax = tonumber(sch.quantityMax)
  local outItem = tonumber(sch.outputItemID)
  if qMin and qMin > 0 then
    qMin = math.floor(qMin)
    qMax = (qMax and qMax >= qMin) and math.floor(qMax) or qMin
  else
    qMin, qMax = nil, nil
  end
  local reagDiff = (#liveReag >= 2) and (not ReagentsMatch(r[7], liveById))
  local curMin = tonumber(r.qMin or r[6]) or 1
  local curMax = tonumber(r.qMax or r[6]) or curMin
  local qtyDiff = (qMin ~= nil) and (qMin ~= curMin or qMax ~= curMax)
  local outDiff = (outItem ~= nil and outItem > 0 and (tonumber(r[5]) or 0) > 0 and outItem ~= tonumber(r[5]))
  if not (reagDiff or qtyDiff or outDiff) then return false end

  local patch = {
    reagents = (#liveReag >= 2) and liveReag or r[7],
    qMin = qMin or curMin,
    qMax = qMax or curMax,
    outItem = (outItem and outItem > 0) and outItem or r[5],
    b = ns.ClientBuild(),
    t = time(),
  }
  if ComradeCraftDB then
    ComradeCraftDB.foreverRecipePatches = ComradeCraftDB.foreverRecipePatches or {}
    ComradeCraftDB.foreverRecipePatches[id] = patch
  end
  local changedOut = ApplyPatchToView(id, r, patch)
  if changedOut and ns.InvalidateProducers then ns.InvalidateProducers() end
  return true, patch
end
ns.VerifyRecipeSchematic = VerifyRecipeSchematic

local function LoadRecipeBounds()
  if not (ComradeCraftDB and ns.Recipes) then return end
  local bounds = ComradeCraftDB.recipeBounds or {}
  local patches = ComradeCraftDB.foreverRecipePatches or {}
  for id, view in pairs(calibrated) do
    local hasB = bounds[id] and ns.BoundIsCurrent(bounds[id])
    local hasP = patches[id] and ns.BoundIsCurrent(patches[id])
    if ns.Recipes[id] ~= view or not (hasB or hasP) then
      if ns.Recipes[id] == view then ns.Recipes[id] = view.baseRecipe end
      calibrated[id] = nil
    end
  end
  for id, b in pairs(bounds) do
    local r = ns.Recipes[id]
    if r and type(b) == "table" and ns.BoundIsCurrent(b) then
      local y = b.y or b[1]
      local g = b.g or b[2]
      local base = r.baseRecipe or r
      SetLiveBounds(id, r, y and y > 0 and y or base[2], g and g > 0 and g or base[3])
    end
  end
  ApplyForeverRecipePatches()
end
ns.ApplyRecipeBounds = LoadRecipeBounds

-- Refines yellow/grey bounds for ANY recipe observed live in WoW Forever's profession window.
local function ObserveRecipeBound(id, r, diff, rank)
  if not (r and diff and rank and rank > 0) then return end
  local y, g = r[2], r[3]
  local ny, ng = y, g
  if diff == 0 and rank >= y then
    ny = rank + 1
    ng = math.max(g, ny + 15)
  elseif diff == 1 and rank < y then
    ny = rank
  elseif diff == 2 and rank < y then
    ny = math.max(1, rank - 10)
  elseif diff == 3 and rank < g then
    ng = rank
    ny = math.min(y, rank)
  end
  if ny ~= y or ng ~= g then
    ComradeCraftDB.recipeBounds = ComradeCraftDB.recipeBounds or {}
    local prev = ComradeCraftDB.recipeBounds[id]
    local curPrev = prev and ns.BoundIsCurrent(prev) and prev or nil
    if curPrev and ns.ForeverDB then ns.ForeverDB.MarkLegacy() end -- the first scan can precede login
    local b = { b = ns.ClientBuild() }
    -- Only record the half(ves) actually confirmed by this live observation; preserve any
    -- previously stored half with its original provenance rather than asserting static defaults.
    if ny ~= y then
      b.y = ny
    elseif curPrev and (curPrev.y or curPrev[1]) then
      b.y = curPrev.y or curPrev[1]
      b.py, b.legacyY = curPrev.py or curPrev.peer, curPrev.legacyY
    end
    if ng ~= g then
      b.g = ng
    elseif curPrev and (curPrev.g or curPrev[2]) then
      b.g = curPrev.g or curPrev[2]
      b.pg, b.legacyG = curPrev.pg or curPrev.peer, curPrev.legacyG
    end
    ComradeCraftDB.recipeBounds[id] = b
    SetLiveBounds(id, r, ny, ng)
  end
end

-- Known recipes of the open profession window, keyed by skill line (static + Forever custom).
local function ScanKnownRecipes()
  if not (ComradeCraftDB and ComradeCraftDB.chars) then return end
  LoadCustomRecipes()
  LoadRecipeBounds()
  local T = C_TradeSkillUI
  local found = {}
  if T and T.GetAllRecipeIDs and T.GetRecipeInfo then
    if T.IsTradeSkillLinked and T.IsTradeSkillLinked() then return end
    if T.IsTradeSkillGuild and T.IsTradeSkillGuild() then return end
    local openLine, openRank = OpenProfessionLineAndRank()
    for _, id in ipairs(T.GetAllRecipeIDs() or {}) do
      local info = T.GetRecipeInfo(id)
      if info and info.learned then
        local existing = ns.Recipes[id]
        local r = existing or DiscoverRecipe(id, info, openLine, openRank)
        if r then
          -- Always verify live C_TradeSkillUI.GetRecipeSchematic reagents & quantityMin/Max even when ns.Recipes[id] exists!
          if existing then VerifyRecipeSchematic(id, r) end
          r = ns.Recipes[id] or r
          -- Active Forever calibration: update yellow/grey thresholds from live client difficulty.
          if openRank then ObserveRecipeBound(id, r, info.relativeDifficulty, openRank) end
          found[r[1]] = found[r[1]] or {}
          found[r[1]][id] = true
        end
      end
    end
  elseif GetNumTradeSkills and GetTradeSkillInfo and GetTradeSkillRecipeLink then
    if IsTradeSkillLinked and IsTradeSkillLinked() then return end
    if IsTradeSkillGuild and IsTradeSkillGuild() then return end
    for i = 1, GetNumTradeSkills() or 0 do
      local _, kind = GetTradeSkillInfo(i)
      if kind and kind ~= "header" and kind ~= "subheader" then
        local link = GetTradeSkillRecipeLink(i)
        local id = type(link) == "string" and tonumber(link:match("enchant:(%d+)") or link:match("spell:(%d+)"))
        local r = id and ns.Recipes[id]
        if r then
          found[r[1]] = found[r[1]] or {}
          found[r[1]][id] = true
        end
      end
    end
  elseif GetNumCrafts and GetCraftInfo and GetCraftRecipeLink then
    for i = 1, GetNumCrafts() or 0 do
      local _, _, kind = GetCraftInfo(i)
      if kind and kind ~= "header" then
        local link = GetCraftRecipeLink(i)
        local id = type(link) == "string" and tonumber(link:match("enchant:(%d+)") or link:match("spell:(%d+)"))
        local r = id and ns.Recipes[id]
        if r then
          found[r[1]] = found[r[1]] or {}
          found[r[1]][id] = true
        end
      end
    end
  else
    return
  end
  local c = ns.CharData()
  c.known = c.known or {}
  local best, most = nil, 0
  for line, set in pairs(found) do
    c.known[line] = set
    if c.knownPartial then c.knownPartial[line] = nil end
    local n = 0
    for _ in pairs(set) do n = n + 1 end
    if n > most then best, most = line, n end
  end
  ns.openLine = best -- the open profession, for the step panel (Tracker.lua)
  c.professions = ScanProfessions()
  ns.RequestRefresh()
end

local function ScanBank()
  if not (ComradeCraftDB and ComradeCraftDB.chars) then return end
  local c = ns.CharData()
  c.bank, c.bankBound = ScanBags(BankIndexes())
  c.updated = time()
  ns.RequestRefresh()
end

-- Inbox items waiting to be looted: counted as owned so the group doesn't double-farm/buy them.
local function ScanInbox()
  if not (ComradeCraftDB and ComradeCraftDB.chars and GetInboxNumItems) then return end
  local out, lots = {}, {}
  local n = GetInboxNumItems() or 0
  for i = 1, n do
    local cod, daysLeft
    if GetInboxHeaderInfo then cod, daysLeft = select(6, GetInboxHeaderInfo(i)) end
    local lot = { e = type(daysLeft) == "number" and math.floor(time() + daysLeft * 86400) or nil, items = {} }
    for a = 1, (type(cod) == "number" and cod > 0) and 0 or (ATTACHMENTS_MAX_RECEIVE or 16) do -- unpaid C.O.D.
      local id, count
      if GetInboxItem then
        local _, itemID, _, qty = GetInboxItem(i, a)
        if type(itemID) == "number" then id, count = itemID, qty end
      end
      if not id and GetInboxItemLink then
        local link = GetInboxItemLink(i, a)
        id = link and tonumber(link:match("item:(%d+)"))
        if id and GetInboxItem then local _, _, _, qty = GetInboxItem(i, a) count = qty end
      end
      if id then
        out[id] = (out[id] or 0) + (count or 1)
        lot.items[id] = (lot.items[id] or 0) + (count or 1)
      end
    end
    if next(lot.items) then lots[#lots + 1] = lot end
  end
  local c = ns.CharData()
  c.mail = next(out) and out or nil
  c.mailLots = lots[1] and lots or nil
  c.updated = time()
  ns.RequestRefresh()
end

-- Drops inbox items whose mail has expired (returned or deleted) since the last mailbox visit.
-- Mail scanned before expiries were stored (no c.mailLots) is kept until the next visit.
function ns.PruneMail(c)
  if not (c and c.mailLots) then return end
  local now, keep, mail = time(), {}, {}
  for _, lot in ipairs(c.mailLots) do
    if not lot.e or lot.e > now then
      keep[#keep + 1] = lot
      for id, k in pairs(lot.items or {}) do mail[id] = (mail[id] or 0) + k end
    end
  end
  if #keep == #c.mailLots then return end
  c.mailLots, c.mail, c.updated = keep[1] and keep or nil, next(mail) and mail or nil, now
end

-- Captures live lowest unit buyout prices while browsing the AH (modern & classic APIs).
-- `prev` keeps the price from before this scan (deal benchmark); `exact` buyouts (item or
-- commodity search) beat a browse minPrice, which may be a bid.
-- Last unfiltered AH name search ({ text = lowercase, exact, t }), set by the hooks below.
local ahQuery

local ahMissingTimer = nil
local function QueueAHMissingRefresh()
  if not ns.RequestRefresh then return end
  if not (C_Timer and C_Timer.NewTimer) then return ns.RequestRefresh() end
  if ahMissingTimer and ahMissingTimer.Cancel then ahMissingTimer:Cancel() end
  ahMissingTimer = C_Timer.NewTimer(2.0, function()
    ahMissingTimer = nil
    ns.RequestRefresh()
  end)
end

-- After a search whose results are complete: a watched recipe item (ns.ahRecipeItems) whose name
-- matches the search but is absent from `present` is marked unlisted for a day.
local function MarkAHMissing(present)
  local q = ahQuery
  if not (q and ComradeCraftDB) or time() - q.t > 30 or ns.IsNeutralAH() then return end
  ahQuery = nil -- consume one-shot search so subsequent addon/background pages never re-match it!
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  ComradeCraftDB.ahMissing = ComradeCraftDB.ahMissing or {}
  local miss, now, changed = ComradeCraftDB.ahMissing, time(), false
  for id, t in pairs(miss) do
    if type(t) ~= "number" or now - t >= ns.AH_MISSING_TTL then miss[id] = nil end
  end
  for item, spell in pairs(ns.ahRecipeItems or {}) do
    local itemName = get and get(item)
    -- Only fall back to the taught spell's name on substring searches: on exact searches,
    -- searching the product ("Shadow Oil") must not blacklist uncached "Recipe: Shadow Oil".
    local name = itemName or (not q.exact and ((C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spell))
      or (GetSpellInfo and GetSpellInfo(spell))))
    name = type(name) == "string" and name:lower()
    local match = name and (q.exact and name == q.text or not q.exact and name:find(q.text, 1, true))
    if match and not present[item] and not miss[item] then miss[item], changed = now, true end
  end
  if changed then QueueAHMissingRefresh() end
end

-- Standalone L2 depth book (top-5 price/qty levels) bounded to <= 250 items.
local MAX_AH_BOOK = 250
local function RecordAHBookLevels(item, levels)
  if not (ComradeCraftDB and type(item) == "number" and item > 0 and type(levels) == "table" and #levels > 0)
    or ns.IsNeutralAH() then return end
  ComradeCraftDB.ahBook = ComradeCraftDB.ahBook or {}
  local dbBook = ComradeCraftDB.ahBook
  if not dbBook[item] then
    local n = 0
    for _ in pairs(dbBook) do n = n + 1 end
    while n >= MAX_AH_BOOK do
      local oldId, oldT
      for id, e in pairs(dbBook) do
        local et = type(e) == "table" and tonumber(e.t) or 0
        if not oldId or et < oldT then oldId, oldT = id, et end
      end
      if not oldId then break end
      dbBook[oldId] = nil
      n = n - 1
    end
  end
  local top5, totalQty = {}, 0
  for i = 1, #levels do
    local lv = levels[i]
    if lv and lv.price and lv.price > 0 and lv.qty and lv.qty > 0 then
      totalQty = totalQty + lv.qty
      if #top5 < 5 then
        top5[#top5 + 1] = { price = math.floor(lv.price), qty = math.floor(lv.qty) }
      end
    end
  end
  if #top5 == 0 then return end
  local p1, q1 = top5[1].price, top5[1].qty
  local p2 = top5[2] and top5[2].price or p1
  dbBook[item] = { p1 = p1, q1 = q1, p2 = p2, qty = totalQty, t = time(), levels = top5 }
end
ns.RecordAHBookLevels = RecordAHBookLevels

-- n: listings of the item in a browse result (crowding for ns.SaleCap), nil when unknown.
local function RecordAHPrice(item, unitPrice, exact, n)
  if not (ComradeCraftDB and item and unitPrice and unitPrice > 0) or ns.IsNeutralAH() then return end
  if ns.RecordVendorSell then ns.RecordVendorSell(item) end
  local miss = ComradeCraftDB.ahMissing
  if miss and miss[item] then
    miss[item] = nil
    QueueAHMissingRefresh()
  end
  ComradeCraftDB.ahPrices = ComradeCraftDB.ahPrices or {}
  local cur = ComradeCraftDB.ahPrices[item]
  local now = time()
  local fresh = cur and (now - (cur.t or 0)) <= 60
  if fresh and cur.exact and not exact then return end
  if not fresh or unitPrice < (cur.price or 0) or (exact and not cur.exact) then
    local prev, prevT = cur and cur.prev, cur and cur.prevT
    if cur and not fresh then prev, prevT = cur.price, cur.t end
    ComradeCraftDB.ahPrices[item] = { price = math.floor(unitPrice), t = now,
      prev = prev, prevT = prevT, exact = exact or nil, n = n or (fresh and cur.n) or nil }
  elseif n then
    cur.n = n
  end
end

local detectPriceTimer = nil
local function ScheduleDetectPriceSource(recordedAny)
  if not (C_Timer and C_Timer.NewTimer) then
    return ns.DetectPriceSource(recordedAny)
  end
  if detectPriceTimer and detectPriceTimer.Cancel then detectPriceTimer:Cancel() end
  detectPriceTimer = C_Timer.NewTimer(0.35, function()
    detectPriceTimer = nil
    ns.DetectPriceSource(recordedAny)
  end)
end

local function ScanAHBrowse(added)
  if not (C_AuctionHouse and C_AuctionHouse.GetBrowseResults) then return end
  local res
  if type(added) == "table" then
    res = added
  else
    local ok, r = pcall(C_AuctionHouse.GetBrowseResults)
    if not (ok and type(r) == "table") then return end
    res = r
  end
  local recordedAny = false
  for _, e in ipairs(res) do
    local id = e.itemKey and e.itemKey.itemID
    if id and e.minPrice and e.minPrice > 0 then
      RecordAHPrice(id, e.minPrice, nil, type(e.totalQuantity) == "number" and e.totalQuantity or nil)
      recordedAny = true
    end
  end
  local full = C_AuctionHouse.HasFullBrowseResults
  if full then
    local okF, isFull = pcall(full)
    if okF and isFull then
      local all = res
      if type(added) == "table" then
        local okAll, fullRes = pcall(C_AuctionHouse.GetBrowseResults)
        if okAll and type(fullRes) == "table" then all = fullRes end
      end
      local present = {}
      for _, e in ipairs(all) do
        local id = e.itemKey and e.itemKey.itemID
        if id then present[id] = true end
      end
      MarkAHMissing(present)
    end
  end
  if recordedAny or not ns.PriceSource then
    if type(added) == "table" then
      ScheduleDetectPriceSource(recordedAny)
    else
      ns.DetectPriceSource(recordedAny)
    end
  end
end

-- Commodity search: results come sorted by unit price; capture lowest buyout, top-5 depth levels,
-- vendor sell price, and feed the standalone LIFO demand engine.
local function ScanAHCommodity(itemID)
  local C = C_AuctionHouse
  local f = C and C.GetCommoditySearchResultInfo
  if not (f and itemID) then return end
  if ns.RecordVendorSell then ns.RecordVendorSell(itemID) end
  local num = 1
  if C.GetNumCommoditySearchResults then
    local okN, n = pcall(C.GetNumCommoditySearchResults, itemID)
    if okN and type(n) == "number" and n > 0 then num = math.min(n, 200) end
  end
  local byPrice, prices, rawBuckets, totalQty, bestPrice = {}, {}, {}, 0, nil
  for i = 1, num do
    local ok, r = pcall(f, itemID, i)
    if ok and type(r) == "table" and type(r.unitPrice) == "number" and r.unitPrice > 0 then
      local up = math.floor(r.unitPrice)
      local q = math.max(1, math.floor(tonumber(r.quantity) or 1))
      if not bestPrice or up < bestPrice then bestPrice = up end
      if not byPrice[up] then prices[#prices + 1] = up end
      byPrice[up] = (byPrice[up] or 0) + q
      totalQty = totalQty + q
      rawBuckets[#rawBuckets + 1] = { unitPrice = up, quantity = q }
    end
  end
  if bestPrice then
    table.sort(prices)
    local levels = {}
    for i = 1, #prices do
      local p = prices[i]
      levels[i] = { price = p, qty = byPrice[p] }
    end
    RecordAHPrice(itemID, bestPrice, true, totalQty > 0 and totalQty or nil)
    RecordAHBookLevels(itemID, levels)
    if ns.Demand and ns.Demand.ObserveCommodity then
      ns.Demand.ObserveCommodity(itemID, rawBuckets)
    end
    ns.DetectPriceSource(true)
  end
end

-- Item search: lowest single-item buyout, top-5 depth levels, vendor sell price, and LIFO lot observation.
local function ScanAHItemSearch(itemKey)
  local C = C_AuctionHouse
  if not (C and C.GetNumItemSearchResults and C.GetItemSearchResultInfo
    and type(itemKey) == "table" and itemKey.itemID) then return end
  local itemID = itemKey.itemID
  if ns.RecordVendorSell then ns.RecordVendorSell(itemID) end
  local okN, n = pcall(C.GetNumItemSearchResults, itemKey)
  local best, bestAny, byPrice, prices, lots, totalQty = nil, nil, {}, {}, {}, 0
  for i = 1, (okN and type(n) == "number") and math.min(n, 200) or 0 do
    local ok, r = pcall(C.GetItemSearchResultInfo, itemKey, i)
    local b = ok and type(r) == "table" and r.buyoutAmount
    if type(b) == "number" and b > 0 then
      local q = math.max(1, math.floor(tonumber(r.quantity) or 1))
      local up = math.floor(b / q)
      if up > 0 then
        if q <= 1 and (not best or b < best) then best = b end
        if not bestAny or up < bestAny then bestAny = up end
        if not byPrice[up] then prices[#prices + 1] = up end
        byPrice[up] = (byPrice[up] or 0) + q
        totalQty = totalQty + q
        if type(r.auctionID) == "number" and r.auctionID > 0 then
          lots[#lots + 1] = { auctionID = r.auctionID, unitPrice = up, quantity = q, timeLeft = r.timeLeft }
        end
      end
    end
  end
  local chosen = best or bestAny
  if chosen then
    table.sort(prices)
    local levels = {}
    for i = 1, #prices do
      local p = prices[i]
      levels[i] = { price = p, qty = byPrice[p] }
    end
    RecordAHPrice(itemID, chosen, true, totalQty > 0 and totalQty or nil)
    RecordAHBookLevels(itemID, levels)
    if #lots > 0 and ns.Demand and ns.Demand.ObserveItemLots then
      ns.Demand.ObserveItemLots(itemID, lots)
    end
    ns.DetectPriceSource(true)
  end
end

local function ScanAHClassic()
  if not (GetNumAuctionItems and GetAuctionItemInfo) then return end
  local n, total = GetNumAuctionItems("list")
  n = n or 0
  local present = {}
  for i = 1, math.min(n, 200) do
    local _, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, _, itemID = GetAuctionItemInfo("list", i)
    if itemID then present[itemID] = true end
    if itemID and buyout and buyout > 0 and count and count > 0 then
      RecordAHPrice(itemID, buyout / count)
    end
  end
  -- Only one page holding every result proves an item is not listed.
  if total and n >= total and n <= 200 then MarkAHMissing(present) end
  ns.DetectPriceSource()
end
-- Unfiltered name searches only: a level, quality, category or "usable" filter could hide the pattern.
if hooksecurefunc and type(QueryAuctionItems) == "function" then
  hooksecurefunc("QueryAuctionItems", function(name, minLevel, maxLevel, page, isUsable, quality, getAll, exact, filterData)
    local text = type(name) == "string" and name:lower() or ""
    local plain = text ~= "" and (tonumber(page) or 0) == 0 and not isUsable and not getAll
      and (tonumber(quality) or 0) <= 0 and (tonumber(minLevel) or 0) == 0 and (tonumber(maxLevel) or 0) == 0
      and filterData == nil
    ahQuery = plain and { text = text, exact = exact and true or nil, t = time() } or nil
  end)
end
-- Browse filters (Enum.AuctionHouseFilter, numbers as on the modern client) that can hide a
-- pattern: usable/uncollected/upgrades only, or a quality left unticked.
local function AHF(name, n)
  local e = Enum and Enum.AuctionHouseFilter
  return e and e[name] or n
end
function ns.BrowseFiltersHide(filters)
  if type(filters) ~= "table" then return false, false end
  local set = {}
  for _, f in ipairs(filters) do set[f] = true end
  if set[AHF("UncollectedOnly", 0)] or set[AHF("UsableOnly", 1)] or set[AHF("UpgradesOnly", 2)] then return true end
  local quality = { AHF("CommonQuality", 5), AHF("UncommonQuality", 6), AHF("RareQuality", 7), AHF("EpicQuality", 8) }
  local anyQ = set[AHF("PoorQuality", 4)] or false
  for _, q in ipairs(quality) do anyQ = anyQ or set[q] or false end
  if anyQ then
    for _, q in ipairs(quality) do if not set[q] then return true end end
  end
  return false, set[AHF("ExactMatch", 3)] or false
end
-- Opt-in Background AH Pricer (read-only SendSearchQuery while AuctionHouseFrame is open,
-- default OFF, strict single-in-flight response lock, >= 2.0s spacing <= 0.5 q/s,
-- 2-strike timeout & throttle-drop 60s circuit breaker, 8s/12s yield on player or external AH traffic).
local AUTO_PRICE_INTERVAL = 2.0 -- <= 0.50 queries/sec (safe below Blizzard server soft-throttle)
local AUTO_PRICE_TICK = 0.5
local AUTO_PRICE_STALE_SEC = 1800 -- 30m staleness refresh threshold
local AUTO_PRICE_YIELD_SEC = 8.0
local AUTO_PRICE_REPLICATE_YIELD_SEC = 12.0
local AUTO_PRICE_INFLIGHT_TIMEOUT = 6.0
local AUTO_PRICE_BREAKER_SEC = 60.0
local AUTO_PRICE_QUEUED_YIELD_SEC = 10.0
local AUTO_PRICE_MAX_TIMEOUTS = 2
local autoAHOpen, autoYieldUntil, autoInFlight, autoElapsed = false, 0, false, 0
local autoQueue, autoCursor, autoTotal, autoTried, autoHookedFrame = {}, 0, 0, {}, nil

local function MonoNow(override)
  return tonumber(override) or (GetTime and GetTime()) or time()
end

-- Idempotent shared cross-addon AH throttle governor (works 100% standalone or with other AH addons).
local function EnsureAHThrottle()
  local g = _G.ComradeAHThrottle
  if type(g) == "table" and type(g.CanQuery) == "function" then return g end
  g = {
    MINOR = 1,
    minSpacingSec = AUTO_PRICE_INTERVAL,
    lastQueryAt = 0,
    inFlightOwner = nil,
    inFlightItem = nil,
    inFlightSince = 0,
    inFlightTimeoutSec = AUTO_PRICE_INFLIGHT_TIMEOUT,
    yieldUntil = 0,
    trippedUntil = 0,
    consecTimeouts = 0,
    lastTripReason = nil,
  }
  -- Dual colon/dot-safe methods so both `g:Method(...)` and `g.Method(...)` work across shared addons.
  local function IsBlizzReady()
    local C = _G.C_AuctionHouse
    if type(C) == "table" and type(C.IsThrottledMessageSystemReady) == "function" then
      return C.IsThrottledMessageSystemReady() ~= false
    end
    return true
  end
  function g.IsTripped(a1, a2)
    local now = (a1 == g) and a2 or a1
    local t = tonumber(now) or MonoNow()
    if g.trippedUntil and t < g.trippedUntil then
      return true, g.trippedUntil - t, g.lastTripReason or "throttled"
    end
    return false, 0, nil
  end
  function g.Trip(a1, a2, a3, a4)
    local sec, reason, now
    if a1 == g then sec, reason, now = a2, a3, a4 else sec, reason, now = a1, a2, a3 end
    local t = tonumber(now) or MonoNow()
    local dur = tonumber(sec) or AUTO_PRICE_BREAKER_SEC
    local untilT = t + dur
    if untilT > (g.trippedUntil or 0) then g.trippedUntil = untilT end
    g.lastTripReason = reason or "throttled"
    g.inFlightOwner = nil
    g.inFlightItem = nil
    g.inFlightSince = 0
    return g.trippedUntil, dur
  end
  function g.Yield(a1, a2, a3)
    local sec, now
    if a1 == g then sec, now = a2, a3 else sec, now = a1, a2 end
    local t = tonumber(now) or MonoNow()
    local untilT = t + (tonumber(sec) or AUTO_PRICE_YIELD_SEC)
    if untilT > (g.yieldUntil or 0) then g.yieldUntil = untilT end
    return g.yieldUntil
  end
  function g.CanQuery(a1, a2, a3, a4)
    local owner, isBg, now
    if a1 == g then owner, isBg, now = a2, a3, a4 else owner, isBg, now = a1, a2, a3 end
    local t = tonumber(now) or MonoNow()
    if not IsBlizzReady() then
      return false, "blizz_throttled"
    end
    if g.inFlightOwner and (g.inFlightSince or 0) > 0 then
      local dt = t - g.inFlightSince
      if dt >= (g.inFlightTimeoutSec or AUTO_PRICE_INFLIGHT_TIMEOUT) then
        g.inFlightOwner = nil
        g.inFlightItem = nil
        g.inFlightSince = 0
        if isBg ~= false then
          g.consecTimeouts = (g.consecTimeouts or 0) + 1
          if g.consecTimeouts >= AUTO_PRICE_MAX_TIMEOUTS then
            g:Trip(AUTO_PRICE_BREAKER_SEC, "timeout", t)
            return false, "tripped"
          end
        end
      elseif isBg ~= false then
        return false, "in_flight"
      end
    end
    if g.trippedUntil and t < g.trippedUntil and isBg ~= false then
      return false, "tripped"
    end
    if isBg ~= false then
      if g.yieldUntil and t < g.yieldUntil then return false, "yield" end
      local minSp = g.minSpacingSec or AUTO_PRICE_INTERVAL
      if (g.lastQueryAt or 0) > 0 and (t - g.lastQueryAt) < minSp then
        return false, "spacing"
      end
    end
    return true, "ok"
  end
  function g.BeginQuery(a1, a2, a3, a4)
    local owner, itemID, now
    if a1 == g then owner, itemID, now = a2, a3, a4 else owner, itemID, now = a1, a2, a3 end
    local t = tonumber(now) or MonoNow()
    g.lastQueryAt = t
    g.inFlightOwner = owner or "ComradeCraft"
    g.inFlightItem = itemID
    g.inFlightSince = t
    return true
  end
  function g.EndQuery(a1, a2, a3, a4)
    local owner, itemID
    if a1 == g then owner, itemID = a2, a3 else owner, itemID = a1, a2 end
    if g.inFlightOwner == nil then return true end
    local iid = tonumber(itemID) or 0
    if owner == nil or owner == "*" or g.inFlightOwner == owner or (iid > 0 and g.inFlightItem == iid) then
      g.inFlightOwner = nil
      g.inFlightItem = nil
      g.inFlightSince = 0
      g.consecTimeouts = 0
      return true
    end
    return false
  end
  _G.ComradeAHThrottle = g
  return g
end

ns.EnsureAHThrottle = EnsureAHThrottle
EnsureAHThrottle()

function ns.AutoPriceEnabled()
  if ns.HasExternalAutoPricer and ns.HasExternalAutoPricer() then return false end
  return (ComradeCraftDB and ComradeCraftDB.settings and ComradeCraftDB.settings.autoPriceAH == true) and true or false
end

function ns.AutoPricePaused(nowOverride)
  local g = EnsureAHThrottle()
  local tripped, rem = g:IsTripped(nowOverride)
  if tripped then return true, math.ceil(rem) end
  return false, 0
end

function ns.YieldAutoPrice(sec, nowOverride)
  local d = tonumber(sec) or AUTO_PRICE_YIELD_SEC
  local t = MonoNow(nowOverride) + d
  if t > autoYieldUntil then autoYieldUntil = t end
  EnsureAHThrottle():Yield(d, nowOverride)
end

local function IsAutoPriceStale(itemID, nowEpoch)
  local ap = ComradeCraftDB and ComradeCraftDB.ahPrices and ComradeCraftDB.ahPrices[itemID]
  local ab = ComradeCraftDB and ComradeCraftDB.ahBook and ComradeCraftDB.ahBook[itemID]
  local apFresh = type(ap) == "table" and (ap.price or 0) > 0 and (nowEpoch - (ap.t or 0)) <= AUTO_PRICE_STALE_SEC
  local abFresh = type(ab) == "table" and (ab.p1 or 0) > 0 and (nowEpoch - (ab.t or 0)) <= AUTO_PRICE_STALE_SEC
  return not (apFresh and abFresh)
end

-- Collects unpriced/stale (>30m) active plan reagents, crafted outputs, and visible unlearned BoE patterns.
function ns.BuildAutoPriceQueue(nowEpoch)
  nowEpoch = tonumber(nowEpoch) or time()
  local c = ComradeCraftDB and ComradeCraftDB.chars and ComradeCraftDB.chars[ns.CharKey()]
  local seen, out = {}, {}
  local function Push(itemID)
    if type(itemID) ~= "number" or itemID <= 0 or seen[itemID] then return end
    if ns.IsVendorItem and ns.IsVendorItem(itemID) then return end
    if ns.IsBoP and ns.IsBoP(itemID) == true then return end
    seen[itemID] = true
    if not autoTried[itemID] and IsAutoPriceStale(itemID, nowEpoch) then
      out[#out + 1] = itemID
    end
  end
  if c then
    -- 1. Active plan reagents (all professions + Wishlist line 0).
    for _, need in pairs(c.needs or {}) do
      for itemID, qty in pairs(need.items or {}) do
        if qty > 0 then Push(itemID) end
      end
      -- 2. Crafted outputs of active plan steps.
      for _, st in ipairs(need.plan or {}) do
        local r = st.spell and ns.Recipes and ns.Recipes[st.spell]
        if r and r[5] and r[5] > 0 then Push(r[5]) end
      end
    end
    for _, e in ipairs(ComradeCraftDB and ComradeCraftDB.wishlist or {}) do
      if e.char == ns.CharKey() and e.item and e.item > 0 then Push(e.item) end
    end
  end
  -- 3. Visible unlearned BoE patterns from AuctionPanel.
  if ns.AuctionPanel and ns.AuctionPanel.BoEPatternIDs then
    for _, p in ipairs(ns.AuctionPanel.BoEPatternIDs() or {}) do
      if p and p.item then Push(p.item) end
    end
  end
  return out
end

function ns.AutoPriceStatus()
  local done = math.min(autoCursor, autoTotal)
  return done, autoTotal, autoAHOpen and ns.AutoPriceEnabled() and done < autoTotal
end

local autoFrame = CreateFrame("Frame")
autoFrame:Hide()

local function StopAutoPrice()
  autoFrame:Hide()
  autoElapsed = 0
end

local function RefreshAutoPriceQueue()
  autoQueue = ns.BuildAutoPriceQueue()
  autoCursor = 0
  autoTotal = #autoQueue
  if autoAHOpen and ns.AutoPriceEnabled() and autoTotal > 0 and not ns.IsNeutralAH()
    and not (ns.HasExternalAutoPricer and ns.HasExternalAutoPricer()) then
    -- Wait a full 2.0s after AH open before the first background check so Blizzard's own open queries settle.
    autoElapsed = AUTO_PRICE_TICK - AUTO_PRICE_INTERVAL
    autoFrame:Show()
  else
    StopAutoPrice()
  end
end

-- Executes at most ONE read-only SendSearchQuery step if AH is open, ready, idle, and unthrottled.
function ns.AutoPriceStep(nowOverride)
  if not (autoAHOpen and ns.AutoPriceEnabled()) then StopAutoPrice() return false end
  if ns.HasExternalAutoPricer and ns.HasExternalAutoPricer() then StopAutoPrice() return false end
  if ns.IsNeutralAH and ns.IsNeutralAH() then StopAutoPrice() return false end
  if InCombatLockdown and InCombatLockdown() then return false end
  if AuctionHouseFrame and AuctionHouseFrame.IsShown and not AuctionHouseFrame:IsShown() then
    StopAutoPrice()
    return false
  end
  local nowM = MonoNow(nowOverride)
  if nowM < autoYieldUntil then return false end
  local C = C_AuctionHouse
  if not (C and C.SendSearchQuery) then StopAutoPrice() return false end
  if C.IsThrottledMessageSystemReady and not C.IsThrottledMessageSystemReady() then return false end
  local g = EnsureAHThrottle()
  local okQ, reason = g:CanQuery("ComradeCraft", true, nowM)
  if not okQ then
    if reason == "tripped" and ns.AuctionPanel and ns.AuctionPanel.NotifyAutoPrice then
      ns.AuctionPanel.NotifyAutoPrice()
    end
    return false
  end
  while autoCursor < autoTotal do
    autoCursor = autoCursor + 1
    local itemID = autoQueue[autoCursor]
    if itemID and not autoTried[itemID] then
      autoTried[itemID] = true
      if ns.RecordVendorSell then ns.RecordVendorSell(itemID) end
      local key = C.MakeItemKey and C.MakeItemKey(itemID) or { itemID = itemID }
      local sortPrice = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0
      g:BeginQuery("ComradeCraft", itemID, nowM)
      local prevInternal = g._internalSending
      g._internalSending = true
      autoInFlight = true
      local okSend = pcall(C.SendSearchQuery, key, { { sortOrder = sortPrice, reverseSort = false } }, false)
      autoInFlight = false
      g._internalSending = prevInternal and true or false
      if not okSend then
        g:EndQuery("ComradeCraft", itemID, nowM)
      end
      if ns.AuctionPanel and ns.AuctionPanel.NotifyAutoPrice then ns.AuctionPanel.NotifyAutoPrice() end
      if autoCursor >= autoTotal then StopAutoPrice() end
      return okSend
    end
  end
  StopAutoPrice()
  if ns.AuctionPanel and ns.AuctionPanel.NotifyAutoPrice then ns.AuctionPanel.NotifyAutoPrice() end
  return false
end

autoFrame:SetScript("OnUpdate", function(_, elapsed)
  autoElapsed = autoElapsed + (elapsed or 0)
  if autoElapsed < AUTO_PRICE_TICK then return end
  autoElapsed = 0
  ns.AutoPriceStep()
end)

function ns.SetAutoPriceEnabled(on)
  if not ComradeCraftDB then return false end
  ComradeCraftDB.settings = ComradeCraftDB.settings or {}
  ComradeCraftDB.settings.autoPriceAH = on and true or false
  if on and autoAHOpen then
    RefreshAutoPriceQueue()
  elseif not on then
    StopAutoPrice()
  end
  if ns.AuctionPanel and ns.AuctionPanel.NotifyAutoPrice then ns.AuctionPanel.NotifyAutoPrice() end
  return on and true or false
end

local function HookAHFrameYield()
  local ahf = AuctionHouseFrame
  if not (ahf and ahf.HookScript) or autoHookedFrame == ahf then return end
  autoHookedFrame = ahf
  pcall(ahf.HookScript, ahf, "OnMouseDown", function() ns.YieldAutoPrice(AUTO_PRICE_YIELD_SEC) end)
  -- NEVER HookScript("OnKey_Down_Disabled") on AuctionHouseFrame: WoW enables non-propagating keyboard capture and breaks ESCAPE!
  local sbar = type(ahf) == "table" and rawget(ahf, "SearchBar") or (type(ahf.SearchBar) == "table" and ahf.SearchBar or nil)
  local sb = type(sbar) == "table" and (rawget(sbar, "SearchBox") or (type(sbar.SearchBox) == "table" and sbar.SearchBox or nil)) or nil
  if type(sb) == "table" and sb.HookScript then
    pcall(sb.HookScript, sb, "OnTextChanged", function(_, userInput)
      if userInput then ns.YieldAutoPrice(AUTO_PRICE_YIELD_SEC) end
    end)
  end
end

ns.On("GLOBAL_MOUSE_DOWN", function()
  if autoAHOpen then ns.YieldAutoPrice(AUTO_PRICE_YIELD_SEC) end
end)

ns.On("AUCTION_HOUSE_SHOW", function()
  autoAHOpen = true
  autoTried = {}
  autoYieldUntil = 0
  EnsureAHThrottle():EndQuery("ComradeCraft", nil)
  HookAHFrameYield()
  RefreshAutoPriceQueue()
end)

ns.On("AUCTION_HOUSE_CLOSED", function()
  autoAHOpen = false
  autoQueue, autoCursor, autoTotal, autoTried = {}, 0, 0, {}
  EnsureAHThrottle():EndQuery("ComradeCraft", nil)
  StopAutoPrice()
end)

ns.On("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED", function()
  EnsureAHThrottle():Trip(AUTO_PRICE_BREAKER_SEC, "dropped")
  if ns.AuctionPanel and ns.AuctionPanel.NotifyAutoPrice then ns.AuctionPanel.NotifyAutoPrice() end
end)

ns.On("AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED", function()
  if autoAHOpen then
    ns.YieldAutoPrice(AUTO_PRICE_QUEUED_YIELD_SEC)
    if ns.AuctionPanel and ns.AuctionPanel.NotifyAutoPrice then ns.AuctionPanel.NotifyAutoPrice() end
  end
end)

if hooksecurefunc and C_AuctionHouse then
  for _, fnName in ipairs({ "PlaceBid", "ConfirmCommoditiesPurchase", "PostCommodity", "PostItem", "CancelAuction" }) do
    if type(C_AuctionHouse[fnName]) == "function" then
      hooksecurefunc(C_AuctionHouse, fnName, function()
        if autoAHOpen then ns.YieldAutoPrice(AUTO_PRICE_YIELD_SEC) end
      end)
    end
  end
  for _, fnName in ipairs({ "ReplicateItems", "QueryOwnedAuctions" }) do
    if type(C_AuctionHouse[fnName]) == "function" then
      hooksecurefunc(C_AuctionHouse, fnName, function()
        if autoAHOpen then ns.YieldAutoPrice(AUTO_PRICE_REPLICATE_YIELD_SEC) end
      end)
    end
  end
end

if hooksecurefunc and C_AuctionHouse and type(C_AuctionHouse.SendBrowseQuery) == "function" then
  hooksecurefunc(C_AuctionHouse, "SendBrowseQuery", function(q)
    if autoAHOpen then ns.YieldAutoPrice(AUTO_PRICE_YIELD_SEC) end
    local text = type(q) == "table" and type(q.searchString) == "string" and q.searchString:lower() or ""
    local hides, exact = ns.BrowseFiltersHide(type(q) == "table" and q.filters)
    local plain = text ~= "" and not hides and not (q.itemClassFilters and #q.itemClassFilters > 0)
      and (tonumber(q.minLevel) or 0) == 0 and (tonumber(q.maxLevel) or 0) == 0
    ahQuery = plain and { text = text, exact = exact or nil, t = time() } or nil
  end)
end
if hooksecurefunc and C_AuctionHouse and type(C_AuctionHouse.SendSearchQuery) == "function" then
  hooksecurefunc(C_AuctionHouse, "SendSearchQuery", function()
    if not autoInFlight then
      ahQuery = nil
      if autoAHOpen then ns.YieldAutoPrice(AUTO_PRICE_YIELD_SEC) end
    end
  end)
end

ns.commands.autoprice = function(arg)
  local a = type(arg) == "string" and arg:lower() or ""
  local on
  if a == "on" or a == "1" or a == "true" then on = true
  elseif a == "off" or a == "0" or a == "false" then on = false
  else on = not ns.AutoPriceEnabled() end
  ns.SetAutoPriceEnabled(on)
  Print(on and ns.L["Background AH auto-pricing: ON"] or ns.L["Background AH auto-pricing: OFF"])
end
-- Test hook: set the last search as the hooks would.
function ns.SetAHQueryForTest(text, exact) ahQuery = text and { text = text:lower(), exact = exact, t = time() } or nil end
ns.On("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", ScanAHBrowse)
ns.On("COMMODITY_SEARCH_RESULTS_UPDATED", function(itemID)
  EnsureAHThrottle():EndQuery("ComradeCraft", itemID)
  ScanAHCommodity(itemID)
end)
ns.On("ITEM_SEARCH_RESULTS_UPDATED", function(itemKey)
  EnsureAHThrottle():EndQuery("ComradeCraft", type(itemKey) == "table" and itemKey.itemID or nil)
  ScanAHItemSearch(itemKey)
end)

local function FlatEqual(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, v in pairs(a) do if b[k] ~= v then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

local function ProfsEqual(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, p in pairs(a) do
    local q = b[k]
    if not q or p.rank ~= q.rank or p.max ~= q.max or p.skillLine ~= q.skillLine then return false end
  end
  for k in pairs(b) do if not a[k] then return false end end
  return true
end

-- Withdrawals/deposits while the bank is open keep c.bank current (no double count with bags).
local bankOpen, bankRescanPending = false, false
local function RescanBank()
  bankRescanPending = false
  if not (bankOpen and ComradeCraftDB and ComradeCraftDB.chars) then return end
  local bank, bankBound = ScanBags(BankIndexes())
  local c = ns.CharData()
  if FlatEqual(c.bank, bank) and FlatEqual(c.bankBound, bankBound) then return end
  c.bank, c.bankBound, c.updated = bank, next(bankBound) and bankBound or nil, time()
  ns.RequestRefresh()
end
local function QueueRescanBank()
  if not bankOpen then return end
  if not (C_Timer and C_Timer.After) then return RescanBank() end
  if bankRescanPending then return end
  bankRescanPending = true
  C_Timer.After(0.2, RescanBank)
end

-- Targeted lightweight scans so frequent events (bag changes, looting, combat) never re-scan
-- unrelated state or trigger redundant UpdateNeeds() passes when nothing actually changed.
local craftItemSet, craftItemCustomRef
local function IsCraftRelevantItem(id, c)
  if not id then return false end
  if c and c.bankAlt then return true end
  if ns.ItemPrices and ns.ItemPrices[id] then return true end
  local curCustom = ComradeCraftDB and ComradeCraftDB.customRecipes
  if (not craftItemSet or craftItemCustomRef ~= curCustom) and ns.Recipes then
    craftItemSet, craftItemCustomRef = {}, curCustom
    for _, r in pairs(ns.Recipes) do
      if type(r) == "table" then
        if r[5] and r[5] > 0 then craftItemSet[r[5]] = true end
        local rg = r[7]
        if type(rg) == "table" then
          for i = 1, #rg, 2 do if rg[i] then craftItemSet[rg[i]] = true end end
        end
      end
    end
  end
  if craftItemSet and craftItemSet[id] then return true end
  if ns.ItemMeta and ns.ItemMeta[id] then return true end
  if ns.ForeverDB and ns.ForeverDB.RecipeSpellForItem and ns.ForeverDB.RecipeSpellForItem(id) then return true end
  if c and type(c.reserved) == "table" and c.reserved[id] then return true end
  local db = ComradeCraftDB
  if db then
    if type(db.farm) == "table" and db.farm[id] then return true end
    if type(db.alerts) == "table" and db.alerts[id] then return true end
    if type(db.requests) == "table" and db.requests[id] then return true end
  end
  local inst = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
  if inst then
    local _, _, _, _, _, cls = inst(id)
    if cls == 2 or cls == 4 then
      local q = (C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(id))
        or (GetItemInfo and select(3, GetItemInfo(id)))
      if type(q) == "number" and q < 2 then return false end
      return true
    end
  end
  return false
end

local function HasCraftRelevantDiff(oldBags, newBags, oldBound, newBound, c)
  if type(oldBags) ~= "table" then return true end
  for id, cnt in pairs(newBags) do
    if oldBags[id] ~= cnt and IsCraftRelevantItem(id, c) then return true end
  end
  for id, cnt in pairs(oldBags) do
    if newBags[id] ~= cnt and IsCraftRelevantItem(id, c) then return true end
  end
  oldBound = type(oldBound) == "table" and oldBound or {}
  for id in pairs(newBound) do
    if not oldBound[id] and IsCraftRelevantItem(id, c) then return true end
  end
  for id in pairs(oldBound) do
    if not newBound[id] and IsCraftRelevantItem(id, c) then return true end
  end
  return false
end

local function ScanBagsOnly()
  if not (ComradeCraftDB and ComradeCraftDB.chars) then return end
  local c = ns.CharData()
  local bags, bound = ScanBags(BagIndexes())
  if FlatEqual(c.bags, bags) and FlatEqual(c.bound, bound) then return end
  local relevant = HasCraftRelevantDiff(c.bags, bags, c.bound, bound, c)
  c.bags, c.bound = bags, bound
  c.updated = time()
  local promoted = (ns.Reserve and ns.Reserve.PromotePending) and ns.Reserve.PromotePending() or 0
  if promoted > 0 then relevant = true end
  if not relevant then
    if ns.Merchant and ns.Merchant.UpdatePanel then ns.Merchant.UpdatePanel() end
    return
  end
  if ns.ClearGiveCache then ns.ClearGiveCache() end
  if ns.Bags and ns.Bags.InvalidateIndex then ns.Bags.InvalidateIndex() end
  ns.RequestRefresh()
end

local function ScanGearOnly()
  if not (ComradeCraftDB and ComradeCraftDB.chars) then return end
  local c = ns.CharData()
  c.equipped, c.equippedLinks = ns.ScanEquipped()
  c.enchants = ns.ScanEnchants()
  c.bagSizes = ns.ScanBagSizes()
  c.updated = time()
  ns.RequestRefresh()
end

local function ScanSpecOnly()
  if not (ComradeCraftDB and ComradeCraftDB.chars) then return end
  local c = ns.CharData()
  local sp, icon, idx = ns.ScanSpec()
  if c.spec == sp and c.specIdx == idx then return end
  c.spec, c.specIcon, c.specIdx = sp, icon, idx
  c.updated = time()
  ns.RequestRefresh()
end

local function ScanProfessionsOnly()
  if not (ComradeCraftDB and ComradeCraftDB.chars) then return end
  local c = ns.CharData()
  local profs = ScanProfessions()
  if ProfsEqual(c.professions, profs) then return end
  c.professions = profs
  c.updated = time()
  ns.RequestRefresh()
end

ns.On("PLAYER_LOGIN", function()
  LoadCustomRecipes()
  LoadRecipeBounds()
  for _, c in pairs(ComradeCraftDB and ComradeCraftDB.chars or {}) do ns.PruneMail(c) end
end)
-- Standing with each faction a recipe needs (ns.ItemReputation): c.reps[factionID] = 1-8.
function ns.ScanReputations()
  if not (ComradeCraftDB and ComradeCraftDB.chars and GetFactionInfoByID and ns.ItemReputation) then return end
  local c = ns.CharData()
  local done = {}
  for _, rep in pairs(ns.ItemReputation) do
    local fid = rep[1]
    if not done[fid] then
      done[fid] = true
      local ok, _, _, standing = pcall(GetFactionInfoByID, fid)
      if ok and type(standing) == "number" and standing > 0 then
        c.reps = c.reps or {}
        c.reps[fid] = standing
      end
    end
  end
end
ns.On("PLAYER_ENTERING_WORLD", function() LoadCustomRecipes() ns.ScanAll() ns.ScanReputations() end)
ns.On("UPDATE_FACTION", function() ns.ScanReputations() end)
ns.On("SKILL_LINES_CHANGED", ScanProfessionsOnly)
local bagScanTimer = nil
local function ScheduleScanBagsOnly()
  if not (C_Timer and C_Timer.NewTimer) then return ScanBagsOnly() end
  local mailOpen = MailFrame and MailFrame.IsShown and MailFrame:IsShown() and true or false
  local delay = mailOpen and 0.65 or 0.15
  if bagScanTimer and bagScanTimer.Cancel then bagScanTimer:Cancel() end
  bagScanTimer = C_Timer.NewTimer(delay, function()
    bagScanTimer = nil
    ScanBagsOnly()
  end)
end
ns.On("BAG_UPDATE_DELAYED", ScheduleScanBagsOnly)
ns.On("CHAT_MSG_SKILL", ScanProfessionsOnly) -- "Your skill in X has increased to N"
for _, e in ipairs({ "CHARACTER_POINTS_CHANGED", "PLAYER_TALENT_UPDATE", "ACTIVE_TALENT_GROUP_CHANGED",
  "PLAYER_SPECIALIZATION_CHANGED" }) do
  ns.On(e, ScanSpecOnly) -- talents change the specialization
end
ns.On("PLAYER_EQUIPMENT_CHANGED", ScanGearOnly)
ns.On("BANKFRAME_OPENED", function() bankOpen = true ScanBank() end)
ns.On("PLAYERBANKSLOTS_CHANGED", QueueRescanBank)
ns.On("BAG_UPDATE_DELAYED", QueueRescanBank)
ns.On("BANKFRAME_CLOSED", function()
  -- Never rescan on BANKFRAME_CLOSED: GetContainerNumSlots(-1) stays > 0 even after bank
  -- item data is unloaded, which would overwrite c.bank with {}.
  bankOpen, bankRescanPending = false, false
end)
local mailScanTimer = nil
ns.On("MAIL_INBOX_UPDATE", function()
  if not (C_Timer and C_Timer.NewTimer) then return ScanInbox() end
  if mailScanTimer and mailScanTimer.Cancel then mailScanTimer:Cancel() end
  mailScanTimer = C_Timer.NewTimer(0.25, function()
    mailScanTimer = nil
    if MailFrame and MailFrame.IsShown and not MailFrame:IsShown() then return end
    ScanInbox()
  end)
end)
ns.On("MAIL_CLOSED", function()
  if mailScanTimer and mailScanTimer.Cancel then mailScanTimer:Cancel(); mailScanTimer = nil end
  if bagScanTimer and bagScanTimer.Cancel then
    bagScanTimer:Cancel()
    bagScanTimer = nil
    ScanBagsOnly()
  end
end)
ns.On("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", ScanAHBrowse)
ns.On("AUCTION_ITEM_LIST_UPDATE", ScanAHClassic)
-- The event can fire in bursts (filters, crafts): only the last one of a 0.5 s burst scans.
local recipeScanGen = 0
ns.On("TRADE_SKILL_LIST_UPDATE", function()
  if not C_Timer then return ScanKnownRecipes() end
  recipeScanGen = recipeScanGen + 1
  local gen = recipeScanGen
  C_Timer.After(0.5, function() if gen == recipeScanGen then ScanKnownRecipes() end end)
end)
ns.On("NEW_RECIPE_LEARNED", function(spell)
  if not (ComradeCraftDB and ComradeCraftDB.chars and spell and ns.Recipes[spell]) then return end
  local c = ns.CharData()
  local line = ns.Recipes[spell][1]
  c.known = c.known or {}
  if not c.known[line] then -- profession never scanned: one recipe is not the full list
    c.known[line] = {}
    c.knownPartial = c.knownPartial or {}
    c.knownPartial[line] = true
  end
  c.known[line][spell] = true
  if ComradeCraftDB.skippedLearn then ComradeCraftDB.skippedLearn[spell] = nil end
  ns.RequestRefresh()
end)

-- Remembers items merchants sell in unlimited supply for gold (never token/extended-cost or limited-stock items),
-- plus the exact NPC name & map coordinates so tooltips can tell you WHICH vendor sells each reagent.
ns.On("MERCHANT_SHOW", function()
  if not (ComradeCraftDB and GetMerchantNumItems and GetMerchantItemID) then return end
  ComradeCraftDB.vendorSeen = ComradeCraftDB.vendorSeen or {}
  ComradeCraftDB.vendorSpot = ComradeCraftDB.vendorSpot or {}
  local npcName = UnitName and UnitName("npc") or nil
  if issecretvalue and issecretvalue(npcName) then npcName = nil end
  local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player") or nil
  local pos = map and C_Map and C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(map, "player") or nil
  local px, py = nil, nil
  if pos then
    if pos.GetXY then px, py = pos:GetXY() else px, py = pos.x, pos.y end
    if px and py then px, py = math.floor(px * 100 + 0.5), math.floor(py * 100 + 0.5) end
  end
  for i = 1, GetMerchantNumItems() do
    local id = GetMerchantItemID(i)
    if id and ns.RecordVendorSell then ns.RecordVendorSell(id) end
    local available, price, extCost, isPurchasable = nil, 0, false, true
    if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
      local info = C_MerchantFrame.GetItemInfo(i)
      if info then
        available = info.numAvailable
        price = info.price or 0
        extCost = info.hasExtendedCost and true or false
        if info.isPurchasable == false then isPurchasable = false end
      end
    elseif GetMerchantItemInfo then
      local _, _, p, _, av, purch, _, hasExt = GetMerchantItemInfo(i)
      available, price, extCost = av, p or 0, hasExt and true or false
      if purch == false then isPurchasable = false end
    end
    if id and available == -1 and price > 0 and not extCost and isPurchasable and not (ns.NOT_VENDOR_ITEMS and ns.NOT_VENDOR_ITEMS[id]) then
      ComradeCraftDB.vendorSeen[id] = true
      if type(npcName) == "string" and npcName ~= "" then
        ComradeCraftDB.vendorSpot[id] = { npc = npcName, map = map, x = px, y = py, price = price }
      end
    end
  end
  local ch = ComradeCraftDB.chars and ComradeCraftDB.chars[ns.CharKey()]
  if ch and type(ch.bags) == "table" and ns.RecordVendorSell then
    for bagItemID in pairs(ch.bags) do ns.RecordVendorSell(bagItemID) end
  end
end)

-- Trainer window: records cost and required skill of each recipe it teaches, so the plan
-- can say "learn X at the trainer (cost)" with Forever's real values. Services are matched
-- to recipe spells by name (game language), within the trainer's profession.
local nameIndex, nameIndexSrc -- [localized spell name] = { spellID, ... }
function ns.InvalidateNameIndex() nameIndex = nil end
local function SpellIDsByName(name)
  if not nameIndex or nameIndexSrc ~= ns.Recipes then
    nameIndex, nameIndexSrc = {}, ns.Recipes
    for spell in pairs(ns.Recipes) do
      local n = ns.SpellName and ns.SpellName(spell)
      if n and not n:find("^spell:") then
        nameIndex[n] = nameIndex[n] or {}
        table.insert(nameIndex[n], spell)
      end
    end
  end
  return nameIndex[name]
end

-- Name twins (a Classic id and a later SoD/Forever one, e.g. Black Mageweave Vest 12048 / 439086):
-- candidates for trainer service i, the one crafting the item it shows first, then lowest id.
function ns.TrainerServiceSpells(i, list)
  if not list or #list == 0 then return {} end
  local out = {}
  for _, sp in ipairs(list) do
    if ns.Recipes and ns.Recipes[sp] then out[#out + 1] = sp end
  end
  if #out < 2 then return out end
  local link = GetTrainerServiceItemLink and GetTrainerServiceItemLink(i)
  local item = type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
  table.sort(out, function(a, b)
    local ra, rb = ns.Recipes[a], ns.Recipes[b]
    local ma, mb = item ~= nil and ra and ra[5] == item, item ~= nil and rb and rb[5] == item
    if ma ~= mb then return ma end
    return a < b
  end)
  return out
end

local scanningTrainer = false
local function ScanTrainer()
  if scanningTrainer or not (ComradeCraftDB and GetNumTrainerServices and GetTrainerServiceInfo) then return end
  scanningTrainer = true
  -- Show every service (available, unavailable, already known), then restore the filters.
  -- Forever takes a boolean on/off (Classic took 1/0).
  local function SetFilter(k, on)
    if not pcall(SetTrainerServiceTypeFilter, k, on) then pcall(SetTrainerServiceTypeFilter, k, on and 1 or 0) end
  end
  local saved = {}
  local found, lineCount, offered, maxReqByLine, minReqByLine = 0, {}, {}, {}, {}
  local ok, err = pcall(function()
    if GetTrainerServiceTypeFilter and SetTrainerServiceTypeFilter then
      for _, k in ipairs({ "available", "unavailable", "used" }) do
        saved[k] = GetTrainerServiceTypeFilter(k)
        if not saved[k] then SetFilter(k, true) end
      end
    end
    local lines = {}
    for name, p in pairs(ns.CharData().professions or {}) do lines[name] = p.skillLine end
    ComradeCraftDB.trainer = ComradeCraftDB.trainer or {}
    for i = 1, GetNumTrainerServices() do
      local name, _, kind = GetTrainerServiceInfo(i)
      if name and kind ~= "header" then
        local skillName, req = nil, nil
        if GetTrainerServiceSkillReq then skillName, req = GetTrainerServiceSkillReq(i) end
        local cost = GetTrainerServiceCost and GetTrainerServiceCost(i) or nil
        local line = skillName and lines[skillName]
        local took = {} -- one spell per service and skill line: its best twin
        for _, spell in ipairs(ns.TrainerServiceSpells(i, SpellIDsByName(name))) do
          local rec = ns.Recipes[spell]
          local sl = rec and rec[1]
          if sl and (not line or sl == line) and not took[sl] then
            took[sl] = true
            ComradeCraftDB.trainer[spell] = { cost = cost, req = req, t = time() }
            offered[spell] = true
            if req then
              if req > (maxReqByLine[sl] or 0) then maxReqByLine[sl] = req end
              if not minReqByLine[sl] or req < minReqByLine[sl] then minReqByLine[sl] = req end
            end
            found = found + 1
            lineCount[sl] = (lineCount[sl] or 0) + 1
          end
        end
      end
    end
  end)
  for k, v in pairs(saved) do
    if not v then SetFilter(k, false) end
  end
  scanningTrainer = false
  if not ok then error(err, 0) end
  -- Never overwrite a trainer spot with an empty list (class/riding trainers or pre-load TRAINER_SHOW).
  if found == 0 then return end
  -- Where this trainer stands and which recipes they actually teach (unlike LibProfessionDB's
  -- flat lists): used for "Learn" waypoints so Apprentice trainers aren't picked for high-rank recipes.
  local guid = UnitGUID and UnitGUID("npc")
  if guid and issecretvalue and issecretvalue(guid) then guid = nil end
  local id = type(guid) == "string" and select(6, strsplit("-", guid))
  local npc = tonumber(id)
  local best, most = nil, 0
  for l, n in pairs(lineCount) do if n > most then best, most = l, n end end
  local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
  local pos = map and C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(map, "player")
  if npc and best then
    if ComradeCraftDB.trainerRefused then ComradeCraftDB.trainerRefused[npc] = nil end
    ComradeCraftDB.trainerSpots = ComradeCraftDB.trainerSpots or {}
    local spot = ComradeCraftDB.trainerSpots[npc] or {}
    local npcName = UnitName and UnitName("npc")
    if npcName and issecretvalue and issecretvalue(npcName) then npcName = nil end
    spot.name = npcName or spot.name
    spot.line = best or spot.line
    spot.scanned = true
    spot.spells = offered
    spot.minReq = minReqByLine[best] or 0
    spot.maxReq = maxReqByLine[best] or 0
    spot.t = time()
    if pos then
      local x, y
      if pos.GetXY then x, y = pos:GetXY() else x, y = pos.x, pos.y end
      if x and y then spot.map, spot.x, spot.y = map, math.floor(x * 10000) / 100, math.floor(y * 10000) / 100 end
    end
    ComradeCraftDB.trainerSpots[npc] = spot
  end
  ns.Log(("trainer: %d recipes recorded, npc %s line %s"):format(found, tostring(npc), tostring(best)))
  ns.RequestRefresh()
end
local trainerScanPending = false
local function ScanTrainerSoon()
  if scanningTrainer then return end
  if not (C_Timer and C_Timer.After) then return ScanTrainer() end
  if trainerScanPending then return end
  trainerScanPending = true
  C_Timer.After(0.15, function()
    trainerScanPending = false
    ScanTrainer()
  end)
end
ns.On("TRAINER_SHOW", ScanTrainer)
ns.On("TRAINER_UPDATE", ScanTrainerSoon)

-- Expert/Artisan trainers on Classic/Forever open a gossip box ("You'll need more training...")
-- with zero options when your skill is too low. Remember that so waypoints skip them until you level up.
local function CheckTrainerRefusal()
  if not (ComradeCraftDB and UnitGUID and strsplit) then return end
  local opts = (C_GossipInfo and C_GossipInfo.GetOptions and #(C_GossipInfo.GetOptions() or {}))
    or (GetNumGossipOptions and GetNumGossipOptions()) or 0
  if opts > 0 then return end
  local guid = UnitGUID("npc")
  if not guid or (issecretvalue and issecretvalue(guid)) then return end
  local id = select(6, strsplit("-", guid))
  local npc = tonumber(id)
  if not npc then return end
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  local c = ns.CharData()
  for pname, p in pairs(c.professions or {}) do
    local line = p.skillLine
    if line and not ns.GATHERING[line] and lib and lib.GetRecipes and lib.GetRecipeSources then
      local matched = false
      for spell in pairs(lib:GetRecipes(line) or {}) do
        local src = lib:GetRecipeSources(spell)
        for _, t in ipairs(src and src.trainer or {}) do
          if t.id == npc then matched = true break end
        end
        if matched then break end
      end
      if matched then
        ComradeCraftDB.trainerRefused = ComradeCraftDB.trainerRefused or {}
        local refName = UnitName and UnitName("npc")
        if refName and issecretvalue and issecretvalue(refName) then refName = nil end
        ComradeCraftDB.trainerRefused[npc] = { line = line, rank = p.rank or 0,
          name = refName or ("#" .. npc), t = time() }
        ns.Print(ns.L["%s requires higher %s skill; skipped for waypoints until you level up."]
          :format(ComradeCraftDB.trainerRefused[npc].name, pname))
        ns.RequestRefresh()
        return
      end
    end
  end
end
ns.On("GOSSIP_SHOW", CheckTrainerRefusal)

ns.commands.scan = function()
  ns.ScanAll()
  local c = ns.CharData()
  local n = 0
  for _ in pairs(c.bags) do n = n + 1 end
  Print(ns.L["scan ok: %d distinct items in bags"]:format(n))
  for name, p in pairs(c.professions) do
    Print(("  %s %s/%s"):format(name, tostring(p.rank), tostring(p.max)))
  end
end

ns.commands.dump = function()
  if DevTools_Dump then
    DevTools_Dump(ns.CharData())
  else
    Print(ns.L["DevTools_Dump missing; see WTF\\...\\SavedVariables\\ComradeCraft.lua after /reload"])
  end
end

-- Color of a recipe at a given rank, from the static table (nil if unknown).
-- Below yellow is orange: a known recipe is craftable, so the learn rank is not needed.
function ns.RecipeColor(spell, rank)
  local r = ns.Recipes and ns.Recipes[spell]
  if not r then return nil end
  local yellow, grey = r[2], r[3]
  if rank < yellow then return "orange" end
  if rank < math.floor((yellow + grey) / 2) then return "yellow" end
  if rank < grey then return "green" end
  return "grey"
end

-- Same, from LibProfessionDB's tiers {orange, yellow, green, grey}. On 614 Forever recipes
-- they disagree with ours (green at the client's low rank); the audit decides which is right.
function ns.LPDBColor(spell, rank)
  local lib = LibStub and LibStub("LibProfessionDB-1.0", true)
  local r = ns.Recipes and ns.Recipes[spell]
  if not (lib and r and lib.GetDifficulty) then return nil end
  local d = lib:GetDifficulty(r[1], spell)
  if not d then return nil end
  if rank < d[2] then return "orange" end
  if rank < d[3] then return "yellow" end
  if rank < d[4] then return "green" end
  return "grey"
end

local DIFF = { [0] = "orange", [1] = "yellow", [2] = "green", [3] = "grey",
  optimal = "orange", medium = "yellow", easy = "green", trivial = "grey" }

local function CurrentRank()
  local T = C_TradeSkillUI
  for _, fn in ipairs({ "GetChildProfessionInfo", "GetBaseProfessionInfo" }) do
    if T[fn] then
      local ok, info = pcall(T[fn])
      if ok and info and info.skillLevel and info.skillLevel > 0 then return info.skillLevel end
    end
  end
  if GetTradeSkillLine then return select(2, GetTradeSkillLine()) end
end

-- With a profession window open: compare the table's colors with the game's.
ns.commands.audit = function()
  local T = C_TradeSkillUI
  if not (T and T.GetAllRecipeIDs and T.GetRecipeInfo) then
    Print(ns.L["audit: C_TradeSkillUI.GetAllRecipeIDs missing on this client"]) return
  end
  local rank = CurrentRank()
  if not rank then Print(ns.L["audit: open a profession window first"]) return end
  local ok, bad, missing, trivialSame, trivialDiff = 0, 0, 0, 0, 0
  local lpOk, lpBad = 0, 0
  for _, id in ipairs(T.GetAllRecipeIDs() or {}) do
    local info = T.GetRecipeInfo(id)
    if info and info.learned then
      local game = DIFF[info.relativeDifficulty]
      local ours = ns.RecipeColor(id, rank)
      local lp = ns.LPDBColor(id, rank)
      if lp then
        if lp == game then lpOk = lpOk + 1 else lpBad = lpBad + 1 end
      end
      if not ours then
        missing = missing + 1
      elseif ours == game then
        ok = ok + 1
      else
        bad = bad + 1
        if bad <= 10 then
          local r = ns.Recipes[id]
          Print(ns.L["  %s (%d): game=%s table=%s [%d/%d]"]:format(info.name or "?", id, tostring(game), ours, r[2], r[3]))
        end
      end
      local r = ns.Recipes[id]
      if r and info.maxTrivialLevel then
        if info.maxTrivialLevel == r[3] then trivialSame = trivialSame + 1 else trivialDiff = trivialDiff + 1 end
      end
    end
  end
  Print(ns.L["audit rank %d: %d ok, %d mismatches, %d missing from the table"]:format(rank, ok, bad, missing))
  if lpOk + lpBad > 0 then
    Print(ns.L["LibProfessionDB: %d ok, %d mismatches"]:format(lpOk, lpBad))
  end
  Print(ns.L["maxTrivialLevel == grey: %d yes, %d no"]:format(trivialSame, trivialDiff))
end

-- Reports which APIs exist on this client, to validate the brief's assumptions.
ns.commands.api = function()
  Print("build : " .. tostring(select(4, GetBuildInfo())))
  local checks = {
    "GetProfessions", "GetProfessionInfo", "GetSkillLineInfo",
    "C_Container", "C_TradeSkillUI", "C_TooltipInfo", "TooltipDataProcessor",
    "ProfessionsFrame", "TradeSkillFrame", "GetTrainerServiceCost", "GetTrainerServiceSkillReq",
    "SetTrainerServiceTypeFilter", "GetSpecialization", "GetTalentTabInfo",
    "PawnGetItemData", "PawnGetSingleValueFromItem", "PawnCommon",
  }
  Print(("  pawn scale : %s"):format(tostring(ns.PawnScaleFor(ns.CharData()))))
  Print(("  spec : %s"):format(tostring((ns.ScanSpec()))))
  for _, k in ipairs({ "OpenRecipe", "OpenTradeSkill", "SetRecipeItemNameFilter" }) do
    Print(("  C_TradeSkillUI.%s : %s"):format(k, (C_TradeSkillUI and C_TradeSkillUI[k]) and ns.L["yes"] or ns.L["no"]))
  end
  for _, k in ipairs(checks) do
    Print(("  %s : %s"):format(k, _G[k] and ns.L["yes"] or ns.L["no"]))
  end
end
