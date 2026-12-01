-- Alerts: short notices (chat line + a toast) for things worth acting on. Each kind can be
-- turned off in Manage group > Options; "a group member can craft your upgrade" is opt-in.
--   mats      your bags now hold everything for the next craft of a profession step
--   cooldown  a profession cooldown (Mooncloth, transmutes...) is ready on one of your characters
--   requests  a craft request arrived or changed (printed by Requests.lua)
--   upgrade   a group member's character can craft an upgrade for you (opt-in)
--   keep      at a merchant or the AH: bag items the group needs; buy back one just sold
local _, ns = ...
local L = ns.L

local Alerts = {}
ns.Alerts = Alerts

local DEFAULTS = { mats = true, cooldown = true, requests = true, upgrade = false, keep = true, zone = true }
local LONG_CD = 600 -- seconds: shorter cooldowns (the global one) are not profession cooldowns
local TOAST_TIME = 12

local function Now() return (GetServerTime and GetServerTime()) or time() end
local function State()
  ComradeCraftDB.alerts = ComradeCraftDB.alerts or {}
  local a = ComradeCraftDB.alerts
  a.upgradeSeen = a.upgradeSeen or {}
  a.cdAlerted = a.cdAlerted or {}
  return a
end

function Alerts.On(kind)
  local s = ComradeCraftDB and ComradeCraftDB.settings and ComradeCraftDB.settings.alerts
  local v = s and s[kind]
  if v == nil then return DEFAULTS[kind] end
  return v
end
function Alerts.Set(kind, on)
  ComradeCraftDB.settings = ComradeCraftDB.settings or {}
  ComradeCraftDB.settings.alerts = ComradeCraftDB.settings.alerts or {}
  ComradeCraftDB.settings.alerts[kind] = on
end

-- Toast ------------------------------------------------------------------------------------

local toast, queue = nil, {}
local ShowNext

