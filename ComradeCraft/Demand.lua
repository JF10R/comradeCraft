-- Demand: standalone in-game LIFO vanished-lot & commodity-bucket sale-rate engine.
-- Estimates realm daily sales velocity from consecutive AH snapshots without external servers.
-- Guards:
--   1. Single-unit items (maxStack == 1 or 1-unit lots) strictly emit ONLY the conservative
--      lower bound `visible_lo` (confirmed partial decrements + demand-reached sweeps).
--   2. Compact memory cap: at most MAX_TRACKED (120) craft items in ComradeCraftDB.ahLots.
--   3. Neutral AH scans are ignored; peer sync only exchanges compact summaries among
--      mutually included group peers.
local _, ns = ...
local L = ns.L

local Demand = {}
ns.Demand = Demand

local MAX_TRACKED = 120
local MAX_LOTS_PER_ITEM = 16
local MAX_BUCKETS_PER_ITEM = 10
local MIN_DT = 10               -- ignore burst/duplicate scans < 10s apart
local MAX_DT = 6 * 3600         -- gaps > 6h reset baseline without crediting vanished lots
local DECAY_HALF_LIFE = 48 * 3600
local RATE_TTL = 7 * 86400
local DENOM_FLOOR_SEC = 3600    -- 1h denominator floor prevents short-window extrapolation spikes
local PEER_SYNC_MAX = 30
local MAX_SKEW = 86400

Demand.MAX_TRACKED = MAX_TRACKED

local function Now(override)
  return tonumber(override) or time()
end

local function MaxStack(itemID)
  local meta = ns.ItemMeta and ns.ItemMeta[itemID]
  if meta and type(meta[5]) == "number" and meta[5] > 0 then return meta[5] end
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local st = get and select(8, get(itemID))
  if type(st) == "number" and st > 0 then return st end
  return nil
end

-- True when the item is non-stackable (maxStack == 1) OR every observed lot/bucket has qty <= 1.
local function IsSingleUnit(itemID, rows)
  local st = MaxStack(itemID)
  if st and st <= 1 then return true end
  if type(rows) == "table" and #rows > 0 then
    local anyMulti = false
    for i = 1, #rows do
      if (rows[i].q or 1) > 1 then anyMulti = true break end
    end
    if not anyMulti then return true end
  end
  return false
end

-- Expiry-clock classification for WoW AH timeLeft bands:
-- 0 = Short (<30m), 1 = Medium (30m..2h), 2 = Long (2h..8h), 3 = VeryLong (8h..24h).
local function CouldHaveExpired(tl, dt)
  if tl == 0 then return true end
  if tl == 1 then return dt >= 1800 end
  if tl == 2 then return dt >= 7200 end
  if tl == 3 then return dt >= 28800 end
  return dt > 1800
end

local function LotsDB()
  if not ComradeCraftDB then return nil end
  ComradeCraftDB.ahLots = ComradeCraftDB.ahLots or {}
  return ComradeCraftDB.ahLots
end

-- Enforces strict <= MAX_TRACKED memory bound via oldest-timestamp eviction.
local function EnsureCapacity(dbLots, itemID)
  if dbLots[itemID] then return end
  local count = 0
  for _ in pairs(dbLots) do count = count + 1 end
  while count >= MAX_TRACKED do
    local oldestID, oldestT = nil, nil
    for id, e in pairs(dbLots) do
      local et = type(e) == "table" and tonumber(e.t) or 0
      if not oldestID or et < oldestT or (et == oldestT and id < oldestID) then
        oldestID, oldestT = id, et
      end
    end
    if not oldestID then break end
    dbLots[oldestID] = nil
    count = count - 1
  end
end

local function DecayFactor(dt)
  if dt <= 0 then return 1 end
  return 0.5 ^ (dt / DECAY_HALF_LIFE)
end

