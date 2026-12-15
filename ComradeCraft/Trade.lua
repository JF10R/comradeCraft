-- Trade: when trading a group member, docks a compact Blizzard panel next to TradeFrame
-- listing what they need from your bags (profession & recipe) and highlights those items
-- in your bags (Blizzard, Baganator, Bagnon, ElvUI). One click places items; never accepts.
local _, ns = ...
local L = ns.L

local Trade = {}
ns.Trade = Trade

local PANEL_W, MAX_ROWS, MAX_SLOTS = 248, 6, 6
local isOpen, dismissed, partnerKey = false, false, nil
local tradeSnap, bothAccepted, wasBothAccepted, castDuringTrade = nil, false, false, {}
local pendingCredit, completeSeen, cancelSeen = nil, false, false -- credit sent items only once the trade completed
local STEP_DELAY = 0.25 -- seconds between placements, so the bag slot locks
local allocatedSlots = {} -- trade slots clicked in-flight before TRADE_PLAYER_ITEM_CHANGED confirms

local function NotifyBags()
  if ns.Bags and ns.Bags.Refresh then ns.Bags.Refresh() end
end

function Trade.IsOpen() return isOpen end
function Trade.CurrentRecipient() return isOpen and partnerKey or nil end

local function ItemInfo(id)
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local name, link
  if get then name, link = get(id) end
  if not name and ns.ItemName then name = ns.ItemName(id) end
  local icon = (C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id))
    or (GetItemIcon and GetItemIcon(id)) or 134400
  return name, link, icon
end

local function FindInBags(item)
  if not (C_Container and C_Container.GetContainerItemInfo) then return nil end
  local lastBag = ns.GetMaxPlayerBag and ns.GetMaxPlayerBag()
    or ((NUM_BAG_SLOTS or 4) + ((NUM_REAGENTBAG_SLOTS and NUM_REAGENTBAG_SLOTS > 0) and 1 or 0))
  for bag = 0, lastBag do
    for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID == item and not info.isLocked then return bag, slot, info.stackCount or 1 end
    end
  end
end

