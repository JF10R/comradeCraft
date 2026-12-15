-- AuctionPanel: compact Blizzard side panel docked to the Auction House frame.
-- Lists missing mats from your plans + Wishlist, shows estimated cost vs your gold balance,
-- flags overpriced live listings, and lets you search any item in the AH in 1 click (even
-- without TSM or Auctionator).
local _, ns = ...
local L = ns.L

local AH = {}
ns.AuctionPanel = AH

local PANEL_W, MAX_ROWS = 258, 10
local isOpen = false
local Draw -- redraw that keeps the audit cache (AH.UpdatePanel drops it)

-- Pure: missing non-vendor materials for the current character (plans + Wishlist), sorted
-- by urgency then estimated cost. Returns items, totalCost, allPriced.
function AH.Items()
  local out, total, complete = {}, 0, true
  if not (ComradeCraftDB and ComradeCraftDB.chars) then return out, total, complete end
  local c = ComradeCraftDB.chars[ns.CharKey()]
  if not c then return out, total, complete end
  local byItem = {}
  for _, need in pairs(c.needs or {}) do
    for item, n in pairs(need.items or {}) do
      if n > 0 and not (ns.IsVendorItem and ns.IsVendorItem(item)) then
        local e = byItem[item]
        local step = need.when and need.when[item]
        if not e then
          e = { item = item, n = 0, step = step }
          byItem[item] = e
          out[#out + 1] = e
        end
        e.n = e.n + n
        if step and (not e.step or step < e.step) then e.step = step end
      end
    end
  end
  for _, e in ipairs(out) do
    local unit = ns.PriceSource and ns.PriceSource(e.item)
    if unit and unit > 0 then
      e.unit = unit
      e.cost = unit * e.n
      total = total + e.cost
    else
      complete = false
    end
  end
  table.sort(out, function(a, b)
    local ua, ub = ns.UrgencyRank(a.step), ns.UrgencyRank(b.step)
    if ua ~= ub then return ua < ub end
    return (a.cost or 0) > (b.cost or 0)
  end)
  return out, total, complete
end

-- Unpriced { item, forWho, crafter } list of unlearned BoE BiS patterns (the heavy audit pass).
local function PatternIds()
  local out, seen = {}, {}
  local function AddPat(rid, forWho, crafter)
    if rid and rid > 0 and not seen[rid] and not (ns.IsBoP and ns.IsBoP(rid)) then
      seen[rid] = true
      out[#out + 1] = { item = rid, forWho = forWho, crafter = crafter }
    end
  end
  local groups = ns.Audit and ns.Audit.Run and ns.Audit.Run() or {}
  for _, grp in ipairs(groups) do
    for _, p in ipairs(grp.patterns or {}) do AddPat(p.recipeItem, grp.targetKey, p.crafter) end
  end
  local me = ns.CharKey and ns.CharKey()
  if me and ns.Audit and ns.Audit.PatternsForCrafter then
    for _, p in ipairs(ns.Audit.PatternsForCrafter(me)) do
      AddPat(p.recipeItem, p.forList and p.forList[1] and p.forList[1].key or me, me)
    end
  end
  return out
end

-- Pure: unlearned BoE (non-BoP) BiS patterns from Audit.Run() + PatternsForCrafter() worth
-- searching on the AH, priced now. `ids`: optional cached PatternIds() result.
function AH.BoEPatterns(ids)
  local out = {}
  for _, p in ipairs(ids or PatternIds()) do
    local unit = ns.PriceSource and ns.PriceSource(p.item)
    out[#out + 1] = { item = p.item, n = 1, cost = unit and unit > 0 and unit or nil,
      forWho = p.forWho, crafter = p.crafter }
  end
  table.sort(out, function(a, b) return (a.cost or 1e12) < (b.cost or 1e12) end)
  return out
end

-- Live AH Bargain Radar: tracks listings seen while browsing the AH (works with TSM/Auctionator
-- market prices, or falls back to a local rolling average in ComradeCraftDB.ahSeen).
local liveSeen = {} -- [itemID] = { price = lowestLiveCopper, ref = marketCopper, pct = discountPct }
local BARGAIN_MIN_PCT = 20
local SEEN_TTL = 30 * 86400 -- ahSeen entries not refreshed for 30 days are dropped
local recorded = {} -- items already fed into ahSeen this AH visit (re-sorts re-send the same rows)

local function RecordSeenPrice(itemID, price)
  if not (ComradeCraftDB and itemID and itemID > 0 and price and price > 0)
    or ns.IsNeutralAH() then return end
  ComradeCraftDB.ahSeen = ComradeCraftDB.ahSeen or {}
  local cur = ComradeCraftDB.ahSeen[itemID]
  local rec = recorded[itemID]
  if not rec then
    if type(cur) ~= "table" then
      recorded[itemID] = { price = price, baseAvg = price, baseN = 0 }
      ComradeCraftDB.ahSeen[itemID] = { avg = price, n = 1, t = time() }
    else
      local baseAvg = cur.avg or price
      local baseN = cur.n or 1
      recorded[itemID] = { price = price, baseAvg = baseAvg, baseN = baseN }
      local n = math.min(20, baseN + 1)
      cur.avg = math.floor((baseAvg * (n - 1) + price) / n + 0.5)
      cur.n, cur.t = n, time()
    end
  elseif price < rec.price then
    rec.price = price
    if rec.baseN == 0 then
      ComradeCraftDB.ahSeen[itemID] = { avg = price, n = 1, t = time() }
    else
      local n = math.min(20, rec.baseN + 1)
      cur = type(cur) == "table" and cur or { avg = rec.baseAvg, n = n, t = time() }
      cur.avg = math.floor((rec.baseAvg * (n - 1) + price) / n + 0.5)
      cur.n, cur.t = n, time()
      ComradeCraftDB.ahSeen[itemID] = cur
    end
  end
end

-- Undated entries predate the once-per-visit count (biased averages): dropped too.
local lastPruneTbl, lastPruneTs = nil, -1
local function PruneSeen()
  local seen = ComradeCraftDB and ComradeCraftDB.ahSeen
  if not seen then return end
  local now = time()
  if seen == lastPruneTbl and now >= lastPruneTs and (now - lastPruneTs) < 600 then
    -- Still drop any newly injected undated entry if present in small test tables
    local n = 0
    for id, e in pairs(seen) do
      if type(e) ~= "table" or not e.t then seen[id] = nil end
      n = n + 1
      if n > 32 then return end
    end
    return
  end
  lastPruneTbl, lastPruneTs = seen, now
  for id, e in pairs(seen) do
    if type(e) ~= "table" or now - (e.t or 0) > SEEN_TTL then seen[id] = nil end
  end
end

function AH.ReferencePrice(itemID)
  -- Not ns.PriceSource: Scan.lua has already stored this scan's listing as the live price.
  local p = ns.ReferencePrice and ns.ReferencePrice(itemID)
  if p and p > 0 then return p end
  local s = ComradeCraftDB and ComradeCraftDB.ahSeen and ComradeCraftDB.ahSeen[itemID]
  if type(s) == "table" and (s.n or 0) >= 2 and (s.avg or 0) > 0 then return s.avg end
end

function AH.ObserveListing(itemID, unitPrice)
  if not (itemID and itemID > 0 and unitPrice and unitPrice > 0) then return false end
  local ref = AH.ReferencePrice(itemID)
  RecordSeenPrice(itemID, unitPrice)
  if ref and ref > 0 then
    local pct = math.floor((1 - unitPrice / ref) * 100 + 0.5)
    if pct >= BARGAIN_MIN_PCT then
      local prev = liveSeen[itemID]
      if not prev or unitPrice < prev.price then
        liveSeen[itemID] = { price = unitPrice, ref = ref, pct = pct }
        return true
      end
    end
  end
  return false
end

local panelItems = {} -- items on the panel rows: only their info/price updates trigger a redraw
local drawPending, drawGen = false, 0
local function ScheduleDraw()
  if not isOpen then return end
  if not (C_Timer and C_Timer.After) then
    Draw()
    return
  end
  if drawPending then return end
  drawPending = true
  local gen = drawGen
  C_Timer.After(0.25, function()
    if gen ~= drawGen then return end
    drawPending = false
    if isOpen then Draw() end
  end)
end

local function BuildBargainWant(patterns)
  local want = {}
  if ns.GroupPlan then
    for _, row in ipairs(ns.GroupPlan()) do
      if (row.toGet or 0) > 0 and not (ns.IsVendorItem and ns.IsVendorItem(row.item)) then
        local who = row.by and row.by[1] and row.by[1].key or nil
        want[row.item] = { n = row.toGet, forWho = who }
      end
    end
  end
  for _, p in ipairs(patterns or AH.BoEPatterns()) do
    if not want[p.item] then want[p.item] = { n = 1, forWho = p.forWho } end
  end
  return want
end

-- Pure: group-needed materials & unlearned BoE BiS patterns spotted at >= 20% below market.
-- `patterns`: optional AH.BoEPatterns() result already built for this redraw.
function AH.Bargains(patterns, cachedWant)
  if not next(liveSeen) then return {} end
  local want = cachedWant or BuildBargainWant(patterns)
  local out = {}
  for itemID, info in pairs(liveSeen) do
    local w = want[itemID]
    if w and info.pct >= BARGAIN_MIN_PCT then
      out[#out + 1] = { item = itemID, n = w.n, forWho = w.forWho,
        cost = info.price, ref = info.ref, pct = info.pct }
    end
  end
  table.sort(out, function(a, b) return a.pct > b.pct end)
  return out
end

-- `added`: AUCTION_HOUSE_BROWSE_RESULTS_ADDED payload, so pages aren't re-counted in ahSeen.
local browseCursor = 0
local function ScanBrowseResults(added)
  if not isOpen then return end
  local bestByItem = {}
  if C_AuctionHouse and C_AuctionHouse.GetBrowseResults then
    local ok, list = true, added
    local startIdx = 1
    if type(added) ~= "table" then
      ok, list = pcall(C_AuctionHouse.GetBrowseResults)
      if ok and type(list) == "table" then
        startIdx = (browseCursor < #list) and (browseCursor + 1) or 1
        browseCursor = #list
      end
    end
    local now = time()
    local ahPrices = ComradeCraftDB and ComradeCraftDB.ahPrices
    local rowsTbl = (ok and type(list) == "table") and list or {}
    for idx = startIdx, #rowsTbl do
      local r = rowsTbl[idx]
      local id = r and r.itemKey and r.itemKey.itemID
      local hasBuyout = r and r.buyoutAmount and r.buyoutAmount > 0
      local price = r and (hasBuyout and r.buyoutAmount or r.minPrice)
      if id and price and price > 0 then
        local ap = ahPrices and ahPrices[id]
        local skipBid = not hasBuyout and ap and ap.exact and (now - (ap.t or 0)) <= 60 and price < (ap.price or 0)
        if not skipBid and (not bestByItem[id] or price < bestByItem[id]) then
          bestByItem[id] = price
        end
      end
    end
  elseif GetNumAuctionItems and GetAuctionItemInfo then
    local n = GetNumAuctionItems("list") or 0
    for i = 1, math.min(n, 200) do
      local _, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, saleStatus, itemID = GetAuctionItemInfo("list", i)
      if itemID and saleStatus ~= 1 and buyout and buyout > 0 then
        local unit = math.floor(buyout / math.max(1, count or 1))
        if unit > 0 and (not bestByItem[itemID] or unit < bestByItem[itemID]) then
          bestByItem[itemID] = unit
        end
      end
    end
  end
  local needRedraw = false
  for id, price in pairs(bestByItem) do
    local newBargain = AH.ObserveListing(id, price)
    if newBargain or panelItems[id] then
      needRedraw = true
    end
  end
  if needRedraw then ScheduleDraw() end
end

-- Searches `itemID` directly in the open Auction House (External AH Terminal provider first,
-- Blizzard Buy tab, Auctionator Shopping when already open, or legacy Classic AH).
function AH.SearchItem(itemID)
  if not (isOpen and itemID) then return false end
  if ns.YieldAutoPrice then ns.YieldAutoPrice(8.0) end
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local name = (get and get(itemID)) or (ns.CachedItemName and ns.CachedItemName(itemID)) or nil
  -- 0. External AH Terminal provider (registered companion AH tab - stays in-tab, 0ms, zero Auctionator freeze).
  if ns.SearchAHExternal and ns.SearchAHExternal(itemID, name) then
    return true
  end
  if not name then
    if C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, itemID) end
    return false
  end
  -- 1. If Blizzard's modern Buy SearchBar is currently visible, search directly in it.
  local sb = type(AuctionHouseFrame) == "table" and rawget(AuctionHouseFrame, "SearchBar") or (AuctionHouseFrame and AuctionHouseFrame.SearchBar)
  local throttled = C_AuctionHouse and C_AuctionHouse.IsThrottledMessageSystemReady and not C_AuctionHouse.IsThrottledMessageSystemReady()
  if type(sb) == "table" and type(sb.SearchBox) == "table" and sb.IsShown and sb:IsShown() then
    if throttled then return false end
    sb.SearchBox:SetText(name)
    if sb.StartSearch then
      pcall(sb.StartSearch, sb)
    elseif C_AuctionHouse and C_AuctionHouse.SendBrowseQuery then
      pcall(C_AuctionHouse.SendBrowseQuery, { searchString = name, sorts = {}, filters = {} })
    end
    return true
  end
  -- 2. Only delegate to Auctionator if the player is ALREADY viewing Auctionator's Shopping tab
  --    (calling MultiSearchExact cold from another tab forces a tab switch + synchronous DB unpack hang).
  local atrShopShown = type(AuctionatorShoppingFrame) == "table" and AuctionatorShoppingFrame.IsShown and AuctionatorShoppingFrame:IsShown()
  if atrShopShown and Auctionator and Auctionator.API and Auctionator.API.v1 and Auctionator.API.v1.MultiSearchExact then
    local clean = name:gsub('[;^"]', "")
    local ok = pcall(Auctionator.API.v1.MultiSearchExact, "ComradeCraft", { clean })
    if ok then return true end
  end
  -- 3. Fallback: modern AH SendBrowseQuery (without minLevel/maxLevel=0) or Classic QueryAuctionItems.
  if C_AuctionHouse and C_AuctionHouse.SendBrowseQuery then
    if throttled then return false end
    if AuctionHouseFrame and AuctionHouseFrame.SetDisplayMode and AuctionHouseFrameDisplayMode
      and AuctionHouseFrameDisplayMode.Buy then
      pcall(AuctionHouseFrame.SetDisplayMode, AuctionHouseFrame, AuctionHouseFrameDisplayMode.Buy)
    end
    if type(sb) == "table" and type(sb.SearchBox) == "table" then sb.SearchBox:SetText(name) end
    pcall(C_AuctionHouse.SendBrowseQuery, { searchString = name, sorts = {}, filters = {} })
    return true
  elseif BrowseName and QueryAuctionItems then
    BrowseName:SetText(name)
    pcall(QueryAuctionItems, name)
    return true
  end
  return false
end

-- Price mats stepper: one native AH search per click for plan mats without a fresh price.
local priceTried, priceStepping = {}, false -- this AH visit: items queried; refresh owed

-- Pure: needed non-vendor plan + Wishlist (line 0) mats; returns remaining (unpriced,
-- not yet queried this visit, by item ID) and the total count.
function AH.PriceQueue()
  local c = ComradeCraftDB and ComradeCraftDB.chars and ComradeCraftDB.chars[ns.CharKey()]
  local seen, left, total = {}, {}, 0
  for _, need in pairs(c and c.needs or {}) do
    for item, n in pairs(need.items or {}) do
      if n > 0 and not seen[item] and not ns.IsVendorItem(item) then
        seen[item], total = true, total + 1
        if not ns.LiveAHPrice(item) and not priceTried[item] then left[#left + 1] = item end
      end
    end
  end
  table.sort(left)
  return left, total
end

function AH.CanPriceMats()
  return isOpen and not ns.PriceSourceIsComplete() and C_AuctionHouse ~= nil
    and C_AuctionHouse.SendSearchQuery ~= nil
end

-- Click handler: sends at most ONE search (one hardware event = one action).
function AH.PriceNext()
  if not AH.CanPriceMats() then return false end
  local C = C_AuctionHouse
  if C.IsThrottledMessageSystemReady and not C.IsThrottledMessageSystemReady() then return false end
  local item = AH.PriceQueue()[1]
  if not item then return false end
  if ns.YieldAutoPrice then ns.YieldAutoPrice(8.0) end
  local key = C.MakeItemKey and C.MakeItemKey(item) or { itemID = item }
  local price = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0
  priceTried[item], priceStepping = true, true
  pcall(C.SendSearchQuery, key, { { sortOrder = price, reverseSort = false } }, false)
  Draw()
  return true
end

-- Search result (after Scan.lua recorded it): feed exact buyouts, redraw; queue empty -> refresh once.
local function OnSearchResult(arg1)
  if not isOpen then return end
  if type(arg1) == "number" and C_AuctionHouse and C_AuctionHouse.GetCommoditySearchResultInfo then
    local ok, r = pcall(C_AuctionHouse.GetCommoditySearchResultInfo, arg1, 1)
    if ok and type(r) == "table" and type(r.unitPrice) == "number" and r.unitPrice > 0 then
      AH.ObserveListing(arg1, r.unitPrice)
    end
  elseif type(arg1) == "table" and arg1.itemID and C_AuctionHouse
    and C_AuctionHouse.GetNumItemSearchResults and C_AuctionHouse.GetItemSearchResultInfo then
    local okN, n = pcall(C_AuctionHouse.GetNumItemSearchResults, arg1)
    local best
    for i = 1, (okN and type(n) == "number") and math.min(n, 200) or 0 do
      local ok, r = pcall(C_AuctionHouse.GetItemSearchResultInfo, arg1, i)
      local b = ok and type(r) == "table" and r.buyoutAmount
      if type(b) == "number" and b > 0 then
        local unit = math.floor(b / math.max(1, r.quantity or 1))
        if unit > 0 and (not best or unit < best) then best = unit end
      end
    end
    if best then
      if liveSeen[arg1.itemID] and best > liveSeen[arg1.itemID].price then
        liveSeen[arg1.itemID] = nil
      end
      AH.ObserveListing(arg1.itemID, best)
    else
      liveSeen[arg1.itemID] = nil
    end
  end
  if priceStepping and #AH.PriceQueue() == 0 then
    priceStepping = false
    ns.DetectPriceSource()
    ns.RequestRefresh()
  end
  ScheduleDraw()
end

local panel, rows, dismissed = nil, nil, false
local activeTab = "mats" -- "mats" | "patterns"

local function ItemInfo(id)
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local name = get and get(id)
  if name then
    if ns.RememberItemName then ns.RememberItemName(id, name) end
  elseif id and id ~= 0 then
    if ns.RequestItemData then ns.RequestItemData(id) end
    name = (ns.CachedItemName and ns.CachedItemName(id)) or nil
  end
  local icon = (C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id))
    or (GetItemIcon and GetItemIcon(id)) or 134400
  return name, icon
end

local function CreateRow(parent)
  local b = CreateFrame("Button", nil, parent)
  b:SetSize(PANEL_W - 20, 24)
  b:SetHighlightTexture("Interface\\Buttons\\UI-Listbox-Highlight2", "ADD")
  b.icon = b:CreateTexture(nil, "ARTWORK")
  b.icon:SetSize(18, 18)
  b.icon:SetPoint("LEFT", 2, 0)
  b.cost = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  b.cost:SetPoint("RIGHT", -2, 0)
  b.cost:SetJustifyH("RIGHT")
  b.name = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  b.name:SetPoint("LEFT", 24, 0)
  b.name:SetPoint("RIGHT", b.cost, "LEFT", -6, 0)
  b.name:SetJustifyH("LEFT")
  b.name:SetWordWrap(false)
  b:SetScript("OnEnter", function(self)
    if self.itemID then
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetItemByID(self.itemID)
      if self.forWho then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine(L["For %s"]:format(ns.DisplayName(self.forWho)), 1, 0.82, 0)
      end
      GameTooltip:AddLine(" ")
      GameTooltip:AddLine(L["Click: search in Auction House."], 0.5, 0.8, 1)
      GameTooltip:Show()
    end
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  b:SetScript("OnClick", function(self)
    if not self.itemID then return end
    if IsShiftKeyDown and IsShiftKeyDown() then
      local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
      local name, link
      if get then name, link = get(self.itemID) end
      if link and HandleModifiedItemClick and HandleModifiedItemClick(link) then return end
      if link and ChatEdit_InsertLink and ChatEdit_InsertLink(link) then return end
      if name then
        local focus = GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus()
        if focus and focus.Insert then focus:Insert(name) return end
      end
    end
    AH.SearchItem(self.itemID)
  end)
  return b
end

local function CreatePanel()
  local anchor = AuctionHouseFrame or AuctionFrame
  if panel or not anchor then return end
  panel = CreateFrame("Frame", "ComradeCraftAHPanel", anchor, BackdropTemplateMixin and "BackdropTemplate" or nil)
  panel:SetSize(PANEL_W, 120)
  panel:SetPoint("TOPLEFT", anchor, "TOPRIGHT", 4, -24)
  panel:SetFrameStrata("HIGH")
  if panel.SetBackdrop then
    panel:SetBackdrop({ bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
      edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", tile = true, tileSize = 16, edgeSize = 16,
      insets = { left = 4, right = 4, top = 4, bottom = 4 } })
    panel:SetBackdropColor(0.043, 0.059, 0.090, 0.96)
    panel:SetBackdropBorderColor(0.722, 0.588, 0.267, 0.98)
  end
  panel.logo = panel:CreateTexture(nil, "ARTWORK")
  panel.logo:SetSize(16, 16)
  panel.logo:SetPoint("TOPLEFT", 10, -10)
  panel.logo:SetTexture(ns.LOGO)
  panel.title = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  panel.title:SetPoint("LEFT", panel.logo, "RIGHT", 6, 0)
  panel.title:SetText(L["To buy at the AH"])
  panel.close = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
  panel.close:SetSize(22, 22)
  panel.close:SetPoint("TOPRIGHT", -2, -2)
  panel.close:SetScript("OnClick", function() dismissed = true panel:Hide() end)
  panel.matsBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  panel.matsBtn:SetSize(74, 18)
  panel.matsBtn:SetPoint("TOPLEFT", 10, -30)
  panel.matsBtn:SetText(L["Materials"])
  panel.matsBtn:SetScript("OnClick", function() activeTab = "mats" Draw() end)
  panel.patBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  panel.patBtn:SetSize(82, 18)
  panel.patBtn:SetPoint("LEFT", panel.matsBtn, "RIGHT", 4, 0)
  panel.patBtn:SetText(L["BoE patterns"])
  panel.patBtn:SetScript("OnClick", function() activeTab = "patterns" Draw() end)
  panel.dealBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  panel.dealBtn:SetSize(74, 18)
  panel.dealBtn:SetPoint("LEFT", panel.patBtn, "RIGHT", 4, 0)
  panel.dealBtn:SetText(L["Bargains"])
  panel.dealBtn:SetScript("OnClick", function() activeTab = "bargains" Draw() end)
  panel.sub = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  panel.sub:SetPoint("TOPLEFT", 10, -52)
  panel.sub:SetWidth(PANEL_W - 20)
  panel.sub:SetJustifyH("LEFT")
  panel.foot = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  panel.foot:SetWidth(PANEL_W - 20)
  panel.foot:SetJustifyH("LEFT")
  panel.priceBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  panel.priceBtn:SetSize(PANEL_W - 20, 20)
  panel.priceBtn:SetScript("OnClick", function() AH.PriceNext() end)
  panel.priceBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine(L["Each click searches the next material without a price."], 1, 1, 1, true)
    GameTooltip:Show()
  end)
  panel.priceBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
  panel.autoBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
  panel.autoBtn:SetSize(PANEL_W - 20, 20)
  panel.autoBtn:SetScript("OnClick", function()
    if ns.SetAutoPriceEnabled then ns.SetAutoPriceEnabled(not ns.AutoPriceEnabled()) end
  end)
  panel.autoBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:AddLine(L["Automatically checks unpriced/stale AH items while the Auction House is open (yields when you click or search)."], 1, 1, 1, true)
    GameTooltip:Show()
  end)
  panel.autoBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
  panel.autoStatus = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  panel.autoStatus:SetWidth(PANEL_W - 20)
  panel.autoStatus:SetJustifyH("LEFT")
  rows = {}
end

local patIds -- PatternIds() cache: bag/browse redraws reuse it, AH.UpdatePanel (Core refresh) drops it
function AH.BoEPatternIDs()
  patIds = patIds or PatternIds()
  return patIds
end
local pinnedMats, cachedPatterns, cachedBargainWant -- pinned row order & group-want cache while AH stays open

local function RepricePinnedMats(list)
  local total = 0
  for _, e in ipairs(list) do
    local unit = ns.PriceSource and ns.PriceSource(e.item)
    if unit and unit > 0 then
      e.unit = unit
      e.cost = unit * e.n
      total = total + e.cost
    else
      e.unit, e.cost = nil, nil
    end
  end
  return list, total
end

local function RepricePinnedPatterns(list)
  for _, p in ipairs(list) do
    local unit = ns.PriceSource and ns.PriceSource(p.item)
    p.cost = (unit and unit > 0) and unit or nil
  end
  return list
end

function Draw()
  drawPending, drawGen = false, drawGen + 1
  if dismissed or not isOpen or (ns.PanelEnabled and not ns.PanelEnabled("ah")) then
    if panel then panel:Hide() end
    return
  end
  if not panel then CreatePanel() end
  if not panel then return end
  local items, total
  if pinnedMats then
    items, total = RepricePinnedMats(pinnedMats)
  else
    items, total = AH.Items()
    pinnedMats = items
  end
  patIds = patIds or PatternIds()
  local patterns
  if cachedPatterns then
    patterns = RepricePinnedPatterns(cachedPatterns)
  else
    patterns = AH.BoEPatterns(patIds)
    cachedPatterns = patterns
  end
  cachedBargainWant = cachedBargainWant or BuildBargainWant(patterns)
  local bargains = AH.Bargains(patterns, cachedBargainWant)
  if #items == 0 and #patterns == 0 and #bargains == 0 then panel:Hide() return end
  if activeTab == "bargains" and #bargains == 0 then activeTab = #items > 0 and "mats" or "patterns"
  elseif activeTab == "patterns" and #patterns == 0 then activeTab = #items > 0 and "mats" or "bargains"
  elseif activeTab == "mats" and #items == 0 then activeTab = #bargains > 0 and "bargains" or "patterns" end
  local showTabs = #patterns > 0 or #bargains > 0
  panel.matsBtn:SetShown(showTabs)
  panel.patBtn:SetShown(showTabs)
  panel.dealBtn:SetShown(showTabs and #bargains > 0)
  if showTabs then
    local nBtns = #bargains > 0 and 3 or 2
    local bw = nBtns == 3 and 76 or 116
    panel.matsBtn:SetWidth(bw)
    panel.patBtn:SetWidth(bw)
    panel.dealBtn:SetWidth(bw)
    panel.matsBtn:SetEnabled(activeTab ~= "mats")
    panel.patBtn:SetEnabled(activeTab ~= "patterns" and #patterns > 0)
    panel.dealBtn:SetEnabled(activeTab ~= "bargains" and #bargains > 0)
    panel.patBtn:SetText(("%s (%d)"):format(L["Patterns"], #patterns))
    panel.dealBtn:SetText(("|cff40ff40%s (%d)|r"):format(L["Deals"], #bargains))
  end
  local list = activeTab == "bargains" and bargains or (activeTab == "patterns" and patterns or items)
  local gold = (GetMoney and GetMoney()) or 0
  panel.sub:ClearAllPoints()
  panel.sub:SetPoint("TOPLEFT", 10, showTabs and -52 or -30)
  panel.sub:SetText(activeTab == "bargains" and L["Group needs spotted below market price."] or L["Click an item to search it."])
  -- Rows stay shown across redraws: hiding the hovered row fires OnLeave and the tooltip flickers.
  local count = math.min(#list, MAX_ROWS)
  for i = count + 1, #rows do rows[i]:Hide() end
  panelItems = {}
  local y = showTabs and -68 or -46
  for i = 1, count do
    local it = list[i]
    local r = rows[i]
    if not r then r = CreateRow(panel) rows[i] = r end
    local name, icon = ItemInfo(it.item)
    if not name and ns.RequestItemData then ns.RequestItemData(it.item) end
    panelItems[it.item] = true
    local changed = r.itemID ~= it.item or r.forWho ~= it.forWho
    r.itemID, r.forWho = it.item, it.forWho
    r:ClearAllPoints()
    r:SetPoint("TOPLEFT", 10, y)
    r.icon:SetTexture(icon)
    local label = name or ("item:" .. it.item)
    if activeTab == "bargains" then
      r.name:SetText(label)
      r.cost:SetText(("|cff40ff40-%d%%|r %s"):format(it.pct or 0, ns.Money(math.floor(it.cost or 0))))
    else
      r.name:SetText(activeTab == "patterns" and label or ("%dx %s"):format(it.n, label))
      r.cost:SetText(it.cost and ("|cffffd100" .. ns.Money(math.floor(it.cost)) .. "|r") or "|cff9d9d9d?|r")
    end
    r:Show()
    if changed and GameTooltip and GameTooltip:IsOwned(r) then r:GetScript("OnEnter")(r) end
    y = y - 24
  end
  local col = total > 0 and (gold >= total and "40ff40" or "ff8040") or "9d9d9d"
  panel.foot:ClearAllPoints()
  panel.foot:SetPoint("TOPLEFT", 10, y - 6)
  panel.foot:SetText((activeTab == "mats" and total > 0)
    and L["Total: %s (you have %s)"]:format("|cff" .. col .. ns.Money(math.floor(total)) .. "|r", ns.Money(gold))
    or L["Gold: %s"]:format(ns.Money(gold)))
  local pb = panel.priceBtn
  if activeTab == "mats" and AH.CanPriceMats() then
    local left, n = AH.PriceQueue()
    pb:ClearAllPoints()
    pb:SetPoint("TOPLEFT", 10, y - 24)
    if #left > 0 then
      pb:SetText(L["Price mats (%d/%d)"]:format(n - #left, n))
    else
      local priced = 0
      for _, it in ipairs(items) do if ns.LiveAHPrice(it.item) then priced = priced + 1 end end
      pb:SetText(L["Mats priced (%d/%d)"]:format(priced, n))
    end
    pb:SetEnabled(#left > 0)
    pb:Show()
    y = y - 26
  else
    pb:Hide()
  end
  if panel.autoBtn and C_AuctionHouse and C_AuctionHouse.SendSearchQuery and not ns.IsNeutralAH()
    and not (ns.HasExternalAutoPricer and ns.HasExternalAutoPricer()) then
    local on = ns.AutoPriceEnabled and ns.AutoPriceEnabled() or false
    local paused = ns.AutoPricePaused and ns.AutoPricePaused() or false
    local done, tot = 0, 0
    if ns.AutoPriceStatus then done, tot = ns.AutoPriceStatus() end
    panel.autoBtn:ClearAllPoints()
    panel.autoBtn:SetPoint("TOPLEFT", 10, y - 24)
    panel.autoBtn:SetText(on and L["Auto-price: ON"] or L["Auto-price: OFF"])
    panel.autoBtn:Show()
    y = y - 24
    if on and paused then
      panel.autoStatus:ClearAllPoints()
      panel.autoStatus:SetPoint("TOPLEFT", 10, y - 4)
      panel.autoStatus:SetText("|cffff8040" .. L["Paused (AH throttled)"] .. "|r")
      panel.autoStatus:Show()
      y = y - 16
    elseif on and tot > 0 then
      panel.autoStatus:ClearAllPoints()
      panel.autoStatus:SetPoint("TOPLEFT", 10, y - 4)
      panel.autoStatus:SetText(L["Background price check: %d/%d"]:format(done, tot))
      panel.autoStatus:Show()
      y = y - 16
    else
      panel.autoStatus:Hide()
    end
  else
    if panel.autoBtn then panel.autoBtn:Hide() end
    if panel.autoStatus then panel.autoStatus:Hide() end
  end
  panel:SetHeight(-y + 30)
  panel:Show()
end

function AH.NotifyAutoPrice()
  if isOpen then ScheduleDraw() end
end

function AH.UpdatePanel()
  patIds, pinnedMats, cachedPatterns, cachedBargainWant = nil, nil, nil, nil
  Draw()
end

ns.On("AUCTION_HOUSE_SHOW", function()
  isOpen, dismissed, recorded = true, false, {}
  PruneSeen()
  pinnedMats, cachedPatterns, cachedBargainWant = nil, nil, nil
  local isLiveWoW = type(UIParent) == "table" and type(rawget(UIParent, 0)) == "userdata"
  if isLiveWoW and C_Timer and C_Timer.After then
    -- Stagger panel creation/draw 1-2 frames after AUCTION_HOUSE_SHOW so 22 handlers don't freeze the opening frame!
    C_Timer.After(0.08, function()
      if not isOpen then return end
      CreatePanel()
      Draw()
    end)
  else
    CreatePanel()
    Draw()
  end
end)
ns.On("AUCTION_HOUSE_CLOSED", function()
  isOpen, drawPending, drawGen, browseCursor = false, false, drawGen + 1, 0
  liveSeen, priceTried, priceStepping, recorded, patIds = {}, {}, false, {}, nil
  pinnedMats, cachedPatterns, cachedBargainWant = nil, nil, nil
  if panel then panel:Hide() end
end)
ns.On("COMMODITY_SEARCH_RESULTS_UPDATED", OnSearchResult)
ns.On("ITEM_SEARCH_RESULTS_UPDATED", OnSearchResult)
ns.On("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", function()
  browseCursor = 0
  ScanBrowseResults()
end)
ns.On("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", ScanBrowseResults)
ns.On("AUCTION_ITEM_LIST_UPDATE", function()
  if not (C_AuctionHouse and C_AuctionHouse.GetBrowseResults) then ScanBrowseResults() end
end)
ns.On("BAG_UPDATE_DELAYED", function()
  if isOpen then
    pinnedMats, cachedBargainWant = nil, nil
    ScheduleDraw()
  end
end)
local infoRefreshPending = false
ns.On("GET_ITEM_INFO_RECEIVED", function(itemID, success)
  if success ~= false and type(itemID) == "number" and itemID > 0 and ns.RememberItemName then
    local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local nm = get and get(itemID)
    if nm then ns.RememberItemName(itemID, nm) end
  end
  if not isOpen or infoRefreshPending or not panelItems[itemID] then return end
  infoRefreshPending = true
  if C_Timer and C_Timer.After then
    C_Timer.After(0.15, function()
      infoRefreshPending = false
      if isOpen then Draw() end
    end)
  else
    infoRefreshPending = false
    Draw()
  end
end)