local function CreateToast()
  toast = CreateFrame("Button", "ComradeCraftToast", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
  toast:SetSize(340, 76)
  toast:SetPoint("TOP", 0, -140)
  toast:SetFrameStrata("DIALOG")
  local solid = toast:CreateTexture(nil, "BACKGROUND", nil, -8)
  solid:SetPoint("TOPLEFT", 4, -4)
  solid:SetPoint("BOTTOMRIGHT", -4, 4)
  solid:SetColorTexture(0.06, 0.05, 0.04, 0.95)
  if toast.SetBackdrop then
    toast:SetBackdrop({ edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 16,
      insets = { left = 4, right = 4, top = 4, bottom = 4 } })
    toast:SetBackdropBorderColor(1, 0.82, 0, 1)
  end
  toast.icon = toast:CreateTexture(nil, "ARTWORK")
  toast.icon:SetSize(36, 36)
  toast.icon:SetPoint("TOPLEFT", 10, -10)
  toast.title = toast:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  toast.title:SetPoint("TOPLEFT", 54, -10)
  toast.title:SetWidth(260)
  toast.title:SetJustifyH("LEFT")
  toast.text = toast:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  toast.text:SetPoint("TOPLEFT", toast.title, "BOTTOMLEFT", 0, -3)
  toast.text:SetWidth(270)
  toast.text:SetJustifyH("LEFT")
  toast.close = CreateFrame("Button", nil, toast, "UIPanelCloseButton")
  toast.close:SetSize(22, 22)
  toast.close:SetPoint("TOPRIGHT", -2, -2)
  toast.close:SetScript("OnClick", function()
    if toast.onDismiss then pcall(toast.onDismiss) end
    toast:Hide()
    ShowNext()
  end)
  toast.buttons = {}
  for i = 1, 2 do
    local b = CreateFrame("Button", nil, toast, "UIPanelButtonTemplate")
    b:SetSize(120, 20)
    b:SetScript("OnClick", function(self)
      if self.fn then self.fn() end
      toast:Hide()
      ShowNext()
    end)
    toast.buttons[i] = b
  end
  toast.buttons[1]:SetPoint("BOTTOMRIGHT", -10, 10)
  toast.buttons[2]:SetPoint("RIGHT", toast.buttons[1], "LEFT", -6, 0)
  toast:SetScript("OnEnter", function(self)
    if self.item then
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:SetItemByID(self.item)
      GameTooltip:Show()
    end
  end)
  toast:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

function ShowNext()
  local t = table.remove(queue, 1)
  if not t then return end
  if not toast then CreateToast() end
  toast.icon:SetTexture(t.icon or 134400)
  toast.title:SetText(t.title)
  toast.text:SetText(t.text or "")
  toast.item = t.item
  toast.onDismiss = t.onDismiss
  for i, b in ipairs(toast.buttons) do
    local spec = t.buttons and t.buttons[i]
    b.fn = spec and spec[2]
    b:SetText(spec and spec[1] or "")
    b:SetShown(spec ~= nil)
  end
  local h = 30 + (toast.title:GetStringHeight() or 12) + (toast.text:GetStringHeight() or 12) + (t.buttons and 26 or 0)
  toast:SetHeight(math.max(60, h))
  toast:Show()
  local shown = toast
  local token = {}
  toast.token = token
  if C_Timer and not t.sticky then
    C_Timer.After(TOAST_TIME, function()
      if shown.token == token and shown:IsShown() then shown:Hide() ShowNext() end
    end)
  end
end

-- Chat line + toast { title, text, icon, item, buttons = { { label, fn } }, sticky }.
function Alerts.Notify(t)
  ns.Print(t.title .. (t.text and t.text ~= "" and (" - " .. t.text) or ""))
  queue[#queue + 1] = t
  if not (toast and toast:IsShown()) then ShowNext() end
end

-- Mats ready ------------------------------------------------------------------------------

local readyState = {} -- [skillLine] = spell that was ready at the last check (no alert on first look)
local primed = false

function Alerts.CheckMats()
  if not (ComradeCraftDB and ComradeCraftDB.chars and ns.CraftQueue and Alerts.On("mats")) then return end
  local c = ns.CharData()
  for name, p in pairs(c.professions or {}) do
    local line = p.skillLine
    if line and c.needs and c.needs[line] then
      local nxt = ns.NextCraft((ns.CraftQueue(c, p, "step")))
      local now = nxt and nxt.ready >= nxt.n and nxt.spell or nil
      if primed and now and readyState[line] ~= now then
        local convTxt = ns.ConversionHints and ns.FormatConversionHints
          and ns.FormatConversionHints(ns.ConversionHints(now, nxt.n, c.bags or {}))
        local msg = L["Your bags hold everything for %dx %s."]:format(nxt.n, nxt.label or ns.SpellName(now))
        if convTxt then msg = msg .. "\n|cff66ccff" .. convTxt .. "|r" end
        Alerts.Notify({ title = L["%s: mats ready"]:format(name),
          text = msg, icon = p.icon, item = nxt.item ~= 0 and nxt.item or nil })
      end
      readyState[line] = now
    end
  end
  primed = true
end

-- Profession cooldowns --------------------------------------------------------------------

-- nil when unknown: in combat the client returns "secret" numbers that addons cannot compare.
local function Secret(v) return issecretvalue and issecretvalue(v) end
local function Cooldown(spell)
  local start, duration
  if C_Spell and C_Spell.GetSpellCooldown then
    local cd = C_Spell.GetSpellCooldown(spell)
    if type(cd) == "table" then start, duration = cd.startTime, cd.duration end
  elseif GetSpellCooldown then
    start, duration = GetSpellCooldown(spell)
  end
  if Secret(start) or Secret(duration) then return nil end
  return start or 0, duration or 0
end

-- Records, for this character, when each known recipe with a long cooldown is ready again
-- (server time), so alts' cooldowns can be announced from any character.
-- Transmutes share one cooldown category with different lengths (10 min to 47 h): every member
-- reports the cast one's lock, which is right for readyAt but not for the per-spell length.
local castAt = {} -- [spell] = GetTime() of the player's own successful cast
ns.On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spell)
  if unit == "player" and spell and GetTime then castAt[spell] = GetTime() end
end)

function Alerts.ScanCooldowns()
  if not (ComradeCraftDB and ComradeCraftDB.chars) then return end
  if InCombatLockdown and InCombatLockdown() then return end -- rescanned on PLAYER_REGEN_ENABLED
  local c = ns.CharData()
  c.cooldowns = c.cooldowns or {}
  local long, shared = {}, {}
  local nowS, nowG = Now(), GetTime and GetTime() or 0 -- snapshot once so shared locks never split across a second boundary
  for _, set in pairs(c.known or {}) do
    for spell in pairs(set) do
      local start, duration = Cooldown(spell)
      if not duration then
        -- unknown now (secret value): keep what we had
      elseif duration > LONG_CD then
        c.cooldowns[spell] = math.floor(nowS + (start + duration - nowG))
        local k = start .. ":" .. duration
        long[spell], shared[k] = { start, duration, k }, (shared[k] or 0) + 1
      elseif duration == 0 and c.cooldowns[spell] and c.cooldowns[spell] > nowS + 60 then
        c.cooldowns[spell] = nowS -- reset early (a game change): ready
      end
    end
  end
  -- Full length per spell (Goldmaking: crafts per day): only when the lock is its own.
  local len = ComradeCraftDB.cooldownLength or {}
  ComradeCraftDB.cooldownLength = len
  for spell, x in pairs(long) do
    local own = shared[x[3]] == 1 or (castAt[spell] and math.abs(castAt[spell] - x[1]) < 5)
    if own and x[2] > (len[spell] or 0) then len[spell] = math.floor(x[2]) end
  end
