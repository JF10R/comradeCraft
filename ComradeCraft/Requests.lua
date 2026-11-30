-- Requests: ask a group member's character to craft something. Stored on both sides and
-- carried by the sync (whispers to players you added); a change waits in an outbox until the
-- other player's addon acknowledges it, so it reaches them the next time you are both online.
-- Statuses: pending -> accepted | declined -> done; the requester can cancel.
local _, ns = ...
local L = ns.L

local Requests = {}
ns.Requests = Requests

local RESEND = 60          -- seconds between two resends of unacknowledged changes to a peer
local KEEP_DAYS = 14       -- finished requests are forgotten after this
local OPEN_DAYS = 60       -- open requests with no change for this long are forgotten too
local TOMB_DAYS = 35       -- removed ids stay blocked longer than a mail lives (30 days)
local STATUS = { pending = true, accepted = true, crafting = true, shipped = true, declined = true, done = true, cancelled = true }
local BY_CRAFTER = { accepted = true, crafting = true, shipped = true, declined = true, done = true }
-- Precedence: a higher rank always wins (a cancel beats a later accept); equal ranks go by time.
local RANK = { pending = 1, accepted = 2, crafting = 3, cancelled = 4, declined = 4, shipped = 5, done = 6 }

local function Now() return (GetServerTime and GetServerTime()) or time() end
local function DB()
  ComradeCraftDB.requests = ComradeCraftDB.requests or {}
  return ComradeCraftDB.requests
end
-- Ids of removed or pruned requests, so an old inbox mail or resend does not bring them back.
local function Tombs()
  ComradeCraftDB.requestTombs = ComradeCraftDB.requestTombs or {}
  return ComradeCraftDB.requestTombs
end
local function Forget(rid)
  DB()[rid] = nil
  Tombs()[rid] = Now()
end

local function LocalCharKey(key)
  local chars = ComradeCraftDB and ComradeCraftDB.chars
  if not (chars and key) then return nil end
  if chars[key] then return key end
  if ns.IsSameChar then
    for k in pairs(chars) do
      if ns.IsSameChar(key, k) then return k end
    end
  end
  return nil
end

-- Role of this account in a request: "crafter" (it is for one of our characters) or "requester".
function Requests.Role(r)
  if not r then return "requester" end
  if r.fromPeer and not r.toPeer then return "crafter" end
  if r.toPeer and not r.fromPeer then return "requester" end
  return LocalCharKey(r.to) and not r.toPeer and "crafter" or "requester"
end

-- The other side's account id.
local function OtherPeer(r) return Requests.Role(r) == "crafter" and r.fromPeer or r.toPeer end

local function Wire(r)
  return { rid = r.id, from = r.from, to = r.to, spell = r.spell, item = r.spell == 0 and r.item or nil,
    qty = r.qty, sentQty = r.sentQty, deliverTo = r.deliverTo,
    chainId = r.chainId, chainStep = r.chainStep, chainTotal = r.chainTotal, blockedBy = r.blockedBy,
    note = r.note, status = r.status, u = r.updated, c = r.created }
end

-- Where the crafter delivers the finished item (next crafter in a chain, else original requester).
function Requests.Recipient(r)
  return (r and r.deliverTo) or (r and r.from) or nil
end

-- True when this request is part of a craft chain waiting on an earlier step to be shipped/done.
function Requests.IsBlocked(r)
  if not (r and r.blockedBy) then return false end
  local prev = DB()[r.blockedBy]
  if not prev then return false end
  return prev.status ~= "shipped" and prev.status ~= "done"
end

local lastSend = {} -- [peerID] = time of the last outbox flush

local function Send(r)
  local peer = ComradeCraftDB.peers and ComradeCraftDB.peers[OtherPeer(r) or ""]
  if not (ns.Sync and peer and peer.included and peer.name) then return end
  ns.Sync.Send({ t = "Q", v = ns.Sync.PROTO, id = ComradeCraftDB.accountId, q = Wire(r) }, "WHISPER", peer.name)
end

-- Sends every change the peer has not acknowledged yet (on any message from them).
function Requests.OnPeerSeen(id)
  local since = Now() - (lastSend[id] or 0)
  if since >= 0 and since < RESEND then return end -- (a clock that went back does not block)
  lastSend[id] = Now()
  for _, r in pairs(DB()) do
    if OtherPeer(r) == id and r.acked ~= r.updated then Send(r) end
  end
end

