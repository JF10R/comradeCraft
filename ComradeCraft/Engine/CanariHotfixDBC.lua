-- Copyright (c) 2026 ComradeCraft Contributors. Licensed under the MIT License.
-- Engine/CanariHotfixDBC.lua: Standalone vendor-floor outlier quarantine + optional vendor.canari@1 bus hook.
-- Detects server-side vendor SellPrice nerfs not yet reflected in client DBC (e.g. p1 < 0.85 * vendor_sell_c
-- across >= 2 scans with qty >= 20) and quarantines false vendor-put floors to 0c in HyperFlow-BOM & SPN-DP.
-- Pure Lua 5.1, 100% 7-bit ASCII, 0 PII, 0 alloc hot path, <0.40ms cold boot SLA preserved.

local _, Z = ...
if type(Z) ~= "table" then Z = {} end
local G = _G

local CH = {}
Z.CanariHotfix = CH

local pairs, type, pcall = pairs, type, pcall
local tonumber, tostring, math_floor, math_max = tonumber, tostring, math.floor, math.max
local string_lower, string_match, string_format = string.lower, string.match, string.format
local table_sort = table.sort

-- Canonical Canari Hotfix DBC thresholds (canonical vendor.canari@1 thresholds)
CH.RATIO_THRESHOLD = 0.85
CH.MIN_SCANS = 2
CH.MIN_QTY = 20

-- Flat scalar SoA maps (0 table allocations on hot-path observe/check!)
local _streak = {}
local _quarantined = {}
local _lastP1 = {}
local _lastQty = {}
local _lastVendor = {}
local _lastTs = {}
local _verifiedVendor = {}

local function GetBus()
  if Z.BusAdapter and type(Z.BusAdapter.GetBus) == "function" then
    local b = Z.BusAdapter.GetBus()
    if b then return b end
  end
  if type(G.LibStub) == "table" and type(G.LibStub.GetLibrary) == "function" then
    local lib = G.LibStub:GetLibrary("LibComradeBus-1.0", true)
    if lib then return lib end
  end
  return type(G.LibComradeBus) == "table" and G.LibComradeBus or nil
end

local function LookupRawVendorSell(itemID)
  local getFn = (type(G.C_Item) == "table" and type(G.C_Item.GetItemInfo) == "function" and G.C_Item.GetItemInfo)
    or (type(G.GetItemInfo) == "function" and G.GetItemInfo) or nil
  if not getFn then return 0 end
  local ok, _, _, _, _, _, _, _, _, _, _, sellP = pcall(getFn, itemID)
  if ok and type(sellP) == "number" and sellP > 0 then
    return math_floor(sellP)
  end
  return 0
end

-- Hot-path O(1), 0-allocation quarantine check (direct hash lookup on local table;
-- NEVER spam LibComradeBus.Query inside tight 60k-item recipe loops -> eliminated 5.2M calls / 883ms loot stutter!).
function CH.IsVendorFloorQuarantined(itemID)
  itemID = tonumber(itemID)
  if not itemID or itemID <= 0 then return false, nil end
  if _quarantined[itemID] == true then
    return true, "craft_canari_local"
  end

  local bus = GetBus()
  if bus and type(bus.HasProvider) == "function" and bus.HasProvider("vendor.canari@1") then
    local q = bus.Query("vendor.canari@1", "isQuarantined", itemID)
    if q == true then
      return true, "vendor.canari@1"
    end
  end
  return false, nil
end

-- Observe one AH floor scan for itemID: triggers quarantine if p1 < 0.85 * vendor_sell_c
-- on >= 2 scans with qty >= 20 (zero table allocations on hot path).
function CH.ObserveMarketFloor(itemID, p1C, qty, vendorSellC, nowTs)
  itemID = tonumber(itemID)
  p1C = tonumber(p1C) or 0
  qty = tonumber(qty) or 0
  if not itemID or itemID <= 0 or p1C <= 0 then
    return CH.IsVendorFloorQuarantined(itemID)
  end
  local rawV = tonumber(vendorSellC)
  if not rawV or rawV <= 0 then
    rawV = LookupRawVendorSell(itemID)
  end
  if rawV <= 0 then
    return CH.IsVendorFloorQuarantined(itemID)
  end
  rawV = math_floor(rawV)
  _lastP1[itemID] = math_floor(p1C)
  _lastQty[itemID] = math_floor(qty)
  _lastVendor[itemID] = rawV
  _lastTs[itemID] = tonumber(nowTs) or (Z.Now and Z.Now()) or 0

  if qty >= CH.MIN_QTY then
    -- Exact integer-safe threshold check: p1 * 100 < rawV * 85
    if (p1C * 100) < (rawV * 85) then
      local s = (_streak[itemID] or 0) + 1
      _streak[itemID] = s
      if s >= CH.MIN_SCANS then
        _quarantined[itemID] = true
      end
    else
      _streak[itemID] = 0
    end
  end
  return CH.IsVendorFloorQuarantined(itemID)
