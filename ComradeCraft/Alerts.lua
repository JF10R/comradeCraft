-- Alerts: short notices (chat line + a toast) for things worth acting on. Each kind can be
-- turned off in Manage group > Options; "a group member can craft your upgrade" is opt-in.
--   mats      your bags now hold everything for the next craft of a profession step
--   cooldown  a profession cooldown (Mooncloth, transmutes...) is ready on one of your characters
--   cooldownSoon  the same, 30 min before it is ready (needs "cooldown" on)
--   requests  a craft request arrived or changed (printed by Requests.lua)
--   upgrade   a group member's character can craft an upgrade for you (opt-in)
--   keep      at a merchant or the AH: bag items the group needs; buy back one just sold
local _, ns = ...
local L = ns.L

local Alerts = {}
ns.Alerts = Alerts

local DEFAULTS = { mats = true, cooldown = true, cooldownSoon = true, requests = true, upgrade = false, keep = true, zone = true }
local LONG_CD = 600 -- seconds: shorter cooldowns (the global one) are not profession cooldowns
local TOAST_TIME = 12

local function Now() return (GetServerTime and GetServerTime()) or time() end
local function State()
  ComradeCraftDB.alerts = ComradeCraftDB.alerts or {}
  local a = ComradeCraftDB.alerts
  a.upgradeSeen = a.upgradeSeen or {}
  a.cdAlerted = a.cdAlerted or {}
  a.cdSoonAlerted = a.cdSoonAlerted or {}
  return a
end
local loginCdNotified = {} -- [charKey .. "|" .. spell] notified this session on login
local CD_JITTER_TOL = 600 -- seconds: timestamps within 10m belong to the same cooldown cycle
local CD_WRITE_TOL  = 180 -- seconds: ignore minor clock drift when refreshing stored cooldowns
local function SameCycle(prev, cur)
  return type(prev) == "number" and type(cur) == "number" and math.abs(prev - cur) <= CD_JITTER_TOL
end
local function StoreCooldown(tbl, spell, newReady)
  local prev = tbl[spell]
  if type(prev) ~= "number" or math.abs(newReady - prev) > CD_WRITE_TOL then
    tbl[spell] = newReady
    return true
  end
  return false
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
  toast.dedupKey = t.dedupKey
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

-- Chat line + toast { title, text, icon, item, buttons = { { label, fn } }, sticky, dedupKey }.
function Alerts.Notify(t)
  if t.dedupKey then
    if toast and toast:IsShown() and toast.dedupKey == t.dedupKey then return end
    for i = 1, #queue do
      if queue[i].dedupKey == t.dedupKey then return end
    end
  end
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
      local now = nxt and nxt.ready >= nxt.n and not nxt.missingStation and nxt.spell or nil
      if now and ns.MissingStationItem and ns.MissingStationItem(c, now) then now = nil end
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
    if type(cd) ~= "table" then return nil end
    start, duration = cd.startTime, cd.duration
  elseif GetSpellCooldown then
    start, duration = GetSpellCooldown(spell)
  else
    return nil
  end
  if start == nil or duration == nil then return nil end
  if Secret(start) or Secret(duration) then return nil end
  return start, duration
end

local function ItemCooldown(itemID)
  local start, duration
  if C_Container and C_Container.GetItemCooldown then
    start, duration = C_Container.GetItemCooldown(itemID)
  elseif GetItemCooldown then
    start, duration = GetItemCooldown(itemID)
  else
    return nil
  end
  if start == nil or duration == nil then return nil end
  if Secret(start) or Secret(duration) then return nil end
  return start, duration
end

local function CooldownDisplayInfo(spell)
  local itemID = ns.ITEM_COOLDOWN_BY_SPELL and ns.ITEM_COOLDOWN_BY_SPELL[spell]
  if itemID then
    local info = ns.ITEM_COOLDOWNS and ns.ITEM_COOLDOWNS[itemID]
    local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local nm, _, _, _, _, _, _, _, _, ic = nil, nil, nil, nil, nil, nil, nil, nil, nil, nil
    if get then nm, _, _, _, _, _, _, _, _, ic = get(itemID) end
    if not nm or nm:find("^Item%d+$") then nm = (info and info.label) or nm or ("item:" .. tostring(itemID)) end
    ic = ic or (GetItemIcon and GetItemIcon(itemID)) or nil
    return nm, ic, itemID
  end
  return ns.SpellName(spell), (C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(spell)) or nil, nil
end

