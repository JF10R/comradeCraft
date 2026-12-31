-- Core: events, SavedVariables, slash command.
local ADDON, ns = ...
ns.name = ADDON
ns.LOGO = "Interface\\AddOns\\ComradeCraft\\Media\\Logo" -- 64x64 TGA (minimap, window, addon list)

local frame = CreateFrame("Frame")
ns.frame = frame

-- Lazy output itemID -> { spellID, ... } index over ns.Recipes.
local recipesByOutput, recipesByOutputSrc, recipesByOutputBuild
function ns.InvalidateRecipesByOutput()
  recipesByOutput, recipesByOutputSrc, recipesByOutputBuild = nil, nil, nil
end
function ns.RecipesByOutput(itemID)
  local src = ns.Recipes
  if not src then return nil end
  if not recipesByOutput or recipesByOutputSrc ~= src or recipesByOutputBuild ~= ns.RecipesBuild then
    local idx = {}
    for spell, r in pairs(src) do
      local out = type(r) == "table" and r[5]
      if type(out) == "number" and out > 0 then
        local list = idx[out]
        if list then list[#list + 1] = spell else idx[out] = { spell } end
      end
    end
    recipesByOutput, recipesByOutputSrc, recipesByOutputBuild = idx, src, ns.RecipesBuild
  end
  if itemID ~= nil then return recipesByOutput[itemID] end
  return recipesByOutput
end

local LOG_MAX = 250 -- lines kept in ComradeCraftDB.log (oldest dropped)

-- Appends a plain-text line to the SavedVariables log (written to disk on /reload or logout).
local function Log(line)
  if not ComradeCraftDB then return end
  local log = ComradeCraftDB.log
  if not log then
    log = {}
    ComradeCraftDB.log = log
  end
  local plain = tostring(line):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
  log[#log + 1] = date("%Y-%m-%d %H:%M:%S") .. " " .. plain
  if #log > LOG_MAX + 32 then
    local shift = #log - LOG_MAX
    for i = 1, LOG_MAX do log[i] = log[i + shift] end
    for i = #log, LOG_MAX + 1, -1 do log[i] = nil end
  elseif #log > LOG_MAX then
    table.remove(log, 1)
  end
end
ns.Log = Log

local function Print(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cffd4af37ComradeCraft|r " .. tostring(msg))
  Log(msg)
end
ns.Print = Print

-- WoW Forever 1.60.1 bag-slot helpers (supports Reagent Bag 5 even when NUM_REAGENTBAG_SLOTS is nil).
function ns.GetReagentBagCount()
  local n = (type(NUM_REAGENTBAG_SLOTS) == "number" and NUM_REAGENTBAG_SLOTS)
    or (Constants and Constants.InventoryConstants and Constants.InventoryConstants.NumReagentBagSlots)
    or 0
  if n <= 0 then
    local base = NUM_BAG_SLOTS or 4
    local total = (type(NUM_TOTAL_EQUIPPED_BAG_SLOTS) == "number" and NUM_TOTAL_EQUIPPED_BAG_SLOTS) or 0
    if total > base then n = total - base end
  end
  if n <= 0 and C_Container and C_Container.GetContainerNumSlots then
    local extra = (NUM_BAG_SLOTS or 4) + 1
    local bankFirst = Enum and Enum.BagIndex and Enum.BagIndex.BankBag_1
    if (not bankFirst or bankFirst > extra) and (C_Container.GetContainerNumSlots(extra) or 0) > 0 then n = 1 end
  end
  return n
end

function ns.GetMaxPlayerBag()
  return (NUM_BAG_SLOTS or 4) + ns.GetReagentBagCount()
end

-- Generic external provider registry (100% standalone: optional companion addons may register
-- callbacks without hardcoding globals). Supported optional methods on `tbl`:
--   getBook(itemID, house)          -> { p1, q1, p2, qty, levels = { { price, qty }, ... } } | nil
--   getVendorSell(itemID)           -> copperNumber | nil
--   scoreItem(char, itemLinkOrID, offHand) -> scoreNumber[, howString] | nil
ns.ExternalProviders = {}
local providerOrder = {}

function ns.RegisterExternalProvider(name, tbl)
  if type(name) ~= "string" or name == "" or type(tbl) ~= "table" then return false end
  if not ns.ExternalProviders[name] then
    providerOrder[#providerOrder + 1] = name
  end
  ns.ExternalProviders[name] = tbl
  if ns.ClearScoreCache then ns.ClearScoreCache() end
  if ns.ClearPriceMemo then ns.ClearPriceMemo() end
  return true
end

function ns.UnregisterExternalProvider(name)
  if type(name) ~= "string" or not ns.ExternalProviders[name] then return false end
  ns.ExternalProviders[name] = nil
  for i = #providerOrder, 1, -1 do
    if providerOrder[i] == name then table.remove(providerOrder, i) end
  end
  if ns.ClearScoreCache then ns.ClearScoreCache() end
  if ns.ClearPriceMemo then ns.ClearPriceMemo() end
  return true
end

function ns.HasExternalBookProvider()
  for i = 1, #providerOrder do
    local p = ns.ExternalProviders[providerOrder[i]]
    if type(p) == "table" and type(p.getBook) == "function" then return true end
  end
  return false
end

function ns.GetExternalBook(itemID, house)
  if not itemID then return nil end
  for i = 1, #providerOrder do
    local p = ns.ExternalProviders[providerOrder[i]]
    if type(p) == "table" and type(p.getBook) == "function" then
      local ok, entry = pcall(p.getBook, itemID, house)
      if ok and type(entry) == "table" and type(entry.p1) == "number" and entry.p1 > 0 then
        return entry
      end
    end
  end
  return nil
end

function ns.GetExternalVendorSell(itemID)
  if not itemID then return nil end
  for i = 1, #providerOrder do
    local p = ns.ExternalProviders[providerOrder[i]]
    if type(p) == "table" and type(p.getVendorSell) == "function" then
      local ok, sell = pcall(p.getVendorSell, itemID)
      if ok and type(sell) == "number" and sell > 0 then
        return math.floor(sell)
      end
    end
  end
  return nil
end

function ns.HasExternalScorer()
  for i = 1, #providerOrder do
    local p = ns.ExternalProviders[providerOrder[i]]
    if type(p) == "table" and type(p.scoreItem) == "function" then return true end
  end
  return false
end

function ns.ScoreItemExternal(char, itemLinkOrID, offHand)
  if not (char and itemLinkOrID) then return nil end
  for i = 1, #providerOrder do
    local p = ns.ExternalProviders[providerOrder[i]]
    if type(p) == "table" and type(p.scoreItem) == "function" then
      local ok, score, how = pcall(p.scoreItem, char, itemLinkOrID, offHand)
      if ok and type(score) == "number" then
        return score, (type(how) == "string" and how ~= "") and how or "stats"
      end
    end
  end
  return nil
end

function ns.GetExternalSaleRate(itemID)
  if not itemID then return nil end
  for i = 1, #providerOrder do
    local p = ns.ExternalProviders[providerOrder[i]]
    if type(p) == "table" and type(p.getSaleRate) == "function" then
      local ok, rate = pcall(p.getSaleRate, itemID)
      if ok and type(rate) == "number" and rate == rate and rate >= 0 then
        return rate
      end
    end
  end
  return nil
end

function ns.SearchAHExternal(itemID, itemName)
  if not itemID then return false end
  for i = 1, #providerOrder do
    local p = ns.ExternalProviders[providerOrder[i]]
    if type(p) == "table" and type(p.searchAH) == "function" then
      local ok, handled = pcall(p.searchAH, itemID, itemName)
      if ok and handled == true then
        return true
      end
    end
  end
  return false
end

function ns.HasExternalAutoPricer()
  if type(_G.ComradeAHThrottle) == "table" and _G.ComradeAHThrottle.ownsAutoPrice == true then
    return true
  end
  for i = 1, #providerOrder do
    local p = ns.ExternalProviders[providerOrder[i]]
    if type(p) == "table" and p.ownsAutoPrice == true then
      return true
    end
  end
  return false
end

ComradeCraftAPI = ComradeCraftAPI or {}
ComradeCraftAPI.RegisterExternalProvider = ns.RegisterExternalProvider
ComradeCraftAPI.UnregisterExternalProvider = ns.UnregisterExternalProvider
ComradeCraftAPI.RegisterProvider = ns.RegisterExternalProvider
ComradeCraftAPI.UnregisterProvider = ns.UnregisterExternalProvider

-- Localized profession display name for a skillLine (translates peers using another WoW client language).
local PROF_SPELLS = {
  [164] = 2018, [165] = 2108, [171] = 2259, [182] = 2366, [185] = 2550, [186] = 2575,
  [197] = 3908, [202] = 4036, [333] = 7411, [356] = 7620, [393] = 8613, [129] = 3273,
}
local profNameCache = {}
function ns.ProfName(line, fallback)
  if line then
    local cached = profNameCache[line]
    if cached then return cached end
    local T = C_TradeSkillUI
    if T and T.GetTradeSkillDisplayName then
      local ok, n = pcall(T.GetTradeSkillDisplayName, line)
      if ok and type(n) == "string" and n ~= "" then profNameCache[line] = n return n end
    end
    local sp = PROF_SPELLS[line]
    if sp then
      local n = (C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(sp))
        or (GetSpellInfo and GetSpellInfo(sp))
      if type(n) == "string" and n ~= "" then profNameCache[line] = n return n end
    end
  end
  return fallback or (line and ("#" .. tostring(line)) or "?")
end

-- Keybinding labels (used by Bindings.xml in WoW's Key Bindings UI).
BINDING_HEADER_COMRADECRAFT = "ComradeCraft"
BINDING_NAME_COMRADECRAFT_TOGGLE = ns.L["Toggle ComradeCraft"]
function ComradeCraft_Toggle()
  if ns.ToggleWindow then ns.ToggleWindow() end
end

-- Addon Compartment callbacks (minimap dropdown menu).
function ComradeCraft_OnAddonCompartmentClick(_, btn)
  if btn == "RightButton" and ns.OpenOptions then ns.OpenOptions()
  elseif ns.ToggleWindow then ns.ToggleWindow() end
end
function ComradeCraft_OnAddonCompartmentEnter(_, menuBtn)
  if not GameTooltip then return end
  GameTooltip:SetOwner(menuBtn or UIParent, "ANCHOR_LEFT")
  GameTooltip:AddLine("ComradeCraft", 1, 0.82, 0)
  if ns.MinimapSummary then ns.MinimapSummary(GameTooltip) end
  GameTooltip:AddLine(" ")
  GameTooltip:AddLine(ns.L["Left-click: open window  |  Right-click: options"], 0.8, 0.8, 0.8)
  GameTooltip:Show()
end
function ComradeCraft_OnAddonCompartmentLeave()
  if GameTooltip then GameTooltip:Hide() end
end

-- Subtle Blizzard sound notifications (configurable in Options).
local SOUNDS = {
  lock = function() return SOUNDKIT and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON or 856 end,
  unlock = function() return SOUNDKIT and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_OFF or 857 end,
  request = function() return SOUNDKIT and SOUNDKIT.TELL_MESSAGE or 3081 end,
  ready = function() return SOUNDKIT and SOUNDKIT.READY_CHECK or 8960 end,
  shipped = function() return SOUNDKIT and SOUNDKIT.IG_QUEST_LIST_COMPLETE or 878 end,
}
function ns.PlaySound(kind)
  if ComradeCraftDB and ComradeCraftDB.settings and ComradeCraftDB.settings.sounds == false then return end
  if not PlaySound then return end
  local fn = SOUNDS[kind]
  local id = fn and fn()
  if id then pcall(PlaySound, id, "Master") end
end

-- Per-companion-panel enable/disable setting (default: all enabled).
function ns.PanelEnabled(name)
  local s = ComradeCraftDB and ComradeCraftDB.settings
  local p = s and s.panels
  return not (p and p[name] == false)
end

function ns.SetPanelEnabled(name, on)
  ComradeCraftDB.settings = ComradeCraftDB.settings or {}
  ComradeCraftDB.settings.panels = ComradeCraftDB.settings.panels or {}
  ComradeCraftDB.settings.panels[name] = on and true or false
  if ns.Mail and ns.Mail.UpdatePanel then ns.Mail.UpdatePanel() end
  if ns.Bank and ns.Bank.UpdatePanel then ns.Bank.UpdatePanel() end
  if ns.Trade and ns.Trade.UpdatePanel then ns.Trade.UpdatePanel() end
  if ns.Merchant and ns.Merchant.UpdatePanel then ns.Merchant.UpdatePanel() end
  if ns.Trainer and ns.Trainer.UpdatePanel then ns.Trainer.UpdatePanel() end
  if ns.AuctionPanel and ns.AuctionPanel.UpdatePanel then ns.AuctionPanel.UpdatePanel() end
end

-- Main window UI scale (0.75 to 1.25).
function ns.UIScale()
  local v = ComradeCraftDB and ComradeCraftDB.settings and tonumber(ComradeCraftDB.settings.uiScale)
  return (v and v >= 0.75 and v <= 1.25) and v or 1.0
end

function ns.SetUIScale(v)
  v = math.max(0.75, math.min(1.25, math.floor((tonumber(v) or 1) * 20 + 0.5) / 20))
  ComradeCraftDB.settings = ComradeCraftDB.settings or {}
  ComradeCraftDB.settings.uiScale = v
  if ComradeCraftFrame and ComradeCraftFrame.SetScale then ComradeCraftFrame:SetScale(v) end
  return v
end

-- Resets main window and all movable trackers back to their default on-screen positions.
function ns.ResetPositions()
  if ComradeCraftDB then
    if ComradeCraftDB.ui then ComradeCraftDB.ui.pos = nil ComradeCraftDB.ui.height = nil end
    if ComradeCraftDB.settings then
      ComradeCraftDB.settings.trackerPos = nil
      ComradeCraftDB.settings.wishlistPos = nil
      ComradeCraftDB.settings.farmPos = nil
    end
  end
  if ComradeCraftFrame then
    ComradeCraftFrame:ClearAllPoints()
    ComradeCraftFrame:SetPoint("CENTER")
    if ComradeCraftFrame.SetHeight then ComradeCraftFrame:SetHeight(560) end
  end
  if ns.SetTracker then ns.SetTracker(nil, true) end
  if ns.Wishlist and ns.Wishlist.RefreshTracker then ns.Wishlist.RefreshTracker() end
  Print(ns.L["All window and tracker positions reset."])
end

-- Shares a short summary line to guild chat (/g), party (/p), or opens the chat input box
-- pre-filled when solo. Never exceeds WoW's 255-byte chat message limit.
function ns.ShareChat(text)
  if type(text) ~= "string" or text == "" then return false end
  local msg = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
  if #msg > 240 then msg = msg:sub(1, 237) .. "..." end
  local inGuild = IsInGuild and IsInGuild()
  local inGroup = IsInGroup and IsInGroup()
  local wantParty = inGroup and (not inGuild or (IsShiftKeyDown and IsShiftKeyDown()))
  if SendChatMessage and (wantParty or inGuild) then
    local chan = wantParty and ((IsInRaid and IsInRaid()) and "RAID" or "PARTY") or "GUILD"
    SendChatMessage(msg, chan)
    return chan
  end
  if ChatEdit_ChooseBoxForSend and ChatEdit_ActivateChat then
    local box = ChatEdit_ChooseBoxForSend()
    if box then
      ChatEdit_ActivateChat(box)
      box:SetText(msg)
      return "EDITBOX"
    end
  end
  Print(msg)
  return "PRINT"
end

local function NormRealm(r)
  return type(r) == "string" and r:gsub("[%s%-']", ""):lower() or ""
end
ns.NormRealm = NormRealm

local function NameSeparator()
  local c = type(Constants) == "table" and Constants.CharacterNameSeparatorConsts or nil
  local s = type(c) == "table" and c.CHARACTERNAME_SURNAME_SEPARATOR or nil
  return (type(s) == "string" and s ~= "") and s or " "
end

-- True on WoW Forever (two-part character names: "First Surname").
function ns.TwoPartNames()
  if type(RegionalUniqueNamesEnabled) == "function" then
    local ok, v = pcall(RegionalUniqueNamesEnabled)
    if ok and v == true then return true end
  end
  if type(Constants) == "table" and type(Constants.CharacterNameSeparatorConsts) == "table" then
    return true
  end
  if type(GetBuildInfo) == "function" then
    local iface = select(4, GetBuildInfo())
    if type(iface) == "number" and iface >= 16000 and iface < 20000 then return true end
  end
  return false
end

local function JoinSurname(first, surname)
  if type(first) ~= "string" or first == "" then return first end
  if type(surname) ~= "string" or surname == "" then return first end
  local sep = NameSeparator()
  local tail = sep .. surname
  if #first > #tail and first:sub(-#tail) == tail then return first end
  return first .. tail
end

-- Full character name of `unit`: on WoW Forever joins First + Surname ("First Surname"),
-- never silently dropping the 2nd return value of UnitNameUnmodified / UnitName.
function ns.UnitFullName(unit)
  unit = unit or "player"
  if not UnitName then return nil end
  local function Safe(v)
    if v == nil or (issecretvalue and issecretvalue(v)) then return nil end
    return v
  end
  if not ns.TwoPartNames() then
    return Safe(UnitName(unit))
  end
  local fn = type(UnitNameUnmodified) == "function" and UnitNameUnmodified or UnitName
  local a, b = fn(unit)
  a, b = Safe(a), Safe(b)
  local full = JoinSurname(a, b)
  if type(full) == "string" and not full:find(NameSeparator(), 1, true) and fn ~= UnitName then
    local a2, b2 = UnitName(unit)
    local other = JoinSurname(Safe(a2), Safe(b2))
    if type(other) == "string" and other:find(NameSeparator(), 1, true) then full = other end
  end
  return full
end

local cachedRealm
local function IsBogusSurnameRealm(r, fullName)
  if type(r) ~= "string" or r == "" or type(fullName) ~= "string" then return false end
  local surname = fullName:match("%s+(%S+)$")
  return surname ~= nil and NormRealm(r) == NormRealm(surname)
end

local function CleanFullName(full)
  if type(full) ~= "string" or full:find("[%c|]") then return nil end
  local clean = (full:match("^[^-]+") or full):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
  if not clean:find(" ", 1, true) then return nil end
  local first = clean:match("^%S+")
  if not (first and #first >= 2) then return nil end
  return clean, first:lower()
end

local negFullNameCache, negCacheDB = {}, nil
function ns.InvalidateFullNameCache()
  negFullNameCache = {}
end

local function ScanFullNameSources(target, includeMailAndPostbox)
  local byFirst, byFirstClass, fullClass = {}, {}, {}
  local hasClassless = {}
  local function Consider(full, cls)
    local clean, low = CleanFullName(full)
    if not clean or (target and low ~= target) then return end
    local lc = clean:lower()
    if type(cls) == "string" and cls ~= "" then
      fullClass[lc] = cls
      local fc = low .. "|" .. cls
      if byFirstClass[fc] == nil then byFirstClass[fc] = clean
      elseif byFirstClass[fc] and byFirstClass[fc]:lower() ~= lc then byFirstClass[fc] = false end
    else
      hasClassless[low] = hasClassless[low] or {}
      hasClassless[low][lc] = true
    end
    if byFirst[low] == nil then byFirst[low] = clean
    elseif byFirst[low] and byFirst[low]:lower() ~= lc then byFirst[low] = false end
  end
  local playerCls = UnitClass and select(2, UnitClass("player"))
  Consider(ns.UnitFullName("player"), playerCls)
  local db = ComradeCraftDB
  if db then
    for k, ch in pairs(db.chars or {}) do
      Consider(k, type(ch) == "table" and ch.class or nil)
    end
    for k, rec in pairs(db.remote or {}) do
      Consider(k, type(rec) == "table" and rec.class or nil)
    end
    for _, p in pairs(db.peers or {}) do
      if type(p) == "table" then
        if p.name then Consider(p.name) end
        for n in pairs(p.names or {}) do Consider(n) end
        for ck, cs in pairs(p.chars or {}) do
          Consider(ck, type(cs) == "table" and cs.cl or nil)
        end
      end
    end
    for k, e in pairs(db.directory or {}) do
      if type(e) == "table" then
        Consider(k, e.cl)
        if e.name then Consider(e.name) end
      end
    end
    for _, nk in pairs(db.renamed or {}) do Consider(nk) end
  end
  if IsInGuild and IsInGuild() and GetNumGuildMembers and GetGuildRosterInfo then
    for i = 1, (GetNumGuildMembers() or 0) do
      local gname, _, _, _, _, _, _, _, _, _, gcls = GetGuildRosterInfo(i)
      if gname then Consider(gname, gcls) end
    end
  end
  if C_FriendList and C_FriendList.GetNumFriends and C_FriendList.GetFriendInfoByIndex then
    for i = 1, (C_FriendList.GetNumFriends() or 0) do
      local info = C_FriendList.GetFriendInfoByIndex(i)
      if info and info.name then Consider(info.name) end
    end
  end
  if IsInGroup and IsInGroup() then
    local n = (GetNumGroupMembers and GetNumGroupMembers()) or 0
    local prefix = (IsInRaid and IsInRaid()) and "raid" or "party"
    for i = 1, math.min(n, 40) do
      local u = prefix .. i
      local ucls = UnitClass and select(2, UnitClass(u))
      Consider(ns.UnitFullName(u), ucls)
    end
  end
  if includeMailAndPostbox then
    if GetInboxNumItems and GetInboxHeaderInfo then
      for i = 1, math.min(GetInboxNumItems() or 0, 50) do
        local _, _, sender = GetInboxHeaderInfo(i)
        if sender then Consider(sender) end
      end
    end
    if type(_G.PostboxDB) == "table" then
      local function ScanHist(tbl)
        if type(tbl) ~= "table" then return end
        if type(tbl.recipientHistory) == "table" then
          for _, n in ipairs(tbl.recipientHistory) do Consider(n) end
        end
      end
      ScanHist(_G.PostboxDB)
      for _, v in pairs(_G.PostboxDB) do
        if type(v) == "table" then
          ScanHist(v)
          for _, v2 in pairs(v) do ScanHist(v2) end
        end
      end
    end
  end
  return byFirst, byFirstClass, fullClass, hasClassless
end

-- Remembers a seen two-part Forever name ("First Last") so legacy 1-word peer keys auto-resolve.
-- Never overwrites an existing entry or stores an ambiguous first name.
function ns.RememberFullName(full)
  if not ComradeCraftDB then return end
  local clean, low = CleanFullName(full)
  if not clean then return end
  ComradeCraftDB.fullNames = ComradeCraftDB.fullNames or {}
  local prev = ComradeCraftDB.fullNames[low]
  local prevClean, prevLow = CleanFullName(prev)
  if prevClean and prevLow == low then
    if prevClean:lower() == clean:lower() then return end
    return
  end
  local byFirst = ScanFullNameSources(low, false)
  local known = byFirst[low]
  if known == false or (type(known) == "string" and known:lower() ~= clean:lower()) then return end
  ComradeCraftDB.fullNames[low] = clean
  for ck in pairs(negFullNameCache) do
    if ck == low or ck:sub(1, #low + 1) == low .. "|" then negFullNameCache[ck] = nil end
  end
end

-- Name shown for a character key: "First Last" when the key has it, else the full name known for
-- it (its sender's two-part name, or one remembered), else the part before the realm.
function ns.DisplayName(key)
  if type(key) ~= "string" then return key end
  local name = key:match("^[^-]+") or key
  local db = ComradeCraftDB
  if name:find(" ", 1, true) or not db then return name end
  local low = name:lower()
  local rec = db.remote and db.remote[key]
  local peer = type(rec) == "table" and rec.peer and db.peers and db.peers[rec.peer]
  local pn = type(peer) == "table" and type(peer.name) == "string" and (peer.name:match("^[^-]+") or peer.name)
  if pn and pn:find(" ", 1, true) and (pn:match("^%S+") or ""):lower() == low then return pn end
  local full = db.fullNames and db.fullNames[low]
  local fClean, fLow = CleanFullName(full)
  if fClean and fLow == low then return fClean end
  return name
end

-- Resolves a unique "First Surname" for a bare first name across live sources (checked first for
-- ambiguity) and remembered names, with a negative cache invalidated on roster/char updates.
function ns.ResolveFullName(firstName, class)
  if type(firstName) ~= "string" or firstName == "" then return nil end
  if firstName:find(" ", 1, true) then return firstName end
  local target = firstName:lower()
  if negCacheDB ~= ComradeCraftDB then negFullNameCache, negCacheDB = {}, ComradeCraftDB end
  local hasClass = type(class) == "string" and class ~= ""
  local cacheKey = hasClass and (target .. "|" .. class) or target
  if negFullNameCache[cacheKey] then return nil end
  local byFirst, byFirstClass, fullClass, hasClassless = ScanFullNameSources(target, true)
  local match
  if hasClass then
    local fc = byFirstClass[target .. "|" .. class]
    local clSet = hasClassless[target]
    local classlessConflict = false
    if type(fc) == "string" and clSet then
      local fcl = fc:lower()
      for k in pairs(clSet) do
        if k ~= fcl and not fullClass[k] then classlessConflict = true break end
      end
    end
    if type(fc) == "string" and not classlessConflict then
      match = fc
    elseif type(byFirst[target]) == "string" then
      local cand = byFirst[target]
      local cc = fullClass[cand:lower()]
      if not cc or cc == class then
        match = cand
      else
        negFullNameCache[cacheKey] = true
        return nil
      end
    elseif byFirst[target] == false or fc == false or classlessConflict then
      negFullNameCache[cacheKey] = true
      return nil
    end
  else
    if byFirst[target] == false then
      negFullNameCache[cacheKey] = true
      return nil
    end
    if type(byFirst[target]) == "string" then match = byFirst[target] end
  end
  if type(match) == "string" then
    ns.RememberFullName(match)
    return match
  end
  local saved = ComradeCraftDB and ComradeCraftDB.fullNames and ComradeCraftDB.fullNames[target]
  local sClean, sLow = CleanFullName(saved)
  if sClean and sLow == target
    and not (hasClass and fullClass[sClean:lower()] and fullClass[sClean:lower()] ~= class) then
    return sClean
  end
  negFullNameCache[cacheKey] = true
  return nil
end

local function RealmName()
  local name = ns.UnitFullName("player")
  local r = GetRealmName and GetRealmName()
  if type(r) == "string" and r ~= "" and not IsBogusSurnameRealm(r, name) then
    cachedRealm = r
    return r
  end
  if GetCVar then
    local cr = GetCVar("realmName")
    if type(cr) == "string" and cr ~= "" and not IsBogusSurnameRealm(cr, name) then
      cachedRealm = cr
      return cr
    end
  end
  if name and name ~= "" and ComradeCraftDB and ComradeCraftDB.chars then
    local prefix = name .. "-"
    local bestR
    for k in pairs(ComradeCraftDB.chars) do
      if k:sub(1, #prefix) == prefix and #k > #prefix then
        local cand = k:sub(#prefix + 1)
        if not IsBogusSurnameRealm(cand, name) and (not bestR or #cand > #bestR) then bestR = cand end
      end
    end
    if bestR then
      cachedRealm = bestR
      return cachedRealm
    end
  end
  if cachedRealm and not IsBogusSurnameRealm(cachedRealm, name) then return cachedRealm end
  if not ns.TwoPartNames() and UnitFullName then
    local _, ur = UnitFullName("player")
    if type(ur) == "string" and ur ~= "" then
      cachedRealm = ur
      return ur
    end
  end
  r = GetNormalizedRealmName and GetNormalizedRealmName()
  if type(r) == "string" and r ~= "" and not IsBogusSurnameRealm(r, name) then
    cachedRealm = r
    return r
  end
  -- Forever can give no usable realm on a new character: reuse the realm of this account's
  -- latest character, or the character would never be saved.
  if ns.TwoPartNames() and ComradeCraftDB and ComradeCraftDB.chars then
    local best, bestU
    for k, ch in pairs(ComradeCraftDB.chars) do
      local kr = k:match("^[^-]+%-(.+)$")
      local u = type(ch) == "table" and ch.updated or 0
      if kr and not IsBogusSurnameRealm(kr, name) and (not bestU or u > bestU) then best, bestU = kr, u end
    end
    if best then
      cachedRealm = best
      return best
    end
  end
  return nil
end
function ns.ResetRealmCache() cachedRealm = nil end -- tests only

function ns.CharKey()
  local name = ns.UnitFullName("player") or ""
  local realm = RealmName()
  return realm and (name .. "-" .. realm) or name
end

local parsedKeyCache, parsedKeyCount = {}, 0
local function ParseCharKey(k)
  local p = parsedKeyCache[k]
  if p ~= nil then return p end
  local b, r = k:match("^([^-]+)-(.*)$")
  b = (b or k):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " "):lower()
  if b == "" then
    parsedKeyCache[k] = false
    return false
  end
  local hasSp = b:find(" ", 1, true) ~= nil
  p = { b = b, nr = NormRealm(r), first = b:match("^%S+"), hasSp = hasSp }
  if parsedKeyCount > 512 then parsedKeyCache, parsedKeyCount = {}, 0 end
  parsedKeyCache[k] = p
  parsedKeyCount = parsedKeyCount + 1
  return p
end

-- True when two character keys refer to the same character (ignoring realm spacing/punctuation,
-- Forever regionally-unique "First Last" realm spelling variants, and legacy 1-word -> 2-word
-- upgrades when optional character records confirm the same class).
function ns.IsSameChar(k1, k2, c1, c2)
  if not (k1 and k2) then return false end
  if k1 == k2 and not (c1 and c2 and c1.class and c2.class and c1.class ~= c2.class) then
    local p = ParseCharKey(k1)
    return p ~= false
  end
  local p1, p2 = ParseCharKey(k1), ParseCharKey(k2)
  if not (p1 and p2) then return false end
  local b1, b2 = p1.b, p2.b
  local twoPart = ns.TwoPartNames()
  if k1 == k2 then
    if twoPart and not p1.hasSp
      and c1 and c2 and c1.class and c2.class and c1.class ~= c2.class then
      return false
    end
    return true
  end
  local sameRealm = p1.nr == p2.nr or p1.nr == "" or p2.nr == ""
  if b1 == b2 then
    if twoPart and not p1.hasSp
      and c1 and c2 and c1.class and c2.class and c1.class ~= c2.class then
      return false
    end
    -- On WoW Forever, two-part names ("First Last") are regionally unique regardless of realm alias.
    if sameRealm or (twoPart and p1.hasSp) then return true end
    return false
  end
  if twoPart and sameRealm and c1 and c2 and c1.class and c2.class and c1.class == c2.class then
    if p1.first and p1.first == p2.first and p1.hasSp ~= p2.hasSp then return true end
  end
  return false
end

local function MergeMissingMap(dst, field, srcMap)
  if type(srcMap) ~= "table" or not next(srcMap) then return end
  dst[field] = dst[field] or {}
  for k, v in pairs(srcMap) do
    if dst[field][k] == nil then dst[field][k] = v end
  end
end

local function MergeCharRecords(dst, src)
  if not (dst and src) or dst == src then return dst end
  -- shared / listed / bankAlt stay as the survivor has them: a merge never turns sharing on.
  if src.class and not dst.class then dst.class = src.class end
  if src.guild and not dst.guild then dst.guild = src.guild end
  if src.route and not dst.route then dst.route = src.route end
  if src.specOverride and not dst.specOverride then dst.specOverride = src.specOverride end
  if src.spec and not dst.spec then
    dst.spec, dst.specIcon, dst.specIdx = src.spec, src.specIcon, src.specIdx
  elseif src.specIcon and not dst.specIcon then
    dst.specIcon = src.specIcon
  end
  if src.level and (not dst.level or src.level > dst.level) then dst.level = src.level end
  if src.bags and next(src.bags) and not (dst.bags and next(dst.bags)) then
    dst.bags = src.bags
    if src.bagBound and not dst.bagBound then dst.bagBound = src.bagBound end
  end
  if src.bank and next(src.bank) and not (dst.bank and next(dst.bank)) then
    dst.bank = src.bank
    if src.bankBound and not dst.bankBound then dst.bankBound = src.bankBound end
  end
  if src.mail and next(src.mail) and not (dst.mail and next(dst.mail)) then
    dst.mail = src.mail
    if src.mailLots and not dst.mailLots then dst.mailLots = src.mailLots end
  elseif src.mailLots and next(src.mailLots) and not (dst.mailLots and next(dst.mailLots)) then
    dst.mailLots = src.mailLots
  end
  if src.professions and next(src.professions) and not (dst.professions and next(dst.professions)) then
    dst.professions = src.professions
  end
  if src.equipped and next(src.equipped) and not (dst.equipped and next(dst.equipped)) then
    dst.equipped = src.equipped
    if src.equippedLinks and not dst.equippedLinks then dst.equippedLinks = src.equippedLinks end
  end
  if src.enchants and next(src.enchants) and not (dst.enchants and next(dst.enchants)) then dst.enchants = src.enchants end
  if src.bagSizes and next(src.bagSizes) and not (dst.bagSizes and next(dst.bagSizes)) then dst.bagSizes = src.bagSizes end
  MergeMissingMap(dst, "bankBound", src.bankBound)
  MergeMissingMap(dst, "bound", src.bound)
  MergeMissingMap(dst, "bound", src.bagBound)
  dst.bagBound = nil
  MergeMissingMap(dst, "targets", src.targets)
  MergeMissingMap(dst, "localTargets", src.localTargets)
  MergeMissingMap(dst, "reps", src.reps)
  MergeMissingMap(dst, "cooldowns", src.cooldowns)
  MergeMissingMap(dst, "reserved", src.reserved)
  if type(src.inTransit) == "table" and #src.inTransit > 0 then
    dst.inTransit = dst.inTransit or {}
    local seen = {}
    for _, e in ipairs(dst.inTransit) do
      if type(e) == "table" then
        seen[tostring(e.to) .. "|" .. tostring(e.item) .. "|" .. tostring(e.arrives)] = true
      end
    end
    for _, e in ipairs(src.inTransit) do
      if type(e) == "table" then
        local tk = tostring(e.to) .. "|" .. tostring(e.item) .. "|" .. tostring(e.arrives)
        if not seen[tk] then
          seen[tk] = true
          dst.inTransit[#dst.inTransit + 1] = e
        end
      end
    end
  end
  dst.known = dst.known or {}
  for line, set in pairs(src.known or {}) do
    if type(set) == "table" then
      local dset = dst.known[line]
      local hadLine = dset ~= nil
      if not dset then
        dset = {}
        dst.known[line] = dset
      end
      for spell in pairs(set) do dset[spell] = true end
      local srcPart = src.knownPartial and src.knownPartial[line]
      if not hadLine and srcPart then
        dst.knownPartial = dst.knownPartial or {}
        dst.knownPartial[line] = true
      elseif not srcPart and dst.knownPartial then
        dst.knownPartial[line] = nil
      end
    end
  end
  return dst
end

-- A character key after renames (Forever "First" -> "First Last"), for data still using the old one.
function ns.RenamedKey(key)
  local map = ComradeCraftDB and ComradeCraftDB.renamed
  for _ = 1, 5 do
    local nk = map and key and map[key]
    if not nk or nk == key then break end
    key = nk
  end
  return key
end

local function RebindPrefixedAlerts(tbl, oldKey, newKey)
  if type(tbl) ~= "table" then return end
  local prefix = oldKey .. "|"
  local moves = {}
  for k, v in pairs(tbl) do
    if type(k) == "string" and k:sub(1, #prefix) == prefix then
      moves[k] = { newKey .. "|" .. k:sub(#prefix + 1), v }
    end
  end
  for ok, m in pairs(moves) do
    if tbl[m[1]] == nil then tbl[m[1]] = m[2] end
    tbl[ok] = nil
  end
end

-- Moves everything stored under a character key to its new key, and remembers the rename so
-- data arriving later with the old key (requests, reservations, mail) lands on the new one.
local function RebindKeyRefs(oldKey, newKey)
  if not (ComradeCraftDB and oldKey and newKey and oldKey ~= newKey) then return end
  ComradeCraftDB.renamed = ComradeCraftDB.renamed or {}
  for k, v in pairs(ComradeCraftDB.renamed) do
    if v == oldKey and k ~= newKey then ComradeCraftDB.renamed[k] = newKey end
  end
  ComradeCraftDB.renamed[oldKey] = newKey
  ComradeCraftDB.renamed[newKey] = nil
  for _, r in pairs(ComradeCraftDB.requests or {}) do
    if type(r) == "table" then
      if r.from == oldKey then r.from = newKey end
      if r.to == oldKey then r.to = newKey end
      if r.deliverTo == oldKey then r.deliverTo = newKey end
    end
  end
  for _, store in ipairs({ ComradeCraftDB.chars or {}, ComradeCraftDB.remote or {} }) do
    for _, ch in pairs(store) do
      if type(ch) == "table" then
        for _, rv in pairs(ch.reserved or {}) do if rv.to == oldKey then rv.to = newKey end end
        for _, e in ipairs(ch.inTransit or {}) do if e.to == oldKey then e.to = newKey end end
        for _, need in pairs(ch.needs or {}) do
          if type(need) == "table" then
            for _, s in pairs(need.sales or {}) do
              if type(s) == "table" and s.deBy == oldKey then s.deBy = newKey end
            end
            for _, inc in pairs(need.incoming or {}) do
              if type(inc) == "table" and type(inc.by) == "table" and inc.by[oldKey] then
                inc.by[newKey] = (inc.by[newKey] or 0) + inc.by[oldKey]
                inc.by[oldKey] = nil
              end
            end
          end
        end
      end
    end
  end
  local lists = ComradeCraftDB.shopLists
  if lists then
    local moves = {}
    for slot, name in pairs(lists) do
      local line = slot:sub(1, #oldKey + 1) == oldKey .. ":" and slot:sub(#oldKey + 2)
      if line then moves[slot] = { newKey .. ":" .. line, name } end
    end
    for slot, m in pairs(moves) do lists[slot], lists[m[1]] = nil, m[2] end
  end
  if ComradeCraftDB.ui and ComradeCraftDB.ui.sel == oldKey then ComradeCraftDB.ui.sel = newKey end
  local budgets = ComradeCraftDB.budgets
  if budgets and budgets[oldKey] then budgets[newKey], budgets[oldKey] = budgets[newKey] or budgets[oldKey], nil end
  if ComradeCraftDB.favorites and ComradeCraftDB.favorites[oldKey] then
    ComradeCraftDB.favorites[newKey] = true
    ComradeCraftDB.favorites[oldKey] = nil
  end
  for _, e in ipairs(ComradeCraftDB.wishlist or {}) do
    if e.char == oldKey then e.char = newKey end
  end
  for _, a in pairs(ComradeCraftDB.farm or {}) do
    if a.char == oldKey then a.char = newKey end
  end
  if type(ComradeCraftDB.alerts) == "table" then
    RebindPrefixedAlerts(ComradeCraftDB.alerts.cdAlerted, oldKey, newKey)
    RebindPrefixedAlerts(ComradeCraftDB.alerts.upgradeSeen, oldKey, newKey)
  end
  ns.InvalidateFullNameCache()
end
ns.RebindKeyRefs = RebindKeyRefs

-- Merges broken "Name-" keys, realm-alias duplicates, legacy 1-word Forever keys (even when
-- multiple alts share a first name, using class disambiguation), and purges stale remote copies
-- of local characters so you never see yourself twice.
local function CleanBrokenCharKeys()
  local chars = ComradeCraftDB and ComradeCraftDB.chars
  if not chars then return end
  local realm = RealmName()
  local aliases = {}
  local function AddAlias(v)
    local nr = NormRealm(v)
    if nr ~= "" then aliases[nr] = true end
  end
  AddAlias(realm)
  if GetRealmName then AddAlias(GetRealmName()) end
  if GetNormalizedRealmName then AddAlias(GetNormalizedRealmName()) end
  if GetCVar then AddAlias(GetCVar("realmName")) end
  if not ns.TwoPartNames() and UnitFullName then local _, ur = UnitFullName("player") AddAlias(ur) end
  local normCur = NormRealm(realm)
  local twoPart = ns.TwoPartNames()
  local groups = {}
  for key in pairs(chars) do
    local bare, r = key:match("^([^-]+)-(.*)$")
    if not bare then bare, r = key, "" end
    local cleanBare = bare:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
    local surname = cleanBare:match("%s+(%S+)$")
    local nr = NormRealm(r)
    -- Also repair Forever keys where surname was mistaken for realm ("First Surname-Mage"),
    -- and unify Forever regionally-unique two-part names across realm spelling variants.
    local bogusSurname = surname and nr ~= "" and nr == NormRealm(surname)
    if (nr == "" or aliases[nr] or bogusSurname or (twoPart and surname ~= nil)) and normCur ~= "" then
      nr = normCur
    end
    if cleanBare ~= "" and nr ~= "" then
      local gkey = cleanBare:lower() .. "|" .. nr
      groups[gkey] = groups[gkey] or {}
      table.insert(groups[gkey], key)
    end
  end
  local moved = false
  for _, list in pairs(groups) do
    if #list > 1 or list[1]:match("-$") or not list[1]:find("-", 1, true) then
      local canonical
      for _, k in ipairs(list) do
        if realm and k:sub(-#realm - 1) == "-" .. realm then canonical = k break end
      end
      if not canonical then
        for _, k in ipairs(list) do
          if k:find("-", 1, true) and not k:match("-$") and (not canonical or #k > #canonical) then canonical = k end
        end
      end
      if not canonical and realm then
        canonical = (list[1]:match("^([^-]+)") or list[1]) .. "-" .. realm
      end
      if canonical then
        local best, bestU, bestLv = nil, -1, -1
        for _, k in ipairs(list) do
          local v = chars[k]
          if v then
            local u, lv = v.updated or 0, v.level or 0
            if u > bestU or (u == bestU and lv > bestLv) then best, bestU, bestLv = v, u, lv end
          end
        end
        if best then
          for _, k in ipairs(list) do
            if chars[k] and chars[k] ~= best then MergeCharRecords(best, chars[k]) end
          end
          chars[canonical] = best
          for _, k in ipairs(list) do
            if k ~= canonical then
              chars[k] = nil
              RebindKeyRefs(k, canonical)
              moved = true
            end
          end
          if ns.UpdateNeeds then ns.UpdateNeeds(best) end
        end
      end
    end
  end
  -- Forever migration: upgrade legacy first-name-only keys ("Alice-<realm>", "First-<realm>")
  -- to full two-part names using current player, existing 2-word chars, and same-realm guildmates
  -- (never friends list or names belonging to known peers/remote/directory entries).
  if realm and twoPart then
    local remoteNames = {}
    local function AddRemoteName(full)
      local clean = CleanFullName(full)
      if clean then remoteNames[clean:lower()] = true end
    end
    for k in pairs(ComradeCraftDB.remote or {}) do AddRemoteName(k) end
    for _, p in pairs(ComradeCraftDB.peers or {}) do
      if type(p) == "table" then
        AddRemoteName(p.name)
        for n in pairs(p.names or {}) do AddRemoteName(n) end
        for ck in pairs(p.chars or {}) do AddRemoteName(ck) end
      end
    end
    for k, e in pairs(ComradeCraftDB.directory or {}) do
      if type(e) == "table" and not e.own then
        AddRemoteName(k)
        AddRemoteName(e.name)
      end
    end
    local function SameSourceRealm(full)
      if type(full) ~= "string" then return false end
      local _, sr = full:match("^([^-]+)-(.*)$")
      return sr == nil or NormRealm(sr) == "" or aliases[NormRealm(sr)] or normCur == ""
    end
    local byFirst, byFirstClass, fullClass, extOnly = {}, {}, {}, {}
    local function RegisterFull(full, cls, isExternal)
      local clean, fl = CleanFullName(full)
      if not clean then return end
      local lc = clean:lower()
      if isExternal then
        if not SameSourceRealm(full) or remoteNames[lc] then return end
      end
      if not isExternal then extOnly[lc] = false
      elseif extOnly[lc] == nil then extOnly[lc] = true end
      if type(cls) == "string" and cls ~= "" then fullClass[lc] = cls end
      if byFirst[fl] == nil then byFirst[fl] = clean
      elseif byFirst[fl] and byFirst[fl]:lower() ~= lc then byFirst[fl] = false end
      if type(cls) == "string" and cls ~= "" then
        local fc = fl .. "|" .. cls
        if byFirstClass[fc] == nil then byFirstClass[fc] = clean
        elseif byFirstClass[fc] and byFirstClass[fc]:lower() ~= lc then byFirstClass[fc] = false end
      end
    end
    local playerCls = UnitClass and select(2, UnitClass("player")) -- the class token (2nd value)
    RegisterFull(ns.UnitFullName("player"), playerCls, false)
    for k, ch in pairs(chars) do
      if type(ch) == "table" and SameSourceRealm(k) then RegisterFull(k, ch.class, false) end
    end
    if IsInGuild and IsInGuild() and GetNumGuildMembers and GetGuildRosterInfo then
      for i = 1, (GetNumGuildMembers() or 0) do
        local gname, _, _, _, _, _, _, _, _, _, gcls = GetGuildRosterInfo(i)
        if gname then RegisterFull(gname, gcls, true) end
      end
    end
    local toMove = {}
    for key, ch in pairs(chars) do
      local bare, r = key:match("^([^-]+)-(.*)$")
      local nr = NormRealm(r)
      if bare and not bare:find(" ", 1, true) and r and r ~= ""
        and (nr == "" or aliases[nr] or normCur == "") then
        local fl = bare:lower()
        local full
        if ch and ch.class then
          full = byFirstClass[fl .. "|" .. ch.class]
          if not full and type(byFirst[fl]) == "string" then
            local cand = byFirst[fl]
            local fc = fullClass[cand:lower()]
            if not fc or fc == ch.class then full = cand end
          end
        else
          local cand = type(byFirst[fl]) == "string" and byFirst[fl] or nil
          if cand and not extOnly[cand:lower()] and not fullClass[cand:lower()] then full = cand end
        end
        if full then
          toMove[#toMove + 1] = { oldKey = key, newKey = full .. "-" .. realm }
        end
      end
    end
    for _, m in ipairs(toMove) do
      local oldC, newC = chars[m.oldKey], chars[m.newKey]
      if oldC and m.oldKey ~= m.newKey and not (newC and oldC.class and newC.class and oldC.class ~= newC.class) then
        local keep
        if not newC then
          keep = oldC
          chars[m.newKey] = oldC
        else
          keep = ((newC.updated or 0) >= (oldC.updated or 0)) and newC or oldC
          local drop = keep == newC and oldC or newC
          MergeCharRecords(keep, drop)
          chars[m.newKey] = keep
        end
        chars[m.oldKey] = nil
        RebindKeyRefs(m.oldKey, m.newKey)
        if ns.UpdateNeeds then ns.UpdateNeeds(keep) end
        moved = true
      end
    end
  end
  -- Purge any stale remote copies of our own local characters (e.g. relayed via Mesh Sync under a
  -- legacy 1-word key or realm alias) so you never appear twice in the group list.
  -- Never purge a 2-word peer character just because an un-upgraded 1-word local alt shares its first name + class.
  if ComradeCraftDB.remote then
    for rKey, rRec in pairs(ComradeCraftDB.remote) do
      local rBare = (rKey:match("^([^-]+)") or rKey):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
      local rTwo = rBare:find(" ", 1, true) ~= nil
      for lKey, lRec in pairs(chars) do
        local lBare = (lKey:match("^([^-]+)") or lKey):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
        local lTwo = lBare:find(" ", 1, true) ~= nil
        if not (rTwo and not lTwo) and ns.IsSameChar(rKey, lKey, rRec, lRec) then
          ComradeCraftDB.remote[rKey] = nil
          moved = true
          break
        end
      end
    end
  end
  if moved and ns.InvalidateAllChars then ns.InvalidateAllChars() end
  if moved and ns.RequestRefresh then ns.RequestRefresh() end
end

-- Returns (and creates) the SavedVariables entry for the current character.
local scratchChar = {}
function ns.CharData()
  local realm = RealmName()
  local name = ns.UnitFullName("player")
  if not realm or type(name) ~= "string" or name == "" or name == "Unknown" or name == UNKNOWNOBJECT then
    return scratchChar
  end
  local _, class = UnitClass("player")
  local key = name .. "-" .. realm
  -- On Forever, if surname hasn't populated yet on a super-early login event, reuse the existing
  -- 2-word entry for this first name + class instead of creating a duplicate 1-word entry.
  if ns.TwoPartNames() and not name:find(" ", 1, true) and class and ComradeCraftDB and ComradeCraftDB.chars then
    local fl = name:lower()
    local curNR = NormRealm(realm)
    local matchKey
    for k, ch in pairs(ComradeCraftDB.chars) do
      local kr = NormRealm(k:match("^[^-]+%-(.+)$"))
      local bare = (k:match("^[^-]+") or k):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
      if (kr == "" or kr == curNR) and bare:find(" ", 1, true)
        and (bare:match("^%S+") or ""):lower() == fl and ch and ch.class == class then
        if matchKey == nil then matchKey = k else matchKey = false break end
      end
    end
    if matchKey then key = matchKey end
  end
  local c = ComradeCraftDB.chars[key]
  if not c then
    c = {}
    if ComradeCraftDB.settings and ComradeCraftDB.settings.autoShareNew then c.shared = true end
    ComradeCraftDB.chars[key] = c
    if ns.InvalidateAllChars then ns.InvalidateAllChars() end
  end
  c.class = class
  c.level = UnitLevel and UnitLevel("player") or c.level
  return c
end

-- Every character the group views show: this account's characters plus the ones received
-- from peers the player included (Sync.lua). Local characters always win on a key clash,
-- and any residual duplicates (realm spelling or 1-word/2-word Forever variants) are collapsed
-- so a character - especially the active player - can never appear twice.
-- Built once per frame (GetTime) and shared: callers must not modify the returned table.
local allMemo, allMemoT, allMemoDB
function ns.InvalidateAllChars()
  allMemo = nil
  ns.InvalidateFullNameCache()
end
function ns.AllChars()
  local now = GetTime and GetTime()
  local db = ComradeCraftDB
  if allMemo and now and allMemoT == now and allMemoDB == db then return allMemo end
  local all = {}
  if not db then return all end
  local meKey = ns.CharKey()
  local localList = {}
  -- Active character first so it always wins any dedup tie.
  local keys = {}
  for key in pairs(db.chars or {}) do keys[#keys + 1] = key end
  table.sort(keys, function(a, b)
    if (a == meKey) ~= (b == meKey) then return a == meKey end
    local ca, cb = db.chars[a], db.chars[b]
    local ua, ub = (ca and ca.updated) or 0, (cb and cb.updated) or 0
    if ua ~= ub then return ua > ub end
    return a < b
  end)
  for _, key in ipairs(keys) do
    local c = db.chars[key]
    local dup = false
    for i = 1, #localList do
      if ns.IsSameChar(key, localList[i].key, c, localList[i].rec) then dup = true break end
    end
    if not dup then
      all[key] = c
      localList[#localList + 1] = { key = key, rec = c }
    end
  end
  if type(db.remotePacked) == "table" and next(db.remotePacked) ~= nil and ns.HydrateAllRemoteSnapshots then
    ns.HydrateAllRemoteSnapshots(db)
  end
  local remoteKeys = {}
  for key in pairs(db.remote or {}) do remoteKeys[#remoteKeys + 1] = key end
  table.sort(remoteKeys, function(a, b)
    local ra, rb = db.remote[a], db.remote[b]
    local ua, ub = (ra and ra.updated) or 0, (rb and rb.updated) or 0
    if ua ~= ub then return ua > ub end
    return a < b
  end)
  local addedRemote = {}
  for _, key in ipairs(remoteKeys) do
    local rec = db.remote[key]
    local peer = rec and db.peers and db.peers[rec.peer]
    if peer and peer.included and not all[key] then
      local dup = false
      for i = 1, #localList do
        if ns.IsSameChar(key, localList[i].key, rec, localList[i].rec) then dup = true break end
      end
      if not dup then
        for i = 1, #addedRemote do
          if ns.IsSameChar(key, addedRemote[i].key, rec, addedRemote[i].rec) then dup = true break end
        end
      end
      if not dup then
        all[key] = rec
        addedRemote[#addedRemote + 1] = { key = key, rec = rec }
      end
    end
  end
  if now then allMemo, allMemoT, allMemoDB = all, now, db end
  return all
end

local SCHEMA_VERSION = 2
local GATHERING_LINES = { [356] = true, [182] = true, [393] = true, [186] = true }
local needsUpgradeRefresh = false

local function CleanPollutedFullNames(db)
  if type(db.fullNames) ~= "table" then return end
  local knownFirsts, knownFulls = {}, {}
  local function MarkFirst(name)
    if type(name) ~= "string" then return end
    local bare = (name:match("^[^-]+") or name):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
    local first = bare:match("^%S+")
    if first and #first >= 2 then knownFirsts[first:lower()] = true end
  end
  local function MarkFull(name)
    local clean, low = CleanFullName(name)
    if not clean then return end
    knownFirsts[low] = true
    local lc = clean:lower()
    if knownFulls[low] == nil then knownFulls[low] = clean
    elseif knownFulls[low] and knownFulls[low]:lower() ~= lc then knownFulls[low] = false end
  end
  local pName = ns.UnitFullName("player")
  MarkFirst(pName)
  MarkFull(pName)
  for k in pairs(db.chars or {}) do MarkFirst(k) MarkFull(k) end
  for k in pairs(db.remote or {}) do MarkFirst(k) MarkFull(k) end
  for _, p in pairs(db.peers or {}) do
    if type(p) == "table" then
      MarkFirst(p.name) MarkFull(p.name)
      for n in pairs(p.names or {}) do MarkFirst(n) MarkFull(n) end
      for ck in pairs(p.chars or {}) do MarkFirst(ck) MarkFull(ck) end
    end
  end
  for k, e in pairs(db.directory or {}) do
    MarkFirst(k) MarkFull(k)
    if type(e) == "table" then MarkFirst(e.name) MarkFull(e.name) end
  end
  for _, r in pairs(db.requests or {}) do
    if type(r) == "table" then
      MarkFirst(r.from) MarkFirst(r.to) MarkFirst(r.deliverTo)
      MarkFull(r.from) MarkFull(r.to) MarkFull(r.deliverTo)
    end
  end
  for _, nk in pairs(db.renamed or {}) do MarkFirst(nk) MarkFull(nk) end
  for k, v in pairs(db.fullNames) do
    local clean, low = CleanFullName(v)
    local kf = type(k) == "string" and k:lower() or nil
    local unique = clean and knownFulls[low]
    if not (clean and kf == low and knownFirsts[low]
      and unique ~= false and (unique == nil or unique:lower() == clean:lower())) then
      db.fullNames[k] = nil
    else
      db.fullNames[k] = clean
    end
  end
end

local function SanitizeCharNeeds(c)
  if type(c) ~= "table" then return end
  if type(c.needs) ~= "table" then c.needs = nil return end
  if c.bankAlt then c.needs = {} return end
  local profRanks = {}
  for _, p in pairs(type(c.professions) == "table" and c.professions or {}) do
    if type(p) == "table" and p.skillLine and not GATHERING_LINES[p.skillLine]
      and not (ns.GATHERING and ns.GATHERING[p.skillLine]) then
      profRanks[p.skillLine] = type(p.rank) == "number" and p.rank or 0
    end
  end
  for line, need in pairs(c.needs) do
    if type(need) ~= "table" then
      c.needs[line] = nil
    else
      need.alts = nil
      local ok
      if line == 0 then
        ok = type(need.items) == "table" and type(need.gross) == "table"
      else
        local rk = profRanks[line]
        ok = rk ~= nil and type(need.items) == "table" and type(need.gross) == "table"
          and type(need.plan) == "table" and type(need.reached) == "number"
          and type(need.target) == "number" and rk < need.target
      end
      if not ok then
        c.needs[line] = nil
      else
        if type(need.sales) == "table" then
          for _, s in pairs(need.sales) do
            if type(s) == "table" and type(s.deBy) == "string" then
              s.deBy = ns.RenamedKey(s.deBy)
            end
          end
        end
        if type(need.incoming) == "table" then
          for _, inc in pairs(need.incoming) do
            if type(inc) == "table" and type(inc.by) == "table" then
              local moves = {}
              for k, v in pairs(inc.by) do
                local nk = type(k) == "string" and ns.RenamedKey(k) or k
                if nk ~= k then moves[k] = { nk, v } end
              end
              for okKey, m in pairs(moves) do
                inc.by[m[1]] = (inc.by[m[1]] or 0) + (tonumber(m[2]) or 0)
                inc.by[okKey] = nil
              end
            end
          end
        end
      end
    end
  end
end

local function MigrateDB(db)
  local ver = tonumber(db.version) or 0
  if ver < 2 then
    -- Reset corrupted skillups (cap crafts recorded gain=0 before v2).
    db.skillups = { raw = {}, colors = {} }
    -- Clean excluded peer caches and orphaned remote records.
    if type(db.peers) == "table" then
      for id, p in pairs(db.peers) do
        if type(p) ~= "table" then
          db.peers[id] = nil
        elseif not p.included then
          p.chars, p.skillups = {}, nil
        end
      end
    end
    if type(db.remote) == "table" then
      for k, rec in pairs(db.remote) do
        if type(rec) ~= "table" or not rec.peer
          or not (db.peers and db.peers[rec.peer] and db.peers[rec.peer].included) then
          db.remote[k] = nil
        end
      end
    end
  end
  CleanBrokenCharKeys()
  if ver < 2 then
    CleanPollutedFullNames(db)
    for _, c in pairs(db.chars or {}) do SanitizeCharNeeds(c) end
    for _, c in pairs(db.remote or {}) do SanitizeCharNeeds(c) end
    needsUpgradeRefresh = true
    db.version = SCHEMA_VERSION
  elseif ver > SCHEMA_VERSION then
    -- Preserve newer schema version if downgraded.
  else
    db.version = ver
  end
  ns.InvalidateFullNameCache()
end

local handlers = {}
ns.handlers = handlers

function handlers.ADDON_LOADED(name)
  if name ~= ADDON then return end
  ComradeCraftDB = ComradeCraftDB or {}
  ComradeCraftDB.chars = ComradeCraftDB.chars or {}
  MigrateDB(ComradeCraftDB)
  frame:UnregisterEvent("ADDON_LOADED")
end

frame:SetScript("OnEvent", function(_, event, ...)
  local h = handlers[event]
  if h then h(...) end
end)
frame:RegisterEvent("ADDON_LOADED")

-- Lets other files register events: ns.On("EVENT", fn)
-- Events missing on this client are skipped (RegisterEvent errors on unknown events).
local PLAYER_ONLY = { UNIT_SPELLCAST_SUCCEEDED = true, UNIT_SPELLCAST_START = true, UNIT_SPELLCAST_STOP = true,
  UNIT_SPELLCAST_FAILED = true, UNIT_SPELLCAST_INTERRUPTED = true } -- all handlers want "player"
-- Several handlers per event: one handler's error is reported (BugSack) and the next ones still run.
local function OnHandlerError(e)
  Log("ERROR " .. tostring(e))
  local h = geterrorhandler and geterrorhandler()
  if h then h(e) end
end
local chains = {}
function ns.On(event, fn)
  local prev, list = handlers[event], chains[event]
  if list then
    list[#list + 1] = fn
  elseif not prev then
    handlers[event] = fn
  else
    list = { prev, fn }
    chains[event] = list
    handlers[event] = function(...)
      local n, args = select("#", ...), { ... }
      for i = 1, #list do
        local h = list[i]
        xpcall(function() h(unpack(args, 1, n)) end, OnHandlerError)
      end
    end
  end
  if not (PLAYER_ONLY[event] and frame.RegisterUnitEvent and pcall(frame.RegisterUnitEvent, frame, event, "player")) then
    pcall(frame.RegisterEvent, frame, event)
  end
end

ns.On("PLAYER_LOGIN", function()
  ns.InvalidateFullNameCache()
  CleanBrokenCharKeys()
  if needsUpgradeRefresh and ComradeCraftDB then
    needsUpgradeRefresh = false
    if ns.UpdateNeeds then
      for _, c in pairs(ComradeCraftDB.chars or {}) do
        if type(c) == "table" then ns.UpdateNeeds(c) end
      end
      for _, rec in pairs(ComradeCraftDB.remote or {}) do
        local peer = type(rec) == "table" and rec.peer and ComradeCraftDB.peers and ComradeCraftDB.peers[rec.peer]
        if peer and peer.included then ns.UpdateNeeds(rec) end
      end
    end
  end
  if IsInGuild and IsInGuild() and C_GuildInfo and C_GuildInfo.GuildRoster then
    pcall(C_GuildInfo.GuildRoster)
  end
end)
ns.On("PLAYER_ENTERING_WORLD", function()
  ns.InvalidateFullNameCache()
  CleanBrokenCharKeys()
end)
-- Roster and friend list updates come in bursts: one key cleanup 2 s after the first of them.
local cleanPending = false
-- Characters still shown by their first name only: looks them up (guild, friends, group, mail)
-- and remembers a unique "First Last" (ns.ResolveFullName), so labels show it from then on.
function ns.LearnFullNames()
  local db = ComradeCraftDB
  if not db then return end
  local tried = {}
  for _, store in ipairs({ db.remote or {}, db.chars or {} }) do
    for key, rec in pairs(store) do
      local first = key:match("^[^-]+") or key
      local cls = type(rec) == "table" and (rec.class or rec.cl) or nil
      local tKey = first .. "|" .. tostring(cls or "")
      if not first:find(" ", 1, true) and not tried[tKey] and not ns.DisplayName(key):find(" ", 1, true) then
        tried[tKey] = true
        ns.ResolveFullName(first, cls)
      end
    end
  end
end
local function CleanSoon()
  ns.InvalidateFullNameCache()
  if cleanPending then return end
  cleanPending = true
  local function run()
    cleanPending = false
    ns.InvalidateFullNameCache()
    CleanBrokenCharKeys()
    ns.LearnFullNames()
  end
  if C_Timer and C_Timer.After then C_Timer.After(2, run) else run() end
end
ns.On("GUILD_ROSTER_UPDATE", CleanSoon)
ns.On("FRIENDLIST_UPDATE", CleanSoon)
ns.On("GROUP_ROSTER_UPDATE", CleanSoon)
local mailNameTimer = nil
ns.On("MAIL_INBOX_UPDATE", function()
  if not (C_Timer and C_Timer.NewTimer) then return ns.InvalidateFullNameCache() end
  if mailNameTimer and mailNameTimer.Cancel then mailNameTimer:Cancel() end
  mailNameTimer = C_Timer.NewTimer(0.25, function()
    mailNameTimer = nil
    ns.InvalidateFullNameCache()
  end)
end)

-- Favorite characters / preferred crafters (float to top of sidebar, directory, and Upgrades ties).
function ns.IsFavorite(key)
  return key ~= nil and ComradeCraftDB and ComradeCraftDB.favorites and ComradeCraftDB.favorites[key] == true or false
end

function ns.ToggleFavorite(key)
  if not (key and ComradeCraftDB) then return false end
  ComradeCraftDB.favorites = ComradeCraftDB.favorites or {}
  local on = not ComradeCraftDB.favorites[key]
  ComradeCraftDB.favorites[key] = on or nil
  if ns.Audit and ns.Audit.Invalidate then ns.Audit.Invalidate() end
  if ns.Directory and ns.Directory.Invalidate then ns.Directory.Invalidate() end
  if ns.RefreshWindow then ns.RefreshWindow() end
  return on
end

-- Recomputes the current character's needs and redraws the window, coalesced: a burst
-- of events (Create All, looting) triggers one recompute 0.3 s after the last one.
-- Defers heavy recomputation while in combat so mid-fight looting/consumables cause zero spikes.
local function IsAnyCraftStationOpen()
  local f = _G and _G.ComradeCraftFrame
  if f and f.IsShown and f:IsShown() then return true end
  if AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown() then return true end
  if MailFrame and MailFrame.IsShown and MailFrame:IsShown() then return true end
  if MerchantFrame and MerchantFrame.IsShown and MerchantFrame:IsShown() then return true end
  if BankFrame and BankFrame.IsShown and BankFrame:IsShown() then return true end
  if TradeFrame and TradeFrame.IsShown and TradeFrame:IsShown() then return true end
  if TradeSkillFrame and TradeSkillFrame.IsShown and TradeSkillFrame:IsShown() then return true end
  return false
end

local refreshPending, refreshTimer, combatRefreshPending, auditDirty, needsDeferred = false, false, false, false, false
function ns.FlushDeferredNeeds()
  if not needsDeferred then return end
  needsDeferred = false
  if ns.UpdateNeeds and ComradeCraftDB and ComradeCraftDB.chars then
    ns.UpdateNeeds(ns.CharData())
  end
end

function ns.RequestRefresh(keepAudit)
  if not keepAudit then auditDirty = true end
  if InCombatLockdown and InCombatLockdown() then
    combatRefreshPending = true
    return
  end
  local mailOpen = MailFrame and MailFrame.IsShown and MailFrame:IsShown() and true or false
  local ahOpen = AuctionHouseFrame and AuctionHouseFrame.IsShown and AuctionHouseFrame:IsShown() and true or false
  local anyOpen = IsAnyCraftStationOpen()
  local isLiveWoW = type(UIParent) == "table" and type(rawget(UIParent, 0)) == "userdata"
  -- Coalesce burst events cleanly in live WoW:
  --   * Open world (no station): 5.0s idle coalesce + defer heavy UpdateNeeds DP until a station/window opens!
  --   * AH / Mailbox open: 1.5s trailing coalesce so rapid posting / Open-All mail NEVER runs UpdateNeeds() between clicks!
  --   * Craft / TradeSkill / Bank / Merchant / Trade: 0.30s responsive refresh
  local delay = (isLiveWoW and (ahOpen or mailOpen)) and 1.50 or ((isLiveWoW and not anyOpen) and 5.0 or (mailOpen and 0.75 or 0.30))
  if refreshPending and not (C_Timer and C_Timer.NewTimer) then return end
  local function run()
    refreshPending = false
    refreshTimer = nil
    if InCombatLockdown and InCombatLockdown() then
      combatRefreshPending = true
      return
    end
    local invAudit = auditDirty
    auditDirty = false
    -- Kept on purpose when dirty: the audit also reads TSM/Auctionator prices, which no signature can see.
    if invAudit and ns.Audit and ns.Audit.Invalidate then ns.Audit.Invalidate() end
    if ns.ClearGiveCache then ns.ClearGiveCache() end
    if ns.PruneInTransit then ns.PruneInTransit() end
    if ns.Reserve and ns.Reserve.Prune then ns.Reserve.Prune() end
    local stationOpenNow = IsAnyCraftStationOpen()
    local liveNow = type(UIParent) == "table" and type(rawget(UIParent, 0)) == "userdata"
    if liveNow and not stationOpenNow then
      -- Open-world farming: NEVER freeze WoW for 650-850ms recomputing 1-300 DP while ComradeCraft is closed!
      needsDeferred = true
    else
      needsDeferred = false
      if ns.UpdateNeeds and ComradeCraftDB and ComradeCraftDB.chars then ns.UpdateNeeds(ns.CharData()) end
    end
    if ns.Alerts then ns.Alerts.CheckMats() end
    if ns.Wishlist then ns.Wishlist.CheckReady() ns.Wishlist.RefreshTracker() end
    if ns.RefreshFarm then ns.RefreshFarm() end -- farming tracker + completed assignments
    if ns.RefreshWindow then ns.RefreshWindow() end
    if ns.UpdateLDB then ns.UpdateLDB() end
    if ns.RefreshTracker then ns.RefreshTracker() end
    if ns.Bags and ns.Bags.Refresh then ns.Bags.Refresh() end
    if ns.Merchant and ns.Merchant.UpdatePanel then ns.Merchant.UpdatePanel() end
    if ns.Bank and ns.Bank.UpdatePanel then ns.Bank.UpdatePanel() end
    if ns.AuctionPanel and ns.AuctionPanel.UpdatePanel then ns.AuctionPanel.UpdatePanel() end
    if ns.Mail and ns.Mail.UpdatePanel then ns.Mail.UpdatePanel() end
    if ns.Trade and ns.Trade.UpdatePanel then ns.Trade.UpdatePanel() end
    if ns.Sync then ns.Sync.MarkDirty() end -- peers hear about the change (debounced)
    if ns.Directory then ns.Directory.MarkDirty() end -- guild directory: ranks and recipes only
  end
  if C_Timer and C_Timer.NewTimer then
    if refreshTimer and refreshTimer.Cancel then refreshTimer:Cancel() end
    refreshPending = true
    refreshTimer = C_Timer.NewTimer(delay, run)
  elseif C_Timer and C_Timer.After then
    refreshPending = true
    C_Timer.After(delay, run)
  else
    run()
  end
end
for _, stEv in ipairs({ "AUCTION_HOUSE_SHOW", "MAIL_SHOW", "MERCHANT_SHOW", "BANKFRAME_OPENED", "TRADE_SHOW", "TRADE_SKILL_SHOW" }) do
  ns.On(stEv, function()
    if needsDeferred then
      if C_Timer and C_Timer.After and type(UIParent) == "table" and type(rawget(UIParent, 0)) == "userdata" then
        C_Timer.After(0.12, ns.FlushDeferredNeeds)
      else
        ns.FlushDeferredNeeds()
      end
    end
  end)
end
ns.On("PLAYER_REGEN_ENABLED", function()
  if combatRefreshPending then
    combatRefreshPending = false
    if C_Timer and C_Timer.After and type(UIParent) == "table" and type(rawget(UIParent, 0)) == "userdata" then
      C_Timer.After(1.20, function()
        if not (InCombatLockdown and InCombatLockdown()) then
          ns.RequestRefresh(not auditDirty)
        else
          combatRefreshPending = true
        end
      end)
    else
      ns.RequestRefresh(not auditDirty)
    end
  end
end)

local commands = {}
ns.commands = commands

SLASH_COMRADECRAFT1 = "/comrade"
SLASH_COMRADECRAFT2 = "/cc"
SlashCmdList.COMRADECRAFT = function(msg)
  local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
  cmd = cmd:lower()
  local fn = commands[cmd == "" and "show" or cmd]
  if fn then
    Log("> /comrade " .. (msg or ""))
    -- Errors are logged with their stack, then re-raised so BugSack still shows them.
    local ok, err = xpcall(function() fn(rest) end, function(e)
      return tostring(e) .. "\n" .. (debugstack and debugstack(2) or "")
    end)
    if not ok then
      Log("ERROR " .. err)
      error(err, 0)
    end
  else
    Print(ns.L["commands: /comrade (window) | share [off] | list [off] | directory [text] | add NAME | remove NAME | peers | sync | guildping [off] | autoprice [on|off] | shop [profession] | tracker [reset] | mail NAME | scan | needs | stats | api | audit | log clear"])
  end
end

commands.log = function(rest)
  if rest == "clear" then
    ComradeCraftDB.log = {}
    Print(ns.L["log cleared"])
  else
    Print(ns.L["%d lines in the log (written to disk on /reload or logout)"]:format(
      #(ComradeCraftDB.log or {})))
  end
end

commands.scale = function(rest)
  local v = tonumber(rest)
  if not v then
    Print(ns.L["Window scale"] .. ": " .. ("%d%%"):format(math.floor(ns.UIScale() * 100 + 0.5)) .. " (/comrade scale 0.75-1.25)")
    return
  end
  v = ns.SetUIScale(v)
  Print(ns.L["Window scale"] .. ": " .. ("%d%%"):format(math.floor(v * 100 + 0.5)))
end

commands.reset = ns.ResetPositions

commands.health = function()
  local b = (type(LibStub) == "table" and type(LibStub.GetLibrary) == "function" and LibStub:GetLibrary("LibComradeBus-1.0", true)) or LibComradeBus
  if type(b) == "table" and type(b.PrintHealth) == "function" then
    b.PrintHealth(Print)
  else
    Print("LibComradeBus-1.0 unavailable.")
  end
end
commands.bushealth = commands.health

commands.perf = function()
  local b = (type(LibStub) == "table" and type(LibStub.GetLibrary) == "function" and LibStub:GetLibrary("LibComradeBus-1.0", true)) or LibComradeBus
  if type(b) == "table" and type(b.PrintPerf) == "function" then
    b.PrintPerf(Print)
  else
    Print("LibComradeBus-1.0 unavailable.")
  end
end
commands.busperf = commands.perf

commands.hub = function()
  if ns.CraftableNowHub and ns.CraftableNowHub.ScanCraftableNow then
    local rows = ns.CraftableNowHub.ScanCraftableNow({}) or {}
    Print(("Craftable Now Hub: %d recipes ready across account stock"):format(#rows))
    for i = 1, math.min(6, #rows) do
      local r = rows[i]
      Print(("  %d. %s x%d (%s)"):format(i, tostring(r.name or r.spellID or "?"), tonumber(r.maxQty or r.qty) or 1, tostring(r.crafter or "")))
    end
  else
    Print("CraftableNowHub unavailable.")
  end
end

commands.mrp = function(arg)
  if ns.RaidMRP and ns.RaidMRP.Plan then
    local plan = ns.RaidMRP.Plan({ name = (arg and arg ~= "") and arg or "Raid" }, {})
    local sh = (plan and plan.shortages) or {}
    Print(("Raid MRP (%s): %d shortages, est %s"):format(tostring(plan and plan.name or "Raid"), #sh, ns.Money and ns.Money(plan and plan.estShortageCopper or 0) or "0c"))
  else
    Print("RaidMRP unavailable.")
  end
end

commands.orders = function(arg)
  if not ns.GuildOrders then Print("GuildOrders unavailable.") return end
  local sub = tostring(arg or ""):lower():match("^%s*(%S*)") or ""
  if sub == "on" then
    ns.GuildOrders.SetEnabled(true)
    Print("GuildOrders: enabled (opt-in).")
  elseif sub == "off" then
    ns.GuildOrders.SetEnabled(false)
    Print("GuildOrders: disabled.")
  else
    local list = ns.GuildOrders.ListOrders() or {}
    Print(("GuildOrders (%s): %d open/active orders"):format(ns.GuildOrders.IsEnabled() and "ON" or "OFF", #list))
  end
end

commands.planners = function()
  if ComradeCraftDB then
    ComradeCraftDB.ui = ComradeCraftDB.ui or {}
    ComradeCraftDB.ui.sel = "planners"
  end
  if ns.ToggleWindow then
    if not (ComradeCraftFrame and ComradeCraftFrame:IsShown()) then ns.ToggleWindow()
    elseif ns.RefreshWindow then ns.RefreshWindow() end
  end
end

-- SavedVariables slimming (Wave 1):
-- 1. TTL-prune stale ahPrices/ahSeen/ahBook entries on logout (never wipe live scan data).
-- 2. Keep remote peer snapshots compressed (!E1: C_EncodingUtil/Deflate) on disk until viewed.
local function GetPriceBus()
  if type(LibStub) == "table" and type(LibStub.GetLibrary) == "function" then
    local lib = LibStub:GetLibrary("LibComradeBus-1.0", true)
    if lib then return lib end
  end
  return type(LibComradeBus) == "table" and LibComradeBus or nil
end

function ns.HasExternalPriceBus()
  local bus = GetPriceBus()
  if type(bus) == "table" and type(bus.HasProvider) == "function" then
    local ok, has = pcall(bus.HasProvider, "price.floor@1")
    if ok and has then return true end
  end
  return false
end

local function GetCodecLibs()
  if not (type(LibStub) == "table" or type(LibStub) == "function") then return nil, nil end
  local okS, LS = pcall(LibStub, "LibSerialize", true)
  local okD, LD = pcall(LibStub, "LibDeflate", true)
  return okS and LS or nil, okD and LD or nil
end

function ns.PackRemoteSnapshot(rec)
  if type(rec) ~= "table" then return nil end
  local LS, LD = GetCodecLibs()
  if not LS then return nil end
  local raw = LS:Serialize(rec)
  if type(raw) ~= "string" then return nil end
  if type(C_EncodingUtil) == "table"
    and C_EncodingUtil.CompressString ~= nil
    and C_EncodingUtil.EncodeBase64 ~= nil then
    local method = Enum and Enum.CompressionMethod and Enum.CompressionMethod.Deflate or nil
    local okC, comp = pcall(C_EncodingUtil.CompressString, raw, method)
    if okC and comp ~= nil then
      local okB, b64 = pcall(C_EncodingUtil.EncodeBase64, comp)
      if okB and type(b64) == "string" then
        return "!E1:" .. b64
      end
    end
  end
  if LD and type(LD.CompressDeflate) == "function" and type(LD.EncodeForPrint) == "function" then
    local comp = LD:CompressDeflate(raw)
    if type(comp) == "string" then
      local enc = LD:EncodeForPrint(comp)
      if type(enc) == "string" then
        return "!D1:" .. enc
      end
    end
  end
  return nil
end

function ns.UnpackRemoteSnapshot(blob)
  if type(blob) ~= "string" then return nil end
  local LS, LD = GetCodecLibs()
  if not LS then return nil end
  local raw = nil
  if blob:sub(1, 4) == "!E1:" then
    if type(C_EncodingUtil) == "table"
      and C_EncodingUtil.DecodeBase64 ~= nil
      and C_EncodingUtil.DecompressString ~= nil then
      local okB, comp = pcall(C_EncodingUtil.DecodeBase64, blob:sub(5))
      if okB and comp ~= nil then
        local method = Enum and Enum.CompressionMethod and Enum.CompressionMethod.Deflate or nil
        local okD, dec = pcall(C_EncodingUtil.DecompressString, comp, method)
        if okD and type(dec) == "string" then raw = dec end
      end
    end
  elseif blob:sub(1, 4) == "!D1:" then
    if LD and type(LD.DecodeForPrint) == "function" and type(LD.DecompressDeflate) == "function" then
      local comp = LD:DecodeForPrint(blob:sub(5))
      if type(comp) == "string" then
        local dec = LD:DecompressDeflate(comp)
        if type(dec) == "string" then raw = dec end
      end
    end
  end
  if type(raw) ~= "string" then return nil end
  local ok, rec = LS:Deserialize(raw)
  return ok and type(rec) == "table" and rec or nil
end

function ns.HydrateRemoteSnapshot(key, db)
  db = db or ComradeCraftDB
  if not (db and type(key) == "string") then return nil end
  if type(db.remote) == "table" and type(db.remote[key]) == "table" then
    return db.remote[key]
  end
  local blob = type(db.remotePacked) == "table" and db.remotePacked[key]
  if type(blob) ~= "string" then return nil end
  local rec = ns.UnpackRemoteSnapshot(blob)
  if type(rec) == "table" then
    db.remote = db.remote or {}
    db.remote[key] = rec
    db.remotePacked[key] = nil
    if next(db.remotePacked) == nil then db.remotePacked = nil end
    return rec
  end
  return nil
end

function ns.HydrateAllRemoteSnapshots(db)
  db = db or ComradeCraftDB
  if not (db and type(db.remotePacked) == "table") then return 0 end
  local n = 0
  local keys = {}
  for k in pairs(db.remotePacked) do keys[#keys + 1] = k end
  for i = 1, #keys do
    if ns.HydrateRemoteSnapshot(keys[i], db) then n = n + 1 end
  end
  return n
end

local function PruneTableByTTL(tbl, ttl, now, dropUndated)
  if type(tbl) ~= "table" then return end
  for k, e in pairs(tbl) do
    if type(e) ~= "table" then
      tbl[k] = nil
    else
      local t = tonumber(e.t)
      if not t then
        if dropUndated then tbl[k] = nil end
      elseif (now - t) > ttl then
        tbl[k] = nil
      end
    end
  end
end

function ns.SlimSavedVariables(db)
  db = db or ComradeCraftDB
  if type(db) ~= "table" then return end
  local now = (type(time) == "function" and time()) or 0
  if now > 0 then
    PruneTableByTTL(db.ahPrices, ns.AH_REF_TTL or (7 * 86400), now, true)
    PruneTableByTTL(db.ahSeen, ns.AH_SEEN_TTL or (30 * 86400), now, true)
    PruneTableByTTL(db.ahBook, ns.AH_PRICE_TTL or 86400, now, false)
  end
  if type(db.remote) == "table" and next(db.remote) ~= nil then
    local packed = type(db.remotePacked) == "table" and db.remotePacked or {}
    local anyPacked = false
    for k, rec in pairs(db.remote) do
      if type(rec) == "table" then
        local blob = ns.PackRemoteSnapshot(rec)
        if type(blob) == "string" then
          packed[k] = blob
          db.remote[k] = nil
          anyPacked = true
        end
      end
    end
    if anyPacked then
      db.remotePacked = packed
    end
  end
end

ns.On("PLAYER_LOGOUT", function()
  ns.SlimSavedVariables(ComradeCraftDB)
end)