-- Pure: a request received from a peer, validated (nil if malformed).
-- Supports both craft requests (spell > 0 in ns.Recipes) and shared bank item requests (spell == 0, item > 0).
function Requests.Clean(q)
  if type(q) ~= "table" then return nil end
  -- No control characters and no "|" (color, texture and link codes) in text shown to the player.
  local function S(v, n) return type(v) == "string" and #v > 0 and #v <= n and not v:find("[%c|]") and v or nil end
  local function N(v, lo, hi) return type(v) == "number" and v >= lo and v <= hi and math.floor(v) or nil end
  local spell = N(q.spell, 0, 2 ^ 31)
  local item = spell == 0 and N(q.item, 1, 2 ^ 31) or (spell and ns.Recipes[spell] and ns.Recipes[spell][5])
  local out = { id = S(q.rid, 48), from = S(q.from, 80), to = S(q.to, 80), spell = spell,
    item = item, qty = N(q.qty, 1, 1000), sentQty = N(q.sentQty, 0, 10000),
    deliverTo = S(q.deliverTo, 80), chainId = S(q.chainId, 48),
    chainStep = N(q.chainStep, 1, 10), chainTotal = N(q.chainTotal, 1, 10),
    blockedBy = S(q.blockedBy, 48),
    note = S(q.note, 120), status = STATUS[q.status] and q.status or nil,
    updated = N(q.u, 0, 2 ^ 31), created = N(q.c, 0, 2 ^ 31) }
  local validTarget = (spell and spell > 0 and ns.Recipes[spell]) or (spell == 0 and item and item > 0)
  if not (out.id and out.from and out.to and validTarget and out.qty and out.status and out.updated) then
    return nil
  end
  local Rk = ns.RenamedKey or function(k) return k end -- a sender still using an old name
  out.from, out.to = Rk(out.from), Rk(out.to)
  if out.deliverTo then out.deliverTo = Rk(out.deliverTo) end
  return out
end

-- Display label for a request (item name for shared bank item requests, else spell name).
function Requests.Label(r)
  if r and r.spell == 0 and r.item and r.item > 0 then
    return ns.ItemName and ns.ItemName(r.item) or ("item:" .. r.item)
  end
  return r and r.spell and ns.SpellName and ns.SpellName(r.spell) or "?"
end

-- True when `key` is the whisper sender or a character bound to peer `id` (as in Sync.SenderAllowed).
local function PeerOwns(id, key, sender)
  local Same = ns.IsSameChar or function(a, b) return a == b end
  if Same(key, sender) then return true end
  local peer = ComradeCraftDB.peers and ComradeCraftDB.peers[id]
  for k in pairs(peer and peer.names or {}) do if Same(key, k) then return true end end
  for k in pairs(peer and peer.chars or {}) do if Same(key, k) then return true end end
  for k, rec in pairs(ComradeCraftDB.remote or {}) do
    if rec.peer == id and Same(key, k) then return true end
  end
  for k, e in pairs(ComradeCraftDB.directory or {}) do
    if type(e) == "table" and e.peer == id and Same(key, k) then return true end
  end
  return false
end

local function KnownChar(key)
  for k in pairs(ns.AllChars()) do if k == key or (ns.IsSameChar and ns.IsSameChar(key, k)) then return true end end
  return false
end

