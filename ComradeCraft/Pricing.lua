-- Pricing: AH price sources (live scans, TSM, Auctionator), vendor item list,
-- deposit estimates, BoP checks, and resale options (vendor / disenchant / AH).
local _, ns = ...

-- Reagents sold by vendors (checked against ItemSparse names, build 1.60.1.70888), plus
-- whatever the addon has seen on merchants (ComradeCraftDB.vendorSeen). Not group needs.
ns.VENDOR_ITEMS = {
  [2320] = true, [2321] = true, [4291] = true, [8343] = true, [14341] = true, -- threads
  [4340] = true, [6260] = true, [2604] = true, [4341] = true, [2605] = true, -- dyes
  [2325] = true, [6261] = true, [4342] = true, [10290] = true, [2324] = true, -- dyes, bleach
  [2678] = true, [2692] = true, [3713] = true, [159] = true, [1179] = true,   -- cooking
  [3371] = true, [3372] = true, [8925] = true, [18256] = true,                -- vials
  [2880] = true, [3466] = true, [3857] = true, [4289] = true, [4470] = true,  -- flux, coal, salt, wood
  [6217] = true, [4399] = true, [4400] = true,                         -- rod, stocks
  [2928] = true, [2930] = true, [8923] = true, [8924] = true, [5173] = true,  -- poison reagents (Rogue vendors)
  [18567] = true, [11291] = true,                                      -- elemental flux, star wood (1.60.1.71139)
}