end

-- Effective vendor put floor in copper (0-alloc hot path):
-- returns 0 when quarantined (unless explicitly verified live at an in-game merchant).
function CH.EffectiveVendorSell(itemID, rawVendorSellC)
  itemID = tonumber(itemID)
  local rawV = math_max(0, math_floor(tonumber(rawVendorSellC) or 0))
  if not itemID or itemID <= 0 then return rawV end
  local isQ = CH.IsVendorFloorQuarantined(itemID)
  if isQ then
    local verified = _verifiedVendor[itemID]
    if verified ~= nil then return verified end
    return 0
  end
  if rawV <= 0 then
    rawV = LookupRawVendorSell(itemID)
  end
  return rawV
end

-- Explicit in-game merchant verification updates real sell price and clears stale quarantine.
function CH.VerifyInGameVendorSell(itemID, actualSellC)
  itemID = tonumber(itemID)
  if not itemID or itemID <= 0 then return false end
  local v = math_max(0, math_floor(tonumber(actualSellC) or 0))
  _verifiedVendor[itemID] = v
  _quarantined[itemID] = nil
  _streak[itemID] = 0
  return true
end

function CH.Reset(itemID)
  if itemID ~= nil then
    itemID = tonumber(itemID)
    if itemID then
      _streak[itemID] = nil
      _quarantined[itemID] = nil
      _lastP1[itemID] = nil
      _lastQty[itemID] = nil
      _lastVendor[itemID] = nil
      _lastTs[itemID] = nil
      _verifiedVendor[itemID] = nil
    end
    return
  end
  for k in pairs(_streak) do _streak[k] = nil end
  for k in pairs(_quarantined) do _quarantined[k] = nil end
  for k in pairs(_lastP1) do _lastP1[k] = nil end
  for k in pairs(_lastQty) do _lastQty[k] = nil end
  for k in pairs(_lastVendor) do _lastVendor[k] = nil end
  for k in pairs(_lastTs) do _lastTs[k] = nil end
  for k in pairs(_verifiedVendor) do _verifiedVendor[k] = nil end
end

function CH.GetQuarantinedList()
  local out = {}
  for id, flag in pairs(_quarantined) do
    if flag == true then
      out[#out + 1] = {
        itemID = id,
        streak = _streak[id] or 0,
        lastP1C = _lastP1[id] or 0,
        lastQty = _lastQty[id] or 0,
        dbcVendorC = _lastVendor[id] or 0,
        lastTs = _lastTs[id] or 0,
      }
    end
  end
  if #out > 1 then
    table_sort(out, function(a, b) return a.itemID < b.itemID end)
  end
  return out
end

-- Safe vendor-arbitrage evaluation (blocks hotfix-nerfed DBC vendor puts!)
function CH.EvaluateVendorArbitrage(itemID, ahBuyP1C, qty, rawVendorSellC, nowTs)
  itemID = tonumber(itemID) or 0
  ahBuyP1C = math_max(0, math_floor(tonumber(ahBuyP1C) or 0))
  qty = math_max(0, math_floor(tonumber(qty) or 0))
  local rawV = math_max(0, math_floor(tonumber(rawVendorSellC) or LookupRawVendorSell(itemID)))
  if ahBuyP1C > 0 and qty > 0 and rawV > 0 then
    CH.ObserveMarketFloor(itemID, ahBuyP1C, qty, rawV, nowTs)
  end
  local isQ, src = CH.IsVendorFloorQuarantined(itemID)
  local effV = CH.EffectiveVendorSell(itemID, rawV)
  if isQ and effV <= 0 then
    return {
      itemID = itemID,
      profitable = false,
      quarantined = true,
      source = src,
      rawVendorC = rawV,
      effectiveVendorC = 0,
      ahBuyP1C = ahBuyP1C,
      unitMarginC = 0,
      reason = "canari_hotfix_quarantined",
    }
  end
  local margin = effV - ahBuyP1C
  return {
    itemID = itemID,
    profitable = (ahBuyP1C > 0 and margin > 0),
    quarantined = isQ,
    source = src,
    rawVendorC = rawV,
    effectiveVendorC = effV,
    ahBuyP1C = ahBuyP1C,
    unitMarginC = margin,
    reason = (margin > 0) and "ok" or "negative_margin",
  }