local function CleanNote(s)
  if type(s) ~= "string" then return nil end
  s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("[%c|]", " ")
  s = s:gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " ")
  if s == "" then return nil end
  if #s > 120 then
    s = s:sub(1, 120)
    -- Avoid splitting a trailing multi-byte UTF-8 sequence.
    while #s > 0 and s:byte(#s) >= 0x80 and s:byte(#s) <= 0xBF do
      s = s:sub(1, #s - 1)
    end
    if #s > 0 and s:byte(#s) >= 0xC0 then s = s:sub(1, #s - 1) end
    s = s:gsub("%s+$", "")
  end
  return s ~= "" and s or nil
end

-- A request (new or changed) from peer `id`, whispered by `sender`. Acknowledged either way.
function Requests.OnRemote(id, q, sender)
  local clean = Requests.Clean(q)
  if not clean then return end
  local db = DB()
  local mine = db[clean.id]
  local toKey = LocalCharKey(clean.to)
  local function Ack()
    ns.Sync.Send({ t = "A", v = ns.Sync.PROTO, id = ComradeCraftDB.accountId, rid = clean.id, u = clean.updated },
      "WHISPER", sender)
  end
  if not mine and Tombs()[clean.id] then Ack() return end -- removed here: stays removed
  if not mine and clean.status == "pending" and toKey and not PeerOwns(id, clean.from, sender) then
    return -- not acked: resent once their character list (HELLO) has reached us
  end
  if not mine then
    if clean.deliverTo and not (KnownChar(clean.deliverTo) or PeerOwns(id, clean.deliverTo, sender)) then
      clean.deliverTo = nil -- unknown: ship to the requester
    end
    -- New: only kept when it is for one of our characters and still open. Always acknowledged
    -- (or it would be re-sent forever); one for a character we do not have is declined.
    if not (toKey and clean.status == "pending") then
      Ack()
      if clean.status == "pending" then
        local back = Wire(clean)
        back.status, back.u = "declined", Now()
        ns.Sync.Send({ t = "Q", v = ns.Sync.PROTO, id = ComradeCraftDB.accountId, q = back }, "WHISPER", sender)
      end
      return
    end
    clean.to = toKey
    clean.fromPeer, clean.acked = id, clean.updated
    db[clean.id] = clean
    if ns.Alerts and ns.Alerts.On("requests") then
      if ns.PlaySound then ns.PlaySound("request") end
      local msgFmt = clean.spell == 0 and L["%s asks %s for %dx %s."] or L["%s asks %s to craft %dx %s."]
      ns.Alerts.Notify({ title = L["New craft request"],
        text = msgFmt:format(ns.DisplayName(clean.from),
          ns.DisplayName(clean.to), clean.qty, Requests.Label(clean)),
        item = clean.item ~= 0 and clean.item or nil,
        buttons = { { L["Open"], function()
          ComradeCraftDB.ui = ComradeCraftDB.ui or {}
          ComradeCraftDB.ui.sel = "requests"
          if not (ComradeCraftFrame and ComradeCraftFrame:IsShown()) then ns.ToggleWindow() else ns.RefreshWindow() end
        end } } })
    end
  elseif OtherPeer(mine) == id
    and ((RANK[clean.status] or 0) > (RANK[mine.status] or 0)
      or (RANK[clean.status] == RANK[mine.status]
        and (clean.updated > (mine.updated or 0)
          or (clean.updated == (mine.updated or 0) and (clean.sentQty or 0) > (mine.sentQty or 0)))))
    -- Each side may only make its own moves: the requester cancels, the crafter answers.
    and ((Requests.Role(mine) == "crafter" and clean.status == "cancelled")
      or (Requests.Role(mine) == "requester" and BY_CRAFTER[clean.status])) then
    local before = mine.status
    mine.status, mine.updated, mine.note = clean.status, clean.updated, clean.note or mine.note
    if clean.sentQty then mine.sentQty = clean.sentQty end
    mine.acked = mine.updated
    if before ~= mine.status and ns.Alerts and ns.Alerts.On("requests") then
      ns.Alerts.Notify({ title = L["Request %dx %s: %s."]:format(mine.qty, Requests.Label(mine), L[mine.status]),
        item = mine.item ~= 0 and mine.item or nil })
    end
  end
  Ack()
  if ns.RefreshWindow then ns.RefreshWindow() end
  if ns.UpdateLDB then ns.UpdateLDB() end
end

function Requests.OnAck(id, rid, u)
  local r = type(rid) == "string" and DB()[rid]
  if r and OtherPeer(r) == id and r.updated == u and r.acked ~= u then
    r.acked = u
    if ns.RefreshWindow then ns.RefreshWindow() end
  end
end

-- New request from one of our characters to a group member's character (key from AllChars).
-- `meta` (optional): { deliverTo, chainId, chainStep, chainTotal, blockedBy }.
function Requests.Create(to, spell, qty, note, meta)
  local target = ns.AllChars()[to]
  if not (target and target.peer and ns.Recipes[spell]) then return nil end
  local now = Now()
  local r = { id = ("%s-%d-%d"):format(ComradeCraftDB.accountId or "x", now, math.random(1000, 9999)),
    from = ns.CharKey(), to = to, toPeer = target.peer, spell = spell, item = ns.Recipes[spell][5],
    qty = math.max(1, math.min(1000, math.floor(qty or 1))), note = CleanNote(note),
    deliverTo = meta and meta.deliverTo or nil, chainId = meta and meta.chainId or nil,
    chainStep = meta and meta.chainStep or nil, chainTotal = meta and meta.chainTotal or nil,
    blockedBy = meta and meta.blockedBy or nil,
    status = "pending", created = now, updated = now }
  DB()[r.id] = r
  Send(r)
  ns.Log(("request: %s -> %s spell %d x%d"):format(r.from, r.to, spell, r.qty))
  ns.Print(L["Request sent to %s. It is delivered as soon as you are both online."]:format(ns.DisplayName(to)))
  if ns.RefreshWindow then ns.RefreshWindow() end
  if ns.UpdateLDB then ns.UpdateLDB() end
  return r
end

-- New item request from a group member's Shared bank alt (spell = 0, item = itemID).
function Requests.CreateItem(to, itemID, qty, note)
  local target = ns.AllChars()[to]
  if not (target and target.peer and itemID and itemID > 0) then return nil end
  local now = Now()
  local r = { id = ("%s-%d-%d"):format(ComradeCraftDB.accountId or "x", now, math.random(1000, 9999)),
    from = ns.CharKey(), to = to, toPeer = target.peer, spell = 0, item = itemID,
    qty = math.max(1, math.min(1000, math.floor(qty or 1))), note = CleanNote(note),
    status = "pending", created = now, updated = now }
  DB()[r.id] = r
  Send(r)
  ns.Log(("bank request: %s -> %s item %d x%d"):format(r.from, r.to, itemID, r.qty))
  ns.Print(L["Request sent to %s. It is delivered as soon as you are both online."]:format(ns.DisplayName(to)))
  if ns.RefreshWindow then ns.RefreshWindow() end
  if ns.UpdateLDB then ns.UpdateLDB() end
  return r
end

-- Status change by this side (crafter: accepted/declined/done; requester: cancelled).
function Requests.Set(rid, status)
  local r = DB()[rid]
  if not (r and STATUS[status]) then return end
  r.status, r.updated = status, Now()
  Send(r)
  if ns.RefreshWindow then ns.RefreshWindow() end
  if ns.UpdateLDB then ns.UpdateLDB() end
end

-- Forgets a finished request on this side only.
function Requests.Remove(rid)
  Forget(rid)
  if ns.RefreshWindow then ns.RefreshWindow() end
  if ns.UpdateLDB then ns.UpdateLDB() end
end

-- Sorted lists for the window: incoming (for our characters) and outgoing.
function Requests.Lists()
  local inc, out = {}, {}
  for _, r in pairs(DB()) do
    table.insert(Requests.Role(r) == "crafter" and inc or out, r)
  end
  local order = { pending = 1, accepted = 2, crafting = 3, shipped = 4, done = 5, declined = 6, cancelled = 7 }
  local function less(a, b)
    if order[a.status] ~= order[b.status] then return order[a.status] < order[b.status] end
    return (a.updated or 0) > (b.updated or 0)
  end
  table.sort(inc, less)
  table.sort(out, less)
  return inc, out
end

-- Open requests waiting for action from us (sidebar badge & glow).
function Requests.OpenCount()
  local n = 0
  for _, r in pairs(DB()) do
    if Requests.Role(r) == "crafter" and (r.status == "pending" or r.status == "accepted" or r.status == "crafting") then
      n = n + 1
    end
  end
  return n
end

-- Live material / stock progress for a request, visible to BOTH crafter and requester.
-- Returns { state = "ship"|"craft"|"missing", text = string, color = hex } or nil.
function Requests.Progress(r)
  if not r or r.status == "done" or r.status == "shipped" or r.status == "declined" or r.status == "cancelled" then
    return nil
  end
  local c = ns.AllChars and ns.AllChars()[r.to]
  if not c then return nil end
  local stock = {}
  for id, n in pairs(c.bags or {}) do stock[id] = (stock[id] or 0) + n end
  for id, n in pairs(c.bank or {}) do stock[id] = (stock[id] or 0) + n end
  local mult = (r.spell and r.spell > 0 and ns.Recipes[r.spell] and ns.Recipes[r.spell][6]) or 1
  local needOut = (r.qty or 1) * math.max(1, mult)
  if r.item and r.item > 0 and (stock[r.item] or 0) >= needOut then
    return { state = "ship", text = L["Ready to ship"], color = "40ff40" }
  end
  if r.spell == 0 then
    local miss = math.max(0, needOut - (stock[r.item] or 0))
    return { state = "missing", text = L["Missing %d"]:format(miss), color = "ffd100" }
  end
  if ns.Audit and ns.Audit.MatsStatus then
    local ms = ns.Audit.MatsStatus(r.spell, r.qty or 1, stock)
    if ms then
      if ms.ready then return { state = "craft", text = L["Ready to craft"], color = "80ff80" } end
      local parts = {}
      for _, m in ipairs(ms.mats or {}) do
        if m.missing > 0 and #parts < 2 then
          parts[#parts + 1] = ("%dx %s"):format(m.missing, ns.ItemName and ns.ItemName(m.item) or ("item:" .. m.item))
        end
      end
      if #parts > 0 then
        return { state = "missing", text = L["Missing %s"]:format(table.concat(parts, ", ")), color = "ffd100" }
      end
    end
  end
  return nil
end

-- Auto-tracks shipping: when we mail or trade an item matching an open incoming request for `toKey`,
-- accumulates sentQty and advances to "shipped" once the full requested quantity has been sent.
function Requests.OnItemSent(toKey, itemID, qty)
  if not (toKey and itemID and itemID > 0 and (qty or 0) > 0) then return 0 end
  local changed, rem = 0, qty
  for _, r in pairs(DB()) do
    local dest = Requests.Recipient(r)
    if rem > 0 and Requests.Role(r) == "crafter"
      and (r.status == "pending" or r.status == "accepted" or r.status == "crafting")
      and r.item == itemID
      and dest and (dest == toKey or (ns.IsSameChar and ns.IsSameChar(dest, toKey))) then
      local mult = (r.spell and r.spell > 0 and ns.Recipes[r.spell] and ns.Recipes[r.spell][6]) or 1
      local needOut = (r.qty or 1) * math.max(1, mult)
      local prevSent = r.sentQty or 0
      local take = math.min(rem, math.max(1, needOut - prevSent))
      r.sentQty = prevSent + take
      rem = rem - take
      r.updated = Now()
      if r.sentQty >= needOut then
        r.status = "shipped"
        if ns.PlaySound then ns.PlaySound("shipped") end
        ns.Print(L["Auto-marked request %dx %s as shipped."]:format(r.qty, Requests.Label(r)))
      else
        ns.Print(L["Sent %d/%d %s."]:format(r.sentQty, needOut, Requests.Label(r)))
      end
      Send(r)
      changed = changed + 1
    end
  end
  if changed > 0 then
    if ns.RefreshWindow then ns.RefreshWindow() end
    if ns.UpdateLDB then ns.UpdateLDB() end
  end
  return changed
end

ns.On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spellID)
  if unit ~= "player" or not spellID or not ComradeCraftDB then return end
  local me = ns.CharKey()
  local changed = false
  for _, r in pairs(DB()) do
    if Requests.Role(r) == "crafter" and (r.to == me or (ns.IsSameChar and ns.IsSameChar(r.to, me)))
      and r.status == "accepted" and r.spell == spellID then
      r.status, r.updated = "crafting", Now()
      Send(r)
      changed = true
    end
  end
  if changed then
    if ns.RefreshWindow then ns.RefreshWindow() end
    if ns.UpdateLDB then ns.UpdateLDB() end
  end
end)