-- Crafted Forever 1.60.1 Alchemy/Eng dyes, gathered herbs & mob-dropped oils (NEVER unlimited NPC vendor items, even if stale in vendorSeen):
ns.NOT_VENDOR_ITEMS = {
  [814] = true,    -- Flask of Oil (Harvest Watcher mob drop, 0 vendors)
  [8153] = true,   -- Wildvine (gathered/mob drop, never unlimited vendor)
  [17056] = true,  -- Light Feather (mob drop, never unlimited vendor)
  [17057] = true,  -- Shiny Fish Scales (fish drop)
  [17058] = true,  -- Fish Oil (fish drop)
  [249409] = true, -- Cerulean Dye (Alchemy #1249630: 2x Frilled Lichen + Empty Vial)
  [249410] = true, -- Golden/Amber Dye (Alchemy #1249633)
  [249430] = true, -- Magenta Dye (Alchemy #1249631: 2x Rosecap + Leaded Vial)
  [249431] = true, -- Viridian Dye (Alchemy #1249632)
  [249432] = true, -- Custom Engineering pigment (#1249634)
}

-- High-demand 1-stock limited vendor recipe scrolls camped on Forever (use AH price when > 2x NPC):
ns.LIMITED_VENDOR_SCROLLS = {
  [5642] = true,  -- Recipe: Free Action Potion
  [6056] = true,  -- Recipe: Frost Protection Potion
  [6057] = true,  -- Recipe: Nature Protection Potion
  [13480] = true, -- Recipe: Major Healing Potion
  [14468] = true, -- Pattern: Runecloth Bag (Qia, Winterspring 1-stock)
  [14472] = true, -- Pattern: Runecloth Cloak
  [14481] = true, -- Pattern: Runecloth Gloves
  [14526] = true, -- Pattern: Mooncloth (Qia, Winterspring 1-stock)
  [16046] = true, -- Schematic: Masterwork Target Dummy
}
local ROGUE_ONLY_VENDOR_ITEMS = {
  [2928] = true, [2930] = true, [5173] = true, [8923] = true, [8924] = true,
}

function ns.IsVendorItem(id)
  if not id or ns.NOT_VENDOR_ITEMS[id] then return false end
  if ROGUE_ONLY_VENDOR_ITEMS[id] and UnitClass then
    local _, cls = UnitClass("player")
    if cls and cls ~= "ROGUE" then return false end
  end
  return ns.VENDOR_ITEMS[id] or (ComradeCraftDB and ComradeCraftDB.vendorSeen
    and ComradeCraftDB.vendorSeen[id]) or false
end

local AH_PRICE_TTL = 86400 -- 24 h freshness window for directly scanned AH prices
ns.AH_PRICE_TTL = AH_PRICE_TTL

-- Neutral AH (Booty Bay, Gadgetzan, Everlook): its own market, 15% cut and x5 deposits, prices
-- often 2-5x the faction AH. Its scans are not your market: they are never recorded.
local NEUTRAL_MAPS = { [1434] = true, [1446] = true, [1452] = true }
local neutralAH = false
ns.On("AUCTION_HOUSE_SHOW", function()
  local prev = neutralAH
  local f = UnitFactionGroup and UnitFactionGroup("npc")
  neutralAH = (f ~= "Alliance" and f ~= "Horde" and UnitExists and UnitExists("npc")) and true or false
  local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
  if map and NEUTRAL_MAPS[map] then neutralAH = true end
  if neutralAH ~= prev and ns.ClearPriceMemo then ns.ClearPriceMemo() end
end)
ns.On("AUCTION_HOUSE_CLOSED", function()
  neutralAH = false
  if ns.InvalidateNeedsCache then ns.InvalidateNeedsCache() end
end)
function ns.IsNeutralAH() return neutralAH end
-- Net proceeds multiplier after AH cut: 15% on Neutral AH (#117), 5% on faction AH.
function ns.AHCutMultiplier()
  return (ns.IsNeutralAH and ns.IsNeutralAH()) and 0.85 or 0.95
end
local AH_REF_TTL = 7 * 86400 -- scanned prices kept this long as deal benchmarks (ns.ReferencePrice)
ns.AH_REF_TTL = AH_REF_TTL

-- Records live merchant sell price into standalone ComradeCraftDB.vendorSell[itemID].
function ns.RecordVendorSell(itemID, sellPrice)
  if not (ComradeCraftDB and type(itemID) == "number" and itemID > 0) then return nil end
  local sell = tonumber(sellPrice)
  if not (sell and sell > 0) then
    local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    sell = get and select(11, get(itemID))
  end
  if type(sell) == "number" and sell > 0 then
    ComradeCraftDB.vendorSell = ComradeCraftDB.vendorSell or {}
    ComradeCraftDB.vendorSell[itemID] = math.floor(sell)
    return ComradeCraftDB.vendorSell[itemID]
  end
  return nil
end

local SKETCH_FRESH_LOCAL_TTL = 6 * 3600 -- P2P sketch only used when no local AH scan < 6h or external provider exists
function ns.LiveAHPrice(item, maxAge)
  local e = ComradeCraftDB and ComradeCraftDB.ahPrices and ComradeCraftDB.ahPrices[item]
  if type(e) == "table" and e.price and e.price > 0 and (time() - (e.t or 0)) <= (maxAge or AH_PRICE_TTL) then return e.price end
end

local memo, memoDepth = nil, 0
local NIL = {}
function ns.BeginPriceMemo()
  memoDepth = memoDepth + 1
  if memoDepth == 1 then
    memo = { tsm = {}, auc = {}, ps = {}, resale = {}, sold = {}, de = {}, opts = {}, iv = {}, bop = {}, rlc = {} }
  end
end
function ns.EndPriceMemo()
  if memoDepth <= 1 then memo, memoDepth = nil, 0 else memoDepth = memoDepth - 1 end
end
function ns.ClearPriceMemo()
  if memo then memo = { tsm = {}, auc = {}, ps = {}, resale = {}, sold = {}, de = {}, opts = {}, iv = {}, bop = {}, rlc = {} } end
  if ns.InvalidateNeedsCache then ns.InvalidateNeedsCache() end
end
function ns.GetPriceMemo()
  return memo
end

local function HasTSM() return TSM_API ~= nil and TSM_API.GetCustomPriceValue ~= nil end
local function HasAuc()
  return Auctionator ~= nil and Auctionator.API ~= nil and Auctionator.API.v1 ~= nil
    and Auctionator.API.v1.GetAuctionPriceByItemID ~= nil
end
local function TSMPrice(item)
  if not HasTSM() then return nil end
  if memo then
    local c = memo.tsm[item]
    if c ~= nil then return c ~= NIL and c or nil end
  end
  local key, found = "i:" .. item, nil
  for _, expr in ipairs({ "DBMinBuyout", "DBRecent", "DBMarket" }) do
    local ok, v = pcall(TSM_API.GetCustomPriceValue, expr, key)
    if ok and type(v) == "number" and v > 0 then found = v break end
  end
  if memo then memo.tsm[item] = found ~= nil and found or NIL end
  return found
end
local function AucPrice(item)
  if not HasAuc() then return nil end
  if memo then
    local c = memo.auc[item]
    if c ~= nil then return c ~= NIL and c or nil end
  end
  local ok, v = pcall(Auctionator.API.v1.GetAuctionPriceByItemID, "ComradeCraft", item)
  local found = (ok and type(v) == "number" and v > 0) and v or nil
  if memo then memo.auc[item] = found ~= nil and found or NIL end
  return found
end

-- True only when TSM or Auctionator prices items (live scans cover just what you browsed).
function ns.PriceSourceIsComplete()
  return HasTSM() or HasAuc()
end

-- Deal benchmark that ignores the scan in progress: TSM, Auctionator, else the scanned price
-- stored before this scan (Scan.lua keeps it as `prev`).
function ns.ReferencePrice(item)
  local v = TSMPrice(item) or AucPrice(item)
  if v then return v end
  local e = ComradeCraftDB and ComradeCraftDB.ahPrices and ComradeCraftDB.ahPrices[item]
  if type(e) == "table" and (e.prev or 0) > 0 and (time() - (e.prevT or 0)) <= AH_REF_TTL then return e.prev end
end

-- Auction prices from live AH scans, TSM (latest buyout/recent/market) and/or Auctionator.
-- When both TSM and Auctionator are loaded, falls back cleanly between them so new/rare items
-- still get a price. Sets ns.PriceSource(itemID) -> copper|nil and ns.PriceSourceName.
local lastPrunePricesTbl, lastPrunePricesT, lastHasLive = nil, 0, false
function ns.DetectPriceSource(justRecordedLive)
  local hasTSM, hasAuc = HasTSM(), HasAuc()
  local prices, now = ComradeCraftDB and ComradeCraftDB.ahPrices, time()
  local hasLive = false
  if prices and justRecordedLive and lastPrunePricesTbl == prices and (now - lastPrunePricesT) < 600 then
    hasLive = true
    lastHasLive = true
  elseif prices and lastPrunePricesTbl == prices and (now - lastPrunePricesT) < 600 then
    -- Fast check on small tables (<64 keys) so unit tests mutating ahPrices in-place stay exact.
    local n, smallSweep, liveHit = 0, true, false
    for id, e in pairs(prices) do
      n = n + 1
      if n > 64 then smallSweep = false break end
      local age = now - (type(e) == "table" and e.t or 0)
      if age > AH_REF_TTL then prices[id] = nil elseif age <= AH_PRICE_TTL then liveHit = true end
    end
    if smallSweep then
      hasLive = liveHit
      lastHasLive = liveHit
    else
      hasLive = lastHasLive
    end
  else
    -- Drop scans past the benchmark window; only fresh ones make "AH" a price source.
    local count = 0
    for id, e in pairs(prices or {}) do
      count = count + 1
      local age = now - (type(e) == "table" and e.t or 0)
      if age > AH_REF_TTL then prices[id] = nil elseif age <= AH_PRICE_TTL then hasLive = true end
    end
    if prices and count > 64 then
      lastPrunePricesTbl, lastPrunePricesT, lastHasLive = prices, now, hasLive
    else
      lastPrunePricesTbl, lastPrunePricesT, lastHasLive = nil, 0, hasLive
    end
  end
  local hasSketch = ns.ForeverDB and ns.ForeverDB.HasPriceSketch and ns.ForeverDB.HasPriceSketch() or false
  if hasTSM or hasAuc or hasLive or hasSketch then
    ns.PriceSourceName = hasTSM and hasAuc and "TSM + Auctionator"
      or hasTSM and "TSM" or hasAuc and "Auctionator" or hasLive and "AH" or "P2P"
    ns.PriceSource = function(item)
      if memo then
        local c = memo.ps[item]
        if c ~= nil then return c ~= NIL and c or nil end
      end
      local v = ns.LiveAHPrice(item, SKETCH_FRESH_LOCAL_TTL) or TSMPrice(item) or AucPrice(item)
      if not v and ns.ForeverDB and ns.ForeverDB.SketchPrice then
        v = ns.ForeverDB.SketchPrice(item)
      end
      if not v then v = ns.LiveAHPrice(item) end
      if memo then memo.ps[item] = v ~= nil and v or NIL end
      return v
    end
  else
    ns.PriceSource, ns.PriceSourceName = nil, nil
  end
  -- Disenchant value of an item (AH value of its expected mats): TSM "Destroy", else Auctionator.
  ns.DisenchantPrice = nil
  local hasAucDE = Auctionator and Auctionator.API and Auctionator.API.v1
    and Auctionator.API.v1.GetDisenchantPriceByItemID ~= nil
  if hasTSM or hasAucDE then
    ns.DisenchantPrice = function(item)
      if memo then
        local c = memo.de[item]
        if c ~= nil then return c ~= NIL and c or nil end
      end
      local found
      if hasTSM then
        local ok, v = pcall(TSM_API.GetCustomPriceValue, "Destroy", "i:" .. item)
        if ok and type(v) == "number" and v > 0 then found = v end
      end
      if not found and hasAucDE then
        local ok, v = pcall(Auctionator.API.v1.GetDisenchantPriceByItemID, "ComradeCraft", item)
        if ok and type(v) == "number" and v > 0 then found = v end
      end
      if memo then memo.de[item] = found ~= nil and found or NIL end
      return found
    end
  end
  ns.ClearPriceMemo()
end
ns.On("PLAYER_LOGIN", function()
  if ComradeCraftDB and type(ComradeCraftDB.vendorSeen) == "table" then
    for id in pairs(ns.NOT_VENDOR_ITEMS) do ComradeCraftDB.vendorSeen[id] = nil end
    for id in pairs(ns.LIMITED_VENDOR_SCROLLS) do ComradeCraftDB.vendorSeen[id] = nil end
  end
  ns.DetectPriceSource()
  ns.RequestRefresh()
end)
ns.On("AUCTION_HOUSE_CLOSED", function()
  ns.DetectPriceSource()
  ns.RequestRefresh()
end)

-- Cost of buying `n` of an item, in copper, or nil when no real price is known:
-- AH price, or the merchant buy price for vendor reagents. Never the sell-price proxy.
function ns.BuyCost(item, n)
  if ns.IsVendorItem(item) then
    local p = ns.ItemPrices and ns.ItemPrices[item]
    if p and p[2] > 0 then return p[2] * n end
  end
  local v = ns.PriceSource and ns.PriceSource(item)
  return v and v > 0 and v * n or nil
end

-- Value of one item in copper: merchant buy price for vendor reagents, else AH price if a
-- source is plugged in (ns.PriceSource), else merchant sell price. Min 1.
function ns.ItemValue(item)
  if memo then
    local c = memo.iv[item]
    if c ~= nil then return c end
  end
  local p = ns.ItemPrices and ns.ItemPrices[item]
  local res
  if ns.IsVendorItem(item) and p and p[2] > 0 then
    res = p[2]
  else
    local v = ns.PriceSource and ns.PriceSource(item)
    if v and v > 0 then
      res = v
    else
      if p then v = p[1] end
      res = math.max(1, v or 1)
    end
  end
  if memo then memo.iv[item] = res end
  return res
end

-- AH deposit, per item: measured when you post (Shopping.lua), else merchant price x ratio.
-- DEPOSIT_LOSS: share counted as lost. Forever refunds it on sale (sale mail: 2s99 + 1s deposit
-- - 14c cut = 3s85), so only expired auctions lose it; we assume a quarter expire once.
ns.DEPOSIT_LOSS = 0.25
-- With a sales rate: a 2 h auction expires with p = exp(-perDay/12) and is reposted until it
-- sells, losing p/(1-p) deposits on average, at most DEPOSIT_RELISTS (then merchant/disenchant).
ns.DEPOSIT_RELISTS = 5
function ns.DepositLoss(item)
  local perDay = ns.RealmSoldPerDay and ns.RealmSoldPerDay(item)
  if not perDay then return ns.DEPOSIT_LOSS end
  local p = math.exp(-perDay / 12)
  if p >= 1 then return ns.DEPOSIT_RELISTS end
  return math.min(ns.DEPOSIT_RELISTS, p / (1 - p))
end
-- Forever, 2 h auctions: 5% of the merchant sell price, at least 1c (about 40 deposits measured
-- in game, e.g. Greater Magic Wand sell 2s -> 10c). Longer durations cost more; not modeled.
ns.DEPOSIT_MIN, ns.DEPOSIT_RATIO = 1, 0.05
ns.AH_MARGIN = 1.1 -- the AH must beat the merchant/disenchant by 10% (time, competition)

-- Sales per day on YOUR auction house: ComradeCraftDB.saleRates (open slot any addon may fill:
-- [itemID] = { perDay, t }, used while under a week old), else registered external provider
-- getSaleRate(item), else TSM's region figure x REALM_SHARE, else standalone LIFO Demand engine.
ns.SALE_RATE_TTL = 7 * 86400
ns.REALM_SHARE = 0.18
function ns.RealmSoldPerDay(item)
  if memo then
    local c = memo.sold[item]
    if c ~= nil then return c ~= NIL and c or nil end
  end
  local found
  local r = ComradeCraftDB and ComradeCraftDB.saleRates and ComradeCraftDB.saleRates[item]
  if type(r) == "table" and type(r.perDay) == "number" and r.perDay >= 0
    and (time() - (r.t or 0)) <= ns.SALE_RATE_TTL then
    found = r.perDay
  elseif ns.GetExternalSaleRate then
    found = ns.GetExternalSaleRate(item)
  end
  if found == nil and TSM_API and TSM_API.GetCustomPriceValue then
    local ok, v = pcall(TSM_API.GetCustomPriceValue, "DBRegionSoldPerDay*1000", "i:" .. item)
    if ok and type(v) == "number" then found = v / 1000 * ns.REALM_SHARE end
  end
  if found == nil and ns.Demand and ns.Demand.Rate then
    local dr = ns.Demand.Rate(item)
    if type(dr) == "number" and dr > 0 then found = dr end
  end
  if found == nil and ns.ForeverDB and ns.ForeverDB.SketchRate then
    local sr = ns.ForeverDB.SketchRate(item)
    if type(sr) == "number" and sr > 0 then found = sr end
  end
  if memo then memo.sold[item] = found ~= nil and found or NIL end
  return found
end

-- Listings of an item seen on your AH in the last day (browse scans), nil if not scanned.
function ns.ListingCount(item)
  local e = ComradeCraftDB and ComradeCraftDB.ahPrices and ComradeCraftDB.ahPrices[item]
  if type(e) == "table" and type(e.n) == "number" and (time() - (e.t or 0)) <= AH_PRICE_TTL then return e.n end
end

-- How many of an item the AH absorbs over a leveling session: sales per day over the horizon
-- (2 days for gear, 3 for stackables), shared with the listings already up, gear at most 5.
-- The rest counts at the merchant or disenchant value.
ns.DEFAULT_SALE_CAP = 5
ns.GEAR_SALE_CAP = 5
local function IsGear(item)
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local stack = get and select(8, get(item))
  if type(stack) == "number" then return stack <= 1 end
  local meta = ns.ItemMeta and ns.ItemMeta[item]
  if meta and type(meta[5]) == "number" and meta[5] > 0 then return meta[5] <= 1 end
  local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
  local cls = instant and select(6, instant(item))
  return cls == 1 or cls == 2 or cls == 4
end
function ns.SaleCap(item)
  local gear = IsGear(item)
  local perDay = ns.RealmSoldPerDay(item)
  local v = perDay and perDay * (gear and 2 or 3) or ns.DEFAULT_SALE_CAP
  local comp = ns.ListingCount(item)
  if comp and comp > 0 then v = v / (1 + (gear and 0.35 or 0.10) * comp / math.max(1, v)) end
  local cap = math.floor(v)
  if gear then cap = math.min(cap, ns.GEAR_SALE_CAP) end
  return cap
end

function ns.AuctionDeposit(item)
  local db = ComradeCraftDB
  local d = db and db.deposits and db.deposits[item]
  if d and d > 0 then return d end
  local p = ns.ItemPrices and ns.ItemPrices[item]
  local sell = p and p[1]
  if not sell then
    local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    sell = get and select(11, get(item))
  end
  return math.max(ns.DEPOSIT_MIN, math.floor((sell or 0) * ns.DEPOSIT_RATIO))
end

-- True for Bind on Pickup (1) and Quest (4) items: cannot be auctioned or mailed to others.
function ns.IsBoP(item)
  if not item or item == 0 then return false end
  if memo then
    local c = memo.bop[item]
    if c ~= nil then
      if c == NIL then return nil end
      return c -- a memoized false must stay false
    end
  end
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local bind = get and select(14, get(item))
  local meta = bind == nil and ns.ItemMeta and ns.ItemMeta[item]
  if meta then bind = meta[1] end -- cold cache: the client's own data (ItemSparse)
  if bind == nil then -- not cached yet: ask the client ONCE; never loop on non-existent hotfix/SoD IDs
    if ns.bindFailed and ns.bindFailed[item] then
      if memo then memo.bop[item] = NIL end
      return nil
    end
    ns.bindUnknown = ns.bindUnknown or {} -- plans re-run once settled (UI/Window.lua)
    ns.bindUnknown[item] = true
    if ns.RequestItemData then ns.RequestItemData(item) end
    if memo then memo.bop[item] = NIL end
    return nil
  end
  local res = bind == 1 or bind == 4
  if memo then memo.bop[item] = res end
  return res
end

-- What you can expect to sell an item for: the lowest of the live price, TSM's market value,
-- the region's average sale (x1.15) and Auctionator's price, so a one-day spike or an unsold
-- listing does not count as income. Buying keeps ns.PriceSource. nil without a price source.
function ns.ResalePrice(item)
  if memo then
    local c = memo.resale[item]
    if c ~= nil then return c ~= NIL and c or nil end
  end
  local best = ns.PriceSource and ns.PriceSource(item)
  if not (best and best > 0) then
    if memo then memo.resale[item] = NIL end
    return nil
  end
  local function Low(v) if type(v) == "number" and v > 0 and v < best then best = v end end
  if HasTSM() then
    local ok, v = pcall(TSM_API.GetCustomPriceValue, "DBMarket", "i:" .. item)
    if ok then Low(v) end
    ok, v = pcall(TSM_API.GetCustomPriceValue, "DBRegionSaleAvg", "i:" .. item)
    if ok and type(v) == "number" then Low(v * 1.15) end
  end
  Low(AucPrice(item))
  if memo then memo.resale[item] = best end
  return best
end

-- Merchant sell price of an item: the live client's, else the one this addon recorded in game, else
-- the shipped table (some of its values differ from the live game).
function ns.MerchantSell(item)
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local v = get and select(11, get(item))
  if type(v) == "number" and v > 0 then return v end
  v = ComradeCraftDB and ComradeCraftDB.vendorSell and ComradeCraftDB.vendorSell[item]
  if type(v) == "number" and v > 0 then return v end
  if ns.GetExternalVendorSell then
    v = ns.GetExternalVendorSell(item)
    if type(v) == "number" and v > 0 then return v end
  end
  local p = ns.ItemPrices and ns.ItemPrices[item]
  return p and p[1] or 0
end

-- What one crafted item brings back, three ways: merchant sell price, disenchant (AH value
-- of its mats; nil if unknown), auction house (price - 5% cut [15% neutral] - expected deposit loss; nil
-- without a price source or for BoP items). deposit = the full deposit, for display.
local EMPTY_RESALE = { vendor = 0 }
function ns.ResaleOptions(item)
  if not item or item == 0 then return EMPTY_RESALE end
  if memo then
    local c = memo.opts[item]
    if c ~= nil then return c end
  end
  local vendor = ns.MerchantSell(item)
  -- Bind unknown (nil: not cached yet) counts as not sellable at the AH, until it loads.
  local ah = ns.IsBoP(item) == false and ns.ResalePrice(item) or nil
  local de = ns.DisenchantPrice and ns.DisenchantPrice(item)
  if not de and ns.DisenchantEstimate then de = ns.DisenchantEstimate(item) end
  local o = { vendor = vendor, de = de }
  if ah and ah > 0 then
    o.deposit = ns.AuctionDeposit(item)
    local keep = ns.AHCutMultiplier and ns.AHCutMultiplier() or 0.95
    o.ah = ah * keep - o.deposit * ns.DepositLoss(item)
  end
  if memo then memo.opts[item] = o end
  return o
end

-- The best way to sell (o = ResaleOptions, values may be scaled): the AH only when it beats
-- the merchant and the disenchant by AH_MARGIN.
function ns.BestResale(o)
  local other = math.max(o.vendor or 0, o.de or 0)
  if o.ah and o.ah > other * ns.AH_MARGIN then return o.ah end
  return other
end