-- Records, for this character, when each known recipe with a long cooldown is ready again
-- (server time), so alts' cooldowns can be announced from any character.
-- Transmutes share one cooldown category with different lengths (10 min to 47 h): every member
-- reports the cast one's lock, which is right for readyAt but not for the per-spell length.
local castAt = {} -- [spell] = GetTime() of the player's own successful cast
local function MirrorCooldownsToDB(c)
  local meKey = ns.CharKey and ns.CharKey()
  if not (meKey and ComradeCraftDB and type(c) == "table" and type(c.cooldowns) == "table") then return end
  ComradeCraftDB.cooldowns = ComradeCraftDB.cooldowns or {}
  if next(c.cooldowns) then
    local copy = {}
    for spell, readyAt in pairs(c.cooldowns) do copy[spell] = readyAt end
    ComradeCraftDB.cooldowns[meKey] = copy
  else
    ComradeCraftDB.cooldowns[meKey] = nil
  end
  -- Keep ComradeCraft Core DB in sync when present so both engines share authoritative cooldowns.
  local coreChars = ComradeCraftDB and ComradeCraftDB.chars
  local coreChar = coreChars and coreChars[meKey]
  if type(coreChar) == "table" then
    coreChar.cooldowns = coreChar.cooldowns or {}
    for spell, readyAt in pairs(c.cooldowns) do coreChar.cooldowns[spell] = readyAt end
  end
end

ns.On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spell)
  if unit ~= "player" or not spell then return end
  if GetTime then castAt[spell] = GetTime() end
  local cdLen = ns.RecipeCooldowns and tonumber(ns.RecipeCooldowns[spell]) or 0
  if cdLen > LONG_CD and ComradeCraftDB and ComradeCraftDB.chars then
    local c = ns.CharData()
    c.cooldowns = c.cooldowns or {}
    local targetReady = math.floor(Now() + cdLen)
    if (tonumber(c.cooldowns[spell]) or 0) < targetReady - 60 then
      c.cooldowns[spell] = targetReady
      MirrorCooldownsToDB(c)
    end
  end
end)

local UINT32_ROLLOVER = 4294967.296 -- 2^32 ms in seconds (WoW GetTime() wrap after PC reboot)
local function RemainingCooldown(start, duration, nowG)
  if not start or not duration or duration <= 0 then return 0 end
  local rem = start + duration - nowG
  -- WoW stores cooldown startTime in uint32 ms; when a multi-day CD started before
  -- the last OS boot, start wraps near 2^32/1000 (~49.71d) so start > nowG.
  if start > nowG and rem > duration + 60 then
    rem = rem - UINT32_ROLLOVER
  end
  if rem < 0 then rem = 0 end
  if rem > duration + 60 then rem = duration end
  return rem
end