-- Login prune: finished requests after KEEP_DAYS, open ones after OPEN_DAYS without change.
function Requests.Prune()
  local now, changed = Now(), false
  for rid, r in pairs(DB()) do
    local finished = r.status == "done" or r.status == "shipped" or r.status == "declined" or r.status == "cancelled"
    local age = now - math.max(r.updated or 0, r.created or 0) -- mail requests start at updated = 0
    if age > (finished and KEEP_DAYS or OPEN_DAYS) * 86400 then
      Forget(rid)
      changed = true
    end
  end
  for rid, t in pairs(Tombs()) do
    if now - t > TOMB_DAYS * 86400 then Tombs()[rid] = nil end
  end
  if changed then
    if ns.RefreshWindow then ns.RefreshWindow() end
    if ns.UpdateLDB then ns.UpdateLDB() end
  end
end

ns.On("PLAYER_LOGIN", function()
  if ComradeCraftDB then Requests.Prune() end
end)

-- Requests by mail (opt-in, off by default): for players who are never online together.
-- The requester writes a mail whose subject carries the request; the crafter's addon reads
-- its inbox headers and adds it. Answers still travel by the sync.
function Requests.MailOn() return ComradeCraftDB.settings and ComradeCraftDB.settings.mailRequests == true end

-- Pure: subject "[CC:<spell>:<qty>:<rid>] <name>" or "[CC:0:<qty>:<rid>:<item>] <name>" (64 chars max) and its parser.
function Requests.MailSubject(r)
  if r.spell == 0 and r.item and r.item > 0 then
    return (("[CC:0:%d:%s:%d] %s"):format(r.qty, r.id, r.item, Requests.Label(r))):sub(1, 64)
  end
  return (("[CC:%d:%d:%s] %s"):format(r.spell, r.qty, r.id, ns.SpellName(r.spell))):sub(1, 64)
