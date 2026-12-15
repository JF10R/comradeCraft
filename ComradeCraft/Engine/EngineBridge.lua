-- Copyright (c) 2026 ComradeCraft Contributors. Licensed under the MIT License.
-- Engine/EngineBridge.lua
-- Wires standalone CanariHotfixDBC (vendor-floor outlier quarantine) and GalloMultiHop
-- (multi-hop craft/buy & 3:1 Enchanting Essence fold/split) into Pricing & Tooltips.
local _, ns = ...
if type(ns) ~= "table" then return end

local G = _G
local Bridge = ns.EngineBridge or {}
ns.EngineBridge = Bridge

local floor, max = math.floor, math.max
local tonumber, tostring, type, pairs, ipairs, pcall = tonumber, tostring, type, pairs, ipairs, pcall
local fmt = string.format

local function isCanariQuarantined(itemID)
  local iid = tonumber(itemID)
  if not (iid and iid > 0) then return false end
  if ns.CanariHotfix and type(ns.CanariHotfix.IsVendorFloorQuarantined) == "function" then
    return ns.CanariHotfix.IsVendorFloorQuarantined(iid) == true
  end
  return false
end

function Bridge.RefreshGalloFromPrices()
  local GM = ns.GalloMultiHop
  if not (type(GM) == "table" and type(GM.Solve) == "function") then return false end
  local books, vendorBuy = {}, {}
  if type(ns.VENDOR_ITEMS) == "table" and type(ns.ItemPrices) == "table" then
    for iid in pairs(ns.VENDOR_ITEMS) do
      local p = ns.ItemPrices[iid]
      if type(p) == "table" and (tonumber(p[2]) or 0) > 0 then
        vendorBuy[iid] = tonumber(p[2])
      end
    end
  end
  local ahP = G.ComradeCraftDB and G.ComradeCraftDB.ahPrices
  if type(ahP) == "table" then
    for iid, rec in pairs(ahP) do
      local id = tonumber(iid)
      local pr = type(rec) == "table" and tonumber(rec.price) or tonumber(rec)
      if id and id > 0 and pr and pr > 0 then
        books[id] = pr
      end
    end
  end
  if next(books) == nil and type(ns.PriceSource) == "function" then
    for _, lid in ipairs({ 10938, 10939, 10998, 11082, 11134, 11135, 11174, 11175, 16202, 16203 }) do
      local pr = ns.PriceSource(lid)
      if type(pr) == "number" and pr > 0 then books[lid] = pr end
    end
  end
  if next(books) == nil then return false end
  local recipes = {}
  if type(ns.Recipes) == "table" then
    for spellID, r in pairs(ns.Recipes) do
      local outId = tonumber(r[5]) or 0
      local mats = type(r[7]) == "table" and r[7] or r[6]
      local outQ = (type(r[7]) == "table" and tonumber(r[6])) or 1
      if outId > 0 and type(mats) == "table" and #mats > 0 then
        recipes[#recipes + 1] = {
          spellID = spellID,
          outputItemID = outId,
          outputQty = outQ,
          reagents = mats,
          cooldownSec = tonumber(r[8]) or 0,
        }
      end
    end
  end
  pcall(GM.Solve, { recipes = recipes, books111 = books, vendorBuy = vendorBuy })
  return true
end

