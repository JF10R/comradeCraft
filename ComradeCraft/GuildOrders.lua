-- GuildOrders: Opt-in Guild Crafting Orders board over GUILD AceComm / C_ChatInfo (330 4.1 #4).
-- Wire cap strictly <= 2048 B on GUILD. Strictly opt-in (off by default).
-- Lifecycle:
--   1. Buyer posts order with tip (+ optional mat reimbursement) -> status = "OPEN".
--   2. Crafter 1-click [Claim Order] broadcasts 30-minute Lamport-LWW lock -> status = "CLAIMED"
--      (rival crafters immediately see CLAIMED and cannot double-claim during lock window).
--   3. Upon crafting (UNIT_SPELLCAST_SUCCEEDED or OnCrafted), order advances to "CRAFTED".
--   4. 1-click StageReturnCodMail pre-fills Mailbox C.O.D. = tip + reimbursedMatCost (0% AH cut!)
--      awaiting 1 human Send click (NEVER calls SendMail!).
local _, ns = ...

local GuildOrders = {}
ns.GuildOrders = GuildOrders

local COMM_PREFIX = "CCOrders"
local PROTO = 1
local MAX_WIRE_GUILD = 2048
local CLAIM_LOCK_SEC = 1800 -- 30 minutes
local ORDER_TTL_SEC = 7 * 86400

GuildOrders.PREFIX = COMM_PREFIX
GuildOrders.MAX_WIRE = MAX_WIRE_GUILD
GuildOrders.CLAIM_LOCK_SEC = CLAIM_LOCK_SEC

local function Now(opts)
  if opts and type(opts.now) == "number" then return opts.now end
  return (GetServerTime and GetServerTime()) or (time and time()) or 0
end

local function MeKey(opts)
  if opts and type(opts.actor) == "string" and opts.actor ~= "" then return opts.actor end
  return (ns.CharKey and ns.CharKey()) or "Player-Realm"
end

local function EnsureDB()
  if not ComradeCraftDB then ComradeCraftDB = {} end
  ComradeCraftDB.settings = ComradeCraftDB.settings or {}
  if not ComradeCraftDB.guildOrders then
    ComradeCraftDB.guildOrders = {
      clock = 0,
      orders = {},
    }
  end
  ComradeCraftDB.guildOrders.orders = ComradeCraftDB.guildOrders.orders or {}
  return ComradeCraftDB.guildOrders
end

-- Strictly opt-in: off by default until player explicitly enables Guild Crafting Orders.
function GuildOrders.IsEnabled()
  return ComradeCraftDB ~= nil
    and type(ComradeCraftDB.settings) == "table"
    and ComradeCraftDB.settings.guildOrders == true
end

function GuildOrders.SetEnabled(on)
  local db = EnsureDB()
  ComradeCraftDB.settings.guildOrders = on and true or nil
  return GuildOrders.IsEnabled(), db
end

-- Compact wire encoder/decoder (uses ns.Sync.Encode/Decode when available, else compact JSON-free table).
local function EncodeWire(msg)
  if ns.Sync and ns.Sync.Encode then
    local enc = ns.Sync.Encode(msg)
    if type(enc) == "string" and #enc <= MAX_WIRE_GUILD then return enc end
  end
  -- Minimal deterministic fallback when LibSerialize/LibDeflate are absent in unit tests.
  local parts = {
    "CCGO1",
    tostring(msg.op or ""),
    tostring(msg.id or ""),
    tostring(msg.buyer or ""),
    tostring(msg.spell or 0),
    tostring(msg.item or 0),
    tostring(msg.qty or 1),
    tostring(msg.tip or 0),
    tostring(msg.matCost or 0),
    tostring(msg.matsMode or "crafter"),
    tostring(msg.status or "OPEN"),
    tostring(msg.claimedBy or ""),
    tostring(msg.claimExp or 0),
    tostring(msg.ts or 0),
    tostring(msg.node or ""),
    tostring(msg.created or 0),
  }
  local wire = table.concat(parts, "\31")
  if #wire > MAX_WIRE_GUILD then return nil end
  return wire
end

local function DecodeWire(text)
  if type(text) ~= "string" or #text == 0 or #text > MAX_WIRE_GUILD then return nil end
  if text:sub(1, 6) == "CCGO1\31" then
    local f = {}
    local pos = 1
    while true do
      local sep = text:find("\31", pos, true)
      if sep then
        f[#f + 1] = text:sub(pos, sep - 1)
        pos = sep + 1
      else
        f[#f + 1] = text:sub(pos)
        break
      end
    end
    if #f < 16 then return nil end
    return {
      v = PROTO,
      op = f[2],
      id = f[3],
      buyer = f[4],
      spell = tonumber(f[5]) or 0,
      item = tonumber(f[6]) or 0,
      qty = tonumber(f[7]) or 1,
      tip = tonumber(f[8]) or 0,
      matCost = tonumber(f[9]) or 0,
      matsMode = f[10],
      status = f[11],
      claimedBy = f[12] ~= "" and f[12] or nil,
      claimExp = tonumber(f[13]) or 0,
      ts = tonumber(f[14]) or 0,
      node = f[15],
      created = tonumber(f[16]) or 0,
    }
  end
  if ns.Sync and ns.Sync.Decode then
    return ns.Sync.Decode(text, "GUILD")
  end
  return nil
end

GuildOrders.Encode = EncodeWire
GuildOrders.Decode = DecodeWire

-- Overridable transport for headless tests. Enforces <= 2048 B on GUILD.
function GuildOrders.transport(text, dist)
  if type(text) ~= "string" or #text > MAX_WIRE_GUILD then return false end
  dist = dist or "GUILD"
  local comm = LibStub and LibStub("AceComm-3.0", true)
  if comm and comm.SendCommMessage then
    comm:SendCommMessage(COMM_PREFIX, text, dist, nil, "NORMAL")
    return true
  end
  if C_ChatInfo and C_ChatInfo.SendAddonMessage then
    if #text <= 255 then
      C_ChatInfo.SendAddonMessage(COMM_PREFIX, text, dist)
      return true
    end
  end
  return false
end

local function BroadcastOrder(op, order)
  if not GuildOrders.IsEnabled() then return false, "disabled" end
  local msg = {
    v = PROTO,
    op = op,
    id = order.id,
    buyer = order.buyer,
    spell = order.spell,
    item = order.item,
    qty = order.qty,
    tip = order.tipCopper,
    matCost = order.reimbursedMatCost,
    matsMode = order.matsMode,
    status = order.status,
    claimedBy = order.claimedBy,
    claimExp = order.claimExpiresAt or 0,
    ts = order.lamport or 1,
    node = order.lastNode or order.buyer,
    created = order.createdAt or 0,
  }
  local wire = EncodeWire(msg)
  if not wire or #wire > MAX_WIRE_GUILD then return false, "wire_too_large" end
  if IsInGuild and not IsInGuild() and GuildOrders.requireGuild ~= false then
    return false, "not_in_guild"
  end
  local sent = GuildOrders.transport(wire, "GUILD")
  return sent ~= false, wire
end

-- Helper: estimate reagent cost when crafter supplies mats (used if buyer omits reimbursedMatCost).
function GuildOrders.EstimateMatCost(spellID, qty)
  qty = math.max(1, math.floor(tonumber(qty) or 1))
  local r = ns.Recipes and ns.Recipes[spellID]
  if not (r and type(r[7]) == "table") then return 0 end
  local total = 0
  local reag = r[7]
  for i = 1, #reag, 2 do
    local matID, cnt = reag[i], (reag[i + 1] or 1) * qty
    local c = ns.BuyCost and ns.BuyCost(matID, cnt)
    if not c and ns.PriceSource then
      local up = ns.PriceSource(matID)
      if type(up) == "number" and up > 0 then c = up * cnt end
    end
    if type(c) == "number" and c > 0 then total = total + c end
  end
  return math.floor(total + 0.5)
end

local STATUS_RANK = { OPEN = 1, CLAIMED = 2, CRAFTED = 3, SHIPPED = 4, CANCELLED = 5 }

-- Lamport LWW merge for a single order (commutative, associative, idempotent).
local function ShouldApplyIncoming(cur, inc, now)
  if not cur then return true end
  -- Expired claim on current order can be superseded by a fresh claim or reopen.
  if cur.status == "CLAIMED" and (cur.claimExpiresAt or 0) > 0 and now >= cur.claimExpiresAt then
    if inc.ts >= (cur.lamport or 0) then return true end
  end
  if (inc.ts or 0) ~= (cur.lamport or 0) then
    return (inc.ts or 0) > (cur.lamport or 0)
  end
  -- Same Lamport clock: higher lifecycle rank wins, else deterministic node tie-break.
  local rInc = STATUS_RANK[inc.status] or 0
  local rCur = STATUS_RANK[cur.status] or 0
  if rInc ~= rCur then return rInc > rCur end
  return tostring(inc.node or "") > tostring(cur.lastNode or "")
end

-- Release any expired 30-minute claim locks back to OPEN.
function GuildOrders.ExpireLocks(nowOverride)
  local db = EnsureDB()
  local now = tonumber(nowOverride) or Now()
  local released = 0
  for id, o in pairs(db.orders) do
    if o.status == "CLAIMED" and (o.claimExpiresAt or 0) > 0 and now >= o.claimExpiresAt then
      o.status = "OPEN"
      o.claimedBy = nil
      o.claimExpiresAt = 0
      released = released + 1
    elseif (o.status == "SHIPPED" or o.status == "CANCELLED") and (now - (o.updatedAt or 0)) > ORDER_TTL_SEC then
      db.orders[id] = nil
    end
  end
  return released
end

-- 1. Buyer posts a new Guild Crafting Order.
function GuildOrders.PostOrder(spellID, opts)
  if not GuildOrders.IsEnabled() then return nil, "opt_in_required" end
  opts = type(opts) == "table" and opts or {}
  spellID = tonumber(spellID or opts.spell)
  if not (spellID and spellID > 0) then return nil, "invalid_spell" end
  local r = ns.Recipes and ns.Recipes[spellID]
  local outItem = opts.item or (r and r[5]) or 0
  local qty = math.max(1, math.min(500, math.floor(tonumber(opts.qty) or 1)))
  local tip = math.max(0, math.floor(tonumber(opts.tipCopper or opts.tip) or 0))
  local matsMode = (opts.matsMode == "buyer") and "buyer" or "crafter"
  local matCost = tonumber(opts.reimbursedMatCost)
  if matCost == nil then
    matCost = (matsMode == "crafter") and GuildOrders.EstimateMatCost(spellID, qty) or 0
  end
  matCost = math.max(0, math.floor(matCost + 0.5))

  local db = EnsureDB()
  local now = Now(opts)
  local buyer = opts.buyer or MeKey(opts)
  db.clock = (db.clock or 0) + 1
  local oid = opts.id or ("go-%d-%d"):format(now, db.clock)
  local order = {
    id = oid,
    buyer = buyer,
    spell = spellID,
    item = outItem,
    qty = qty,
    tipCopper = tip,
    reimbursedMatCost = matCost,
    matsMode = matsMode,
    status = "OPEN",
    claimedBy = nil,
    claimExpiresAt = 0,
    lamport = db.clock,
    lastNode = buyer,
    createdAt = now,
    updatedAt = now,
    craftedQty = 0,
    stagedCodCopper = tip + matCost,
  }
  db.orders[oid] = order
  local ok, wire = BroadcastOrder("POST", order)
  return order, wire, ok
end

-- 2. Crafter 1-click [Claim Order]: locks order for 30 minutes & broadcasts on GUILD.
function GuildOrders.ClaimOrder(orderID, opts)
  if not GuildOrders.IsEnabled() then return nil, "opt_in_required" end
  opts = type(opts) == "table" and opts or {}
  local db = EnsureDB()
  local now = Now(opts)
  GuildOrders.ExpireLocks(now)
  local order = db.orders[orderID]
  if not order then return nil, "not_found" end
  local crafter = opts.crafter or MeKey(opts)
  if order.status == "CLAIMED" and order.claimedBy ~= crafter and now < (order.claimExpiresAt or 0) then
    return nil, "already_claimed"
  end
  if order.status ~= "OPEN" and not (order.status == "CLAIMED" and order.claimedBy == crafter) then
    return nil, "not_claimable"
  end
  db.clock = math.max(db.clock or 0, order.lamport or 0) + 1
  order.status = "CLAIMED"
  order.claimedBy = crafter
  order.claimExpiresAt = now + CLAIM_LOCK_SEC
  order.lamport = db.clock
  order.lastNode = crafter
  order.updatedAt = now
  local ok, wire = BroadcastOrder("CLAIM", order)
  return order, wire, ok
end

-- Release a claim back to OPEN (e.g. crafter changed mind).
function GuildOrders.UnclaimOrder(orderID, opts)
  opts = type(opts) == "table" and opts or {}
  local db = EnsureDB()
  local order = db.orders[orderID]
  if not order then return nil, "not_found" end
  local me = opts.crafter or MeKey(opts)
  if order.status ~= "CLAIMED" or order.claimedBy ~= me then return nil, "not_owner" end
  local now = Now(opts)
  db.clock = math.max(db.clock or 0, order.lamport or 0) + 1
  order.status = "OPEN"
  order.claimedBy = nil
  order.claimExpiresAt = 0
  order.lamport = db.clock
  order.lastNode = me
  order.updatedAt = now
  local ok, wire = BroadcastOrder("UNCLAIM", order)
  return order, wire, ok
end

-- 3. Mark order crafted when Crafter casts the ordered spell (or via UNIT_SPELLCAST_SUCCEEDED).
function GuildOrders.OnCrafted(spellID, orderID, opts)
  opts = type(opts) == "table" and opts or {}
  local db = EnsureDB()
  local me = opts.crafter or MeKey(opts)
  local now = Now(opts)
  local target = orderID and db.orders[orderID] or nil
  if not target and spellID then
    for _, o in pairs(db.orders) do
      if o.status == "CLAIMED" and o.claimedBy == me and o.spell == spellID then
        target = o
        break
      end
    end
  end
  if not target then return nil end
  if target.claimedBy ~= me then return nil, "not_claimer" end
  target.craftedQty = (target.craftedQty or 0) + 1
  if target.craftedQty >= (target.qty or 1) then
    db.clock = math.max(db.clock or 0, target.lamport or 0) + 1
    target.status = "CRAFTED"
    target.lamport = db.clock
    target.lastNode = me
    target.updatedAt = now
    target.stagedCodCopper = (target.tipCopper or 0) + (target.reimbursedMatCost or 0)
    target.readyToStageMail = true
    if GuildOrders.IsEnabled() then
      BroadcastOrder("CRAFTED", target)
    end
  end
  return target
end

-- Helper: fill Send Mail C.O.D. controls (Blizzard or Postbox). NEVER calls SendMail!
local function FillCodMailboxForm(recipient, subject, codCopper)
  codCopper = math.max(0, math.floor(tonumber(codCopper) or 0))
  local short = (type(recipient) == "string" and (recipient:match("^[^-]+") or recipient)) or ""
  local pb = _G and _G.PostboxFrame
  if pb and pb.IsShown and pb:IsShown() and pb.Tabs and pb.Tabs.send then
    local s = pb.Tabs.send
    if s.ToBox and s.ToBox.SetText then s.ToBox:SetText(short) end
    if s.SubjectBox and s.SubjectBox.SetText then s.SubjectBox:SetText(subject) end
    if s.CODButton then
      if s.CODButton.SetChecked then pcall(s.CODButton.SetChecked, s.CODButton, true) end
      if s.CODButton.Click then pcall(s.CODButton.Click, s.CODButton) end
    end
    if s.MoneyFrame and MoneyInputFrame_SetCopper then
      pcall(MoneyInputFrame_SetCopper, s.MoneyFrame, codCopper)
    end
    return
  end
  if SendMailNameEditBox and SendMailNameEditBox.SetText then
    SendMailNameEditBox:SetText(short)
  end
  if SendMailSubjectEditBox and SendMailSubjectEditBox.SetText then
    SendMailSubjectEditBox:SetText(subject)
  end
  if SendMailCODButton then
    if SendMailCODButton.Click then pcall(SendMailCODButton.Click, SendMailCODButton)
    elseif SendMailCODButton.SetChecked then pcall(SendMailCODButton.SetChecked, SendMailCODButton, true) end
  end
  if SendMailRadioButton_OnClick then pcall(SendMailRadioButton_OnClick, 2) end
  if SendMailMoney and MoneyInputFrame_SetCopper then
    pcall(MoneyInputFrame_SetCopper, SendMailMoney, codCopper)
  else
    local g = math.floor(codCopper / 10000)
    local s = math.floor(codCopper / 100) % 100
    local c = codCopper % 100
    if SendMailMoneyGold and SendMailMoneyGold.SetText then SendMailMoneyGold:SetText(tostring(g)) end
    if SendMailMoneySilver and SendMailMoneySilver.SetText then SendMailMoneySilver:SetText(tostring(s)) end
    if SendMailMoneyCopper and SendMailMoneyCopper.SetText then SendMailMoneyCopper:SetText(tostring(c)) end
  end
end

-- 4. 1-Click Mailbox Return C.O.D. Staging (tip + reimbursedMatCost, 0% AH cut, 0 auto-send!).
function GuildOrders.StageReturnCodMail(orderID, opts)
  opts = type(opts) == "table" and opts or {}
  local db = EnsureDB()
  local order = db.orders[orderID]
  if not order then return nil, "not_found" end
  local mailOpen = (opts.mailboxOpen == true) or (ns.Mail and ns.Mail.IsOpen and ns.Mail.IsOpen())
  if not mailOpen then return nil, "mailbox_closed" end
  local r = ns.Recipes and ns.Recipes[order.spell]
  local yield = (r and math.max(1, r[6] or 1)) or 1
  local outQty = (order.qty or 1) * yield
  local codCopper = (order.tipCopper or 0) + (order.reimbursedMatCost or 0)
  local itemName = (order.item and order.item > 0 and ns.ItemName and ns.ItemName(order.item))
    or (ns.SpellName and ns.SpellName(order.spell))
    or ("Order #" .. tostring(order.id))
  local subject = ("[GuildOrder] %s (0%% AH cut)"):format(itemName):sub(1, 64)

  if ns.Mail and ns.Mail.PrepareItem and order.item and order.item > 0 then
    ns.Mail.PrepareItem(order.buyer, order.item, outQty)
  end
  FillCodMailboxForm(order.buyer, subject, codCopper)

  local ahCutSaved = math.floor(codCopper * 0.05 + 0.5)
  order.stagedCodCopper = codCopper
  order.stagedAt = Now(opts)
  return {
    ok = true,
    orderId = order.id,
    to = order.buyer,
    item = order.item,
    qty = outQty,
    tipCopper = order.tipCopper or 0,
    reimbursedMatCost = order.reimbursedMatCost or 0,
    codCopper = codCopper,
    ahCutSaved = ahCutSaved,
    subject = subject,
    awaitingHumanSendClick = true,
  }
end

-- Buyer stages reagent mail to the crafter who claimed the order (0 auto-send!).
function GuildOrders.StageReagentMail(orderID, opts)
  opts = type(opts) == "table" and opts or {}
  local db = EnsureDB()
  local order = db.orders[orderID]
  if not (order and order.claimedBy) then return nil, "not_claimed" end
  local mailOpen = (opts.mailboxOpen == true) or (ns.Mail and ns.Mail.IsOpen and ns.Mail.IsOpen())
  if not mailOpen then return nil, "mailbox_closed" end
  local r = ns.Recipes and ns.Recipes[order.spell]
  local reag = r and r[7] or {}
  local staged = {}
  for i = 1, #reag, 2 do
    local matID, q = reag[i], (reag[i + 1] or 1) * (order.qty or 1)
    if ns.Mail and ns.Mail.PrepareItem then
      ns.Mail.PrepareItem(order.claimedBy, matID, q)
    end
    staged[#staged + 1] = { item = matID, qty = q }
  end
  local short = order.claimedBy:match("^[^-]+") or order.claimedBy
  if SendMailNameEditBox and SendMailNameEditBox.SetText then SendMailNameEditBox:SetText(short) end
  if SendMailSubjectEditBox and SendMailSubjectEditBox.SetText then
    SendMailSubjectEditBox:SetText("[GuildOrder Mats] " .. tostring(order.id))
  end
  return { ok = true, to = order.claimedBy, items = staged, awaitingHumanSendClick = true }
end

local MAX_ORDERS, BIG = 200, 2 ^ 31

-- Peer fields through Sync's Num/Str bounds; nil when any present field is out of shape.
local function CleanIncoming(m)
  local Num, Str = ns.Sync and ns.Sync.Num, ns.Sync and ns.Sync.Str
  if not (Num and Str and type(m) == "table" and m.v == PROTO) then return nil end
  local out, bad = {}, false
  local function Opt(field, v)
    if v ~= nil then out[field] = v elseif m[field] ~= nil and m[field] ~= "" then bad = true end
  end
  out.id, out.spell = Str(m.id, 48), Num(m.spell, 1, BIG)
  if not (out.id and out.spell and STATUS_RANK[m.status]) then return nil end
  out.status = m.status
  Opt("buyer", Str(m.buyer, 80)) Opt("claimedBy", Str(m.claimedBy, 80)) Opt("node", Str(m.node, 80))
  Opt("item", Num(m.item, 0, BIG)) Opt("qty", Num(m.qty, 1, 500)) Opt("tip", Num(m.tip, 0, BIG))
  Opt("matCost", Num(m.matCost, 0, BIG)) Opt("claimExp", Num(m.claimExp, 0, BIG))
  Opt("ts", Num(m.ts, 0, BIG)) Opt("created", Num(m.created, 0, BIG))
  Opt("matsMode", (m.matsMode == "buyer" or m.matsMode == "crafter") and m.matsMode or nil)
  if bad then return nil end
  out.ts = out.ts or 0 -- ShouldApplyIncoming compares it
  return out
end

-- Keeps at most MAX_ORDERS, dropping the least recently updated (local time) first.
local function CapOrders(db)
  local list = {}
  for _, o in pairs(db.orders) do list[#list + 1] = o end
  if #list <= MAX_ORDERS then return end
  table.sort(list, function(a, b)
    if (a.updatedAt or 0) ~= (b.updatedAt or 0) then return (a.updatedAt or 0) < (b.updatedAt or 0) end
    return tostring(a.id) < tostring(b.id)
  end)
  for i = 1, #list - MAX_ORDERS do db.orders[list[i].id] = nil end
end

-- Receive and merge incoming GUILD order wire packet (LWW Lamport convergence).
function GuildOrders.OnMessage(text, dist, sender, opts)
  if not GuildOrders.IsEnabled() then return false, "disabled" end
  if dist and dist ~= "GUILD" then return false, "bad_dist" end
  if type(text) ~= "string" or #text > MAX_WIRE_GUILD then return false, "wire_too_large" end
  if type(InCombatLockdown) == "function" and InCombatLockdown() then return false, "combat" end
  local msg = CleanIncoming(DecodeWire(text))
  if not msg then
    return false, "malformed"
  end
  local db = EnsureDB()
  local now = Now(opts)
  GuildOrders.ExpireLocks(now)
  if (msg.ts or 0) > (db.clock or 0) then db.clock = msg.ts end
  local cur = db.orders[msg.id]
  if not ShouldApplyIncoming(cur, msg, now) then
    return false, "stale"
  end
  db.orders[msg.id] = {
    id = msg.id,
    buyer = msg.buyer or sender or "Unknown",
    spell = msg.spell,
    item = msg.item or (ns.Recipes and ns.Recipes[msg.spell] and ns.Recipes[msg.spell][5]) or 0,
    qty = math.max(1, tonumber(msg.qty) or 1),
    tipCopper = math.max(0, tonumber(msg.tip) or 0),
    reimbursedMatCost = math.max(0, tonumber(msg.matCost) or 0),
    matsMode = msg.matsMode == "buyer" and "buyer" or "crafter",
    status = STATUS_RANK[msg.status] and msg.status or "OPEN",
    claimedBy = msg.claimedBy,
    claimExpiresAt = tonumber(msg.claimExp) or 0,
    lamport = tonumber(msg.ts) or 1,
    lastNode = msg.node or sender or "",
    createdAt = tonumber(msg.created) or now,
    updatedAt = now,
    stagedCodCopper = math.max(0, tonumber(msg.tip) or 0) + math.max(0, tonumber(msg.matCost) or 0),
  }
  CapOrders(db)
  return true, db.orders[msg.id]
end

function GuildOrders.GetOrder(orderID)
  local db = EnsureDB()
  return db.orders[orderID]
end

function GuildOrders.ListOrders(filter, nowOverride)
  local db = EnsureDB()
  GuildOrders.ExpireLocks(nowOverride)
  local out = {}
  for _, o in pairs(db.orders) do
    if not filter or filter == "ALL" or o.status == filter then
      out[#out + 1] = o
    end
  end
  table.sort(out, function(a, b)
    local ra, rb = STATUS_RANK[a.status] or 9, STATUS_RANK[b.status] or 9
    if ra ~= rb then return ra < rb end
    if (a.tipCopper or 0) ~= (b.tipCopper or 0) then return (a.tipCopper or 0) > (b.tipCopper or 0) end
    return tostring(a.id) < tostring(b.id)
  end)
  return out
end

-- Event wiring: register AceComm prefix & UNIT_SPELLCAST_SUCCEEDED craft tracker.
if type(ns.On) == "function" then
  ns.On("PLAYER_LOGIN", function()
    local comm = LibStub and LibStub("AceComm-3.0", true)
    if comm and comm.Embed then
      comm:Embed(GuildOrders)
      GuildOrders:RegisterComm(COMM_PREFIX, function(_, text, dist, sender)
        GuildOrders.OnMessage(text, dist, sender)
      end)
    elseif C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
      pcall(C_ChatInfo.RegisterAddonMessagePrefix, COMM_PREFIX)
    end
  end)
  ns.On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
    if unit == "player" and spellID and GuildOrders.IsEnabled() then
      GuildOrders.OnCrafted(spellID)
    end
  end)
end