end
function Requests.ParseSubject(subject)
  local spell, qty, rid, item = (subject or ""):match("^%[CC:(%d+):(%d+):([%w%-]+):(%d+)%]")
  if spell then return tonumber(spell), tonumber(qty), rid, tonumber(item) end
  spell, qty, rid = (subject or ""):match("^%[CC:(%d+):(%d+):([%w%-]+)%]")
  if not spell then return nil end
  return tonumber(spell), tonumber(qty), rid
end

local function NormRealm(r)
  if ns.NormRealm then return ns.NormRealm(r) end
  return type(r) == "string" and r:gsub("[%s%-']", ""):lower() or ""
end

local function SplitSenderKey(k)
  if type(k) ~= "string" then return nil end
  local b, r = k:match("^([^-]+)-(.*)$")
  b = (b or k):gsub("^%s+", ""):gsub("%s+$", ""):gsub("%s+", " "):lower()
  if b == "" then return nil end
  return b, b:match("^%S+"), b:find(" ", 1, true) ~= nil, NormRealm(r)
end

-- Group member's character key for a mail sender name, and its account id.
local function SenderKey(sender)
  if type(sender) ~= "string" or sender == "" then return nil end
  local chars = ns.AllChars and ns.AllChars() or {}
  local peers = ComradeCraftDB and ComradeCraftDB.peers or {}
  for key, c in pairs(chars) do
    if c.peer and ns.IsSameChar and ns.IsSameChar(sender, key) then return key, c.peer end
  end
  for pid, p in pairs(peers) do
    if type(p) == "table" and p.included then
      if p.name and ns.IsSameChar and ns.IsSameChar(sender, p.name) then return p.name, pid end
      for k in pairs(p.names or {}) do
        if ns.IsSameChar and ns.IsSameChar(sender, k) then return k, pid end
      end
    end
  end
  local _, first, hasSp, sRealm = SplitSenderKey(sender)
  if not first then return nil end
  local function LooseMatch(k)
    local _, kf, kSp, kRealm = SplitSenderKey(k)
    return kf == first and hasSp ~= kSp and (sRealm == "" or kRealm == "" or sRealm == kRealm)
  end
  local matchKey, matchPeer, ambig
  for key, c in pairs(chars) do
    if c.peer and LooseMatch(key) then
      if matchKey then ambig = true break end
      matchKey, matchPeer = key, c.peer
    end
  end
  if ambig then return nil end
  if matchKey then return matchKey, matchPeer end
  for pid, p in pairs(peers) do
    if type(p) == "table" and p.included then
      local function ConsiderPeerKey(k)
        if not LooseMatch(k) then return end
        if not matchKey then
          matchKey, matchPeer = k, pid
        elseif matchPeer ~= pid or (k ~= matchKey and not (ns.IsSameChar and ns.IsSameChar(k, matchKey))) then
          ambig = true
        elseif not matchKey:find("-", 1, true) and k:find("-", 1, true) then
          matchKey = k
        end
      end
      if p.name then ConsiderPeerKey(p.name) end
      if not ambig then
        for k in pairs(p.names or {}) do
          ConsiderPeerKey(k)
          if ambig then break end
        end
      end
      if ambig then break end
    end
  end
  if ambig then return nil end
  return matchKey, matchPeer