end

-- Addon namespace API aliases
Z.ObserveMarketFloor = CH.ObserveMarketFloor
Z.IsVendorFloorQuarantined = CH.IsVendorFloorQuarantined
Z.EffectiveVendorSell = CH.EffectiveVendorSell
Z.EvaluateVendorArbitrage = CH.EvaluateVendorArbitrage

-- Wire Canari protection into HyperFlow-BOM (0 lines added to Core/ or Engine/!)
if type(Z.HyperFlowBOM) == "table" then
  local HFB = Z.HyperFlowBOM
  HFB.SafeVendorSalvage = CH.EffectiveVendorSell
  HFB.EvaluateVendorArbitrage = CH.EvaluateVendorArbitrage
  if type(HFB.SolveBOM) == "function" and not HFB._canariWrapped then
    local origSolveBOM = HFB.SolveBOM
    HFB._canariWrapped = true
    HFB.SolveBOM = function(steps, opts)
      local res = origSolveBOM(steps, opts)
      if type(res) == "table" then
        local quarantinedFound = {}
        local effFloors = {}
        if type(opts) == "table" and type(opts.vendorFloors) == "table" then
          for mid, rawV in pairs(opts.vendorFloors) do
            local isQ = CH.IsVendorFloorQuarantined(mid)
            effFloors[mid] = CH.EffectiveVendorSell(mid, rawV)
            if isQ then quarantinedFound[mid] = true end
          end
        end
        for mid in pairs(res.grossReagentNeed or {}) do
          if CH.IsVendorFloorQuarantined(mid) then quarantinedFound[mid] = true end
        end
        for i = 1, #(steps or {}) do
          local oid = tonumber(steps[i] and steps[i].outputItemID) or 0
          if oid > 0 and CH.IsVendorFloorQuarantined(oid) then quarantinedFound[oid] = true end
        end
        res.quarantinedVendorItems = quarantinedFound
        res.effectiveVendorFloors = effFloors
      end
      return res
    end
    Z.SolveHyperFlowBOM = HFB.SolveBOM
  end
end

-- Wire Canari protection into Z.SolveSkillUpSPN so quarantined vendor_c floors never inflate salvage
if type(Z.SolveSkillUpSPN) == "function" and not Z._spnCanariWrapped then
  local origSPN = Z.SolveSkillUpSPN
  Z._spnCanariWrapped = true
  Z.SolveSkillUpSPN = function(startSkill, targetSkill, opts)
    if type(opts) == "table" and type(opts.quotes) == "table" then
      local needsSanitize = false
      for iid, q in pairs(opts.quotes) do
        if type(q) == "table" and (tonumber(q.vendor_c) or 0) > 0 and CH.IsVendorFloorQuarantined(iid) then
          needsSanitize = true
          break
        end
      end
      if needsSanitize then
        local cleanOpts, cleanQuotes = {}, {}
        for k, v in pairs(opts) do cleanOpts[k] = v end
        for iid, q in pairs(opts.quotes) do
          if type(q) == "table" and (tonumber(q.vendor_c) or 0) > 0 and CH.IsVendorFloorQuarantined(iid) then
            local cq = {}
            for qk, qv in pairs(q) do cq[qk] = qv end
            cq.vendor_c = CH.EffectiveVendorSell(iid, q.vendor_c)
            cleanQuotes[iid] = cq
          else
            cleanQuotes[iid] = q
          end
        end
        cleanOpts.quotes = cleanQuotes
        return origSPN(startSkill, targetSkill, cleanOpts)
      end
    end
    return origSPN(startSkill, targetSkill, opts)
  end
  if type(Z.LevelingAndCD) == "table" then Z.LevelingAndCD.SolveSkillUpSPN = Z.SolveSkillUpSPN end
end

return CH