end

-- Announces each cooldown that became ready (once per ready time).
function Alerts.CheckCooldowns()
  if not (ComradeCraftDB and ComradeCraftDB.chars and Alerts.On("cooldown")) then return end
  local st = State()
  local seeding = not st.cdSeeded -- first run after the upgrade: past cooldowns are old news
  st.cdSeeded = true
  for key, c in pairs(ComradeCraftDB.chars) do
    local groups = {} -- [readyAt] = lowest spell: spells sharing one lock (transmutes) toast once
    for spell, readyAt in pairs(c.cooldowns or {}) do
      local id = key .. "|" .. spell
      if readyAt <= Now() and st.cdAlerted[id] ~= readyAt then
        st.cdAlerted[id] = readyAt
        if not seeding and (not groups[readyAt] or spell < groups[readyAt]) then groups[readyAt] = spell end
      end
    end
    for _, spell in pairs(groups) do
      Alerts.Notify({ title = L["Cooldown ready: %s"]:format(ns.SpellName(spell)),
        text = L["on %s"]:format(ns.DisplayName(key)),
        icon = C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(spell) or nil })
    end
  end
end

-- Upgrades a group member can craft (opt-in) ----------------------------------------------

-- Short stat summary for players without Pawn: "+5 Intellect, +3 Stamina" (top 3).
local function StatSummary(item)
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  local _, link = get(item)
  local stats = link and ((C_Item and C_Item.GetItemStats and C_Item.GetItemStats(link)) or (GetItemStats and GetItemStats(link)))
  local list = {}
  for k, v in pairs(type(stats) == "table" and stats or {}) do
    local name = _G[k]
    if type(name) == "string" and type(v) == "number" and v > 0 and not k:find("DAMAGE") then
      list[#list + 1] = { name = name, v = v }
    end
  end
  table.sort(list, function(a, b) return a.v > b.v end)
  local out = {}
  for i = 1, math.min(3, #list) do out[i] = ("+%d %s"):format(list[i].v, list[i].name) end
  return table.concat(out, ", ")
end

-- For the current character: recipes of group members (other accounts) whose product is an
-- upgrade, not shown before. Returns { { key, spell, item, gain, how } }.
function Alerts.FindUpgrades()
  local me = ns.CharData()
  local st, out, bestBySpell = State(), {}, {}
  for key, c in pairs(ns.AllChars()) do
    if c.peer then
      for _, set in pairs(c.known or {}) do
        for spell in pairs(set) do
          local r = ns.Recipes[spell]
          local item = r and r[5]
          local seenKey = ns.CharKey() .. "|" .. spell
          if item and item ~= 0 and not st.upgradeSeen[seenKey] and not (ns.IsBoP and ns.IsBoP(item)) then
            local up, gain, how = ns.UpgradeFor(item, me)
            if up and gain then
              local prev = bestBySpell[spell]
              if not prev or gain > prev.gain or (gain == prev.gain and key < prev.key) then
                bestBySpell[spell] = { key = key, spell = spell, item = item, gain = gain, how = how }
              end
            end
          end
        end
      end
    end
  end
  for _, u in pairs(bestBySpell) do out[#out + 1] = u end
  table.sort(out, function(a, b) return a.gain > b.gain or (a.gain == b.gain and a.spell < b.spell) end)
  return out
end

function Alerts.CheckUpgrades()
  if not (ComradeCraftDB and ComradeCraftDB.chars and Alerts.On("upgrade")) then return end
  local st, shown = State(), 0
  for _, u in ipairs(Alerts.FindUpgrades()) do
    if shown >= 3 then break end -- a few at a time; the rest come next check
    local seenKey = ns.CharKey() .. "|" .. u.spell
    if not st.upgradeSeen[seenKey] then
      st.upgradeSeen[seenKey] = true
      shown = shown + 1
      local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
      local name, _, _, _, _, _, _, _, _, icon = get(u.item)
      local detail = u.how == "pawn" and L["+%d with Pawn"]:format(math.floor(u.gain + 0.5))
        or u.how == "stats" and (L["+%d score"]:format(math.floor(u.gain + 0.5)) .. (function()
          local s = StatSummary(u.item)
          return s ~= "" and (" (" .. s .. ")") or ""
        end)())
        or (L["+%d item levels"]:format(math.floor(u.gain + 0.5)) .. (function()
          local s = StatSummary(u.item)
          return s ~= "" and (" (" .. s .. ")") or ""
        end)())
      Alerts.Notify({ title = L["%s can craft an upgrade for you"]:format(ns.DisplayName(u.key)),
        text = (name or ns.SpellName(u.spell)) .. ": " .. detail, icon = icon, item = u.item, sticky = true,
        buttons = { { L["Ask for it"], function() ns.Requests.ShowDialog(u.key, u.spell) end },
          { L["Not interested"], function() end } } })
    end
  end
end

-- Wiring ----------------------------------------------------------------------------------

local cdPending = false
ns.On("SPELL_UPDATE_COOLDOWN", function()
  if cdPending or not C_Timer then return end
  cdPending = true
  C_Timer.After(2, function() cdPending = false Alerts.ScanCooldowns() end)
end)
ns.On("PLAYER_REGEN_ENABLED", function() Alerts.ScanCooldowns() end)
ns.On("PLAYER_LOGIN", function()
  if not C_Timer then return end
  C_Timer.After(20, function()
    Alerts.ScanCooldowns()
    Alerts.CheckCooldowns()
    Alerts.CheckUpgrades()
  end)
  if C_Timer.NewTicker then C_Timer.NewTicker(60, Alerts.CheckCooldowns) end
end)

-- Keep for the group -----------------------------------------------------------------------

local function ItemName(id)
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  return get and get(id) or ("item:" .. id)
end

-- Who needs an item (plus manual bag reservations): { { name, n } }, most first.
function Alerts.Wanted(item)
  local out = {}
  if (ns.IsVendorItem and ns.IsVendorItem(item)) or (ns.IsBoP and ns.IsBoP(item)) then return out end
  local me = ns.CharKey()
  local res = ns.Reserve and ns.Reserve.Get and ns.Reserve.Get(item)
  if res and res.to then
    out[#out + 1] = { name = ns.DisplayName(res.to), n = res.qty or 1 }
  end
  for key, c in pairs(ns.AllChars()) do
    local n = ns.NeedOf(c, item)
    if n > 0 then out[#out + 1] = { name = key == me and L["you"] or ns.DisplayName(key), n = n } end
  end
  table.sort(out, function(a, b) return a.n > b.n end)
  return out
end

local function WantedText(item)
  local w = Alerts.Wanted(item)
  if #w == 0 then return nil end
  local names = {}
  for i = 1, math.min(2, #w) do names[i] = w[i].name end
  return L["%s: %d for %s"]:format(ItemName(item), w[1].n, table.concat(names, ", ")), w[1].n
end

-- On opening a merchant or the AH: bag items the group needs (one notice per visit).
function Alerts.CheckKeep()
  if not (ComradeCraftDB and ComradeCraftDB.chars and Alerts.On("keep")) then return end
  local lines, total = {}, 0
  for item in pairs(ns.CharData().bags or {}) do
    local text = WantedText(item)
    if text then
      total = total + 1
      if #lines < 4 then lines[#lines + 1] = text end
    end
  end
  if total == 0 then return end
  table.sort(lines)
  if total > #lines then lines[#lines + 1] = L["and %d more"]:format(total - #lines) end
  Alerts.Notify({ title = L["Keep for your group"], text = table.concat(lines, "\n") })
end

-- After a sale: an item the group needs in the merchant's buyback list gets a Buy back button.
local buybackCounts = {} -- [link] = count of stacks seen at last check
local function BuybackItems()
  local out = {}
  for i = 1, (GetNumBuybackItems and GetNumBuybackItems() or 0) do
    local link = GetBuybackItemLink and GetBuybackItemLink(i)
    local id = link and tonumber(link:match("item:(%d+)"))
    if id then out[#out + 1] = { index = i, id = id, link = link } end
  end
  return out
end

function Alerts.CheckBuyback(prime)
  if not (ComradeCraftDB and ComradeCraftDB.chars) then return end
  local curCounts, idOfLink = {}, {}
  for _, b in ipairs(BuybackItems()) do
    curCounts[b.link] = (curCounts[b.link] or 0) + 1
    idOfLink[b.link] = b.id
  end
  for link, cnt in pairs(curCounts) do
    if cnt > (buybackCounts[link] or 0) then
      local id = idOfLink[link]
      local text = not prime and Alerts.On("keep") and WantedText(id)
      if text then
        Alerts.Notify({ title = L["You sold %s"]:format(ItemName(id)), text = text, item = id, sticky = true,
          buttons = { { L["Buy back"], function()
            for _, x in ipairs(BuybackItems()) do
              if x.id == id then BuybackItem(x.index) return end
            end
          end } } })
      end
    end
  end
  buybackCounts = curCounts
end

ns.On("MERCHANT_SHOW", function()
  buybackCounts = {}
  Alerts.CheckBuyback(true) -- earlier sales: no notice
  Alerts.CheckKeep()
end)
ns.On("MERCHANT_UPDATE", function() Alerts.CheckBuyback() end)
ns.On("AUCTION_HOUSE_SHOW", function() Alerts.CheckKeep() end)