end

-- Inbox headers -> new incoming requests for the character reading the mail.
function Requests.ScanInbox()
  if not (Requests.MailOn() and GetInboxNumItems and GetInboxHeaderInfo) then return end
  local db, added = DB(), 0
  for i = 1, GetInboxNumItems() do
    local _, _, sender, subject = GetInboxHeaderInfo(i)
    local spell, qty, rid, item = Requests.ParseSubject(subject)
    local from, peer = SenderKey(sender)
    local p = peer and ComradeCraftDB.peers and ComradeCraftDB.peers[peer]
    local valid = spell and ((spell > 0 and ns.Recipes[spell]) or (spell == 0 and item and item > 0))
    if valid and from and p and p.included and not db[rid] and not Tombs()[rid] then
      local now = Now()
      local req = { id = rid, from = from, to = ns.CharKey(), fromPeer = peer, spell = spell,
        item = spell == 0 and item or ns.Recipes[spell][5],
        qty = math.max(1, math.min(1000, qty)), status = "pending",
        created = now, updated = 0, acked = 0, byMail = true }
      db[rid] = req
      added = added + 1
      local msgFmt = spell == 0 and L["%s asks %s for %dx %s."] or L["%s asks %s to craft %dx %s."]
      ns.Print(msgFmt:format(ns.DisplayName(from),
        ns.DisplayName(ns.CharKey()), qty, Requests.Label(req)) .. " " .. L["(by mail)"])
    end
  end
  if added > 0 then
    ns.Log(("requests: %d from the inbox"):format(added))
    if ns.RefreshWindow then ns.RefreshWindow() end
    if ns.UpdateLDB then ns.UpdateLDB() end
  end
end
ns.On("MAIL_INBOX_UPDATE", function() Requests.ScanInbox() end)