-- Accepted/crafting incoming enchant requests (no output item) for the active trade partner.
function Trade.EnchantRequestsFor(toKey)
  local out = {}
  if not (toKey and ComradeCraftDB and ComradeCraftDB.requests and ns.Requests) then return out end
  local me = ns.CharKey()
  for _, r in pairs(ComradeCraftDB.requests) do
    local dest = ns.Requests.Recipient and ns.Requests.Recipient(r) or r.from
    if (r.status == "accepted" or r.status == "crafting")
      and ns.Requests.Role(r) == "crafter" and r.to == me
      and r.spell and r.spell > 0 and (not r.item or r.item == 0)
      and dest and (dest == toKey or (ns.IsSameChar and ns.IsSameChar(dest, toKey))) then
      out[#out + 1] = r
    end
  end
  return out
end

local function HasLockedInBags(item)
  if not (C_Container and C_Container.GetContainerItemInfo) then return false end
  local lastBag = ns.GetMaxPlayerBag and ns.GetMaxPlayerBag()
    or ((NUM_BAG_SLOTS or 4) + ((NUM_REAGENTBAG_SLOTS and NUM_REAGENTBAG_SLOTS > 0) and 1 or 0))
  for bag = 0, lastBag do
    for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID == item and info.isLocked then return true end
    end
  end
  return false
end

local function SlotOccupiedAPI(i)
  if GetTradePlayerItemLink and GetTradePlayerItemLink(i) then return true end
  if GetTradePlayerItemInfo then
    local name, tex, count = GetTradePlayerItemInfo(i)
    if name or tex or (count and count > 0) then return true end
  end
  return false
end

local function FreeTradeSlot()
  for i = 1, MAX_SLOTS do
    if not allocatedSlots[i] and not SlotOccupiedAPI(i) then return i end
  end
end

-- Paced placement queue: one bag stack (or split) per step into the next free trade slot.
local queue, running = {}, false
local function ResetQueue() queue, running = {}, false end

local function Step()
  local job = queue[1]
  if not job or not isOpen or (InCombatLockdown and InCombatLockdown()) then return ResetQueue() end
  local slotIdx = FreeTradeSlot()
  if not slotIdx then
    ns.Print(L["Trade window is full (%d slots)."]:format(MAX_SLOTS))
    return ResetQueue()
  end
  if CursorHasItem and CursorHasItem() then return ResetQueue() end
  local bag, slot, stack = FindInBags(job.item)
  if bag then
    local take = math.min(job.n, stack)
    if take < stack and C_Container.SplitContainerItem then
      C_Container.SplitContainerItem(bag, slot, take)
    elseif C_Container.PickupContainerItem then
      C_Container.PickupContainerItem(bag, slot)
    end
    if ClickTradeButton then ClickTradeButton(slotIdx) end
    if CursorHasItem and CursorHasItem() then
      if ClearCursor then ClearCursor() end
      table.remove(queue, 1)
    else
      allocatedSlots[slotIdx] = { seen = SlotOccupiedAPI(slotIdx) }
      job.n = job.n - take
      job.retries = nil
    end
  elseif HasLockedInBags(job.item) and (job.retries or 0) < 5 then
    job.retries = (job.retries or 0) + 1
    if C_Timer and C_Timer.After then
      C_Timer.After(STEP_DELAY, Step)
      return
    else
      table.remove(queue, 1)
    end
  else
    table.remove(queue, 1)
  end
  if bag and job.n <= 0 then table.remove(queue, 1) end
  if #queue == 0 then return ResetQueue() end
  if C_Timer and C_Timer.After then C_Timer.After(STEP_DELAY, Step) else ResetQueue() end
end

local function EnqueueItem(item, n)
  if not isOpen or (InCombatLockdown and InCombatLockdown()) or not (n and n > 0) then return false end
  if not FreeTradeSlot() then
    ns.Print(L["Trade window is full (%d slots)."]:format(MAX_SLOTS))
    return false
  end
  for _, job in ipairs(queue) do
    if job.item == item then
      local want = job.want or job.n
      if n > want then
        job.n = job.n + (n - want)
        job.want = n
      end
      return true
    end
  end
  queue[#queue + 1] = { item = item, n = n, want = n }
  return true
end

-- Queues `n` of `item` (several bag stacks if needed) for the trade window. Never accepts trade.
function Trade.PlaceItem(item, n)
  if not EnqueueItem(item, n) then return false end
  if not running then
    running = true
    Step()
  end
  return true
end

function Trade.PlaceAll()
  if not (isOpen and partnerKey and ns.Mail) then return end
  local totals, order = {}, {}
  for _, it in ipairs(ns.Mail.ItemsFor(partnerKey)) do
    local n = it.inBags or 0
    if n > 0 then
      if not totals[it.item] then
        totals[it.item] = 0
        order[#order + 1] = it.item
      end
      totals[it.item] = totals[it.item] + n
    end
  end
  local added = false
  for _, item in ipairs(order) do
    if EnqueueItem(item, totals[item]) then added = true end
  end
  if added and not running then
    running = true
    Step()
  end
end

local panel, button, rows

local function ItemReason(it)
  local base
  if it.reserved then
    return "|cffc080ff" .. L["reserved"] .. "|r"
  elseif it.request then
    base = L["craft request"]
  else
    local parts = {}
    if it.prof then parts[#parts + 1] = it.prof end
    if it.spell and ns.SpellName then
      local sn = ns.SpellName(it.spell)
      if sn and not sn:find("^spell:") then parts[#parts + 1] = sn end
    end
    base = table.concat(parts, " - ")
  end
  if it.convertsTo then
    local tn = ns.ItemName and ns.ItemName(it.convertsTo) or ("item:" .. it.convertsTo)
    return base ~= "" and (base .. " -> " .. tn) or ("-> " .. tn)
  end
  return base
end

local function CreateRow(parent)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(PANEL_W - 20, 28)
  b:SetHighlightTexture("Interface\\Buttons\\UI-Listbox-Highlight2", "ADD")
  b.icon = b:CreateTexture(nil, "ARTWORK")
  b.icon:SetSize(22, 22)
  b.icon:SetPoint("LEFT", 2, 0)
  b.qty = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  b.qty:SetPoint("TOPRIGHT", -2, -2)
  b.qty:SetJustifyH("RIGHT")
  b.name = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  b.name:SetPoint("TOPLEFT", 28, -2)
  b.name:SetPoint("RIGHT", b.qty, "LEFT", -4, 0)
  b.name:SetJustifyH("LEFT")
  b.name:SetWordWrap(false)
  b.sub = b:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  b.sub:SetPoint("BOTTOMLEFT", 28, 2)
  b.sub:SetPoint("RIGHT", -2, 0)
  b.sub:SetJustifyH("LEFT")
  b.sub:SetWordWrap(false)
  b:SetScript("OnEnter", function(self)
    if self.itemID then
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetItemByID(self.itemID)
      GameTooltip:Show()
    elseif self.enchantSpell and GameTooltip.SetSpellByID then
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetSpellByID(self.enchantSpell)
      GameTooltip:AddLine(L["Click to open this enchant for the trade slot."], 0.5, 0.8, 1, true)
      GameTooltip:Show()
    end
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  b:SetScript("OnClick", function(self)
    if self.enchantSpell and ns.OpenRecipe then
      ns.OpenRecipe(self.enchantSpell)
    elseif self.itemID and (self.qtyNum or 0) > 0 then
      Trade.PlaceItem(self.itemID, self.qtyNum)
    end
  end)
  return b
end

local function CreatePanel()
  if panel or not TradeFrame then return end
  panel = CreateFrame("Frame", "ComradeCraftTradePanel", TradeFrame, BackdropTemplateMixin and "BackdropTemplate" or nil)
  panel:SetSize(PANEL_W, 110)
  panel:SetPoint("TOPLEFT", TradeFrame, "TOPRIGHT", 4, -24)
  panel:SetFrameStrata("HIGH")
  if panel.SetBackdrop then
    panel:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", tile = true, tileSize = 16, edgeSize = 16,
      insets = { left = 4, right = 4, top = 4, bottom = 4 } })
    panel:SetBackdropColor(0.06, 0.05, 0.04, 0.94)
    panel:SetBackdropBorderColor(0.8, 0.68, 0.35, 1)
  end
  panel.logo = panel:CreateTexture(nil, "ARTWORK")
  panel.logo:SetSize(16, 16)
  panel.logo:SetPoint("TOPLEFT", 10, -10)
  panel.logo:SetTexture(ns.LOGO)
  panel.title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  panel.title:SetPoint("LEFT", panel.logo, "RIGHT", 6, 0)
  panel.title:SetText("ComradeCraft")
  panel.close = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
  panel.close:SetSize(22, 22)
  panel.close:SetPoint("TOPRIGHT", -2, -2)
  panel.close:SetScript("OnClick", function()
    dismissed = true
    panel:Hide()
  end)
  panel.sub = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  panel.sub:SetPoint("TOPLEFT", 10, -30)
  panel.sub:SetWidth(PANEL_W - 20)
  panel.sub:SetJustifyH("LEFT")
  button = CreateFrame("Button", "ComradeCraftTradeButton", panel, "UIPanelButtonTemplate")
  button:SetSize(PANEL_W - 20, 22)
  button:SetText(L["Place needed items"])
  button:SetScript("OnClick", Trade.PlaceAll)
  panel.foot = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  panel.foot:SetWidth(PANEL_W - 20)
  panel.foot:SetJustifyH("LEFT")
  rows = {}
end

function Trade.UpdatePanel()
  if not panel then return end
  if dismissed or not (isOpen and partnerKey and ns.Mail) or (ns.PanelEnabled and not ns.PanelEnabled("trade")) then
    panel:Hide()
    return
  end
  local items = ns.Mail.ItemsFor(partnerKey)
  local enchants = Trade.EnchantRequestsFor(partnerKey)
  if #items == 0 and #enchants == 0 then
    panel:Hide()
    return
  end
  local chars = ns.AllChars()
  panel.sub:SetText(L["For %s"]:format(ns.ClassColored(partnerKey, chars[partnerKey] and chars[partnerKey].class)))
  local y, bagReady, rIdx = -48, 0, 0 -- rows stay shown across redraws; the unused tail is hidden below
  for _, er in ipairs(enchants) do
    if rIdx >= MAX_ROWS then break end
    rIdx = rIdx + 1
    local r = rows[rIdx]
    if not r then r = CreateRow(panel) rows[rIdx] = r end
    local ico = (C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(er.spell)) or 136244
    local changed = r.mode ~= "enchant" or r.enchantSpell ~= er.spell
    r.mode, r.enchantSpell, r.itemID, r.qtyNum = "enchant", er.spell, nil, nil
    r:ClearAllPoints()
    r:SetPoint("TOPLEFT", 10, y)
    r.icon:SetTexture(ico)
    r.icon:SetDesaturated(false)
    r.icon:SetAlpha(1)
    r.name:SetText("|cff66ccff" .. (ns.SpellName and ns.SpellName(er.spell) or ("spell:" .. er.spell)) .. "|r")
    r.qty:SetText("|cff40ff40" .. L["Enchant"] .. "|r")
    r.sub:SetText(L["Click to open recipe (trade slot 7)"])
    r:Show()
    if changed and GameTooltip and GameTooltip:IsOwned(r) then r:GetScript("OnEnter")(r) end
    y = y - 30
  end
  for i = 1, #items do
    if rIdx >= MAX_ROWS then break end
    rIdx = rIdx + 1
    local it = items[i]
    local r = rows[rIdx]
    if not r then r = CreateRow(panel) rows[rIdx] = r end
    local name, _, icon = ItemInfo(it.item)
    local inBags, inBank = it.inBags or 0, it.inBank or 0
    local bankOnly = inBags == 0
    if not bankOnly then bagReady = bagReady + 1 end
    local changed = r.mode ~= "item" or r.itemID ~= it.item
    r.mode, r.itemID, r.qtyNum, r.enchantSpell = "item", it.item, inBags, false
    r:ClearAllPoints()
    r:SetPoint("TOPLEFT", 10, y)
    r.icon:SetTexture(icon)
    r.icon:SetDesaturated(bankOnly)
    r.icon:SetAlpha(bankOnly and 0.55 or 1)
    local dname = name or ("item:" .. it.item)
    r.name:SetText(bankOnly and ("|cff888888" .. dname .. "|r") or dname)
    r.qty:SetText(bankOnly and ("|cff888888x%d (%s)|r"):format(inBank, L["in bank"]) or ("|cffffd100x" .. inBags .. "|r"))
    r.sub:SetText(ItemReason(it))
    r:Show()
    if changed and GameTooltip and GameTooltip:IsOwned(r) then r:GetScript("OnEnter")(r) end
    y = y - 30
  end
  for i = rIdx + 1, #rows do
    rows[i]:Hide()
    rows[i].mode, rows[i].itemID, rows[i].qtyNum, rows[i].enchantSpell = nil, nil, nil, nil
  end
  if #items > 0 then
    button:SetEnabled(bagReady > 0)
    button:ClearAllPoints()
    button:SetPoint("TOPLEFT", 10, y - 4)
    button:Show()
    y = y - 30
  else
    button:Hide()
  end
  panel.foot:SetPoint("TOPLEFT", 10, y - 2)
  panel.foot:SetText(bagReady > 0 and ("|cff80ff80" .. L["Highlighted in your bags"] .. "|r")
    or (#enchants > 0 and ("|cff66ccff" .. L["Enchant auto-completes request on trade"] .. "|r")
    or ("|cff9d9d9d" .. L["In bank (retrieve first)"] .. "|r")))
  panel:SetHeight(-y + 22)
  panel:Show()
end

local function SnapshotTradeItems()
  local items = {}
  for i = 1, MAX_SLOTS do
    local link = GetTradePlayerItemLink and GetTradePlayerItemLink(i)
    local id = link and tonumber(link:match("item:(%d+)"))
    if id then
      local count
      if GetTradePlayerItemInfo then
        local _, _, c = GetTradePlayerItemInfo(i)
        count = c
      end
      items[id] = (items[id] or 0) + (count or 1)
    end
  end
  tradeSnap = next(items) and items or nil
end

local function Accepted(v)
  return v == 1 or v == true
end

local function AnyTradeSlotNonEmpty()
  for i = 1, MAX_SLOTS do
    if SlotOccupiedAPI(i) then return true end
  end
  return false
end

ns.On("TRADE_SHOW", function()
  isOpen, dismissed, tradeSnap, bothAccepted, wasBothAccepted, castDuringTrade = true, false, nil, false, false, {}
  pendingCredit, completeSeen, cancelSeen = nil, false, false
  allocatedSlots = {}
  ResetQueue()
  local name = ns.UnitFullName and ns.UnitFullName("NPC") or (UnitName and UnitName("NPC"))
  if name and (issecretvalue and issecretvalue(name)) then name = nil end
  partnerKey = name and ns.Mail and ns.Mail.KeyForName(name) or nil
  CreatePanel()
  Trade.UpdatePanel()
  NotifyBags()
end)
ns.On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
  if isOpen and unit == "player" and spellID then castDuringTrade[spellID] = true end
end)
ns.On("TRADE_PLAYER_ITEM_CHANGED", function(slot)
  if not isOpen then return end
  if type(slot) == "number" then
    if allocatedSlots[slot] then
      if SlotOccupiedAPI(slot) then allocatedSlots[slot].seen = true
      elseif allocatedSlots[slot].seen then allocatedSlots[slot] = nil end
    end
  else
    for i = 1, MAX_SLOTS do
      if allocatedSlots[i] then
        if SlotOccupiedAPI(i) then allocatedSlots[i].seen = true
        elseif allocatedSlots[i].seen then allocatedSlots[i] = nil end
      end
    end
  end
  local slotCleared = (type(slot) == "number" and not SlotOccupiedAPI(slot)) or not AnyTradeSlotNonEmpty()
  if not ((completeSeen or wasBothAccepted) and slotCleared) then
    SnapshotTradeItems()
    wasBothAccepted = false
  end
end)
ns.On("TRADE_TARGET_ITEM_CHANGED", function()
  if isOpen and not completeSeen then wasBothAccepted = false end
end)
ns.On("TRADE_ACCEPT_UPDATE", function(playerAccepted, targetAccepted)
  if isOpen then
    if Accepted(playerAccepted) or Accepted(targetAccepted) or AnyTradeSlotNonEmpty() then
      SnapshotTradeItems()
    end
    bothAccepted = Accepted(playerAccepted) and Accepted(targetAccepted)
    if bothAccepted then wasBothAccepted = true end
  end
end)
ns.On("TRADE_REQUEST_CANCEL", function()
  cancelSeen = true
  pendingCredit = nil
  completeSeen = false
end)
local function Credit(rec)
  if rec.snap and ns.Requests.OnItemSent then
    for itemID, qty in pairs(rec.snap) do ns.Requests.OnItemSent(rec.partner, itemID, qty) end
  end
  for _, er in ipairs(Trade.EnchantRequestsFor(rec.partner)) do
    if rec.casts[er.spell] then
      ns.Requests.Set(er.id, "done")
      if ns.PlaySound then ns.PlaySound("shipped") end
    end
  end
end

-- Both accepting is not completion (full bags, Escape): wait for ERR_TRADE_COMPLETE, which may
-- arrive before or after TRADE_CLOSED. Without that global string, credit on close as before.
ns.On("TRADE_CLOSED", function()
  if partnerKey and ns.Requests and not cancelSeen then
    local rec = { partner = partnerKey, snap = tradeSnap, casts = castDuringTrade }
    if completeSeen or ((bothAccepted or wasBothAccepted) and not ERR_TRADE_COMPLETE and not LE_GAME_ERR_TRADE_COMPLETE) then
      Credit(rec)
    elseif (ERR_TRADE_COMPLETE or LE_GAME_ERR_TRADE_COMPLETE) and (rec.snap or next(rec.casts)) then
      pendingCredit = rec
    end
  end
  isOpen, partnerKey, tradeSnap, bothAccepted, wasBothAccepted, castDuringTrade = false, nil, nil, false, false, {}
  completeSeen, cancelSeen = false, false
  allocatedSlots = {}
  ResetQueue()
  if panel then panel:Hide() end
  NotifyBags()
end)
ns.On("UI_INFO_MESSAGE", function(a, b)
  local isCancel = (ERR_TRADE_CANCELLED and (a == ERR_TRADE_CANCELLED or b == ERR_TRADE_CANCELLED))
    or (LE_GAME_ERR_TRADE_CANCELLED and a == LE_GAME_ERR_TRADE_CANCELLED)
  if isCancel then
    cancelSeen = true
    pendingCredit = nil
    completeSeen = false
    return
  end
  local isComplete = (LE_GAME_ERR_TRADE_COMPLETE and a == LE_GAME_ERR_TRADE_COMPLETE)
    or (ERR_TRADE_COMPLETE and (a == ERR_TRADE_COMPLETE or b == ERR_TRADE_COMPLETE))
  if not isComplete then return end
  if pendingCredit then
    local rec = pendingCredit
    pendingCredit = nil
    Credit(rec)
  elseif isOpen and not cancelSeen then
    completeSeen = true
  end
end)
ns.On("BAG_UPDATE_DELAYED", function() if isOpen then Trade.UpdatePanel() end end)