function Alerts.ScanCooldowns()
  if not (ComradeCraftDB and ComradeCraftDB.chars) then return end
  if InCombatLockdown and InCombatLockdown() then return end -- rescanned on PLAYER_REGEN_ENABLED
  local c = ns.CharData()
  c.cooldowns = c.cooldowns or {}
  local long, shared = {}, {}
  local nowS, nowG = Now(), GetTime and GetTime() or 0 -- snapshot once so shared locks never split across a second boundary
  -- Self-heal any previously stored uint32 rollover timestamps (+49.71d).
  for sp, readyAt in pairs(c.cooldowns) do
    if type(readyAt) == "number" and (readyAt - nowS) > 2000000 then
      local fixed = readyAt
      while (fixed - nowS) > 2000000 do fixed = fixed - 4294967 end
      c.cooldowns[sp] = fixed
    end
  end
  for _, set in pairs(c.known or {}) do
    for spell in pairs(set) do
      local start, duration = Cooldown(spell)
      if not duration then
        -- unknown now (secret value or unloaded spell cache): keep what we had
      elseif duration > LONG_CD then
        StoreCooldown(c.cooldowns, spell, math.floor(nowS + RemainingCooldown(start, duration, nowG)))
        local k = start .. ":" .. duration
        long[spell], shared[k] = { start, duration, k }, (shared[k] or 0) + 1
      end
      -- Never clobber a valid future cooldown when GetSpellCooldown transiently returns 0,0
      -- (e.g. during boat/continent transitions or unloaded tradeskill spell cache); real
      -- cooldowns expire naturally at nowS >= readyAt, and TRADE_SKILL_SHOW is authoritative.
    end
  end
  -- Scan item-use profession cooldowns (e.g. Salt Shaker #15846 -> spell 19566, 71h).
  for itemID, info in pairs(ns.ITEM_COOLDOWNS or {}) do
    local held = (c.bags and (c.bags[itemID] or 0) > 0) or (c.bank and (c.bank[itemID] or 0) > 0)
      or (GetItemCount and (tonumber(GetItemCount(itemID, true)) or 0) > 0)
    if held then
      local start, duration = ItemCooldown(itemID)
      local sp = info.spell
      if not duration then
        -- secret value in combat or uncached item: keep existing timestamp
      elseif duration > LONG_CD then
        StoreCooldown(c.cooldowns, sp, math.floor(nowS + RemainingCooldown(start, duration, nowG)))
        local k = "item:" .. itemID .. ":" .. start .. ":" .. duration
        long[sp], shared[k] = { start, duration, k }, 1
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
  -- Mirror into unified cross-alt ComradeCraftDB.cooldowns[charKey][spell] = readyAt.
  MirrorCooldownsToDB(c)
end

-- Authoritative TradeSkill cooldown reader (called on TRADE_SKILL_SHOW / TRADE_SKILL_UPDATE).
-- Unlike GetSpellCooldown, GetTradeSkillCooldown(i) reflects true server cooldown state for open
-- profession recipes (including Mooncloth #18560) and safely restores/clears stale timestamps.
function Alerts.ScanTradeSkillCooldowns()
  if not (ComradeCraftDB and ComradeCraftDB.chars) then return end
  if InCombatLockdown and InCombatLockdown() then return end
  if type(GetNumTradeSkills) ~= "function" or type(GetTradeSkillInfo) ~= "function" or type(GetTradeSkillCooldown) ~= "function" then
    return
  end
  if C_TradeSkillUI and ((C_TradeSkillUI.IsTradeSkillLinked and C_TradeSkillUI.IsTradeSkillLinked())
      or (C_TradeSkillUI.IsTradeSkillGuild and C_TradeSkillUI.IsTradeSkillGuild())) then
    return
  end
  local n = tonumber(GetNumTradeSkills()) or 0
  if n <= 0 then return end
  local c = ns.CharData()
  c.cooldowns = c.cooldowns or {}
  local nowS, changed = Now(), false
  for i = 1, n do
    local sName, sType = GetTradeSkillInfo(i)
    if sType and sType ~= "header" and sName then
      local link = type(GetTradeSkillRecipeLink) == "function" and GetTradeSkillRecipeLink(i) or nil
      local spell = type(link) == "string" and tonumber(link:match("enchant:(%d+)") or link:match("spell:(%d+)")) or nil
      if not spell and ns.RecipeByName then spell = ns.RecipeByName[sName] end
      if spell then
        local cd = tonumber(GetTradeSkillCooldown(i))
        if cd and cd > LONG_CD then
          if StoreCooldown(c.cooldowns, spell, math.floor(nowS + cd + 0.5)) then
            changed = true
          end
        elseif (not cd or cd <= 0) and c.cooldowns[spell] and c.cooldowns[spell] > nowS + 60 then
          -- Authoritative confirmation from the open TradeSkill window that this recipe has no cooldown.
          c.cooldowns[spell] = nowS
          changed = true
        end
      end
    end
  end
  if changed then MirrorCooldownsToDB(c) end
end

local CD_SOON_WINDOW = 1800 -- 30 min pre-ready heads-up for tracked profession cooldowns

local function CooldownCouponSuffix(spell)
  if not (ns.Solver and ns.Solver.EvaluateCooldownSpell) then return "" end
  local val = ns.Solver.EvaluateCooldownSpell(spell)
  if not (val and val.netPerCast and val.netPerCast > 0 and val.couponPerDay and val.couponPerDay > 0) then return "" end
  return (" (+%s, ~%s/d)"):format(
    ns.Money(math.floor(val.netPerCast + 0.5)),
    ns.Money(math.floor(val.couponPerDay + 0.5)))
end

-- Announces each cooldown that became ready (once per ready time) OR is within 30 min of ready.
-- When isLogin == true (fired on PLAYER_LOGIN), guarantees a once-per-login reminder for any
-- currently ready tracked profession cooldown across all alts.
function Alerts.CheckCooldowns(isLogin)
  if not (ComradeCraftDB and ComradeCraftDB.chars and Alerts.On("cooldown")) then return end
  local st = State()
  local seeding = not st.cdSeeded -- first run after the upgrade: past cooldowns are old news
  st.cdSeeded = true
  local soonOn = Alerts.On("cooldownSoon")
  local nowS = Now()
  -- Merge ComradeCraftDB.chars[key].cooldowns (authoritative when present) and ComradeCraftDB.cooldowns.
  local function NormSpell(id)
    local icd = ns.ITEM_COOLDOWNS and ns.ITEM_COOLDOWNS[id]
    return icd and icd.spell or id
  end
  local byChar, hasCharCD = {}, {}
  for key, c in pairs(ComradeCraftDB.chars) do
    if type(c) == "table" and type(c.cooldowns) == "table" then
      hasCharCD[key] = true
      byChar[key] = {}
      for spell, readyAt in pairs(c.cooldowns) do
        if type(spell) == "number" and type(readyAt) == "number" then byChar[key][NormSpell(spell)] = readyAt end
      end
    end
  end
  for k, v in pairs(type(ComradeCraftDB.cooldowns) == "table" and ComradeCraftDB.cooldowns or {}) do
    if type(v) == "table" then
      if type(v.readyAt) == "number" and (type(v.spell) == "number" or type(v.item) == "number") then
        local ck = v.char or tostring(k)
        if not hasCharCD[ck] then
          byChar[ck] = byChar[ck] or {}
          byChar[ck][NormSpell(v.spell or v.item)] = v.readyAt
        end
      elseif not hasCharCD[k] then
        byChar[k] = byChar[k] or {}
        for spell, readyAt in pairs(v) do
          if type(spell) == "number" and type(readyAt) == "number" then
            byChar[k][NormSpell(spell)] = readyAt
          end
        end
      end
    end
  end
  for key, cdMap in pairs(byChar) do
    local readyGroups, soonGroups = {}, {}
    for spell, readyAt in pairs(cdMap) do
      local id = key .. "|" .. spell
      if readyAt <= nowS then
        local fresh = not SameCycle(st.cdAlerted[id], readyAt)
        if fresh then st.cdAlerted[id] = readyAt end
        local shouldFire = (not seeding and fresh) or (isLogin and not loginCdNotified[id])
        if shouldFire then
          loginCdNotified[id] = true
          if not readyGroups[readyAt] or spell < readyGroups[readyAt].spell then
            readyGroups[readyAt] = { spell = spell, id = id }
          end
        end
      else
        local rem = readyAt - nowS
        local trackedCD = ns.IsCooldownRecipe and ns.IsCooldownRecipe(spell)
        if soonOn and trackedCD and rem <= CD_SOON_WINDOW then
          local freshSoon = not SameCycle(st.cdSoonAlerted[id], readyAt)
          if freshSoon then st.cdSoonAlerted[id] = readyAt end
          local shouldSoon = (not seeding and freshSoon)
          if shouldSoon then
            loginCdNotified[id .. ":soon"] = true
            if not soonGroups[readyAt] or spell < soonGroups[readyAt].spell then
              soonGroups[readyAt] = { spell = spell, id = id }
            end
          end
        end
      end
    end
    for readyAt, entry in pairs(readyGroups) do
      local spell, id = entry.spell, entry.id
      local dispName, dispIcon, dispItem = CooldownDisplayInfo(spell)
      Alerts.Notify({
        title = L["Cooldown ready: %s"]:format(dispName),
        text = L["on %s"]:format(ns.DisplayName(key)) .. CooldownCouponSuffix(spell),
        icon = dispIcon, item = dispItem,
        dedupKey = id .. ":ready",
        onDismiss = function()
          st.cdAlerted[id] = readyAt
          loginCdNotified[id] = true
        end,
      })
    end
    for readyAt, entry in pairs(soonGroups) do
      local spell, id = entry.spell, entry.id
      local dispName, dispIcon, dispItem = CooldownDisplayInfo(spell)
      local mins = math.max(1, math.ceil((readyAt - nowS) / 60))
      Alerts.Notify({
        title = L["Cooldown ready soon: %s"]:format(dispName),
        text = L["on %s (%d min)"]:format(ns.DisplayName(key), mins) .. CooldownCouponSuffix(spell),
        icon = dispIcon, item = dispItem,
        dedupKey = id .. ":soon",
        onDismiss = function()
          st.cdSoonAlerted[id] = readyAt
          loginCdNotified[id .. ":soon"] = true
        end,
      })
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
local function ScheduleCooldownScan()
  if cdPending or not C_Timer then return end
  cdPending = true
  C_Timer.After(2, function() cdPending = false Alerts.ScanCooldowns() end)
end
ns.On("SPELL_UPDATE_COOLDOWN", ScheduleCooldownScan)
ns.On("BAG_UPDATE_COOLDOWN", ScheduleCooldownScan)
ns.On("PLAYER_REGEN_ENABLED", ScheduleCooldownScan)
ns.On("TRADE_SKILL_SHOW", function() Alerts.ScanTradeSkillCooldowns() end)
ns.On("TRADE_SKILL_UPDATE", function() Alerts.ScanTradeSkillCooldowns() end)
ns.On("PLAYER_LOGIN", function()
  if not C_Timer then return end
  C_Timer.After(6, function()
    Alerts.ScanCooldowns()
    Alerts.CheckCooldowns(true)
  end)
  C_Timer.After(20, function()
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
local buybackTimer = nil
ns.On("MERCHANT_UPDATE", function()
  if C_Timer and C_Timer.NewTimer then
    if buybackTimer and buybackTimer.Cancel then buybackTimer:Cancel() end
    buybackTimer = C_Timer.NewTimer(0.25, function()
      buybackTimer = nil
      Alerts.CheckBuyback()
    end)
  else
    Alerts.CheckBuyback()
  end
end)
ns.On("AUCTION_HOUSE_SHOW", function() Alerts.CheckKeep() end)