-- Observes a commodity search result snapshot (buckets without auctionID: { { price/unitPrice/p, qty/quantity/q }, ... }).
-- Tracks (unitPrice, quantity) depth decrements as conservative lower-bound `certain` flow,
-- plus cleared price levels strictly below the new minimum price as `reached`.
function Demand.ObserveCommodity(itemID, rawBuckets, nowOverride)
  if not (ComradeCraftDB and type(itemID) == "number" and itemID > 0 and type(rawBuckets) == "table") then return nil end
  if ns.IsNeutralAH and ns.IsNeutralAH() then return nil end
  local byPrice, prices = {}, {}
  for i = 1, #rawBuckets do
    local b = rawBuckets[i]
    if type(b) == "table" then
      local p = tonumber(b.unitPrice or b.price or b.p)
      local q = tonumber(b.quantity or b.qty or b.q)
      if p and p > 0 and q and q > 0 then
        p = math.floor(p)
        q = math.floor(q)
        if not byPrice[p] then prices[#prices + 1] = p end
        byPrice[p] = (byPrice[p] or 0) + q
      end
    end
  end
  table.sort(prices)
  local buckets = {}
  for i = 1, math.min(#prices, MAX_BUCKETS_PER_ITEM) do
    local p = prices[i]
    buckets[i] = { p = p, q = byPrice[p] }
  end
  local now = Now(nowOverride)
  local dbLots = LotsDB()
  EnsureCapacity(dbLots, itemID)
  local single = IsSingleUnit(itemID, buckets)
  local prev = dbLots[itemID]
  if type(prev) == "table" and prev.mode == "buckets" and type(prev.lots) == "table" and type(prev.t) == "number" then
    local dt = now - prev.t
    if dt < MIN_DT then
      return prev
    elseif dt <= MAX_DT then
      local curMinP = buckets[1] and buckets[1].p or nil
      local certain, reached, lifoExtra = 0, 0, 0
      for i = 1, #prev.lots do
        local pb = prev.lots[i]
        local cq = byPrice[pb.p] or 0
        if cq < pb.q then
          if cq > 0 then
            -- Surviving price level with strictly smaller quantity -> confirmed partial fill.
            certain = certain + (pb.q - cq)
          elseif curMinP and pb.p < curMinP then
            -- Entire price level strictly below new cheapest listing vanished -> swept by demand.
            reached = reached + pb.q
          elseif not single and not prev.s and pb.q >= 2 and dt <= 1800 then
            lifoExtra = lifoExtra + pb.q
          end
        end
      end
      local decay = DecayFactor(dt)
      local isSingle = (single or prev.s) and true or false
      local loAdd = certain + reached
      local estAdd = isSingle and loAdd or (loAdd + lifoExtra)
      prev.lo = (prev.lo or 0) * decay + loAdd
      prev.est = isSingle and prev.lo or ((prev.est or 0) * decay + estAdd)
      prev.win = math.min(RATE_TTL, (prev.win or 0) * decay + dt)
      prev.s = isSingle
      local denomDays = math.max(prev.win, DENOM_FLOOR_SEC) / 86400
      prev.loRate = prev.lo / denomDays
      prev.rate = (prev.s and prev.lo or prev.est) / denomDays
      prev.n = (prev.n or 0) + 1
      prev.t = now
      prev.lots = buckets
      if ns.ClearPriceMemo then ns.ClearPriceMemo() end
      return prev
    end
  end
  -- Initialize or reset snapshot baseline (preserving decayed cumulative rate if present).
  local e = type(prev) == "table" and prev or { lo = 0, est = 0, win = 0, n = 0 }
  e.mode = "buckets"
  e.t = now
  e.s = single and true or false
  e.lots = buckets
  if e.s and e.lo then
    e.est = e.lo
    if e.loRate then e.rate = e.loRate end
  end
  dbLots[itemID] = e
  return e
end

-- Observes item/lot rows with auctionID: { { id/auctionID, p/unitPrice, q/quantity, tl/timeLeft }, ... }.
-- Applies Price-then-LIFO ordering (unitPrice ASC, auctionID DESC) + timeLeft expiry-clock classification.
-- WP6 Guard: single-unit items (maxStack == 1 or 1-unit lots) strictly emit `visible_lo` only.
function Demand.ObserveItemLots(itemID, rawLots, nowOverride)
  if not (ComradeCraftDB and type(itemID) == "number" and itemID > 0 and type(rawLots) == "table") then return nil end
  if ns.IsNeutralAH and ns.IsNeutralAH() then return nil end
  local lots = {}
  for i = 1, #rawLots do
    local r = rawLots[i]
    if type(r) == "table" then
      local aid = tonumber(r.auctionID or r.id)
      local q = math.max(1, math.floor(tonumber(r.quantity or r.qty or r.q) or 1))
      local p = tonumber(r.unitPrice or r.p)
      if not p and tonumber(r.buyoutAmount) and tonumber(r.buyoutAmount) > 0 then
        p = math.floor(tonumber(r.buyoutAmount) / q)
      end
      local tl = tonumber(r.timeLeft or r.tl)
      if aid and aid > 0 and p and p > 0 then
        lots[#lots + 1] = { id = math.floor(aid), p = math.floor(p), q = q, tl = tl }
      end
    end
  end
  -- Price-then-LIFO fill order: cheapest price first; at equal price, newest auctionID (DESC) fills first.
  table.sort(lots, function(a, b)
    if a.p ~= b.p then return a.p < b.p end
    return a.id > b.id
  end)
  while #lots > MAX_LOTS_PER_ITEM do lots[#lots] = nil end

  local now = Now(nowOverride)
  local dbLots = LotsDB()
  EnsureCapacity(dbLots, itemID)
  local single = IsSingleUnit(itemID, lots)
  local prev = dbLots[itemID]
  if type(prev) == "table" and prev.mode == "lots" and type(prev.lots) == "table" and type(prev.t) == "number" then
    local dt = now - prev.t
    if dt < MIN_DT then
      return prev
    elseif dt <= MAX_DT then
      local curByID = {}
      for i = 1, #lots do curByID[lots[i].id] = lots[i] end
      local curMinP = lots[1] and lots[1].p or nil

      -- Pass 1: confirmed partial fills on surviving lots + deepest confirmed demand index.
      local certain, maxReachedIdx = 0, 0
      for i = 1, #prev.lots do
        local pl = prev.lots[i]
        local cl = curByID[pl.id]
        if cl and cl.q < pl.q then
          certain = certain + (pl.q - cl.q)
          if i > maxReachedIdx then maxReachedIdx = i end
        end
      end

      -- Pass 2: vanished lots classified by Price-then-LIFO reachability and expiry clock.
      local reached, lifoExtra = 0, 0
      for i = 1, #prev.lots do
        local pl = prev.lots[i]
        if not curByID[pl.id] then
          local expired = CouldHaveExpired(pl.tl, dt)
          local sweptByPartial = i < maxReachedIdx
          local sweptByPrice = (curMinP ~= nil) and (pl.p < curMinP) and not expired
          if sweptByPartial or sweptByPrice then
            reached = reached + pl.q
          elseif not expired and not single and not prev.s and pl.q >= 2
            and (not curMinP or pl.p == curMinP) then
            lifoExtra = lifoExtra + pl.q
          end
        end
      end

      local decay = DecayFactor(dt)
      local isSingle = (single or prev.s) and true or false
      local loAdd = certain + reached
      local estAdd = isSingle and loAdd or (loAdd + lifoExtra)
      prev.lo = (prev.lo or 0) * decay + loAdd
      prev.est = isSingle and prev.lo or ((prev.est or 0) * decay + estAdd)
      prev.win = math.min(RATE_TTL, (prev.win or 0) * decay + dt)
      prev.s = isSingle
      local denomDays = math.max(prev.win, DENOM_FLOOR_SEC) / 86400
      prev.loRate = prev.lo / denomDays
      prev.rate = (prev.s and prev.lo or prev.est) / denomDays
      prev.n = (prev.n or 0) + 1
      prev.t = now
      prev.lots = lots
      if ns.ClearPriceMemo then ns.ClearPriceMemo() end
      return prev
    end
  end

  local e = type(prev) == "table" and prev or { lo = 0, est = 0, win = 0, n = 0 }
  e.mode = "lots"
  e.t = now
  e.s = single and true or false
  e.lots = lots
  if e.s and e.lo then
    e.est = e.lo
    if e.loRate then e.rate = e.loRate end
  end
  dbLots[itemID] = e
  return e
end

-- Returns estimated daily sales rate for `itemID` (local LIFO observation first, else median of
-- mutually included peer summaries). Returns rate, isSingleUnit, source ("local"|"peer") or nil.
function Demand.Rate(itemID, nowOverride)
  if not (ComradeCraftDB and type(itemID) == "number" and itemID > 0) then return nil end
  local now = Now(nowOverride)
  local e = ComradeCraftDB.ahLots and ComradeCraftDB.ahLots[itemID]
  if type(e) == "table" and (e.n or 0) >= 1 and type(e.t) == "number" and (now - e.t) <= RATE_TTL then
    local r = e.s and (e.loRate or e.rate) or e.rate
    if type(r) == "number" and r > 0 then
      return r, e.s and true or false, "local"
    end
  end
  local pd = ComradeCraftDB.peerDemand
  if type(pd) == "table" then
    local peers = ComradeCraftDB.peers
    local vals, anySingle = {}, false
    for pid, map in pairs(pd) do
      local p = peers and peers[pid]
      if p and p.included and type(map) == "table" then
        local pe = map[itemID]
        if type(pe) == "table" and type(pe.r) == "number" and pe.r > 0
          and type(pe.t) == "number" and (now - pe.t) <= RATE_TTL then
          vals[#vals + 1] = pe.r
          if pe.s then anySingle = true end
        end
      end
    end
    if #vals > 0 then
      table.sort(vals)
      local mid = math.floor((#vals + 1) / 2)
      local med = (#vals % 2 == 1) and vals[mid] or ((vals[mid] + vals[mid + 1]) / 2)
      return med, anySingle, "peer"
    end
  end
  return nil
end

-- Compact daily rate summary payload for Sync.lua HELLO (sent only to mutually included group peers).
-- Format: { [itemID] = { rate_x10, timestamp, isSingleFlag } }, max PEER_SYNC_MAX (30) freshest items.
function Demand.SyncPayload(nowOverride)
  local dbLots = ComradeCraftDB and ComradeCraftDB.ahLots
  if type(dbLots) ~= "table" then return nil end
  local now = Now(nowOverride)
  local cand = {}
  for id, e in pairs(dbLots) do
    if type(id) == "number" and id > 0 and type(e) == "table"
      and (e.n or 0) >= 1 and type(e.t) == "number" and (now - e.t) <= RATE_TTL then
      local r = e.s and (e.loRate or e.rate) or e.rate
      if type(r) == "number" and r >= 0.05 then
        cand[#cand + 1] = { id = id, r = r, t = e.t, s = e.s and 1 or 0 }
      end
    end
  end
  if #cand == 0 then return nil end
  table.sort(cand, function(a, b)
    if a.t ~= b.t then return a.t > b.t end
    return a.id < b.id
  end)
  local out = {}
  for i = 1, math.min(#cand, PEER_SYNC_MAX) do
    local c = cand[i]
    out[c.id] = { math.max(1, math.floor(c.r * 10 + 0.5)), c.t, c.s }
  end
  return out
end

-- Validates and stores a compact daily-rate summary received from an included group peer.
function Demand.OnPeerRates(peerId, dr, nowOverride)
  if not (ComradeCraftDB and type(peerId) == "string" and peerId ~= "") then return 0 end
  if type(dr) ~= "table" then return 0 end
  local now = Now(nowOverride)
  local clean, n = {}, 0
  for id, row in pairs(dr) do
    local itemID = tonumber(id)
    if itemID and itemID >= 1 and itemID <= 2 ^ 31 and type(row) == "table" and n < MAX_TRACKED then
      itemID = math.floor(itemID)
      local r10 = tonumber(row[1])
      local ts = tonumber(row[2])
      local sf = row[3] == 1
      if r10 and r10 == r10 and r10 >= 1 and r10 <= 1000000
        and ts and ts == ts and ts >= (now - RATE_TTL) and ts <= (now + MAX_SKEW) then
        clean[itemID] = { r = r10 / 10, t = math.floor(ts), s = sf or nil }
        n = n + 1
      end
    end
  end
  ComradeCraftDB.peerDemand = ComradeCraftDB.peerDemand or {}
  ComradeCraftDB.peerDemand[peerId] = n > 0 and clean or nil
  if ns.ClearPriceMemo then ns.ClearPriceMemo() end
  return n
end

function Demand.ForgetPeer(peerId)
  if ComradeCraftDB and type(ComradeCraftDB.peerDemand) == "table" and peerId then
    ComradeCraftDB.peerDemand[peerId] = nil
    if ns.ClearPriceMemo then ns.ClearPriceMemo() end
  end
end

-- Tooltip line: only shown when Demand actually has a positive LIFO estimate for `itemID`.
function Demand.AddTooltip(tooltip, itemID)
  if not (tooltip and itemID and itemID > 0) then return end
  local rate = Demand.Rate(itemID)
  if not (rate and rate > 0) then return end
  local rateStr = rate >= 10 and ("%.0f"):format(rate) or ("%.1f"):format(rate)
  tooltip:AddLine(L["Est. sales/day: %s (LIFO rule, validated on stacks)"]:format(rateStr), 0.72, 0.88, 1)
  tooltip:Show()
end
