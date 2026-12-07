-- CRDT: Conflict-Free Replicated Data Types for peer/guild crafting state sync (329 C2).
--   1. ORSet     (Observed-Remove Set, add-wins) -> wishlists & crafting requests
--   2. LWWMap    (Last-Writer-Wins Map w/ Lamport logical clock) -> reservations & order locks
--   3. PNCounter (Positive-Negative Counter) -> partial in-transit shipments & delivered counts
-- All Merge operations are strictly commutative, associative, and idempotent (pure Lua 5.1).
local _, ns = ...

local CRDT = {}
ns.CRDT = CRDT

local function ShallowCopy(tbl)
  if type(tbl) ~= "table" then return tbl end
  local out = {}
  for k, v in pairs(tbl) do out[k] = v end
  return out
end

-- 1. OR-Set (Observed-Remove Set, Add-Wins) -----------------------------------------------

local ORSet = {}
CRDT.ORSet = ORSet

function ORSet.New(nodeId)
  return {
    kind = "orset",
    nodeId = tostring(nodeId or "local"),
    seq = 0,
    adds = {},    -- [elemKey] = { [tag] = true }
    removes = {}, -- [elemKey] = { [tag] = true }
    meta = {},    -- [elemKey] = { tag = latestTag, payload = any }
  }
end

function ORSet.Add(set, elemKey, payload, explicitTag)
  if not (type(set) == "table" and elemKey ~= nil) then return nil end
  local k = tostring(elemKey)
  set.seq = (set.seq or 0) + 1
  local tag = explicitTag or (tostring(set.nodeId or "local") .. ":" .. tostring(set.seq))
  set.adds[k] = set.adds[k] or {}
  set.adds[k][tag] = true
  local cur = set.meta[k]
  if not cur or tag >= (cur.tag or "") then
    set.meta[k] = { tag = tag, payload = payload }
  end
  return tag
end

function ORSet.Remove(set, elemKey)
  if not (type(set) == "table" and elemKey ~= nil) then return false end
  local k = tostring(elemKey)
  local adds = set.adds[k]
  if not adds then return false end
  local rem = set.removes[k]
  if not rem then
    rem = {}
    set.removes[k] = rem
  end
  local removedAny = false
  for tag in pairs(adds) do
    if not rem[tag] then
      rem[tag] = true
      removedAny = true
    end
  end
  return removedAny
end

function ORSet.Has(set, elemKey)
  if not (type(set) == "table" and elemKey ~= nil) then return false end
  local k = tostring(elemKey)
  local adds = set.adds[k]
  if not adds then return false end
  local rem = set.removes[k]
  for tag in pairs(adds) do
    if not (rem and rem[tag]) then return true end
  end
  return false
end

function ORSet.Get(set, elemKey)
  if not ORSet.Has(set, elemKey) then return nil end
  local m = set.meta[tostring(elemKey)]
  return m and m.payload or true
end