-- Pure: builds a multi-profession craft chain for `qty` of `spell` crafted by `targetKey`.
-- Walks reagents recursively (depth <= 3) and finds any missing intermediate crafted item
-- that another group member knows how to make (e.g. Arcanite Bar -> Enchanted Thorium -> Armor).
-- Returns ordered list of steps (sub-crafts first, final craft last):
--   { { to, spell, qty, item, isFinal } }.
function Requests.BuildChain(targetKey, spell, qty)
  local r = ns.Recipes and ns.Recipes[spell]
  if not (r and targetKey) then return {} end
  qty = math.max(1, math.floor(tonumber(qty) or 1))
  local chars = ns.AllChars and ns.AllChars() or {}
  -- Total stock across the whole group (bags + bank + mail) so we only chain what is actually missing.
  local stock = {}
  for _, c in pairs(chars) do
    for _, src in ipairs({ c.bags or {}, c.bank or {}, c.mail or {} }) do
      for id, n in pairs(src) do stock[id] = (stock[id] or 0) + n end
    end
  end
  -- Index who in the group can craft each product item (prefer ready cooldown, then targetKey, own, fav, peers).
  local now = Now()
  local producerOf = {}
  for ckey, c in pairs(chars) do
    local basePrio = ckey == targetKey and 0 or (not c.peer and 1 or (ns.IsFavorite and ns.IsFavorite(ckey) and 2 or 3))
    for _, set in pairs(c.known or {}) do
      for sp in pairs(set) do
        local sr = ns.Recipes[sp]
        local outItem = sr and sr[5]
        if outItem and outItem > 0 then
          local readyAt = c.cooldowns and c.cooldowns[sp] or 0
          local onCD = readyAt > now and 1 or 0
          local prev = producerOf[outItem]
          local better = not prev
            or (onCD < prev.onCD)
            or (onCD == prev.onCD and onCD == 1 and readyAt < prev.readyAt)
            or (onCD == prev.onCD and basePrio < prev.prio)
          if better then
            producerOf[outItem] = { key = ckey, spell = sp, yield = math.max(1, sr[6] or 1),
              prio = basePrio, onCD = onCD, readyAt = readyAt }
          end
        end
      end
    end
  end
  local steps, visited = {}, {}
  local function Walk(sp, cnt, ownerKey, depth)
    if depth >= 3 or visited[sp] then return end
    visited[sp] = true
    local rec = ns.Recipes[sp]
    local reag = rec and rec[7] or {}
    for i = 1, #reag, 2 do
      local item, need = reag[i], reag[i + 1] * cnt
      local have = stock[item] or 0
      if have >= need then
        stock[item] = have - need
      else
        local miss = need - have
        stock[item] = 0
        local prod = producerOf[item]
        if prod and prod.spell ~= sp and prod.key ~= ownerKey and not (ns.IsBoP and ns.IsBoP(item)) then
          local subQty = math.ceil(miss / prod.yield)
          Walk(prod.spell, subQty, prod.key, depth + 1)
          steps[#steps + 1] = { to = prod.key, deliverTo = ownerKey, spell = prod.spell,
            qty = subQty, item = item, isFinal = false }
        end
      end
    end
    visited[sp] = nil
  end
  Walk(spell, qty, targetKey, 0)
  steps[#steps + 1] = { to = targetKey, deliverTo = nil, spell = spell, qty = qty, item = r[5] or 0, isFinal = true }
  return steps
end

-- Dispatches every peer step of a multi-profession craft chain (linking chainId, blockedBy, deliverTo)
-- and pins own sub-crafts to Wishlist.
function Requests.SendChain(steps, note)
  if type(steps) ~= "table" or #steps == 0 then return 0 end
  local final = steps[#steps]
  local finalName = (final.item and final.item > 0 and ns.ItemName and ns.ItemName(final.item)) or ns.SpellName(final.spell)
  local chainId = ("ch-%s-%d-%d"):format(ComradeCraftDB.accountId or "x", Now(), math.random(100, 999))
  local sent, prevReqId = 0, nil
  local chars = ns.AllChars and ns.AllChars() or {}
  for idx, st in ipairs(steps) do
    local tag = ("[Chain %d/%d -> %s]"):format(idx, #steps, finalName)
    local fullNote = CleanNote((type(note) == "string" and note ~= "") and (tag .. " " .. note) or tag)
    local c = chars[st.to]
    if c and c.peer then
      local req = Requests.Create(st.to, st.spell, st.qty, fullNote, {
        deliverTo = st.deliverTo,
        chainId = chainId,
        chainStep = idx,
        chainTotal = #steps,
        blockedBy = prevReqId,
      })
      if req then
        prevReqId = req.id
        sent = sent + 1
      end
    elseif ns.Wishlist and ns.Wishlist.Add then
      local destKey = st.deliverTo or final.to
      local destShort = ns.DisplayName and ns.DisplayName(destKey) or (destKey:match("^[^-]+") or destKey)
      ns.Wishlist.Add(st.spell, st.qty, destShort, fullNote, true, st.to)
      sent = sent + 1
    end
  end
  if sent > 0 then
    ns.Print(L["Craft chain planned (%d steps for %s)."]:format(sent, finalName))
  end
  return sent
end

-- Request dialog: quantity + note, from a recipe of a group member's character ------------

local dialog
local function CreateDialog()
  dialog = CreateFrame("Frame", "ComradeCraftRequestDialog", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  dialog:SetSize(360, 150)
  dialog:SetPoint("CENTER", 0, 100)
  dialog:SetFrameStrata("DIALOG")
  dialog:SetToplevel(true)
  dialog:EnableMouse(true)
  local solid = dialog:CreateTexture(nil, "BACKGROUND", nil, -8)
  solid:SetPoint("TOPLEFT", 4, -4)
  solid:SetPoint("BOTTOMRIGHT", -4, 4)
  solid:SetColorTexture(0.06, 0.05, 0.04, 0.97)
  if dialog.SetBackdrop then
    dialog:SetBackdrop({ edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 16,
      insets = { left = 4, right = 4, top = 4, bottom = 4 } })
    dialog:SetBackdropBorderColor(1, 0.82, 0, 1)
  end
  dialog.title = dialog:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  dialog.title:SetPoint("TOPLEFT", 14, -14)
  dialog.title:SetWidth(332)
  dialog.title:SetJustifyH("LEFT")
  local function Labeled(y, text, w)
    local fs = dialog:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("TOPLEFT", 14, y)
    fs:SetText(text)
    local eb = CreateFrame("EditBox", nil, dialog, "InputBoxTemplate")
    eb:SetSize(w, 20)
    eb:SetPoint("TOPLEFT", 110, y + 4)
    eb:SetAutoFocus(false)
    eb:SetScript("OnEscapePressed", function() dialog:Hide() end)
    return eb
  end
  dialog.qty = Labeled(-46, L["Quantity"], 50)
  dialog.qty:SetNumeric(true)
  dialog.note = Labeled(-74, L["Note (optional)"], 230)
  dialog.note:SetMaxLetters(120)
  dialog.send = CreateFrame("Button", nil, dialog, "UIPanelButtonTemplate")
  dialog.send:SetSize(110, 22)
  dialog.send:SetPoint("BOTTOMRIGHT", -12, 12)
  dialog.send:SetText(L["Send request"])
  dialog.send:SetScript("OnClick", function()
    local qty = tonumber(dialog.qty:GetText()) or 1
    local note = dialog.note:GetText() or ""
    if type(dialog.itemID) == "number" and dialog.itemID > 0 then
      Requests.CreateItem(dialog.to, dialog.itemID, qty, note)
    else
      Requests.Create(dialog.to, dialog.spell, qty, note)
    end
    dialog:Hide()
  end)
  dialog.cancel = CreateFrame("Button", nil, dialog, "UIPanelButtonTemplate")
  dialog.cancel:SetSize(84, 22)
  dialog.cancel:SetPoint("RIGHT", dialog.send, "LEFT", -6, 0)
  dialog.cancel:SetText(CANCEL or "Cancel")
  dialog.cancel:SetScript("OnClick", function() dialog:Hide() end)
  dialog.chain = CreateFrame("Button", nil, dialog, "UIPanelButtonTemplate")
  dialog.chain:SetSize(134, 22)
  dialog.chain:SetPoint("BOTTOMLEFT", 12, 12)
  dialog.chain:SetScript("OnClick", function()
    local qty = tonumber(dialog.qty:GetText()) or 1
    local note = dialog.note:GetText() or ""
    local steps = Requests.BuildChain(dialog.to, dialog.spell, qty)
    if #steps > 1 then Requests.SendChain(steps, note) end
    dialog:Hide()
  end)
  dialog.chain:SetScript("OnEnter", function(self)
    if not (dialog.to and dialog.spell and dialog.spell > 0) then return end
    local qty = tonumber(dialog.qty:GetText()) or 1
    local steps = Requests.BuildChain(dialog.to, dialog.spell, qty)
    if #steps <= 1 then return end
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:AddLine(L["Multi-profession craft chain"], 1, 0.82, 0)
    for i, st in ipairs(steps) do
      GameTooltip:AddDoubleLine(("%d. %dx %s"):format(i, st.qty, ns.SpellName(st.spell)),
        ns.DisplayName(st.to), 1, 1, 1, 0.5, 0.8, 1)
    end
    GameTooltip:Show()
  end)
  dialog.chain:SetScript("OnLeave", function() GameTooltip:Hide() end)
  dialog.chain:Hide()
  if UISpecialFrames then tinsert(UISpecialFrames, "ComradeCraftRequestDialog") end
end

function Requests.ShowDialog(to, spell, defaultNote)
  if not dialog then CreateDialog() end
  dialog.to, dialog.spell, dialog.itemID = to, spell, nil
  dialog.title:SetText(L["Ask %s to craft %s"]:format(ns.DisplayName(to), ns.SpellName(spell)))
  dialog.qty:SetText("1")
  dialog.note:SetText(defaultNote or "")
  local chain = Requests.BuildChain(to, spell, 1)
  if #chain > 1 then
    dialog.chain:SetText(L["Plan chain (%d)"]:format(#chain))
    dialog.chain:Show()
  else
    dialog.chain:Hide()
  end
  dialog:Show()
  dialog.qty:SetFocus()
end

function Requests.ShowItemDialog(to, itemID, defaultQty)
  if not dialog then CreateDialog() end
  dialog.to, dialog.spell, dialog.itemID = to, 0, itemID
  local name = ns.ItemName and ns.ItemName(itemID) or ("item:" .. tostring(itemID))
  dialog.title:SetText(L["Ask %s for %s"]:format(ns.DisplayName(to), name))
  dialog.qty:SetText(tostring(math.max(1, math.floor(defaultQty or 1))))
  dialog.note:SetText("")
  dialog.chain:Hide()
  dialog:Show()
  dialog.qty:SetFocus()
end