function Bridge.Mount()
  if Bridge._mounted then return true end
  Bridge._mounted = true
  ns._galloSavings = ns._galloSavings or {}

  -- 1) Guard ns.ItemValue against Canari-quarantined merchant sell prices (memo-aware)
  if type(ns.ItemValue) == "function" and not ns._canariItemValueWrapped then
    ns._canariItemValueWrapped = true
    local origItemValue = ns.ItemValue
    ns.ItemValue = function(item)
      local m = ns.GetPriceMemo and ns.GetPriceMemo()
      if m then
        local c = m.iv[item]
        if c ~= nil then return c end
      end
      local res
      if isCanariQuarantined(item) and not (ns.IsVendorItem and ns.IsVendorItem(item)) then
        local v = ns.PriceSource and ns.PriceSource(item)
        res = max(1, tonumber(v) or 1)
      else
        res = origItemValue(item)
      end
      if m then m.iv[item] = res end
      return res
    end
  end

  -- 2) Wire GalloMultiHop.QueryMinCost into ns.BuyCost (auto-picks 3:1 Essence fold & cheaper sub-crafts)
  if type(ns.BuyCost) == "function" and not ns._galloBuyCostWrapped then
    ns._galloBuyCostWrapped = true
    local origBuyCost = ns.BuyCost
    ns.BuyCost = function(item, n)
      local qty = tonumber(n) or 1
      local directTotal = origBuyCost(item, qty)
      local GM = ns.GalloMultiHop
      if type(GM) == "table" and type(GM.QueryMinCost) == "function" then
        local galloUnit, hops, baseUnit = GM.QueryMinCost(item)
        if galloUnit and galloUnit > 0 and (tonumber(hops) or 0) >= 1 then
          local galloTotal = galloUnit * qty
          if (not directTotal) or (galloTotal < directTotal) then
            local refUnit = (directTotal and floor(directTotal / max(1, qty))) or tonumber(baseUnit) or galloUnit
            ns._galloSavings[item] = max(0, refUnit - galloUnit)
            return galloTotal
          end
        end
      end
      return directTotal
    end
  end

  if type(ns.On) == "function" then
    ns.On("PLAYER_LOGIN", Bridge.RefreshGalloFromPrices)
    ns.On("AUCTION_HOUSE_CLOSED", Bridge.RefreshGalloFromPrices)
  end

  -- 3) Optional multi-hop craft/fold tooltip hint
  local function appendGalloTip(tooltip, itemID)
    local iid = tonumber(itemID)
    local GM = ns.GalloMultiHop
    if not (iid and iid > 0 and type(tooltip) == "table" and type(tooltip.AddLine) == "function"
      and type(GM) == "table" and type(GM.QueryMinCost) == "function") then
      return
    end
    if type(tooltip.IsForbidden) == "function" and tooltip:IsForbidden() then return end
    local galloUnit, hops, baseUnit = GM.QueryMinCost(iid)
    if galloUnit and galloUnit > 0 and (tonumber(hops) or 0) >= 1 then
      local direct = (ns.PriceSource and ns.PriceSource(iid)) or tonumber(baseUnit) or 0
      if direct <= 0 or galloUnit < direct then
        local save = (direct > galloUnit) and (direct - galloUnit) or (ns._galloSavings[iid] or 0)
        local fmtM = ns.Money or ns.FormatMoney or tostring
        local saveStr = (save > 0) and (" (-" .. fmtM(save) .. "/u)") or ""
        local isFR = type(G.GetLocale) == "function" and G.GetLocale() == "frFR"
        local lbl = isFR and "Moins cher 95p crafter/convertir :" or "Cheaper to craft/convert:"
        tooltip:AddLine(
          fmt("|cff38bdf8[ComradeCraft]|r %s %s%s", lbl, fmtM(galloUnit), saveStr),
          0.78, 0.90, 1.0
        )
      end
    end
  end

  local kit = rawget(G, "ComradeTooltipKit")
  if type(kit) == "table" and type(kit.RegisterItemSection) == "function" then
    kit.RegisterItemSection("craft_gallo_bpath", 32, function(tip, ctx)
      if ctx and ctx.itemID then appendGalloTip(tip, ctx.itemID) end
    end)
  elseif type(G.TooltipDataProcessor) == "table" and type(G.TooltipDataProcessor.AddTooltipPostCall) == "function"
    and type(G.Enum) == "table" and type(G.Enum.TooltipDataType) == "table" and G.Enum.TooltipDataType.Item ~= nil then
    pcall(G.TooltipDataProcessor.AddTooltipPostCall, G.Enum.TooltipDataType.Item, function(tip, data)
      if type(data) == "table" and data.id then appendGalloTip(tip, data.id) end
    end)
  elseif type(G.GameTooltip) == "table" and type(G.GameTooltip.HookScript) == "function" then
    pcall(G.GameTooltip.HookScript, G.GameTooltip, "OnTooltipSetItem", function(tip)
      local _, lnk = tip:GetItem()
      local iid = type(lnk) == "string" and tonumber(lnk:match("item:(%d+)")) or nil
      if iid then appendGalloTip(tip, iid) end
    end)
  end

  return true
end

Bridge.Mount()
return Bridge