function ORSet.Elements(set)
  local out = {}
  if type(set) ~= "table" then return out end
  for k in pairs(set.adds or {}) do
    if ORSet.Has(set, k) then
      local m = set.meta and set.meta[k]
      out[#out + 1] = { key = k, payload = m and m.payload or nil }
    end
  end
  table.sort(out, function(a, b) return a.key < b.key end)
  return out
end

function ORSet.Merge(a, b, nodeId)
  local out = ORSet.New(nodeId or (a and a.nodeId) or (b and b.nodeId) or "merged")
  out.seq = math.max((a and a.seq) or 0, (b and b.seq) or 0)
  local function Absorb(src)
    if type(src) ~= "table" then return end
    for k, tags in pairs(src.adds or {}) do
      out.adds[k] = out.adds[k] or {}
      for tag in pairs(tags) do out.adds[k][tag] = true end
    end
    for k, tags in pairs(src.removes or {}) do
      out.removes[k] = out.removes[k] or {}
      for tag in pairs(tags) do out.removes[k][tag] = true end
    end
    for k, m in pairs(src.meta or {}) do
      if type(m) == "table" then
        local cur = out.meta[k]
        if not cur or (m.tag or "") > (cur.tag or "") then
          out.meta[k] = { tag = m.tag, payload = ShallowCopy(m.payload) }
        end
      end
    end
  end
  Absorb(a)
  Absorb(b)
  return out
end

-- 2. LWW-Map with Lamport Logical Clocks (Reservations & Claim Locks) ---------------------

local LWWMap = {}
CRDT.LWWMap = LWWMap

function LWWMap.New(nodeId)
  return {
    kind = "lwwmap",
    nodeId = tostring(nodeId or "local"),
    clock = 0,
    entries = {}, -- [key] = { value = any, ts = lamportInt, node = nodeId }
  }
end

local function LWWWins(cand, cur)
  if not cur then return true end
  local cts = tonumber(cand.ts) or 0
  local rts = tonumber(cur.ts) or 0
  if cts ~= rts then return cts > rts end
  return tostring(cand.node or "") > tostring(cur.node or "")
end

function LWWMap.Set(m, key, value, explicitTs, explicitNode)
  if not (type(m) == "table" and key ~= nil) then return nil end
  local k = tostring(key)
  local nextClock
  if type(explicitTs) == "number" then
    nextClock = math.floor(explicitTs)
    if nextClock > (m.clock or 0) then m.clock = nextClock end
  else
    m.clock = (m.clock or 0) + 1
    nextClock = m.clock
  end
  local entry = {
    value = value,
    ts = nextClock,
    node = tostring(explicitNode or m.nodeId or "local"),
  }
  local cur = m.entries[k]
  if LWWWins(entry, cur) then
    m.entries[k] = entry
    return entry
  end
  return cur
end

function LWWMap.Delete(m, key)
  return LWWMap.Set(m, key, nil)
end

function LWWMap.Get(m, key)
  if not (type(m) == "table" and key ~= nil) then return nil, 0, nil end
  local e = m.entries and m.entries[tostring(key)]
  if not e then return nil, 0, nil end
  return e.value, e.ts, e.node
end

function LWWMap.Entries(m)
  local out = {}
  if type(m) ~= "table" then return out end
  for k, e in pairs(m.entries or {}) do
    if e.value ~= nil then
      out[#out + 1] = { key = k, value = e.value, ts = e.ts, node = e.node }
    end
  end
  table.sort(out, function(a, b) return a.key < b.key end)
  return out
end

function LWWMap.Merge(a, b, nodeId)
  local out = LWWMap.New(nodeId or (a and a.nodeId) or (b and b.nodeId) or "merged")
  out.clock = math.max((a and a.clock) or 0, (b and b.clock) or 0)
  local function Absorb(src)
    if type(src) ~= "table" then return end
    for k, e in pairs(src.entries or {}) do
      if type(e) == "table" then
        local cur = out.entries[k]
        if LWWWins(e, cur) then
          out.entries[k] = { value = ShallowCopy(e.value), ts = e.ts or 0, node = tostring(e.node or "") }
        end
      end
    end
  end
  Absorb(a)
  Absorb(b)
  return out
end

-- 3. PN-Counter (Positive-Negative Counter for Partial In-Transit Shipments) --------------

local PNCounter = {}
CRDT.PNCounter = PNCounter

function PNCounter.New()
  return {
    kind = "pncounter",
    p = {}, -- [nodeId] = cumulative increments
    n = {}, -- [nodeId] = cumulative decrements
  }
end

function PNCounter.Inc(c, nodeId, delta)
  if type(c) ~= "table" then return 0 end
  local d = math.max(0, math.floor(tonumber(delta) or 1))
  local id = tostring(nodeId or "local")
  c.p[id] = (c.p[id] or 0) + d
  return PNCounter.Value(c)
end

function PNCounter.Dec(c, nodeId, delta)
  if type(c) ~= "table" then return 0 end
  local d = math.max(0, math.floor(tonumber(delta) or 1))
  local id = tostring(nodeId or "local")
  c.n[id] = (c.n[id] or 0) + d
  return PNCounter.Value(c)
end

function PNCounter.Value(c)
  if type(c) ~= "table" then return 0 end
  local pos, neg = 0, 0
  for _, v in pairs(c.p or {}) do pos = pos + (tonumber(v) or 0) end
  for _, v in pairs(c.n or {}) do neg = neg + (tonumber(v) or 0) end
  return pos - neg
end

function PNCounter.Merge(a, b)
  local out = PNCounter.New()
  local function Absorb(src)
    if type(src) ~= "table" then return end
    for id, v in pairs(src.p or {}) do
      local num = tonumber(v) or 0
      if num > (out.p[id] or 0) then out.p[id] = num end
    end
    for id, v in pairs(src.n or {}) do
      local num = tonumber(v) or 0
      if num > (out.n[id] or 0) then out.n[id] = num end
    end
  end
  Absorb(a)
  Absorb(b)
  return out
end

-- 4. Multi-Item Shipment PN-Counter Map (tracks partial in-transit qty per itemID) --------

local ShipmentLedger = {}
CRDT.ShipmentLedger = ShipmentLedger

function ShipmentLedger.New()
  return { kind = "shipment_ledger", items = {} }
end

function ShipmentLedger.Ship(led, itemID, nodeId, qty)
  local k = tostring(itemID)
  led.items[k] = led.items[k] or PNCounter.New()
  return PNCounter.Inc(led.items[k], nodeId, qty)
end

function ShipmentLedger.Receive(led, itemID, nodeId, qty)
  local k = tostring(itemID)
  led.items[k] = led.items[k] or PNCounter.New()
  return PNCounter.Dec(led.items[k], nodeId, qty)
end

function ShipmentLedger.InTransit(led, itemID)
  local c = led and led.items and led.items[tostring(itemID)]
  if not c then return 0 end
  return math.max(0, PNCounter.Value(c))
end

function ShipmentLedger.Merge(a, b)
  local out = ShipmentLedger.New()
  local seen = {}
  if a and a.items then for k in pairs(a.items) do seen[k] = true end end
  if b and b.items then for k in pairs(b.items) do seen[k] = true end end
  for k in pairs(seen) do
    out.items[k] = PNCounter.Merge(a and a.items and a.items[k], b and b.items and b.items[k])
  end
  return out
end
