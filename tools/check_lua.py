"""Syntax-check the addon with Lua 5.1, then load it against minimal WoW API stubs.

Usage: tools/.venv/Scripts/python tools/check_lua.py   (needs: pip install lupa)
Stubs only cover load-time calls; real API behavior is verified in game.
"""
import json
import os
import re
import sys

import lupa.lua51 as lupa

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ADDON = os.path.join(ROOT, "ComradeCraft")

STUBS = r"""
-- Generic widget mock: Create* returns a widget, Get* returns 0, anything else is a no-op.
local Widget
local methods = {
  SetScript = function(self, name, fn) self.scripts[name] = fn if name == "OnEvent" then self.onEvent = fn end end,
  GetScript = function(self, name) return self.scripts[name] end,
  Show = function(self) self.shown = true if self.scripts.OnShow then self.scripts.OnShow(self) end end,
  Hide = function(self) self.shown = false end,
  IsShown = function(self) return self.shown end,
  SetShown = function(self, v) if v then self:Show() else self:Hide() end end,
  SetText = function(self, t) self.text = t end,
  GetText = function(self) return rawget(self, "text") end,
}
Widget = function()
  return setmetatable({ scripts = {}, shown = true }, { __index = function(_, k)
    if methods[k] then return methods[k] end
    if k:match("^Create") then return function() return Widget() end end
    if k:match("^Get") then return function() return 0 end end
    return function() end
  end })
end
MockWidget = Widget
function CreateFrame(_, name)
  local f = Widget()
  if not _G.__frame then _G.__frame = f end
  if name then _G[name] = f end
  __widgets = (__widgets or 0) + 1
  return f
end
UIParent = Widget()
UISpecialFrames = {}
tinsert = table.insert
RAID_CLASS_COLORS = { MAGE = { colorStr = "ff3fc7eb" } }
LOCALIZED_CLASS_NAMES_MALE = { MAGE = "Mage" }
-- 14th value: bindType 0 (no binding), so synthetic items are known tradeable (ns.IsBoP).
GetItemInfo = function(id) return "Item" .. id, "|Hitem:" .. id .. "|h", nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, 0 end
GetItemIcon = function() return 134400 end
C_Timer = { After = function(_, fn) fn() end }
__errors = {}
geterrorhandler = function() return function(e) __errors[#__errors + 1] = tostring(e) end end
DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) __log[#__log + 1] = m end }
__log = {}
SlashCmdList = {}
UnitName = function() return "Test" end
UnitClass = function() return "Mage", "MAGE" end
GetRealmName = function() return "Realm" end
date = os.date
debugstack = function() return debug.traceback("", 2) end
GetBuildInfo = function() return "1.60.1", "70888", "", 16001 end
time = os.time
GetProfessions = function() return 1 end
GetProfessionInfo = function() return "Tailoring", 0, 86, 150, 0, 0, 197 end
C_Container = {
  GetContainerNumSlots = function() return 2 end,
  GetContainerItemInfo = function(bag, slot) if bag == 0 then return { itemID = 2589, stackCount = 10 } end end,
}
"""


def main():
    toc = open(os.path.join(ADDON, "ComradeCraft.toc"), encoding="utf-8").read()
    files = [l.split("[", 1)[0].strip().replace("\\", "/") for l in toc.splitlines()
             if l.strip() and not l.startswith("#")]

    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    compile_ = lua.eval("function(src, name) local f, err = loadstring(src, name) return f, err end")
    failed = False
    chunks = []
    for name in files:
        src = open(os.path.join(ADDON, name), encoding="utf-8").read()
        fn, err = compile_(src, "@" + name)
        if fn is None:
            print(f"SYNTAX {err}")
            failed = True
        else:
            chunks.append((name, fn))
    if failed:
        return 1

    # Locale completeness: every key the code uses (ns.L["..."], ns.Plural(n, "...", "..."))
    # must have a frFR translation, and frFR must not keep keys the code no longer uses.
    code = "".join(open(os.path.join(ADDON, n), encoding="utf-8").read()
                   for n in files if not n.startswith(("Libs/", "Locales/")) and n != "Locale.lua")
    # ns.L["..."] and a file-local alias L["..."]; Plural keys; plus keys built at runtime.
    used = set(re.findall(r'(?<![\w.])(?:ns\.)?L\["((?:[^"\\]|\\.)*)"\]', code))
    for a, b in re.findall(r'ns\.Plural\([^,]+,\s*"([^"]*)",\s*"([^"]*)"\)', code):
        used.update((a, b))
    used.update(["orange", "yellow", "green", "grey", "trainer", "vendor", "quest", "drop", "container",
                 "Enchant", "Consumable", "Bag", "Weapon", "Armor", "Reagent", "Other", "now", "soon", "later",
                 "pending", "accepted", "crafting", "shipped", "declined", "done", "cancelled",
                 "Journeyman", "Expert", "Artisan", "Master"])
    # A lone backslash before a letter ("Interface\DialogFrame" typed with one) is not a
    # path separator in Lua: the texture silently fails to load. Also catch bare L[...] without local L.
    for n in files:
        if n.startswith("Libs/") or n.startswith("Locales/") or n == "Locale.lua":
            continue
        full_src = open(os.path.join(ADDON, n), encoding="utf-8").read()
        if re.search(r'(?<![\w.])L\[', full_src) and not re.search(r'local\s+L\s*=\s*ns\.L', full_src):
            print(f"GLOBAL_L {n}: uses L[...] without 'local L = ns.L'")
            return 1
        for i, line in enumerate(full_src.splitlines(), 1):
            if re.search(r'(?<!\\)\\(?![\\nrt"\'0-9])[A-Za-z]', line):
                print(f"BACKSLASH {n}:{i}: {line.strip()[:80]}")
                return 1
    # Each language: exactly the used keys, and the same format specifiers in the same order.
    locs = {"frFR": "Locale.lua"}
    for n in files:
        if n.startswith("Locales/"):
            locs[os.path.splitext(os.path.basename(n))[0]] = n
    bad = False
    for code, n in locs.items():
        src = open(os.path.join(ADDON, n), encoding="utf-8").read()
        pairs = re.findall(r'^\s*\["((?:[^"\\]|\\.)*)"\]\s*=\s*"((?:[^"\\]|\\.)*)"', src, re.M | re.S)
        keys = set(re.findall(r'^\s*\["((?:[^"\\]|\\.)*)"\]\s*=', src, re.M))
        for k in sorted(used - keys):
            print(f"LOCALE missing {code}: {k}"); bad = True
        for k in sorted(keys - used):
            print(f"LOCALE unused {code} key: {k}"); bad = True
        spec = re.compile(r'%[-+ #0]*\d*(?:\.\d+)?[dsfx%]')
        for k, v in pairs:
            if spec.findall(k) != spec.findall(v):
                print(f"LOCALE {code} format mismatch: {k!r} -> {v!r}"); bad = True
    if bad:
        return 1

    # Standalone MIT hygiene: zero occurrences of the private companion name anywhere in ComradeCraft/.
    forbidden = ("Comrade" + "Goblin").lower()
    for root_dir, dirs, fnames in os.walk(ADDON):
        dirs[:] = [d for d in dirs if d not in (".git", ".venv", "__pycache__")]
        for fn_name in fnames:
            if not fn_name.endswith((".lua", ".toc", ".xml", ".md", ".py")):
                continue
            fpath = os.path.join(root_dir, fn_name)
            txt = open(fpath, encoding="utf-8", errors="ignore").read().lower()
            if forbidden in txt:
                print(f"STANDALONE_VIOLATION {fpath}")
                return 1

    lua.execute(STUBS)
    ns = lua.table()
    for name, fn in chunks:
        # Third-party libs are syntax-checked only (the addon must tolerate their absence),
        # except LibStub + LibProfessionDB, whose data the addon reads.
        if name.startswith("Libs/") and not name.startswith(("Libs/LibStub/", "Libs/LibProfessionDB-1.0/",
                                                              "Libs/LibSerialize/", "Libs/LibDeflate/")):
            continue
        try:
            fn("ComradeCraft", ns)
        except lupa.LuaError as e:
            print(f"LOAD {name}: {e}")
            return 1

    run = lua.eval("""function(ns)
      local f = __frame
      f.onEvent(f, "ADDON_LOADED", "ComradeCraft")
      f.onEvent(f, "PLAYER_ENTERING_WORLD")
      SlashCmdList.COMRADECRAFT("scan")
      SlashCmdList.COMRADECRAFT("")
      local c = ComradeCraftDB.chars["Test-Realm"]
      assert(c.bags[2589] == 20, "bag scan: expected 20 linen, got " .. tostring(c.bags[2589]))
      assert(c.professions.Tailoring.rank == 86, "profession scan")
      assert(ns.RecipeColor(2963, 1) == "orange")
      assert(ns.RecipeColor(2963, 25) == "yellow")
      assert(ns.RecipeColor(2963, 37) == "green")
      assert(ns.RecipeColor(2963, 50) == "grey")
      -- Needs: Bolt of Linen 1->50. Orange 1..24 = 24 crafts; from 25 the chance is
      -- (50-r)/25, below MIN_GAIN 0.25 from r=44, so it stops at 44 ("lowgain").
      -- 25..43 = 25*(H25-H6) ~ 34.15 crafts. Total ~58.15 crafts * 2 linen -> 117.
      local needs, reached, plan, info = ns.ComputeNeeds(1, 50, { [2963] = true })
      assert(reached == 44 and #plan == 1, "needs: plan, reached " .. reached)
      assert(info.reason == "lowgain", "needs: reason")
      assert(needs[2589] == 117, "needs: expected 117 linen, got " .. tostring(needs[2589]))
      -- Owned intermediates: at 1-10 the plan's bolt crafts give half the points (orange), so
      -- owned bolts must not replace them (9 linen either way).
      do
      local n2, _, _, i2 = ns.ComputeNeeds(1, 10, { [2963] = true, [2385] = true }, nil, { [2996] = 10 })
      local n1 = ns.ComputeNeeds(1, 10, { [2963] = true, [2385] = true })
      assert(n1[2589] == 9 and n2[2589] == 9 and not i2.used[2996], "owned bolts: point-giving bolts kept, got "
        .. tostring(n1[2589]) .. " -> " .. tostring(n2[2589]))
      -- Grey bolts (50+) give nothing: each owned one replaces 2 linen.
      local g1, _, gp = ns.ComputeNeeds(50, 60, { [2963] = true, [2385] = true })
      local g2, _, _, gi = ns.ComputeNeeds(50, 60, { [2963] = true, [2385] = true }, nil, { [2996] = 3 })
      assert(gp[1].subs[2963] and gp[1].subs[2963] >= 3 and gi.used[2996] == 3 and g2[2589] == g1[2589] - 6,
        "owned grey bolts: 3 used, 6 linen fewer, got " .. tostring(g1[2589]) .. " -> " .. tostring(g2[2589]))
      end
      -- Vest (bolt + thread) with bolt known: bolt is expanded to 2 linen, vest costs 3.
      needs = ns.ComputeNeeds(50, 60, { [2963] = true, [2385] = true })
      assert(needs[2589] and needs[2320], "needs: vest expands bolt into linen + thread")
      assert(needs[2996] == nil, "needs: bolt should be expanded, not requested")
      -- Intermediates count as skill-ups: at orange, a vest action = vest + 1 bolt = 2 points
      -- for 3 raw mats (1.5/pt) beats bolt alone (2/pt). 1->10 = 9 points = 4.5 vests.
      local _, _, p2 = ns.ComputeNeeds(1, 10, { [2963] = true, [2385] = true })
      assert(p2[1].spell == 2385, "intermediates: vest should win, got " .. p2[1].spell)
      assert(math.abs(p2[1].crafts - 4.5) < 1e-6, "intermediates: expected 4.5 vests, got " .. p2[1].crafts)
      assert(math.abs(p2[1].subs[2963] - 4.5) < 1e-6, "intermediates: expected 4.5 bolts")
      -- Cross-profession producer (allKnown) expands but does not add points to this line.
      local fakeBar = 2840 -- Copper Bar, smelted by Mining spell 2657
      if ns.Recipes[2657] then
        assert(ns.Recipes[2657][5] == fakeBar and ns.Recipes[2657][1] ~= 197, "smelting row")
      end
      -- All grey -> blocked at the start rank.
      local _, r2 = ns.ComputeNeeds(86, 150, { [2963] = true })
      assert(r2 == 86, "needs: should be blocked at 86")

      -- Trade skill scan feeds known recipes, then net needs subtract owned linen (20).
      C_TradeSkillUI = {
        GetAllRecipeIDs = function() return { 2963, 2385 } end,
        GetRecipeInfo = function(id) return { learned = (id == 2963) } end,
      }
      GetProfessionInfo = function() return "Tailoring", 0, 1, 75, 0, 0, 197 end
      f.onEvent(f, "TRADE_SKILL_LIST_UPDATE")
      assert(c.known[197][2963] and not c.known[197][2385], "known scan")
      local net = c.needs[197].items[2589]
      assert(net and net > 0, "net needs")
      assert(ns.NeedOf(c, 2589) == net, "NeedOf")

      -- Tooltip line uses the DB.
      local lines = {}
      local tt = { AddDoubleLine = function(_, l, r) lines[#lines + 1] = l .. " | " .. r end,
        AddLine = function() end, Show = function() end }
      ns.AddNeeds(tt, 2589)
      assert(#lines == 1 and lines[1]:find("needs " .. net) and lines[1]:find("Tailoring"),
        "tooltip: " .. tostring(lines[1]))
      SlashCmdList.COMRADECRAFT("needs")

      -- Catalog: a second character needing Bolts of Linen (what Test can craft) is tagged;
      -- a level-15 cloth chest fits a level-20 mage, not a druid.
      ComradeCraftDB.chars["Vez-Realm"] = { class = "DRUID", level = 20, professions = {},
        needs = { [197] = { name = "Tailoring", items = { [2996] = 5 } } } }
      local cat = ns.CraftCatalog("Test-Realm")
      assert(cat[1].spell == 2963 and cat[1].needers[1].key == "Vez-Realm" and cat[1].needers[1].n == 5,
        "catalog: Vez needs the bolts Test can craft")
      local oldGet = GetItemInfo
      GetItemInfo = function(id)
        if id == 99001 then return "Robe", nil, 2, 15, 15, "Armor", "Cloth", 1, "INVTYPE_CHEST", 0, 0, 4, 1 end
        return oldGet(id)
      end
      assert(ns.ItemFits(99001, { class = "MAGE", level = 20 }), "fits: cloth for a mage")
      assert(not ns.ItemFits(99001, { class = "DRUID", level = 20 }), "fits: not for a druid")
      assert(not ns.ItemFits(99001, { class = "MAGE", level = 30 }), "fits: too low for level 30")
      -- Upgrades: item level vs the piece worn in that slot; Pawn's class scale when present.
      local fitsGet = GetItemInfo
      GetItemInfo = function(id)
        local il = ({ [99001] = 15, [99002] = 10, [99003] = 20 })[id]
        if il then return "Robe" .. id, "|Hitem:" .. id .. "|h", 2, il, 15, "Armor", "Cloth", 1, "INVTYPE_CHEST", 0, 0, 4, 1 end
        return fitsGet(id)
      end
      local up, gain = ns.UpgradeFor(99001, { class = "MAGE", level = 20, equipped = { [5] = 99002 } })
      assert(up and gain == 5, "upgrade: +5 item levels over the worn chest")
      assert(not ns.UpgradeFor(99001, { class = "MAGE", level = 20, equipped = { [5] = 99003 } }), "upgrade: worse than worn")
      local up2, gain2 = ns.UpgradeFor(99001, { class = "MAGE", level = 20 })
      assert(up2 and gain2 == nil, "upgrade: no equipment data -> fits, gain unknown")
      PawnCommon = { Scales = { ["Classic:MAGE1"] = { ClassID = 8, LocalizedName = "Mage: Arcane" },
        ["Classic:MAGE3"] = { ClassID = 8, LocalizedName = "Mage: Frost" } } }
      PawnGetItemData = function(link) return { link = link } end
      PawnGetSingleValueFromItem = function(data) return data.link:find("99001") and 50 or 30 end
      local mageFrost = { class = "MAGE", spec = "Frost", level = 20, equipped = { [5] = 99003 } }
      assert(ns.PawnScaleFor(mageFrost) == "Classic:MAGE3", "pawn: spec scale picked")
      local up3, gain3, how3 = ns.UpgradeFor(99001, mageFrost)
      assert(up3 and gain3 == 20 and how3 == "pawn", "pawn: score decides (50 vs 30), not item level")
      PawnCommon, PawnGetItemData, PawnGetSingleValueFromItem = nil, nil, nil
      -- Generic ExternalProviders registry: optional external gear scorer via ComradeCraftAPI.
      do (function() -- own function: the outer one is at the 200-locals limit
      local extArgs
      assert(type(ComradeCraftAPI) == "table" and type(ComradeCraftAPI.RegisterExternalProvider) == "function",
        "api: ComradeCraftAPI.RegisterExternalProvider exported")
      ComradeCraftAPI.RegisterExternalProvider("test_gear", {
        scoreItem = function(ch, item, offHand)
          extArgs = { ch.class, ch.spec, ch.level, offHand }
          if tostring(item):find("99003") then return nil end -- unknown to provider
          return tostring(item):find("99001") and 90 or 40, "stats"
        end,
      })
      ns.ClearScoreCache()
      local up4, gain4, how4 = ns.UpgradeFor(99001, { class = "MAGE", spec = "Frost", level = 20, equipped = { [5] = 99002 } })
      assert(up4 and gain4 == 50 and how4 == "stats" and extArgs[1] == "MAGE" and extArgs[2] == "Frost"
        and extArgs[3] == 20, "ext gear provider: score decides, char passed")
      ns.ItemScore(99002, { class = "MAGE", spec = "Frost", level = 20 }, true)
      assert(extArgs[4] == true, "ext gear provider: off-hand flag passed")
      local s5, how5 = ns.ItemScore(99003, { class = "MAGE", spec = "Frost", level = 20 })
      assert(s5 == 20 and how5 == "ilvl", "ext gear provider: nil falls back to standalone scoring")
      ComradeCraftAPI.RegisterExternalProvider("test_gear", {
        scoreItem = function() error("boom") end,
      })
      ns.ClearScoreCache()
      assert(ns.ItemScore(99001, { class = "MAGE", spec = "Frost", level = 20 }) == 15, "ext gear provider: error is ignored")
      ComradeCraftAPI.UnregisterExternalProvider("test_gear")
      ns.ClearScoreCache()
      end)() end
      GetItemInfo = fitsGet
      GetItemInfo = oldGet
      local gm = ns.GroupMaterials()
      assert(gm[1] and gm[1].total > 0, "group materials")
      -- Views render without error: group, group search, character craft tab with a filter.
      ComradeCraftDB.ui = ComradeCraftDB.ui or {}
      if not (ComradeCraftFrame and ComradeCraftFrame:IsShown()) then SlashCmdList.COMRADECRAFT("") end
      ComradeCraftDB.ui.sel = "group"
      ns.RefreshWindow()
      ComradeCraftFrame.search.text = "bolt"
      ns.RefreshWindow()
      ComradeCraftDB.ui.sel, ComradeCraftDB.ui.tab = "Test-Realm", "craft"
      ns.RefreshWindow()
      ComradeCraftFrame.search.text = nil
      ComradeCraftDB.ui.tab = "plan"
      ns.RefreshWindow()
      ComradeCraftDB.chars["Vez-Realm"] = nil

      -- Window: /comrade opens it, renders a header + row + material, Escape-registered.
      -- (the earlier bare "/comrade" already opened it, before any needs existed)
      assert(ComradeCraftFrame and ComradeCraftFrame:IsShown(), "window: not shown")
      assert(UISpecialFrames[1] == "ComradeCraftFrame", "window: Escape")
      SlashCmdList.COMRADECRAFT("show")
      assert(not ComradeCraftFrame:IsShown(), "window: toggle off")
      local before = __widgets
      SlashCmdList.COMRADECRAFT("")
      assert(ComradeCraftFrame:IsShown(), "window: toggle on")
      -- (widgets are pooled and the window auto-refreshes, so check the rendered text instead)
      local d = ns.DescribeNeed(c.professions.Tailoring, c)
      assert(d.plan and d.plan[1] and d.plan[1]:find("1-", 1, true), "window: plan line, got " .. tostring(d.plan and d.plan[1]))
      assert(ComradeCraftFrame.badge.text:find("1 member"), "window badge: " .. tostring(ComradeCraftFrame.badge.text))

      -- LibProfessionDB loaded with Forever data; Brown Linen Vest is {1,23,45,70} there,
      -- so at rank 30 it says yellow while our table says orange (yellow from 45).
      local LPDB = LibStub("LibProfessionDB-1.0", true)
      assert(LPDB and LPDB:IsGameVersion("Forever") and LPDB:IsReady(), "lpdb: not loaded for Forever")
      assert(LPDB:GetRequiredSkill(197, 2385) == 10, "lpdb: vest requiredSkill")
      assert(ns.LPDBColor(2385, 30) == "yellow" and ns.RecipeColor(2385, 30) == "orange", "lpdb: color rules")

      -- SkillLog: two yellow Bolt crafts at 30 (gain) then 31 (no gain). Timers are queued.
      local timers = {}
      C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
      local liveRank = 30
      GetProfessionInfo = function() return "Tailoring", 0, liveRank, 75, 0, 0, 197 end
      C_TradeSkillUI.GetRecipeInfo = function() return { learned = true, relativeDifficulty = 1 } end
      ComradeCraftDB.skillups = nil
      f.onEvent(f, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2963)
      liveRank = 31
      f.onEvent(f, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 2963)
      f.onEvent(f, "UNIT_SPELLCAST_SUCCEEDED", "player", "guid", 999999) -- not a recipe: ignored
      for _, fn in ipairs(timers) do fn() end
      local y = ComradeCraftDB.skillups.colors.yellow
      assert(y and y.n == 2 and y.gained == 1, "skilllog: expected 2 yellow crafts, 1 gain")
      assert(math.abs(y.expected - 1.56) < 1e-9, "skilllog: expected formula sum 1.56, got " .. y.expected)
      assert(ComradeCraftDB.skillups.raw[1].game == "yellow", "skilllog: game color")
      -- Calibration: 60 yellow samples at half the formula rate -> factor 0.5.
      assert(ns.Calibration("yellow") == nil, "calibration: too few samples")
      y.n, y.gained, y.expected = 60, 30, 60
      assert(math.abs(ns.SkillUpChance(2963, 30) - 0.4) < 1e-9, "calibration: 0.8 * 0.5")
      assert(ns.SkillUpChance(2963, 10) == 1, "calibration: orange untouched")
      SlashCmdList.COMRADECRAFT("stats")
      ComradeCraftDB.skillups = nil

      -- Trainer scan: services matched to recipe spells by name; cost and skill recorded and
      -- preferred over LibProfessionDB. Filters are widened then restored.
      C_Spell = { GetSpellName = function(id)
        return ({ [2385] = "Brown Linen Vest", [8776] = "Linen Belt" })[id] end }
      local filters = { available = true, unavailable = false, used = true }
      GetTrainerServiceTypeFilter = function(k) return filters[k] end
      SetTrainerServiceTypeFilter = function(k, v) filters[k] = v == 1 end
      GetNumTrainerServices = function() return 2 end
      GetTrainerServiceInfo = function(i) return ({ "Brown Linen Vest", "Linen Belt" })[i], nil, "available" end
      GetTrainerServiceSkillReq = function(i) return "Tailoring", ({ 12, 15 })[i], true end
      GetTrainerServiceCost = function(i) return ({ 50, 125 })[i] end
      UnitGUID = function() return "Creature-0-562-0-10969380-2485-AAAFD0FD82" end
      strsplit = function(sep, s)
        local t = {}
        for part in (s .. sep):gmatch("([^" .. sep .. "]*)" .. sep) do t[#t + 1] = part end
        return unpack(t)
      end
      C_Map = {
        GetBestMapForUnit = function() return 1453 end,
        GetPlayerMapPosition = function() return { x = 0.5123, y = 0.4267 } end,
      }
      f.onEvent(f, "TRAINER_SHOW")
      UnitGUID, strsplit, C_Map = nil, nil, nil
      local tv = ComradeCraftDB.trainer[2385]
      assert(tv and tv.cost == 50 and tv.req == 12, "trainer: vest recorded")
      local ts = ComradeCraftDB.trainerSpots and ComradeCraftDB.trainerSpots[2485]
      assert(ts and ts.line == 197 and ts.map == 1453, "trainer: spot recorded from Creature GUID")
      ComradeCraftDB.trainerSpots = nil
      assert(filters.unavailable == false, "trainer: filter restored")
      assert(ns.TrainerRecipes(197, 75, {})[2385] == 12, "trainer: seen req wins over LibProfessionDB")
      assert(ns.Money(12345) == "1g 23s 45c", "money: " .. ns.Money(12345))
      -- Opening a recipe uses C_TradeSkillUI.OpenRecipe when present.
      local opened
      C_TradeSkillUI.OpenRecipe = function(id) opened = id end
      ns.OpenRecipe(2963)
      assert(opened == 2963, "open recipe")

      -- Prices: with a TSM-like source, steps and the total get costs; vendor reagents use the
      -- merchant buy price. Without a source, no cost is shown.
      assert(ns.DescribeNeed(c.professions.Tailoring, c).cost == nil, "cost: hidden without prices")
      TSM_API = { GetCustomPriceValue = function(_, itemStr)
        return ({ ["i:2589"] = 100 })[itemStr] end }
      ns.DetectPriceSource()
      assert(ns.PriceSourceName == "TSM", "cost: TSM detected")
      assert(ns.BuyCost(2589, 3) == 300 and ns.BuyCost(2320, 2) == 20, "cost: AH and vendor prices")
      ns.UpdateNeeds(c)
      local dc = ns.DescribeNeed(c.professions.Tailoring, c)
      assert(dc.cost and dc.cost:find("TSM", 1, true), "cost: total line, got " .. tostring(dc.cost))
      assert(dc.totals and dc.totals.routes[1].active and dc.totals.routes[1].buy > 0
        and dc.totals.routes[1].brut >= dc.totals.routes[1].buy, "totals: gross >= to buy > 0")
      assert(dc.steps[1].range:find("c", 1, true), "cost: step range has a price, got " .. dc.steps[1].range)
      assert(ns.DisenchantPrice and ns.DisenchantPrice(2589) == 100, "de price: TSM Destroy source wired")
      TSM_API, ns.PriceSource, ns.PriceSourceName, ns.DisenchantPrice = nil, nil, nil, nil
      ns.UpdateNeeds(c)

      -- Route types: with bolts selling for 1g, "profit" grinds bolts (mats - resale < 0),
      -- "cheap" keeps the vest (fewest mats per point). Milestones hold the per-bracket copper.
      local oldPS = ns.PriceSource
      ns.PriceSource = function(item) return ({ [2589] = 100, [2996] = 10000, [2385] = 1000 })[item] end
      local _, _, pc, ic = ns.ComputeNeeds(1, 10, { [2963] = true, [2385] = true }, nil, nil, nil, "cheap")
      local _, _, pp, ip = ns.ComputeNeeds(1, 10, { [2963] = true, [2385] = true }, nil, nil, nil, "profit")
      assert(pc[1].spell == 2385 and pp[1].spell == 2963, "routes: cheap=vest, profit=bolt, got "
        .. pc[1].spell .. "/" .. pp[1].spell)
      assert(ic.milestones[0] and ic.milestones[0].points == 9 and ip.milestones[0].ah > ip.milestones[0].mats,
        "routes: milestone totals")
      ns.PriceSource = oldPS
      ComradeCraftDB.settings = ComradeCraftDB.settings or {}
      ns.SetRouteMode("Test-Realm", "profit")
      assert(ns.RouteMode(c) == "profit" and c.needs[197] and c.needs[197].mode == "profit", "routes: mode stored")
      assert(ns.Sync.CleanRecord({ class = "MAGE", route = "profit" }).route == "profit"
        and ns.Sync.CleanRecord({ class = "MAGE", route = "x" }).route == nil, "routes: synced, validated")

      -- Target skill: rank caps crossed, stored target drives c.needs, auto-reset, sync, steps.
      do
      local rc = ns.RankCaps(150, 300)
      -- Merchant recipes: in the plan, priced once seen on a merchant; cooldown recipes never.
      do
        local vr = ns.VendorRecipes(171, 300, {})
        -- Reputation recipes: only when the character's standing is high enough.
        local girdle = ns.ForeverDB.RecipeSpellForItem(19203)
        assert(girdle and ns.ItemReputation[19203][1] == 529 and not ns.RecipeRepOK(girdle, {})
          and not ns.RecipeRepOK(girdle, { reps = { [529] = 4 } }) and ns.RecipeRepOK(girdle, { reps = { [529] = 5 } })
          and ns.RecipeRepOK(7259, {}), "reputation recipes: need the standing")
        assert(vr[7259] == 190 and not vr[2329], "vendor recipes: Nature Protection Potion, not trainer ones")
        assert(ns.IsCooldownRecipe(11479) and not ns.IsCooldownRecipe(7259), "cooldown recipes: transmute")
        assert(ns.CooldownCraftsPerDay(11479) == 24 and ns.CooldownCraftsPerDay(17187) == 86400 / 169200
          and ns.IsCooldownRecipe(25146) and not ns.IsCooldownRecipe(818),
          "cooldown recipes: client lengths (Iron to Gold 1 h, Arcanite 47 h); Campfire 5 min stays groundable")
        local _, _, cdPlan = ns.ComputeNeeds(225, 260, {}, {}, {}, { [11479] = 225 }, "cheap")
        assert(#cdPlan == 0, "cooldown recipes: never planned")
        -- A mat with no AH price, no merchant and none held (Fiery Core) rules the recipe out.
        ns.Recipes[999801] = { 197, 20, 40, 1, 999802, 1, { 999803, 1 } }
        local oldPSX, oldComplete = ns.PriceSource, ns.PriceSourceIsComplete
        ns.PriceSource = function(item) return item == 2589 and 100 or nil end
        ns.PriceSourceIsComplete = function() return true end
        local _, _, xPlan = ns.ComputeNeeds(1, 10, { [999801] = true }, nil, {}, nil, "cheap")
        local _, _, hPlan = ns.ComputeNeeds(1, 10, { [999801] = true }, nil, { [999803] = 5 }, nil, "cheap")
        assert(#xPlan == 0 and #hPlan == 1, "unobtainable mat: no route, unless you hold it")
        -- A partial AH scan (no TSM/Auctionator) cannot judge a mat unobtainable: route kept.
        ns.PriceSourceIsComplete = function() return false end
        local _, _, pPlan = ns.ComputeNeeds(1, 10, { [999801] = true }, nil, {}, nil, "cheap")
        ns.PriceSourceIsComplete = oldComplete
        assert(#pPlan == 1, "unobtainable mat: partial price source keeps the route")
        ns.PriceSource, ns.Recipes[999801] = oldPSX, nil
        -- Nested owned intermediates (A made from B): B under owned A is not removed twice.
        ns.Recipes[999911] = { 164, 20, 40, 1, 999901, 1, { 999902, 1, 999904, 1 } } -- A, other line
        ns.Recipes[999912] = { 164, 20, 40, 1, 999902, 1, { 999905, 2 } } -- B
        ns.Recipes[999913] = { 197, 20, 40, 1, 999903, 1, { 999901, 1, 999905, 1 } }
        local nk = { [999911] = true, [999912] = true, [999913] = true }
        ns.PriceSource, ns.ItemPrices[999901], ns.ItemPrices[999902] = nil, { 100, 0 }, { 10, 0 }
        local nn, _, _, ni = ns.ComputeNeeds(1, 10, { [999913] = true }, nk, { [999901] = 4, [999902] = 9 }, nil, "cheap")
        ns.PriceSource = oldPSX
        -- 9 crafts: 27 Y raw; 4 owned A cover 4 B (8 Y); the 5 B left come from owned B (10 Y) -> 9.
        assert(ni.used[999901] == 4 and ni.used[999902] == 5 and nn[999905] == 9 and nn[999904] == 5,
          "nested intermediates: B counted once, got used B " .. tostring(ni.used[999902]) .. ", Y " .. tostring(nn[999905]))
        ns.Recipes[999911], ns.Recipes[999912], ns.Recipes[999913] = nil, nil, nil
        ns.ItemPrices[999901], ns.ItemPrices[999902] = nil, nil
        local lib = LibStub("LibProfessionDB-1.0", true)
        local rid = lib:GetRecipeItem(7259)
        local lp, lseen = ns.RecipeBuyPrice(7259)
        assert(lp == 2000 and not lseen, "vendor price: game data list price before a visit")
        ComradeCraftDB.foreverVendors = ComradeCraftDB.foreverVendors or {}
        ComradeCraftDB.foreverVendors[rid] = { npc = 8679, name = "Glyx Brewright", map = 1434, x = 28, y = 77, cost = 20000 }
        assert(select(2, ns.RecipeBuyPrice(7259)) and ns.RecipeBuyPrice(7259) == 20000, "vendor price: seen on a merchant wins")
        local vp = { skillLine = 171, rank = 190, max = 225 }
        local vc = { level = 40, known = { [171] = { [2329] = true } }, needs = { [171] = { name = "Alchemy",
          plan = { { spell = 7259, from = 190, to = 200, crafts = 10, subs = {}, learn = true } }, reached = 200,
          target = 200, cap = 225, items = {}, vendor = {}, gross = {}, milestones = {} } } }
        local vd = ns.DescribeNeed(vp, vc)
        local ve = vd.steps[1].entries[1]
        assert(ve.kind == "learn" and ve.buy and ve.copper == 20000 and ve.detail:find("Glyx Brewright", 1, true),
          "vendor recipe step: buy from the merchant, with its price, got " .. tostring(ve.detail))
        ComradeCraftDB.foreverVendors[rid] = nil
        -- Teaching item = bought/looted on Forever: Thorium Widget leaves the trainer list and is
        -- sold by the vendor of your own faction (our own faction data, no Questie needed).
        assert(ns.ForeverDB.RecipeSpellForItem(16042) == 19791, "forever db: recipe item -> spell")
        -- Looted pattern on the AH (Radiant Boots, plans 12697): planned at its AH price.
        local rb = ns.ForeverDB.RecipeSpellForItem(12697)
        local oldPSA = ns.PriceSource
        ns.PriceSource = function(item) return item == 12697 and 30000 or nil end
        assert(rb and ns.AuctionRecipes(164, 300, {})[rb] and ns.RecipeLearnCost(rb) == 30000, "ah recipes: looted plans on the AH")
        ns.PriceSource = function() return nil end
        assert(not ns.AuctionRecipes(164, 300, {})[rb], "ah recipes: none without an AH price")
        ns.PriceSource = oldPSA
        local rq, rqGuess = ns.RequiredSkill(18401, 250)
        assert(rq == ns.Recipes[18401][2] and rqGuess and ns.RequiredSkill(7259, 190) == 190,
          "required skill: a later-expansion value is capped at the Forever yellow rank")
        assert(ns.TaughtByItem(19791) and not ns.TrainerRecipes(202, 300, {})[19791], "thorium widget: not a trainer recipe")
        local oldUFG = UnitFactionGroup
        UnitFactionGroup = function() return "Alliance" end
        assert(ns.VendorRecipes(202, 300, {})[19791] and ns.NpcFaction(5175) == "A", "thorium widget: Alliance vendor")
        local tw = ns.RecipeSources(19791).vendor.list
        assert(#tw == 1 and tw[1].id == 5175, "thorium widget: only the Ironforge vendor for Alliance")
        UnitFactionGroup = function(u) return u == "npc" and "Horde" or "Alliance" end
        local oldGUID = UnitGUID
        UnitGUID = function(u) return u == "npc" and "Creature-0-1-2-3-4242-0000" or nil end
        local oldSplit = strsplit
        strsplit = function(sep, str)
          local out = {}
          for part in (str .. sep):gmatch("(.-)" .. sep:gsub("%p", "%%%0")) do out[#out + 1] = part end
          return unpack(out)
        end
        ns.ForeverDB.ObserveNpcFaction()
        strsplit = oldSplit
        assert(ComradeCraftDB.npcFaction[4242] == "H" and ns.NpcFaction(4242) == "H", "npc faction: seen in game")
        UnitFactionGroup, UnitGUID = oldUFG, oldGUID
        ComradeCraftDB.npcFaction = nil
      end
      assert(#ns.RankCaps(150, 175) == 1 and rc[1] == 150 and rc[2] == 225 and #rc == 2
        and #ns.RankCaps(75, 75) == 0, "target: rank caps")
      assert(ns.TargetFor(c, c.professions.Tailoring) == 75, "target: default = cap")
      ns.SetTarget("Test-Realm", 197, 30)
      assert(c.targets[197] == 30 and c.needs[197].target == 30 and c.needs[197].reached == 30
        and c.needs[197].cap == 75, "target: below the cap, got " .. tostring(c.needs[197].reached))
      ns.SetTarget("Test-Realm", 197, 120)
      assert(c.needs[197].target == 120 and c.needs[197].rankCaps[1] == 75, "target: past the cap")
      ns.SetTarget("Test-Realm", 197, 999)
      assert(c.targets[197] == 300, "target: clamped to 300")
      ns.SetTarget("Test-Realm", 197, 30)
      c.professions.Tailoring.rank = 30
      ns.UpdateNeeds(c)
      assert(c.targets == nil, "target: reset once the rank catches up")
      c.professions.Tailoring.rank = 1
      ns.SetTarget("Test-Realm", 197, nil)
      assert(c.targets == nil and c.needs[197].target == 75, "target: back to the cap")
      -- A difficulty bound seen before the data's build (pre-hotfix) is ignored.
      do
        local g0 = ns.Recipes[3326][3]
        ComradeCraftDB.recipeBounds = ComradeCraftDB.recipeBounds or {}
        ComradeCraftDB.recipeBounds[3326] = { y = 50, g = 75 }
        ns.ApplyRecipeBounds()
        assert(ns.Recipes[3326][3] == g0, "recipe bounds: an old observation does not undo a hotfix")
        ComradeCraftDB.recipeBounds[3326] = { y = 50, g = 95, b = ns.DataBuild() }
        ns.ApplyRecipeBounds()
        assert(ns.Recipes[3326][3] == 95, "recipe bounds: a current observation applies")
        ns.Recipes[3326][3], ComradeCraftDB.recipeBounds[3326] = g0, nil
      end
      -- Budget too small: the route stops, the rest is shown greyed with a banner.
      ComradeCraftDB.settings = ComradeCraftDB.settings or {}
      local oldObj, oldB, oldK, oldM = ComradeCraftDB.settings.groupObjective, c.bags, c.bank, c.mail
      ComradeCraftDB.settings.groupObjective, c.bags, c.bank, c.mail = "solo", {}, {}, {} -- nothing free
      ComradeCraftDB.budgets = { ["Test-Realm"] = 1 }
      ns.UpdateNeeds(c)
      local bn = c.needs[197]
      assert(bn and bn.reason == "budget" and bn.overPlan and #bn.overPlan > 0 and bn.overPlan[1].over,
        "budget: greyed rest of the way computed")
      local bd = ns.DescribeNeed(c.professions.Tailoring, c)
      local sawDim = false
      for _, st in ipairs(bd.steps) do if st.over and st.entries[1].dim then sawDim = true end end
      assert(bd.budgetStop and bd.budgetStop.reached == bn.reached and sawDim, "budget: banner + greyed steps")
      ComradeCraftDB.budgets = nil
      ns.UpdateNeeds(c)
      assert(not c.needs[197].overPlan, "budget: removed = full route again")
      ComradeCraftDB.settings.groupObjective, c.bags, c.bank, c.mail = oldObj, oldB, oldK, oldM
      ns.UpdateNeeds(c)
      -- Each step shows what its crafts sell back and its profit or loss.
      do
        local oldPS, oldPN, oldNames = ns.PriceSource, ns.PriceSourceName, ComradeCraftDB.itemNames
        ComradeCraftDB.itemNames = nil -- names seen here must not leak into later cache tests
        ns.PriceSource, ns.PriceSourceName = function() return 50 end, "Test"
        ns.UpdateNeeds(c)
        local sd, seen = ns.DescribeNeed(c.professions.Tailoring, c), false
        for _, st in ipairs(sd.steps) do
          if not st.rankCap then
            assert(st.back and st.back > 0 and math.abs(st.net - (st.back - st.copper)) < 1e-6, "steps: resale and net")
            seen = true
          end
        end
        assert(seen, "steps: resale and net shown on a priced plan")
        ns.PriceSource, ns.PriceSourceName, ComradeCraftDB.itemNames = oldPS, oldPN, oldNames
        ns.UpdateNeeds(c)
      end
      -- Tools and stations: masks, held tools, entries in the steps, spots seen and shared.
      do
        local oc, oi, ot, of, ofn = ns.ToolCategories, ns.ToolItems, ns.RecipeTools, ns.RecipeFocus, ns.FocusNames
        ns.ToolCategories = { [161] = { "Gnomish Army Knife", 24, 127 }, [162] = { "Blacksmith Hammer", 24, 4 },
          [165] = { "Mining Pick", 24, 8 }, [375] = { "Runed Golden Rod", 3, 7 }, [377] = { "Runed Arcanite Rod", 3, 31 } }
        ns.ToolItems = { [5956] = 162, [260811] = 161, [11130] = 375, [16207] = 377 }
        assert(ns.ToolFits(161, 162) and not ns.ToolFits(162, 165) and ns.ToolFits(377, 375)
          and not ns.ToolFits(375, 377), "tools: a knife is a hammer, a hammer no pick, arcanite rod fits golden")
        assert(ns.HasTool({ bags = { [260811] = 1 } }, 162) and not ns.HasTool({ bags = {} }, 162)
          and ns.HasTool({ bank = { [16207] = 1 } }, 375), "tools: held in bags or bank")
        local ti, how = ns.ToolSource(162)
        assert(ti == 5956 and how == "vendor", "tools: the hammer is bought")
        local sp = c.needs[197].plan[1].spell
        ns.RecipeTools, ns.RecipeFocus, ns.FocusNames = { [sp] = { 162 } }, { [sp] = 1 }, { [1] = "Anvil" }
        ComradeCraftDB.stations = { [1] = { { 1453, 50, 50 } } }
        local ob, obk, om = c.bags, c.bank, c.mail
        c.bags, c.bank, c.mail = {}, {}, {}
        local td = ns.DescribeNeed(c.professions.Tailoring, c)
        c.bags, c.bank, c.mail = ob, obk, om
        local kinds, nTool, nStation = {}, 0, 0
        for _, st in ipairs(td.steps) do
          for _, e in ipairs(st.entries) do
            kinds[e.kind] = kinds[e.kind] or e
            if e.kind == "tool" then nTool = nTool + 1 end
            if e.kind == "station" then nStation = nStation + 1 end
          end
        end
        assert(kinds.tool and kinds.tool.item == 5956 and nTool == 1, "tools: missing hammer listed once")
        assert(kinds.station and kinds.station.focus == 1 and kinds.station.label:find(ns.L["Anvil"], 1, true)
          and nStation >= 1, "stations: craft at an anvil, nearest spot shown")
        local oldMap = C_Map
        C_Map = { GetBestMapForUnit = function() return 1453 end,
          GetPlayerMapPosition = function() return { x = 0.612, y = 0.704 } end }
        ns.ObserveStation(sp)
        ns.ObserveStation(sp)
        C_Map = oldMap
        assert(#ComradeCraftDB.stations[1] == 2 and ComradeCraftDB.stations[1][2][2] == 61.2, "stations: spot saved once")
        local pay = ns.ForeverDB.Payload()
        assert(pay and pay.st and #pay.st[1] == 2, "stations: shared with peers")
        ns.ForeverDB.OnRemote("peerTools", { st = { [1] = { { 1454, 10, 20 }, { 1454, 300, 20 } } },
          np = { [999901] = { "H", 1454, 40, 50 }, [999902] = { "X" } } })
        assert(#ns.StationSpots(1) == 3, "stations: peer spot merged, bad one dropped")
        local spot = ns.NpcSpot(999901)
        assert(ns.NpcFaction(999901) == "H" and spot and spot.uiMap == 1454 and ns.NpcFaction(999902) == nil,
          "npcs: peer faction and spot")
        ns.NpcData = { [999903] = { "A", 1455, 30, 40 } }
        assert(ns.NpcFaction(999903) == "A" and ns.NpcSpot(999903).uiMap == 1455, "npcs: baked Data/Npcs.lua")
        ns.NpcData = nil
        ComradeCraftDB.foreverPeers.peerTools, ComradeCraftDB.stations = nil, nil
        ns.ToolCategories, ns.ToolItems, ns.RecipeTools, ns.RecipeFocus, ns.FocusNames = oc, oi, ot, of, ofn
      end
      -- A merchant selling a schematic (Forever: C_MerchantFrame only, no GetMerchantItemInfo).
      do
        local oldMap, o1, o2, o3, o4, o5, o6, o7 = C_Map, UnitGUID, UnitName, UnitFactionGroup, strsplit,
          GetMerchantNumItems, GetMerchantItemLink, C_MerchantFrame
        UnitGUID = function() return "Creature-0-13552-0-15040224-5175-7204E8B5A8" end
        UnitName = function() return "Gearcutter Cogspinner" end
        UnitFactionGroup = function(u) return "Alliance" end
        strsplit = function(sep, s)
          local t = {}
          for part in (s .. sep):gmatch("([^" .. sep .. "]*)" .. sep) do t[#t + 1] = part end
          return unpack(t)
        end
        C_Map = { GetBestMapForUnit = function() return 1455 end,
          GetPlayerMapPosition = function() return { x = 0.68, y = 0.43 } end }
        GetMerchantNumItems = function() return 1 end
        GetMerchantItemLink = function() return "|Hitem:16042::::::::11:1491::14:::::::|h[Schematic: Thorium Widget]|h" end
        C_MerchantFrame = { GetItemInfo = function() return { price = 12000 } end }
        ns.ForeverDB.ObserveMerchant()
        ns.ForeverDB.ObserveNpcFaction()
        local v = ComradeCraftDB.foreverVendors[16042]
        assert(v and v.cost == 12000 and v.npc == 5175 and v.fac == "A", "merchant: schematic recorded with its price")
        assert(ComradeCraftDB.npcSpots[5175][1] == 1455, "merchant: npc spot recorded")
        UnitGUID, UnitName, UnitFactionGroup, strsplit, GetMerchantNumItems, GetMerchantItemLink, C_MerchantFrame =
          o1, o2, o3, o4, o5, o6, o7
        C_Map = oldMap
        ComradeCraftDB.foreverVendors[16042], ComradeCraftDB.npcSpots, ComradeCraftDB.npcFaction = nil, nil, nil
      end
      -- Goldmaking: a sub-component crafted when cheaper (EZ-Thro Grenade's Fireproof Fuse), net per
      -- craft after the AH cut and deposit, daily earnings from sales volume, recipes worth buying.
      do
        local oldPS, oldV, oldA, oldLC = ns.PriceSource, ns.VendorRecipes, ns.AuctionRecipes, ns.RecipeLearnCost
        -- grenade 999831 <- fuse 999832 (AH 1864) + powder 999833; fuse <- 999834 + 999835 (283 together)
        ns.Recipes[999841] = { 202, 100, 120, 1, 999831, 1, { 999832, 1, 999833, 1 } }
        ns.Recipes[999842] = { 202, 100, 120, 1, 999832, 1, { 999834, 1, 999835, 1 } }
        ns.Recipes[999843] = { 202, 100, 120, 1, 999836, 1, { 999833, 2 } }
        ns.InvalidateProducers() -- recipes added at runtime
        ns.PriceSource = function(i)
          return ({ [999831] = 3000, [999832] = 1864, [999833] = 100, [999834] = 183, [999835] = 100, [999836] = 900 })[i]
        end
        local can = { [999841] = true, [999842] = true }
        local u, via = ns.UnitCost(999832, can, {})
        assert(u == 283 and via == 999842, "goldmaking: fuse crafted (2s83) rather than bought (18s64)")
        assert(ns.UnitCost(999832, { [999841] = true }, {}) == 1864, "goldmaking: fuse bought without its recipe")
        local e = ns.CraftEconomics(999841, can, { [999842] = true }, {})
        local dep = ns.AuctionDeposit(999831) * ns.DEPOSIT_LOSS
        assert(e and math.abs(e.net - (3000 * 0.95 - dep - 383)) < 0.01 and e.subs[1].item == 999832
          and e.subs[1].known, "goldmaking: net uses the crafted fuse, flagged")
        ComradeCraftDB.saleRates = { [999831] = { perDay = 30, t = time() } }
        local gc = { known = { [202] = { [999841] = true, [999842] = true } } }
        local top = ns.Goldmakers(gc, 202)
        assert(top[1] and top[1].spell == 999841 and math.abs(top[1].daily - top[1].net * 9) < 0.01,
          "goldmaking: daily = net x 30% of 30 sales")
        ns.COOLDOWN_RECIPES[999841] = true
        for _, x in ipairs(ns.Goldmakers(gc, 202)) do
          assert(x.spell ~= 999841, "goldmaking: a cooldown recipe is not a repeat goldmaker")
        end
        local cd = ns.Goldmakers(gc, 202, false, true)
        assert(cd[1] and cd[1].spell == 999841 and cd[1].daily == nil and #cd == 1,
          "goldmaking: cooldown recipes apart, per day unknown until the cooldown is seen")
        ComradeCraftDB.cooldownLength = { [999841] = 172800 }
        cd = ns.Goldmakers(gc, 202, false, true)
        assert(math.abs(cd[1].daily - cd[1].net * 0.5) < 0.01, "goldmaking: 2-day cooldown = half a craft a day")
        ns.COOLDOWN_RECIPES[999841], ComradeCraftDB.cooldownLength = nil, nil
        ns.VendorRecipes = function() return { [999843] = 110 } end
        ns.AuctionRecipes = function() return {} end
        ns.RecipeLearnCost = function(s) return s == 999843 and 10000 or nil end
        local pr = ns.ProfitableRecipes({ known = { [202] = {} } }, 202, 105)
        local pe = pr[1]
        assert(pe and pe.spell == 999843 and not pe.canLearn and pe.payback == math.ceil(10000 / pe.net),
          "goldmaking: schematic worth buying, payback in crafts")
        local oldT = ns.TrainerRecipes
        ns.TrainerRecipes = function() return {} end
        ns.VendorRecipes = function() return {} end
        ns.AuctionRecipes = function() return { [999843] = 110 } end
        local wi = ns.Goldmakers({ known = {} }, 202, true)
        assert(wi[1] and wi[1].spell == 999843 and wi[1].req, "goldmaking: what-if includes recipes sold at the AH")
        ns.TrainerRecipes = oldT
        -- Merchant shuffle: product sells to a merchant for more than its mats (no AH needed).
        local oldIP = ns.ItemPrices[999836]
        ns.ItemPrices[999836] = { 500, 0 }
        local vs = ns.VendorShuffles({ known = { [202] = { [999843] = true } } }, 202)
        assert(vs[1] and vs[1].spell == 999843 and vs[1].net == 300 and vs[1].vendor, "goldmaking: merchant shuffle")
        ns.ItemPrices[999836] = oldIP
        -- Restock: raw mats for a batch, fuse crafted (cheaper), what is held subtracted.
        local rc = { known = { [202] = { [999841] = true, [999842] = true } }, bags = { [999834] = 2 } }
        local need = {}
        for _, x in ipairs(ns.RestockItems(rc, 999841, 5)) do need[x.item] = x.n end
        assert(need[999834] == 3 and need[999835] == 5 and need[999833] == 5 and not need[999832],
          "goldmaking: restock = raw mats of 5 crafts minus bags")
        ns.ShopItems("Test", { { item = 999834, n = 3 } })
        -- Queue: into the Wishlist (step panel Orders mode crafts the fuse first).
        ns.QueueGoldCraft({ spell = 999841, stackable = true })
        local we = ns.Wishlist.Find(999841)
        assert(we and we.qty == 20 and ComradeCraftDB.settings.trackerMode == "orders", "goldmaking: queued 20 (stackable)")
        ns.Wishlist.Remove(we.id)
        ComradeCraftDB.settings.trackerMode = nil
        ns.PriceSource, ns.VendorRecipes, ns.AuctionRecipes, ns.RecipeLearnCost = oldPS, oldV, oldA, oldLC
        ComradeCraftDB.saleRates = nil
        ns.Recipes[999841], ns.Recipes[999842], ns.Recipes[999843] = nil, nil, nil
      end
      -- Quest-reward recipe: offered as an alternative when it makes the route cheaper.
      do
        local lib = LibStub("LibProfessionDB-1.0")
        local oldSrc, oldPS = lib.GetRecipeSources, ns.PriceSource
        ns.Recipes[999821] = { 197, 20, 40, 1, 999822, 1, { 999823, 1 } }
        ns.Recipes[999824] = { 197, 20, 40, 1, 999825, 1, { 2589, 1 } }
        ns.InvalidateProducers()
        lib.GetRecipeSources = function(self, spell)
          if spell == 999824 then return { quest = { { id = 123 } } } end
          return oldSrc(self, spell)
        end
        ns.PriceSource = function(item) return ({ [2589] = 10, [999823] = 50000 })[item] end
        local p = { skillLine = 197, rank = 1, max = 75 }
        local known = { [999821] = true }
        local g, r = ns.ComputeNeeds(1, 10, known, known, {}, {}, "cheap")
        local cost = 0
        for item, k in pairs(g) do cost = cost + k * ns.ItemValue(item) end
        local alts = ns.QuestAlternatives(p, 10, known, known, {}, {}, "cheap", nil, nil, { reached = r, cost = cost })
        assert(alts and alts[1].spell == 999824 and alts[1].quest == 123 and alts[1].save > 0,
          "quest recipe: offered as a cheaper alternative")
        lib.GetRecipeSources, ns.PriceSource = oldSrc, oldPS
        ns.Recipes[999821], ns.Recipes[999824] = nil, nil
      end
      -- Bought recipe used for 2 points (price 20s > 6s saved on mats): dropped; used for 20: kept.
      do
        local oldPS, oldLC, oldCN = ns.PriceSource, ns.RecipeLearnCost, ns.ComputeNeeds
        ns.Recipes[999851] = { 197, 30, 60, 1, 999852, 1, { 999853, 4 } }
        ns.Recipes[999854] = { 197, 30, 60, 1, 999855, 1, { 999853, 1 } }
        ns.PriceSource = function(item) return item == 999853 and 100 or nil end
        ns.RecipeLearnCost = function(s) return s == 999854 and 2000 or nil end
        local known, learn = { [999851] = true }, { [999854] = 10 }
        local function Uses(pl) for _, st in ipairs(pl) do if st.spell == 999854 then return true end end end
        local calls = 0
        local function Run(target)
          local g, r, pl, inf = ns.ComputeNeeds(1, target, known, known, {}, learn, "cheap")
          calls = 0
          ns.ComputeNeeds = function(...) calls = calls + 1 return oldCN(...) end
          local g2, r2, p2, _, l2, dr = ns.DropCostlyBuys(1, target, known, known, {}, learn, "cheap", nil, nil, g, r, pl, inf)
          ns.ComputeNeeds = oldCN
          return pl, r, g2, r2, p2, l2, dr
        end
        local pl, r, _, r2, p2, l2, dr = Run(12)
        assert(Uses(pl) and dr and dr[1] == 999854 and not Uses(p2) and r2 >= r and not l2[999854]
          and learn[999854] == 10 and calls == 1, "drop buys: a recipe bought for 2 points is skipped")
        pl, r, _, r2, p2, l2, dr = Run(30)
        assert(Uses(pl) and not dr and p2 == pl and r2 == r and l2[999854] and calls == 1,
          "drop buys: a recipe bought for 20 points is kept")
        ns.PriceSource, ns.RecipeLearnCost, ns.ComputeNeeds = oldPS, oldLC, oldCN
        ns.Recipes[999851], ns.Recipes[999854] = nil, nil
      end
      -- A friend's character: the target is local (kit), never sent, and wins over theirs.
      ComradeCraftDB.remote = ComradeCraftDB.remote or {}
      local fr = { class = "MAGE", peer = "pvT", targets = { [197] = 60 }, updated = 5,
        professions = { Tailoring = { skillLine = 197, rank = 45, max = 75 } },
        known = { [197] = { [2963] = true } } }
      ComradeCraftDB.remote["Friend-Realm"] = fr
      ns.SetTarget("Friend-Realm", 197, 50)
      assert(fr.localTargets[197] == 50 and fr.targets[197] == 60 and fr.updated == 5
        and fr.needs[197].target == 50, "target: friend's target is local")
      ns.SetTarget("Friend-Realm", 197, nil)
      assert(fr.localTargets == nil and fr.needs[197].target == 60, "target: friend's own target back")
      ComradeCraftDB.remote["Friend-Realm"] = nil
      local ct = ns.Sync.CleanRecord({ class = "MAGE", targets = { [197] = 175, [171] = 999, x = 5 } }).targets
      assert(ct and ct[197] == 175 and ct[171] == nil and ct.x == nil, "target: synced, validated")
      local _, _, pb = ns.ComputeNeeds(1, 10, { [2963] = true, [2385] = true }, nil, nil, nil, "cheap", nil, { [5] = true })
      assert(#pb == 2 and pb[1].to == 5 and pb[2].from == 5 and pb[2].spell == pb[1].spell, "target: step split at a cap")
      assert(ns.ShoppingListLabel({ name = "Tailoring", target = 175 }, 131, true) == "Tailoring (131-175)"
        and ns.ShoppingListLabel({ name = "Tailoring", target = 175 }, 131, false) == "Tailoring", "target: list label")
      local oldPS2 = ns.PriceSource
      ns.PriceSource = function(item) return item == 2589 and 100 or nil end
      local tt = ns.TargetTotals({ mode = "cheap", reached = 40, gross = { [2589] = 10 }, items = { [2589] = 4 },
        vendor = {}, milestones = { [0] = { best = 50 } },
        alt = { mode = "profit", reached = 40, gross = { [2589] = 12 }, items = { [2589] = 6 }, milestones = { [0] = { best = 500 } } } },
        30, true)
      local a1, a2 = tt.routes[1], tt.routes[2]
      -- Resale unit by unit: SaleCap units at the AH, the rest at the merchant or disenchanted
      -- by a character of yours with enough Enchanting.
      do
        local oldCap, oldCtx = ns.SaleCap, ns.resaleCtx
        ns.Recipes[999811] = { 197, 20, 40, 1, 999812, 1, { 2589, 1 } }
        ns.ItemPrices[999812] = { 50, 200 }
        local oldPS3, oldDE = ns.PriceSource, ns.DisenchantEstimate
        ns.PriceSource = function(item) return ({ [2589] = 10, [999812] = 10000 })[item] end
        ns.DisenchantEstimate = function(item) return item == 999812 and 300 or nil end
        ns.SaleCap = function() return 3 end
        ns.resaleCtx = { deBy = function() return "Ench-Realm" end }
        local _, _, _, si = ns.ComputeNeeds(1, 10, { [999811] = true }, nil, {}, nil, "cheap")
        local s = si.sales[999812]
        assert(s and math.floor(s.ah + 0.5) == 3 and s.de > 0 and s.vendor == 0 and s.deBy == "Ench-Realm",
          "resale: 3 at the AH, the rest disenchanted")
        ns.resaleCtx = { deBy = function() return nil end }
        _, _, _, si = ns.ComputeNeeds(1, 10, { [999811] = true }, nil, {}, nil, "cheap")
        assert(si.sales[999812].de == 0 and si.sales[999812].vendor > 0, "resale: no enchanter = merchant")
        -- Sales volume: a fresh saleRates entry (any addon may fill it) wins, a stale one is ignored.
        ns.SaleCap = oldCap
        ComradeCraftDB.saleRates = { [999812] = { perDay = 2, t = time() }, [999813] = { perDay = 9, t = 1 } }
        assert(ns.SaleCap(999812) == 2 * 3 and ns.SaleCap(999813) == ns.DEFAULT_SALE_CAP,
          "sales volume: open saleRates slot, fresh only")
        ComradeCraftDB.saleRates = nil
        -- Budget: the route stops when the gold at hand (budget + earlier sales) runs out.
        ns.PriceSource = function(item) return item == 2589 and 10 or nil end -- product barely sells
        ns.ItemPrices[999812] = { 1, 4 }
        ns.resaleCtx = { budget = 25, deBy = function() return nil end }
        local _, bReached, _, bi = ns.ComputeNeeds(1, 10, { [999811] = true }, nil, {}, nil, "cheap")
        ns.resaleCtx = { deBy = function() return nil end }
        local _, fReached, _, fi = ns.ComputeNeeds(1, 10, { [999811] = true }, nil, {}, nil, "cheap")
        assert(fReached == 10 and fi.reason == nil and (fi.peak or 0) > 0, "budget: no limit reaches the target, peak known")
        assert(bReached < 10 and bi.reason == "budget" and bi.short > 0, "budget: stops when the gold runs out")
        ns.resaleCtx = { budget = 25, deBy = function() return nil end }
        local _, oReached = ns.ComputeNeeds(1, 10, { [999811] = true }, nil, { [2589] = 100 }, nil, "cheap")
        assert(oReached == 10, "budget: mats you already hold cost nothing")
        -- Group stock already includes your own bags: 5 owned + the same 5 in stock = 5 free.
        ns.resaleCtx = { deBy = function() return nil end }
        local _, _, _, si1 = ns.ComputeNeeds(1, 10, { [999811] = true }, nil, { [2589] = 5 }, nil, "cheap")
        local _, _, _, si2 = ns.ComputeNeeds(1, 10, { [999811] = true }, nil, { [2589] = 5 }, nil, "cheap", { [2589] = 5 })
        assert((si1.peak or 0) > 0 and math.abs((si1.peak or 0) - (si2.peak or 0)) < 1e-6,
          "budget: own stock not counted twice, peak " .. tostring(si1.peak) .. " vs " .. tostring(si2.peak))
        ns.SaleCap, ns.resaleCtx, ns.PriceSource, ns.DisenchantEstimate = oldCap, oldCtx, oldPS3, oldDE
        ns.Recipes[999811], ns.ItemPrices[999812] = nil, nil
      end
      assert(a1.brut == 1000 and a1.buy == 400 and a1.resale == 50 and a1.net == 380 and a1.netOk,
        "totals: net = to buy - resale + trainer, got " .. a1.net)
      assert(a2.brut == 1200 and a2.buy == 600 and a2.net == 100 and a2.noTrainer, "totals: other route")
      ns.PriceSource = oldPS2
      -- A rank step comes before the first step past the cap, warned when the level is too low.
      local fp = { skillLine = 197, rank = 70, max = 75 }
      local fc = { level = 5, known = { [197] = { [2963] = true } }, needs = { [197] = { name = "Tailoring",
        plan = { { spell = 2963, from = 75, to = 80, crafts = 5, subs = {} } }, rankCaps = { 75 },
        reached = 80, target = 80, cap = 75, items = {}, vendor = {}, gross = {}, milestones = {} } } }
      local fd = ns.DescribeNeed(fp, fc)
      assert(fd.steps[1].rankCap == 75 and fd.steps[1].warn and fd.steps[2].from == 75, "target: rank step + level warning")
      end
      local mt = ns.MilestoneRows(c.needs[197])
      local r1 = mt and mt.rows[1]
      assert(r1 and r1.from == 1 and r1.to == 75 and #r1.routes == 3 and r1.routes[1].mode == "cheap" and r1.routes[2].mode == "simple"
        and r1.routes[3].active and r1.routes[3].m and r1.routes[3].net == r1.routes[3].m.mats - r1.routes[3].m.best,
        "routes: milestone rows")
      local ro = ns.ResaleOptions(2996)
      assert(ro.vendor >= 0 and ro.ah == nil and ro.de == nil, "resale: no AH, cloth not disenchantable")
      -- Lesser Magic Wand: merchant 1s10, AH 1s49 -> 1s41 after the cut, minus a quarter of the 5c
      -- estimated deposit (5% of the sell price) = 1s40, over 1s10 + 10%: the AH wins.
      local oldPS = ns.PriceSource
      ns.PriceSource = function(i) return i == 11287 and 149 or nil end
      local rw = ns.ResaleOptions(11287)
      assert(rw.vendor == 110 and rw.deposit == 5 and math.abs(rw.ah - (149 * 0.95 - 1.25)) < 0.01
        and ns.BestResale(ns.ResaleOptions(11287)) > 110, "resale: 5% deposit, AH wins " .. tostring(rw.ah))
      ns.PriceSource = function(i) return i == 11287 and 118 or nil end
      assert(ns.BestResale(ns.ResaleOptions(11287)) == 110, "resale: AH under merchant + 10%, merchant wins")
      ns.PriceSource = function(i) return i == 11287 and 149 or nil end
      ns.LearnDeposit(11287, 130, 13)
      assert(ns.ResaleOptions(11287).deposit == 10 and ns.AuctionDeposit(11288) == 10, "resale: measured deposit")
      assert(ns.BestResale(ns.ResaleOptions(11287)) > 130, "resale: low measured deposit, AH wins")
      ns.PriceSource = function(i) return i == 11287 and 125 or nil end
      assert(ns.BestResale(ns.ResaleOptions(11287)) == 110, "resale: AH must beat the merchant by 10%")
      ns.PriceSource, ComradeCraftDB.deposits = oldPS, nil
      ComradeCraftDB.ui.sel = "Test-Realm"
      ComradeCraftDB.ui.tab = "plan"
      ns.RefreshWindow()
      ns.SetRouteMode("Test-Realm", "simple") -- whole pass + Plan tab with the simple route
      ns.RefreshWindow()
      do
      ns.UpdateNeeds(c, true) -- other routes: computed only when the comparison asks (lazy), then kept
      local ln = c.needs[197]
      local la = ln.alts == nil and ns.NeedAlts(ln)
      assert(la and #la == 2 and la[1].mode == "cheap" and la[2].mode == "profit" and ns.NeedAlts(ln) == la
        and ns.routeBan == nil, "simple: other routes computed on demand, cached")
      ns.RefreshWindow()
      local sn = c.needs[197]
      local smt = ns.MilestoneRows(sn)
      assert(sn.mode == "simple" and #sn.alts == 2 and ns.routeBan == nil and smt and #smt.rows[1].routes == 3
        and smt.rows[1].routes[2].active and #ns.TargetTotals(sn, 0, true).routes == 3, "simple: full pass, 3 routes compared")
      end
      ns.SetRouteMode("Test-Realm", "cheap")
      -- Collapse: a folded profession renders as one line in Plan and Can craft.
      ComradeCraftDB.ui.collapsed = { [197] = true }
      ns.RefreshWindow()
      ComradeCraftDB.ui.tab = "craft"
      ns.RefreshWindow()
      ComradeCraftDB.ui.tab, ComradeCraftDB.ui.collapsed = "plan", nil
      ns.RefreshWindow()

      -- Sources: LibProfessionDB npc ids + QuestieDB spawns; nearest friendly trainer gets the
      -- TomTom waypoint (same map as the player wins).
      local lib = LibStub("LibProfessionDB-1.0")
      local oldSrc = lib.GetRecipeSources
      lib.GetRecipeSources = function(_, spell)
        if spell == 3915 then return { trainer = { { id = 1, name = "Far" }, { id = 2, name = "Near" }, { id = 3, name = "Enemy" }, total = 5 } } end
      end
      LibQuestieDB = { Npc = {
        name = function(id) return "N" .. id end,
        friendlyToFaction = function(id) return id == 3 and "H" or "AH" end,
        spawns = function(id) return ({ [1] = { [12] = { { 10, 10 } } }, [2] = { [14] = { { 50, 52 } } }, [3] = { [14] = { { 50, 50 } } } })[id] end } }
      QuestieLoader = { ImportModule = function() return { GetUiMapIdByAreaId = function(_, a) return a + 1000 end } end }
      UnitFactionGroup = function() return "Alliance" end
      C_Map = { GetBestMapForUnit = function() return 1014 end,
        GetPlayerMapPosition = function() return { x = 0.5, y = 0.5 } end, GetAreaInfo = function(a) return "Zone" .. a end }
      local src = ns.RecipeSources(3915)
      assert(#src.trainer.list == 2 and src.trainer.list[1].name == "Near" and src.trainer.total == 5, "sources: friendly, nearest first")
      local wp
      TomTom = { AddWaypoint = function(_, m, x, y, o) wp = { m = m, x = x, y = y, title = o.title } end }
      assert(ns.WaypointRecipe(3915) and wp.m == 1014 and math.abs(wp.x - 0.5) < 1e-9, "sources: waypoint on the nearest")
      local tl = {}
      ns.AddSourceLines({ AddLine = function(_, l) tl[#tl + 1] = l end, AddDoubleLine = function(_, l, r) tl[#tl + 1] = l .. "=" .. r end }, 3915)
      assert(table.concat(tl, "|"):find("Near (Zone14 50, 52)", 1, true) and table.concat(tl, "|"):find("and 3 more", 1, true),
        "sources: tooltip " .. table.concat(tl, "|"))
      -- Next rank: Cooking at 150 -> the Expert Cookbook (skill 125) from its vendor or the AH.
      local ra = ns.RankAdvice({ skillLine = 185, rank = 150, max = 150 })
      assert(ra and ra.entries[1] and ra.entries[1].item == 16072 and ra.entries[1].detail:find("125", 1, true),
        "rank: expert cookbook " .. tostring(ra and ra.entries[1] and ra.entries[1].detail))
      local rb = ns.RankAdvice({ skillLine = 197, rank = 150, max = 150 })
      assert(rb and rb.entries[1] and rb.entries[1].kind == "trainer" and rb.entries[1].label == "Georgio Bolero"
        and rb.notes[1]:find("trainer", 1, true), "rank: primary from a trainer")
      assert(ns.RankAdvice({ skillLine = 185, rank = 225, max = 225 }).notes[1]:find("Questie", 1, true), "rank: artisan needs Questie")
      -- With QuestieDB: the quest needing Cooking 225, for our faction, nearest giver; waypoint on click.
      LibQuestieDB = { Enum = { factionRaceMasks = { Alliance = 1, Horde = 2 } },
        Quest = { GetAllIds = function() return { 10, 11, 12 } end,
          requiredSkill = function(id) return ({ [10] = { 185, 225 }, [11] = { 185, 225 }, [12] = { 197, 225 } })[id] end,
          requiredRaces = function(id) return id == 11 and 2 or 0 end,
          name = function(id) return "Q" .. id end, requiredLevel = function() return 35 end,
          startedBy = function() return { { 8125 } } end },
        Npc = { name = function() return "Dirge" end, friendlyToFaction = function() return "AH" end,
          spawns = function() return { [440] = { { 52, 28 } } } end } }
      UnitFactionGroup = function() return "Alliance" end
      local rq2 = ns.RankAdvice({ skillLine = 185, rank = 225, max = 225 })
      assert(rq2.entries[1] and rq2.entries[1].kind == "quest" and rq2.entries[1].label == "Q10" and #rq2.entries == 1
        and rq2.entries[1].detail:find("Dirge", 1, true), "rank: artisan quest found " .. tostring(rq2.entries[1] and rq2.entries[1].detail))
      LibQuestieDB, UnitFactionGroup = nil, nil
      assert(ns.DescribeNeed({ skillLine = 185, rank = 150, max = 150 }, { known = { [185] = {} } }).rank, "rank: shown at the cap")
      -- A visited trainer (exact position) beats the capped LibProfessionDB list.
      ComradeCraftDB.trainerSpots = { [5482] = { name = "Stephen Ryback", line = 197, map = 1014, x = 51, y = 51 } }
      ComradeCraftDB.trainer = ComradeCraftDB.trainer or {}
      local src2 = ns.RecipeSources(3915)
      assert(src2.trainer.list[1].name == "Stephen Ryback" and src2.trainer.list[1].visited, "sources: visited trainer first")
      ComradeCraftDB.trainerSpots = nil
      lib.GetRecipeSources, LibQuestieDB, QuestieLoader, TomTom, C_Map, UnitFactionGroup = oldSrc, nil, nil, nil, nil, nil

      -- Shopping: biggest need first; Auctionator list built from exact search terms.
      local si = ns.ShoppingItems({ items = { [2589] = 5, [2320] = 9, [2996] = 0 } })
      assert(#si == 2 and si[1].item == 2320 and si[2].n == 5, "shopping: sorted, zero dropped")
      assert(not ns.CanExportShopping(), "shopping: no Auctionator")
      local made
      Auctionator = { API = { v1 = {
        ConvertToSearchString = function(_, t) return '"' .. t.searchString .. '";;;;;;;;;;;;;' .. t.quantity end,
        CreateShoppingList = function(_, name, list) made = { name = name, list = list } end } } }
      local nn = ns.ExportShopping("Test-Realm", 197)
      assert(nn and nn > 0 and made.name == "ComradeCraft: Tailoring" and made.list[1]:find('"Item', 1, true),
        "shopping: exported " .. tostring(nn))
      SlashCmdList.COMRADECRAFT("shop tail")
      -- TSM: search text with exact names and max quantities; odd names skipped.
      local ts, tskip = ns.TSMSearchString({ { item = 1, n = 124 }, { item = 2, n = 60 }, { item = 3, n = 1 }, { item = 4, n = 2 } },
        function(id) return ({ "Linen Cloth", "Wool Cloth", "A/B" })[id] end)
      assert(ts == "Linen Cloth/exact/x124;Wool Cloth/exact/x60" and tskip == 2, "tsm search text: " .. ts)
      -- TSM group: unique path per import; import text; stale = all bought, or replaced.
      local gp = ns.TSMGroupPath("Vez", "Tailoring", 80, 125)
      assert(gp == "ComradeCraft`Vez`Tailoring 80-125", "tsm group path")
      assert(ns.TSMGroupString(gp, { { item = 2589 }, { item = 2320 } }) == "group:" .. gp .. ",i:2589,i:2320", "tsm group text")
      local stale = ns.TSMStaleGroups({
        ["ComradeCraft`Vez`Tailoring 80-125"] = { 2589 },   -- replaced by 95-125
        ["ComradeCraft`Vez`Tailoring 95-125"] = { 2589 },   -- current
        ["ComradeCraft`Vez`Cooking 1-50"] = { 2672 },       -- all bought
        ["Other`Group"] = { 1 },
      }, function(_, _, id) return id == 2589 end)
      assert(#stale == 2 and stale[1].path:find("Cooking") and stale[1].reason == "done"
        and stale[2].path:find("80%-125") and stale[2].reason == "replaced", "tsm stale groups")
      TSM_API = {}
      ns.ShoppingAction("Test-Realm", 197)
      assert(ComradeCraftCopyFrame and ComradeCraftCopyFrame.search.value:find("/exact/x", 1, true)
        and ComradeCraftCopyFrame.group.value:find("^group:ComradeCraft`Test`Tailoring %d+%-%d+,i:"), "tsm: copy window "
        .. tostring(ComradeCraftCopyFrame and ComradeCraftCopyFrame.group.value))
      TSM_API = nil
      -- Step panel: opens with the profession window, shows the first step; bags allow N crafts.
      assert(ns.CraftableNow(2963, { [2589] = 7 }) == 3 and ns.CraftableNow(2963, {}) == 0, "craftable now")
      -- (market-value plan here: under "group", the 20 owned linen make bolts free, no learn step first)
      ComradeCraftDB.settings.groupObjective = "solo"
      ns.UpdateNeeds(c)
      f.onEvent(f, "TRADE_SKILL_LIST_UPDATE")
      assert(ns.openLine == 197, "tracker: open line " .. tostring(ns.openLine))
      f.onEvent(f, "TRADE_SKILL_SHOW")
      assert(ComradeCraftTracker and ComradeCraftTracker:IsShown(), "tracker: shown")
      assert(ComradeCraftTracker.title.text:find("Tailoring", 1, true), "tracker: title " .. tostring(ComradeCraftTracker.title.text))
      assert(ComradeCraftTracker.entries[1].entry ~= nil, "tracker: first step entries")
      -- Craft queue: bolts first (bags hold linen), one click crafts the batch.
      -- Craft queue: a recipe still to learn blocks it; otherwise the first batch the bags
      -- allow (enchants are done by hand); one click sends that batch.
      local cq = ns.CraftQueue(c, c.professions.Tailoring, "step")
      local nq, blk = ns.NextCraft(cq)
      assert(cq[1].learn and nq == nil and blk == cq[1], "queue: learn first blocks")
      ComradeCraftDB.settings.groupObjective = nil
      local pick = ns.NextCraft({ { spell = 1, n = 5, ready = 0 }, { spell = 2, n = 3, ready = 3, enchant = true },
        { spell = 3, n = 4, ready = 2 } })
      assert(pick and pick.spell == 3, "queue: first ready non-enchant")
      local crafted
      C_TradeSkillUI.CraftRecipe = function(spell, n) crafted = { spell, n } end
      ComradeCraftTracker.next = { spell = 2963, ready = 2 }
      ComradeCraftTracker.craft.scripts.OnClick(ComradeCraftTracker.craft)
      assert(crafted and crafted[1] == 2963 and crafted[2] == 2, "queue: craft next sends the batch")
      ComradeCraftDB.settings.queueExtent = "milestone"
      ns.RefreshTracker()
      ComradeCraftDB.settings.queueExtent = nil
      -- A step with an intermediate: the bags line is about the bolts, not the vest.
      local sc = { bags = { [2589] = 4 }, known = { [197] = { [2963] = true, [2385] = true } },
        professions = { Tailoring = { skillLine = 197, rank = 1, max = 10 } } }
      ns.UpdateNeeds(sc)
      local fe
      for _, e in ipairs(ns.DescribeNeed(sc.professions.Tailoring, sc).steps[1].entries) do
        if e.kind == "craft" and not e.stock then fe = e break end
      end
      assert(fe and fe.spell == 2963 and ns.CraftableNow(fe.spell, sc.bags) == 2, "tracker: first craft is the bolt")
      SlashCmdList.COMRADECRAFT("tracker")
      assert(ComradeCraftDB.settings.tracker == false, "tracker: toggled off")
      assert(not ns.TrackerOn() and #ns.SkillupStatsLines() >= 1, "manage: tracker state, stats lines")
      -- Help view renders; the tour: Skip hides it for the session only, finishing marks it done.
      ComradeCraftDB.ui.sel = "help"
      ns.RefreshWindow()
      ComradeCraftDB.ui.sel = "group"
      ComradeCraftDB.settings.tutorialDone = nil
      ns.StartTutorial(true)
      local tour = ComradeCraftTour
      tour.skip.scripts.OnClick(tour.skip)
      assert(not ComradeCraftDB.settings.tutorialDone and not tour:IsShown(), "tour: skip")
      ns.StartTutorial()
      assert(not tour:IsShown(), "tour: skipped stays hidden this session")
      ns.StartTutorial(true)
      for _ = 1, 5 do tour.next.scripts.OnClick(tour.next) end
      assert(ComradeCraftDB.settings.tutorialDone == true and not tour:IsShown(), "tour: done after the last card")
      SlashCmdList.COMRADECRAFT("tracker")
      f.onEvent(f, "TRADE_SKILL_CLOSE")
      assert(not ComradeCraftTracker:IsShown() and ns.openLine == nil, "tracker: hidden on close")
      Auctionator = nil

      -- Sync, simulated with a captured transport: privacy by default, mutual add, cleaning.
      local sent = {}
      ns.Sync.transport = function(text, dist, target)
        sent[#sent + 1] = { msg = ns.Sync.Decode(text), dist = dist, target = target }
      end
      IsInGuild = function() return true end
      IsInInstance = function() return false end
      Ambiguate = function(n) return n end
      local rt = ns.Sync.Decode(ns.Sync.Encode({ t = "H", x = { 1, "a" } }))
      assert(rt and rt.t == "H" and rt.x[2] == "a", "sync: encode/decode roundtrip")
      local cnt = 0
      for _ in pairs(ns.Sync.Hello().c) do cnt = cnt + 1 end
      assert(cnt == 0, "sync: no character leaves unless shared")
      sent = {}
      ns.Sync.Announce()
      assert(#sent == 1 and sent[1].dist == "GUILD" and sent[1].msg.t == "P" and sent[1].msg.c == nil,
        "sync: login sends only a presence ping to the guild")
      local function From(msg, sender) ns.Sync.OnMessage(ns.Sync.Encode(msg), "WHISPER", sender) end
      sent = {}
      From({ t = "P", v = 1, id = "peerVez" }, "Vez")
      local pv = ComradeCraftDB.peers.peerVez
      assert(pv and not pv.included and #sent == 0, "sync: a ping makes a suggestion, no reply")
      local vezHello = { t = "H", v = 1, id = "peerVez", c = { ["Vez-Realm"] = { u = 100, cl = "DRUID", lv = 20,
        p = { [197] = { 50, 75, "Tailoring" } } }, ["bad|key"] = { u = 1 } } }
      From(vezHello, "Vez")
      assert(pv.asked and not next(pv.chars), "sync: hello from a player we did not add: stub only")
      assert(#sent == 0, "sync: no reply to a player we did not add")
      c.shared = true
      From({ t = "R", v = 1, id = "peerVez", k = { "Test-Realm" } }, "Vez")
      assert(#sent == 0, "sync: requests from non-added players are refused")
      ns.Sync.Include("peerVez")
      assert(sent[1] and sent[1].msg.t == "H" and sent[1].msg.c["Test-Realm"] and sent[1].target == "Vez",
        "sync: adding whispers our shared summaries")
      vezHello.r = true -- their answer to our HELLO
      From(vezHello, "Vez")
      assert(pv.chars["Vez-Realm"] and not pv.chars["bad|key"], "sync: hello stored, bad key dropped")
      assert(sent[2] and sent[2].msg.t == "R" and sent[2].msg.k[1] == "Vez-Realm", "sync: adding requests their data")
      sent = {}
      From({ t = "D", v = 1, id = "peerVez", key = "Vez-Realm", rec = { class = "DRUID", level = 20, updated = 100,
        professions = { Tailoring = { rank = 1, max = 75, skillLine = 197 } }, known = { [197] = { 2963, 999999 } },
        owned = { [2589] = 3, [123456789] = 5 } } }, "Vez")
      local vr = ComradeCraftDB.remote["Vez-Realm"]
      assert(vr and vr.known[197][2963] and not vr.known[197][999999], "sync: unknown spell dropped")
      assert(vr.bags[2589] == 3 and not vr.bags[123456789], "sync: unknown item dropped")
      assert(ns.AllChars()["Vez-Realm"] and vr.needs and vr.needs[197], "sync: remote character visible with needs")
      From({ t = "R", v = 1, id = "peerVez", k = { "Test-Realm", "Nope-Realm" } }, "Vez")
      assert(#sent == 1 and sent[1].msg.t == "D" and sent[1].msg.key == "Test-Realm", "sync: added player gets data")
      -- Craft requests: ours goes to Vez and is re-sent until Vez's addon acknowledges it; Vez's
      -- answer updates our copy; theirs for our character lands in our list; bad ones are dropped.
      local function OfType(t)
        local out = {}
        for _, m in ipairs(sent) do if m.msg.t == t then out[#out + 1] = m end end
        return out
      end
      GetServerTime = function() return 1000 end
      sent = {}
      local rq = ns.Requests.Create("Vez-Realm", 2963, 3, "for my vest")
      local q1 = OfType("Q")[1]
      assert(rq and q1 and q1.target == "Vez" and q1.msg.q.qty == 3 and q1.msg.q.note == "for my vest", "requests: sent to Vez")
      sent = {}
      From({ t = "P", v = 1, id = "peerVez" }, "Vez")
      assert(#OfType("Q") == 1, "requests: not acknowledged -> re-sent when Vez shows up")
      From({ t = "A", v = 1, id = "peerVez", rid = rq.id, u = rq.updated }, "Vez")
      assert(rq.acked == rq.updated, "requests: acknowledged")
      sent = {}
      From({ t = "Q", v = 1, id = "peerVez", q = { rid = rq.id, from = "Test-Realm", to = "Vez-Realm", spell = 2963,
        qty = 3, status = "accepted", u = 1005 } }, "Vez")
      assert(rq.status == "accepted" and OfType("A")[1] and OfType("A")[1].msg.rid == rq.id, "requests: answer applied, acked")
      From({ t = "Q", v = 1, id = "peerVez", q = { rid = "vz-1", from = "Vez-Realm", to = "Test-Realm", spell = 2963,
        qty = 2, status = "pending", u = 1000 } }, "Vez")
      From({ t = "Q", v = 1, id = "peerVez", q = { rid = "vz-2", from = "Vez-Realm", to = "Other-Realm", spell = 2963,
        qty = 2, status = "pending", u = 1000 } }, "Vez")
      From({ t = "Q", v = 1, id = "peerVez", q = { rid = "vz-3", from = "Vez-Realm", to = "Test-Realm", spell = 999999,
        qty = 2, status = "pending", u = 1000 } }, "Vez")
      local rqs = ComradeCraftDB.requests
      assert(rqs["vz-1"] and ns.Requests.Role(rqs["vz-1"]) == "crafter" and not rqs["vz-2"] and not rqs["vz-3"],
        "requests: only valid ones for our characters")
      assert(ns.Requests.OpenCount() == 1, "requests: one to answer")
      assert(rqs["vz-1"].item == ns.Recipes[2963][5], "requests: item set from our table")
      -- A request for a character we do not have: acknowledged and declined (no endless resend).
      sent = {}
      From({ t = "Q", v = 1, id = "peerVez", q = { rid = "vz-4", from = "Vez-Realm", to = "Nobody-Realm", spell = 2963,
        qty = 1, status = "pending", u = 1000 } }, "Vez")
      assert(OfType("A")[1] and OfType("Q")[1] and OfType("Q")[1].msg.q.status == "declined", "requests: foreign target declined")
      -- Escape codes rejected; roles enforced (Vez cannot mark our request cancelled-by-us states).
      assert(ns.Requests.Clean({ rid = "x", from = "A|cffff0000", to = "B", spell = 2963, qty = 1, status = "pending", u = 1 }) == nil,
        "requests: escape codes rejected")
      From({ t = "Q", v = 1, id = "peerVez", q = { rid = "vz-1", from = "Vez-Realm", to = "Test-Realm", spell = 2963,
        qty = 2, status = "done", u = 2000 } }, "Vez")
      assert(rqs["vz-1"].status == "pending", "requests: requester cannot mark done")
      -- Mail helper attaches the crafted bolts of an accepted request from Vez.
      rqs["vz-1"].status = "accepted"
      local bolt = ns.Recipes[2963][5]
      local me = ns.CharData()
      local savedBolt = me.bags[bolt]
      me.bags[bolt] = 5
      local gotBolt
      for _, g in ipairs(ns.Mail.ItemsFor("Vez-Realm")) do if g.item == bolt then gotBolt = g.n end end
      assert(gotBolt == 2, "requests: mail attaches the 2 crafted bolts, got " .. tostring(gotBolt))
      me.bags[bolt] = savedBolt
      rqs["vz-1"].status = "pending"
      ComradeCraftDB.ui.sel = "requests"
      ns.RefreshWindow()
      sent = {}
      ns.Requests.Set("vz-1", "done")
      local q2 = OfType("Q")[1]
      assert(q2 and q2.msg.q.status == "done" and q2.target == "Vez", "requests: crafter's answer sent back")
      ns.Requests.ShowDialog("Vez-Realm", 2963)
      ComradeCraftRequestDialog.qty.text = "4"
      sent = {}
      ComradeCraftRequestDialog.send.scripts.OnClick(ComradeCraftRequestDialog.send)
      assert(OfType("Q")[1] and OfType("Q")[1].msg.q.qty == 4, "requests: dialog sends")
      -- By mail (opt-in): subject round-trips; the crafter's inbox scan adds it once, only when on.
      local subj = ns.Requests.MailSubject({ spell = 2963, qty = 3, id = "abc-1700000000-1234" })
      local sp, sq, sr = ns.Requests.ParseSubject(subj)
      assert(#subj <= 64 and sp == 2963 and sq == 3 and sr == "abc-1700000000-1234", "requests: mail subject " .. subj)
      GetInboxNumItems = function() return 1 end
      GetInboxHeaderInfo = function() return nil, nil, "Vez", "[CC:2963:2:vz-mail-1] Bolt" end
      f.onEvent(f, "MAIL_INBOX_UPDATE")
      assert(not rqs["vz-mail-1"], "requests: mail mode off by default")
      ComradeCraftDB.settings.mailRequests = true
      f.onEvent(f, "MAIL_INBOX_UPDATE")
      f.onEvent(f, "MAIL_INBOX_UPDATE")
      assert(rqs["vz-mail-1"] and rqs["vz-mail-1"].to == "Test-Realm" and rqs["vz-mail-1"].from == "Vez-Realm"
        and rqs["vz-mail-1"].qty == 2, "requests: inbox request added once")
      ComradeCraftDB.settings.mailRequests, GetInboxNumItems, GetInboxHeaderInfo = nil, nil, nil
      -- Alerts: each fires once; upgrade alerts are opt-in and offer to ask for the craft.
      local notes = {}
      local origNotify = ns.Alerts.Notify
      ns.Alerts.Notify = function(t) notes[#notes + 1] = t origNotify(t) end
      local me = ns.CharData()
      GetTime = function() return 500 end
      GetSpellCooldown = function(spell) if spell == 2963 then return 490, 3600 end return 0, 0 end
      me.known = me.known or {}
      me.known[197] = me.known[197] or {}
      me.known[197][2963] = true
      ns.Alerts.ScanCooldowns()
      assert(me.cooldowns[2963] == 1000 + 3590, "alerts: cooldown ready time " .. tostring(me.cooldowns[2963]))
      ns.Alerts.CheckCooldowns() -- first run seeds silently (nothing ready yet)
      me.cooldowns[2963] = 900
      ns.Alerts.CheckCooldowns()
      ns.Alerts.CheckCooldowns()
      assert(#notes == 1 and notes[1].title:find("Cooldown ready", 1, true), "alerts: cooldown announced once")
      -- Combat: secret numbers cannot be compared; the scan keeps the old value, no error.
      issecretvalue = function() return true end
      ns.Alerts.ScanCooldowns()
      assert(me.cooldowns[2963] == 900, "alerts: secret cooldown skipped")
      InCombatLockdown = function() return true end
      issecretvalue = nil
      ns.Alerts.ScanCooldowns()
      assert(me.cooldowns[2963] == 900, "alerts: no cooldown scan in combat")
      InCombatLockdown = nil
      do -- Shared transmute category: Arcanite's 47 h lock must not become Elemental Fire's length.
        local savedKnown, savedLen = me.known[171], ComradeCraftDB.cooldownLength
        me.known[171], ComradeCraftDB.cooldownLength = { [17187] = true, [25146] = true }, nil
        GetSpellCooldown = function(spell) if spell == 17187 or spell == 25146 then return 490, 169200 end return 0, 0 end
        ns.Alerts.ScanCooldowns()
        local len = ComradeCraftDB.cooldownLength
        assert(me.cooldowns[25146] == me.cooldowns[17187] and not len[25146] and not len[17187],
          "alerts: shared lock sets readyAt, not lengths")
        GetTime = function() return 490 end
        f.onEvent(f, "UNIT_SPELLCAST_SUCCEEDED", "player", "g", 17187)
        GetTime = function() return 500 end
        ns.Alerts.ScanCooldowns()
        assert(len[17187] == 169200 and not len[25146], "alerts: length recorded for the cast spell only")
        me.known[171], ComradeCraftDB.cooldownLength = savedKnown, savedLen
        me.cooldowns[17187], me.cooldowns[25146] = nil, nil
      end
      GetSpellCooldown, GetTime, InCombatLockdown = nil, nil, nil
      -- Keep: at a merchant, bag items another character needs; after a sale, a Buy back offer.
      local other = { needs = { [197] = { name = "Tailoring", items = { [2589] = 12 } } } }
      ComradeCraftDB.chars["Mira-Realm"] = other
      me.bags = { [2589] = 30, [159] = 5 }
      local before = #notes
      ns.Alerts.CheckKeep()
      assert(#notes == before + 1 and notes[#notes].title == "Keep for your group", "keep: notice at the merchant")
      local mira
      for _, w in ipairs(ns.Alerts.Wanted(2589)) do if w.name == "Mira" then mira = w.n end end
      assert(mira == 12, "keep: who needs it " .. tostring(mira))
      assert(#ns.Alerts.Wanted(159) == 0, "keep: unneeded item")
      local bb = {}
      GetNumBuybackItems = function() return #bb end
      GetBuybackItemLink = function(i) return bb[i] end
      local bought
      BuybackItem = function(i) bought = i end
      ns.Alerts.CheckBuyback(true)
      bb = { "|cffffffff|Hitem:2589::|h[Linen Cloth]|h|r" }
      ns.Alerts.CheckBuyback()
      local bn = notes[#notes]
      assert(#notes == before + 2 and bn.buttons and bn.buttons[1][1] == "Buy back", "keep: buy back offer")
      bn.buttons[1][2]()
      assert(bought == 1, "keep: buy back clicks the right slot")
      ns.Alerts.CheckBuyback()
      assert(#notes == before + 2, "keep: one offer per sale")
      ComradeCraftDB.chars["Mira-Realm"], me.bags = nil, nil
      GetNumBuybackItems, GetBuybackItemLink, BuybackItem = nil, nil, nil
      -- mats: no alert on the first look, one when the next craft becomes ready
      local origQ, origN = ns.CraftQueue, ns.NextCraft
      local readyNow = false
      ns.CraftQueue = function() return {} end
      ns.NextCraft = function() if readyNow then return { spell = 2963, n = 2, ready = 2, item = 2996, label = "Bolt" } end end
      notes = {}
      ns.Alerts.CheckMats()
      readyNow = true
      ns.Alerts.CheckMats()
      ns.Alerts.CheckMats()
      assert(#notes == 1 and notes[1].title:find("mats ready", 1, true), "alerts: mats ready once")
      ns.CraftQueue, ns.NextCraft = origQ, origN
      -- upgrade (opt-in): Vez knows Bolt of Linen; pretend it is an upgrade for us
      local origUp = ns.UpgradeFor
      ns.UpgradeFor = function(item) if item == ns.Recipes[2963][5] then return true, 7, "pawn" end end
      notes = {}
      ns.Alerts.CheckUpgrades()
      assert(#notes == 0, "alerts: upgrade alert off by default")
      ns.Alerts.Set("upgrade", true)
      ns.Alerts.CheckUpgrades()
      ns.Alerts.CheckUpgrades()
      assert(#notes == 1 and notes[1].title:find("Vez", 1, true) and notes[1].text:find("+7", 1, true), "alerts: upgrade once")
      ComradeCraftRequestDialog:Hide()
      notes[1].buttons[1][2]()
      assert(ComradeCraftRequestDialog:IsShown(), "alerts: Ask for it opens the request dialog")
      ns.UpgradeFor, ns.Alerts.Notify = origUp, origNotify
      ns.Alerts.Set("upgrade", false)
      ComradeCraftDB.ui.sel = "manage"
      ns.RefreshWindow()
      for _, r in pairs(rqs) do r.acked = r.updated end -- (as if Vez acknowledged: later tests count messages)
      GetServerTime = nil
      c.shared = nil
      sent = {}
      From({ t = "R", v = 1, id = "peerVez", k = { "Test-Realm" } }, "Vez")
      assert(#sent == 0, "sync: unshared character never sent")
      From({ t = "D", v = 1, id = "peerVez", key = "Test-Realm", rec = { class = "MAGE" } }, "Vez")
      assert(not ComradeCraftDB.remote["Test-Realm"], "sync: our own characters cannot be overwritten")
      assert(ns.Sync.CleanRecord({ class = "<b>" }).class == nil, "sync: bad class rejected")
      ComradeCraftDB.ui.sel = "group"
      ns.RefreshWindow()
      IsInInstance = function() return true end
      sent = {}
      ns.Sync.AnnounceToGroup()
      assert(#sent == 0 and ns.Sync.QueueSize() == 1, "sync: queued inside an instance")
      IsInInstance = function() return false end
      f.onEvent(f, "ZONE_CHANGED_NEW_AREA")
      assert(#sent == 1 and ns.Sync.QueueSize() == 0, "sync: flushed after leaving")
      -- They upgrade "Vez" to "Vez Ironcrest": your kit target and favorite follow the new key.
      ComradeCraftDB.remote["Vez-Realm"].localTargets = { [197] = 60 }
      ComradeCraftDB.favorites = ComradeCraftDB.favorites or {}
      ComradeCraftDB.favorites["Vez-Realm"] = true
      ComradeCraftDB.requests = ComradeCraftDB.requests or {}
      ComradeCraftDB.requests["rn-1"] = { id = "rn-1", from = "Test-Realm", to = "Vez-Realm", spell = 2963, qty = 1,
        status = "pending", updated = 1 }
      c.reserved = { [2589] = { to = "Vez-Realm", qty = 3, t = 1 } }
      ComradeCraftDB.shopLists = ComradeCraftDB.shopLists or {}
      ComradeCraftDB.shopLists["Vez-Realm:197"] = "Tailoring"
      From({ t = "H", v = 1, id = "peerVez", c = { ["Vez Ironcrest-Realm"] = { u = time() + 60, cl = "DRUID", lv = 20 } } }, "Vez")
      local vi = ComradeCraftDB.remote["Vez Ironcrest-Realm"]
      assert(vi and vi.localTargets and vi.localTargets[197] == 60 and not ComradeCraftDB.remote["Vez-Realm"]
        and ComradeCraftDB.favorites["Vez Ironcrest-Realm"] and not ComradeCraftDB.favorites["Vez-Realm"],
        "sync: a first-name key upgraded to the full name keeps your target and favorite")
      assert(ComradeCraftDB.requests["rn-1"].to == "Vez Ironcrest-Realm" and c.reserved[2589].to == "Vez Ironcrest-Realm"
        and ComradeCraftDB.shopLists["Vez Ironcrest-Realm:197"] and not ComradeCraftDB.shopLists["Vez-Realm:197"],
        "rename: requests, reservations and shopping lists follow")
      do
      local lateQ = ns.Requests.Clean({ rid = "rn-2", from = "Vez-Realm", to = "Test-Realm", spell = 2963, qty = 1,
        status = "pending", u = 5 })
      local lateR = ns.Sync.CleanRecord({ class = "DRUID", reserved = { [2589] = { t = "Vez-Realm", q = 2 } } })
      assert(lateQ.from == "Vez Ironcrest-Realm" and lateR.reserved[2589].to == "Vez Ironcrest-Realm",
        "rename: data arriving later with the old name lands on the new one")
      end
      ComradeCraftDB.requests["rn-1"], c.reserved, ComradeCraftDB.shopLists["Vez Ironcrest-Realm:197"] = nil, nil, nil
      From({ t = "D", v = 1, id = "peerVez", key = "Vez Ironcrest-Realm", rec = { class = "DRUID", updated = time() + 60 } }, "Vez")
      assert(ComradeCraftDB.remote["Vez Ironcrest-Realm"].localTargets[197] == 60, "sync: target kept when their record arrives")
      assert(ns.Sync.UpgradedKey("Wo-R", { ["Wo A-R"] = {}, ["Wo B-R"] = {} }, {}) == nil
        and ns.Sync.UpgradedKey("Wo-R", { ["Wox A-R"] = {} }, {}) == nil, "sync: ambiguous or other first name: no rename")
      ComradeCraftDB.favorites["Vez Ironcrest-Realm"] = nil
      From({ t = "H", v = 1, id = "peerVez", c = {} }, "Vez")
      assert(not ComradeCraftDB.remote["Vez-Realm"] and not ComradeCraftDB.remote["Vez Ironcrest-Realm"],
        "sync: a character they stop sharing disappears")
      ns.Sync.Exclude("peerVez")
      assert(not ns.AllChars()["Vez-Realm"], "sync: excluded peer hidden")
      ns.RefreshWindow()

      -- Specialization: Classic talent tabs (name, icon, points) and Wrath shape (id, name, desc, icon, points).
      GetNumTalentTabs = function() return 3 end
      GetTalentTabInfo = function(t) return ({ "Arcane", "Fire", "Frost" })[t], "icon" .. t, ({ 2, 0, 14 })[t] end
      assert(ns.ScanSpec() == "Frost", "spec: classic shape")
      GetTalentTabInfo = function(t) return t, ({ "Balance", "Feral Combat", "Restoration" })[t], "", "i", ({ 0, 11, 3 })[t] end
      assert(ns.ScanSpec() == "Feral Combat", "spec: wrath shape")
      ns.ScanAll()
      assert(c.spec == "Feral Combat", "spec stored")
      assert(ns.Sync.CleanSummary({ sp = "Frost", p = {} }).sp == "Frost", "spec synced")
      GetNumTalentTabs, GetTalentTabInfo = nil, nil

      -- Manage view and filters render; the profession filter hides other professions.
      ComradeCraftDB.ui.sel = "manage"
      ns.RefreshWindow()
      ComradeCraftDB.ui.sel, ComradeCraftDB.ui.tab = "Test-Realm", "plan"
      ComradeCraftDB.ui.prof = 197
      ns.RefreshWindow()
      ComradeCraftDB.ui.prof = 333 -- not a profession of anyone: reset to all
      ComradeCraftDB.ui.sel = "group"
      ns.RefreshWindow()
      assert(ComradeCraftDB.ui.prof == nil, "filter: unknown profession resets to all")
      ComradeCraftDB.ui.hideGathering = false
      ns.RefreshWindow()
      ComradeCraftDB.ui.hideGathering = nil

      -- Group supply: spare = owned - own planned use; the asker is left out.
      local saved2 = ComradeCraftDB.chars
      ComradeCraftDB.chars = {
        ["A-R"] = { bags = { [2592] = 50 }, needs = { [197] = { gross = { [2592] = 20 }, items = {} } } },
        ["B-R"] = { bags = { [2592] = 5 }, bank = { [2592] = 5 }, needs = { [197] = { gross = { [2592] = 30 }, items = { [2592] = 20 } } } },
      }
      local tot, who = ns.GroupSupply(2592, "B-R")
      assert(tot == 30 and who[1].key == "A-R" and who[1].n == 30, "supply: A spares 30, B excluded")
      assert(ns.Surplus(ComradeCraftDB.chars["B-R"], 2592) == 0, "supply: B uses all its stock")
      local tt2 = { AddLine = function() end, Show = function() end, lines = {} }
      tt2.AddDoubleLine = function(self, l, r) self.lines[#self.lines + 1] = l .. "|" .. r end
      ns.AddNeeds(tt2, 2592)
      assert(tt2.lines[#tt2.lines]:find("A 30", 1, true), "supply: tooltip line, got " .. tostring(tt2.lines[#tt2.lines]))
      -- Give list: A's 30 spare go to B (needs 20, step 1), the rest to nobody.
      ComradeCraftDB.chars["B-R"].needs[197].when = { [2592] = 1 }
      ComradeCraftDB.chars["B-R"].needs[197].name = "Tailoring"
      local give = ns.GiveList("A-R")
      assert(#give == 1 and give[1].to == "B-R" and give[1].n == 20 and give[1].step == 1, "give: 20 to B, now")
      assert(#ns.GiveList("B-R") == 0, "give: B has no spare")
      -- Minimap summary and group view with a give list render without error.
      local mt = { AddLine = function() end, AddDoubleLine = function() end }
      local oldKey = ns.CharKey
      ns.CharKey = function() return "A-R" end
      ns.MinimapSummary(mt)
      ComradeCraftDB.ui.sel = "group"
      ns.RefreshWindow()
      ns.CharKey = oldKey
      ComradeCraftDB.chars = saved2
      -- Shared calibration: an added peer's skill-up totals count, a non-added one does not.
      ComradeCraftDB.skillups = { raw = {}, colors = { green = { n = 30, gained = 10, expected = 15 } } }
      ComradeCraftDB.peers.calib = { included = true, skillups = ns.Sync.CleanSkillups({ green = { 30, 20, 15 } }) }
      ComradeCraftDB.peers.other = { included = false, skillups = { green = { n = 100, gained = 0, expected = 50 } } }
      assert(ns.Calibration("green") == 1, "calibration: 60 crafts, 30 gained / 30 expected")
      assert(next(ns.Sync.CleanSkillups({ green = { 10, 50, 5 }, purple = { 1, 1, 1 } })) == nil,
        "calibration: gained > n and unknown colors rejected")
      ComradeCraftDB.peers.calib, ComradeCraftDB.peers.other, ComradeCraftDB.skillups = nil, nil, nil

      -- Mail: Vez needs 15 linen; our bags hold two stacks of 10. Expect a whole stack, then a
      -- split of 5, attached to free slots; recipient and subject filled; nothing sent.
      local saved3 = ComradeCraftDB.chars
      ComradeCraftDB.chars = {
        ["Test-Realm"] = { bags = { [2589] = 20 } },
        ["Vez Stone-Realm"] = { needs = { [197] = { name = "T", items = { [2589] = 15 }, when = { [2589] = 1 } } } },
      }
      local slots = { [1] = { itemID = 2589, stackCount = 10 }, [2] = { itemID = 2589, stackCount = 10 } }
      local attached, cursor, ops = {}, nil, {}
      local oldC = C_Container
      C_Container = {
        GetContainerNumSlots = function(bag) return bag == 0 and 2 or 0 end,
        GetContainerItemInfo = function(bag, slot) return bag == 0 and slots[slot] or nil end,
        PickupContainerItem = function(_, slot) cursor = { slots[slot].itemID, slots[slot].stackCount }; slots[slot] = nil; ops[#ops + 1] = "pick" .. slot end,
        SplitContainerItem = function(_, slot, n)
          cursor = { slots[slot].itemID, n }
          slots[slot] = { itemID = slots[slot].itemID, stackCount = slots[slot].stackCount - n }
          ops[#ops + 1] = "split" .. slot .. ":" .. n
        end,
      }
      GetSendMailItem = function(i) return attached[i] and "x" or nil end
      ClickSendMailItemButton = function(i) attached[i] = cursor; cursor = nil end
      CursorHasItem = function() return cursor ~= nil end
      ClearCursor = function() cursor = nil end
      local oldTimer = C_Timer
      C_Timer = { After = function(_, fn) fn() end }
      SendMailFrame = MockWidget()
      SendMailNameEditBox, SendMailSubjectEditBox = MockWidget(), MockWidget()
      SendMailNameEditBox.text, SendMailSubjectEditBox.text = "", ""
      f.onEvent(f, "MAIL_SHOW")
      assert(ns.Mail.KeyForName("vez stone") == "Vez Stone-Realm", "mail: name match")
      ns.Mail.Prepare("Vez Stone-Realm")
      assert(ops[1] == "pick1" and ops[2] == "split2:5", "mail: whole stack then split, got " .. table.concat(ops, ","))
      assert(attached[1][2] == 10 and attached[2][2] == 5 and cursor == nil, "mail: 10 + 5 attached, cursor clear")
      assert(SendMailNameEditBox.text == "Vez Stone" and SendMailSubjectEditBox.text == "ComradeCraft", "mail: form filled")
      f.onEvent(f, "MAIL_CLOSED")
      ns.Mail.Prepare("Vez Stone-Realm") -- closed: only a message
      do -- Mail queue: a double click attaches once; closing or retyping the recipient stops it.
        local pend = {}
        local function Drain() local i = 1 while pend[i] do pend[i]() i = i + 1 end pend = {} end
        local function Reset()
          slots[1], slots[2] = { itemID = 2589, stackCount = 10 }, { itemID = 2589, stackCount = 10 }
          attached, ops, cursor = {}, {}, nil
        end
        C_Timer = { After = function(_, fn) pend[#pend + 1] = fn end }
        f.onEvent(f, "MAIL_SHOW")
        Reset()
        ns.Mail.Prepare("Vez Stone-Realm")
        ns.Mail.Prepare("Vez Stone-Realm") -- double click while attaching
        Drain()
        local total = 0
        for _, a in pairs(attached) do total = total + a[2] end
        assert(total == 15, "mail queue: double click attached " .. total .. " instead of 15")
        Reset()
        ns.Mail.Prepare("Vez Stone-Realm")
        f.onEvent(f, "MAIL_CLOSED")
        Drain()
        assert(#ops == 1, "mail queue: dropped on close, got " .. table.concat(ops, ","))
        f.onEvent(f, "MAIL_SHOW")
        Reset()
        ns.Mail.Prepare("Vez Stone-Realm")
        SendMailNameEditBox.text = "Test"
        Drain()
        assert(#ops == 1, "mail queue: dropped on recipient change, got " .. table.concat(ops, ","))
        f.onEvent(f, "MAIL_CLOSED")
      end
      C_Container, C_Timer = oldC, oldTimer
      ComradeCraftDB.chars = saved3
      ComradeCraftDB.fullNames = nil -- "Vez Stone" remembered here would relabel later "Vez-Realm" tests

      -- Disenchant: yields by required level and type; advice keeps ONE cheapest enchant target
      -- per slot the plan needs, keeps gear for a member it fits, disenchants the rest.
      local oldGII = GetItemInfo
      local ITEMS = {
        [90001] = { "Cheap Bracers", 2, 12, "INVTYPE_WRIST", 10, 4, 2 },   -- quality, reqLevel, equipLoc, sell, class, subclass
        [90002] = { "Fine Bracers", 2, 12, "INVTYPE_WRIST", 50, 4, 2 },
        [90003] = { "Green Sword", 2, 12, "INVTYPE_WEAPON", 30, 2, 7 },
        [90004] = { "Cloth Robe", 2, 18, "INVTYPE_ROBE", 40, 4, 1 },
        [90005] = { "Blue Ring", 3, 12, "INVTYPE_FINGER", 90, 4, 0 },
      }
      GetItemInfo = function(id)
        local t = ITEMS[id]
        if t then return t[1], "|Hitem:" .. id .. "|h", t[2], 20, t[3], "", "", 1, t[4], 0, t[5], t[6], t[7] end
        return oldGII(id)
      end
      local ya = ns.DisenchantYield(90001)
      assert(math.abs(ya[10940] - 1.875) < 1e-9 and math.abs(ya[10939] - 0.3) < 1e-9, "de: armor 75% dust 20% essence")
      local yw = ns.DisenchantYield(90003)
      assert(math.abs(yw[10940] - 0.5) < 1e-9 and math.abs(yw[10939] - 1.125) < 1e-9, "de: weapon reversed")
      assert(ns.DisenchantYield(90005)[10978] == 1, "de: rare gives one shard")
      assert(ns.DisenchantYield(2589) == nil, "de: cloth (trade good) is not disenchantable")
      local saved4 = ComradeCraftDB.chars
      ComradeCraftDB.chars = {
        ["Test-Realm"] = { class = "WARRIOR", level = 20, bags = { [90001] = 1, [90002] = 1, [90003] = 1, [90004] = 1 },
          professions = { Enchanting = { skillLine = 333, rank = 60, max = 75 } },
          needs = { [333] = { name = "Enchanting", items = {}, plan = { { spell = 7418, subs = {} } } } } },
        ["Mage-Realm"] = { class = "MAGE", level = 20, needs = { [333] = { name = "Enchanting", items = { [10940] = 9 } } } },
      }
      local adv = {}
      for _, a in ipairs(ns.BagAdvice("Test-Realm")) do adv[a.item] = a end
      assert(adv[90001].verdict == "target" and adv[90002].verdict == "disenchant", "de: cheapest bracers kept as target")
      assert(adv[90004].verdict == "gear" and adv[90004].to == "Mage-Realm", "de: robe kept for the mage")
      assert(adv[90003].verdict == "disenchant" and adv[90003].useful, "de: sword disenchanted, dust is needed")
      ComradeCraftDB.ui.sel = "group"
      ns.RefreshWindow()
      ComradeCraftDB.chars = saved4
      -- Logging: bag diff finds the source; loot recorded with item facts.
      assert(ns.DisenchantedItem({ [90001] = 1, [2589] = 5 }, { [2589] = 5, [10940] = 2 }, { [10940] = 2 }) == 90001,
        "de: source found by bag diff")
      local bagNow = { [90002] = 1 }
      local oldScan = ns.ScanBagContents
      ns.ScanBagContents = function() return bagNow end
      GetNumLootItems = function() return 1 end
      GetLootSlotLink = function() return "|Hitem:10940:0|h" end
      GetLootSlotInfo = function() return nil, nil, 2 end
      C_Timer = { After = function(_, fn) fn() end }
      f.onEvent(f, "UNIT_SPELLCAST_START", "player", "g", 13262)
      bagNow = {}
      f.onEvent(f, "LOOT_OPENED")
      f.onEvent(f, "LOOT_CLOSED")
      local dl = ComradeCraftDB.disenchants.raw[1]
      assert(dl and dl.item == 90002 and dl.loot[10940] == 2 and dl.quality == 2, "de: disenchant logged")
      ns.ScanBagContents, GetItemInfo = oldScan, oldGII

      -- Urgency: first plan step using an item; most-wanted sorts now < soon < later, then size.
      local when = ns.FirstStepOf({ { spell = 2963, subs = {} }, { spell = 2385, subs = { [2963] = 1 } } })
      assert(when[2589] == 1 and when[2320] == 2, "urgency: first step per item")
      assert(ns.Urgency(1) == "now" and ns.Urgency(4) == "soon" and ns.Urgency(5) == "later"
        and ns.Urgency(nil) == "later", "urgency buckets")
      local saved = ComradeCraftDB.chars
      ComradeCraftDB.chars = {
        ["A-R"] = { needs = { [197] = { name = "T", items = { [111] = 100 }, when = { [111] = 6 } } } },
        ["B-R"] = { needs = { [197] = { name = "T", items = { [222] = 5, [111] = 3 }, when = { [222] = 1, [111] = 3 } } } },
      }
      local gm2 = ns.GroupMaterials()
      assert(gm2[1].item == 222 and gm2[2].item == 111, "urgency: urgent small need first")
      assert(gm2[2].step == 3 and gm2[2].by[1].key == "B-R", "urgency: soonest needer first in the breakdown")
      ComradeCraftDB.chars = saved

      -- Group plan (1) objective: Spare-R can spare 1000 linen. "group" makes bolts free and
      -- grinds them; "solo" (or no stock) keeps the vest, fewest mats per point, as before.
      local savedF, oldPSF = ComradeCraftDB.chars, ns.PriceSource
      ComradeCraftDB.chars = {
        ["Test-Realm"] = { bags = { [2320] = 50 } },
        ["Spare-R"] = { bags = { [2589] = 1000 }, bank = { [2589] = 10 }, needs = { [197] = { gross = { [2589] = 10 }, items = {} } } },
      }
      ns.PriceSource = function(item) return ({ [2589] = 100 })[item] end
      local gst = ns.GroupStock(ComradeCraftDB.chars["Test-Realm"])
      assert(gst[2589] == 1000 and gst[2320] == nil, "group plan: stock = the others' spare, vendor thread left out")
      local kv = { [2963] = true, [2385] = true }
      local gn0, _, gp0 = ns.ComputeNeeds(1, 10, kv, nil, nil, nil, "cheap")
      local gn1, _, gp1 = ns.ComputeNeeds(1, 10, kv, nil, nil, nil, "cheap", { [99999] = 5 })
      local _, _, gpg = ns.ComputeNeeds(1, 10, kv, nil, nil, nil, "cheap", gst)
      assert(gp0[1].spell == 2385 and gp1[1].spell == 2385 and #gp0 == #gp1 and gn0[2589] == gn1[2589],
        "group plan: no usable stock = unchanged route")
      assert(gpg[1].spell == 2963 and #gpg == 1, "group plan: the group's linen makes bolts cheaper, got " .. gpg[1].spell)
      -- Same through UpdateNeeds: the character's route follows the objective.
      local tF = ComradeCraftDB.chars["Test-Realm"]
      tF.professions, tF.known = { Tailoring = { skillLine = 197, rank = 1, max = 10 } }, { [197] = kv }
      ns.UpdateNeeds(tF)
      local groupFirst = tF.needs[197].plan[1].spell
      ComradeCraftDB.settings.groupObjective = "solo"
      ns.UpdateNeeds(tF)
      local soloFirst = tF.needs[197].plan[1].spell
      ComradeCraftDB.settings.groupObjective = nil
      assert(groupFirst == 2963 and soloFirst ~= 2963, "group plan: UpdateNeeds follows the objective, got "
        .. groupFirst .. "/" .. soloFirst)
      tF.professions, tF.known, tF.needs = nil, nil, nil
      ns.SetGroupObjective("solo")
      assert(ns.GroupObjective() == "solo" and ComradeCraftDB.settings.groupObjective == "solo", "group plan: objective stored")
      ns.SetGroupObjective("group")
      assert(ns.GroupObjective() == "group", "group plan: objective back to group")
      -- Simplest route counts mats already in bags as free in solo mode too (First Aid 137->150, 15x
      -- Simple Poultice mats held: 3174 + 2678 + 2723): Simple Poultice (1259342) leads, 0c to buy.
      do
        local savedS, oldPSS = ComradeCraftDB.chars, ns.PriceSource
        local savedObj = ComradeCraftDB.settings.groupObjective
        ComradeCraftDB.chars = { ["Test-Realm"] = { bags = { [3174] = 15, [2678] = 15, [2723] = 15 } } }
        ns.PriceSource = function(item)
          return ({ [3174] = 900, [2723] = 900, [2592] = 120, [3372] = 400, [2692] = 50, [2453] = 400,
            [1475] = 100, [1288] = 200, [2321] = 100 })[item]
        end
        local tS = ComradeCraftDB.chars["Test-Realm"]
        local faKnown = { [3277] = true, [3278] = true, [7934] = true, [1259342] = true, [1259347] = true, [1244433] = true }
        tS.professions, tS.known = { ["First Aid"] = { skillLine = 129, rank = 137, max = 150 } }, { [129] = faKnown }
        ComradeCraftDB.settings.groupObjective = "solo"
        ns.SetRouteMode("Test-Realm", "simple")
        ns.UpdateNeeds(tS)
        local sn = tS.needs[129]
        assert(sn and sn.mode == "simple" and sn.plan[1], "simplest owned: plan built")
        local planStr = {}
        for _, st in ipairs(sn.plan) do planStr[#planStr + 1] = st.spell .. ":" .. st.from .. "-" .. st.to end
        planStr = table.concat(planStr, ",")
        assert(sn.plan[1].spell == 1259342, "simplest owned: Simple Poultice first, got " .. planStr)
        assert(sn.items[3174] == nil and sn.items[2723] == nil, "simplest owned: bag mats not re-bought, plan " .. planStr)
        -- Cheapest keeps its market-value behavior (owned mats are not free in solo mode).
        ns.SetRouteMode("Test-Realm", "cheap")
        ns.UpdateNeeds(tS)
        assert(tS.needs[129].mode == "cheap" and tS.needs[129].plan[1], "simplest owned: cheap route still built")
        ns.SetRouteMode("Test-Realm", "cheap")
        tS.professions, tS.known, tS.needs = nil, nil, nil
        ComradeCraftDB.settings.groupObjective = savedObj
        ComradeCraftDB.chars, ns.PriceSource = savedS, oldPSS
      end
      -- (2) synced farm table: valid entries kept, bad ones dropped, 40 at most.
      local cr = ns.Sync.CleanRecord({ class = "MAGE", farm = { [2589] = 30, [2592] = 0, x = 5, [2593] = -2 } })
      assert(cr.farm and cr.farm[2589] == 30 and cr.farm[2592] == nil and cr.farm.x == nil and cr.farm[2593] == nil,
        "group plan: farm cleaned")
      assert(ns.Sync.CleanRecord({ class = "MAGE", farm = "x" }).farm == nil
        and ns.Sync.CleanRecord({ farm = { [2589] = "lots" } }).farm == nil, "group plan: bad farm dropped")
      local bigF, nF = {}, 0
      for i = 1, 60 do bigF[1000 + i] = 1 end
      for _ in pairs(ns.Sync.CleanRecord({ farm = bigF }).farm) do nF = nF + 1 end
      assert(nF == 40, "group plan: farm capped at 40, got " .. nF)
      -- (3) assignments: tracker line, x drops it; the dialog's Yes assigns; done = one notice.
      local notesF, origNotifyF = {}, ns.Alerts.Notify
      ns.Alerts.Notify = function(t) notesF[#notesF + 1] = t end
      local meF = ComradeCraftDB.chars["Test-Realm"]
      meF.bags = { [2589] = 3 }
      ns.FarmAssign(2589, 20)
      local fa = ComradeCraftDB.farm[2589]
      assert(fa and fa.target == 20 and fa.char == "Test-Realm" and meF.updated, "farm: assigned")
      local fl = ns.Farmers(2589)
      assert(#fl == 1 and fl[1].own and fl[1].key == "Test-Realm" and fl[1].target == 20, "farm: farmer listed")
      local ftr = ComradeCraftFarmTracker
      -- The 3 already held do not count: progress starts at 0.
      assert(ftr and ftr:IsShown() and ftr.lines[1].text.text:find("0/20", 1, true), "farm: tracker line "
        .. tostring(ftr and ftr.lines[1].text.text))
      ns.SetFarmTracker(false)
      assert(not ftr:IsShown(), "farm: tracker turned off")
      ns.SetFarmTracker(true)
      assert(ftr:IsShown(), "farm: tracker back on")
      ftr.lines[1].drop.scripts.OnClick(ftr.lines[1].drop)
      assert(ComradeCraftDB.farm[2589] == nil and not ftr:IsShown(), "farm: x drops it, tracker hidden")
      ns.ShowFarmDialog(2589, 5, "Vez")
      assert(ComradeCraftFarmDialog.text.text == "5 Item2589 needed for Vez. Do you want to farm them?", "farm: dialog text")
      ComradeCraftFarmDialog.yes.scripts.OnClick(ComradeCraftFarmDialog.yes)
      assert(ComradeCraftDB.farm[2589] and ComradeCraftDB.farm[2589].target == 5 and #notesF == 0, "farm: Yes assigns")
      meF.bags[2589] = 10
      ns.RefreshFarm()
      ns.RefreshFarm()
      assert(#notesF == 1 and notesF[1].title == "Farming done: Item2589" and ComradeCraftDB.farm[2589] == nil
        and not ftr:IsShown(), "farm: done once, cleared")
      -- (4) Group plan view: Need-R needs 50 wool and 8 linen; Spare-R spares 20 wool; we farm the
      -- linen, Vez (a peer) farms the wool. Rows, tooltip lines and the view render.
      ComradeCraftDB.chars["Need-R"] = { class = "MAGE", needs = { [197] = { name = "Tailoring",
        items = { [2592] = 50, [2589] = 8, [2996] = 4 }, gross = { [2592] = 50, [2589] = 8 }, when = { [2592] = 1, [2589] = 2 } } } }
      ComradeCraftDB.chars["Spare-R"] = { bags = { [2592] = 20 } }
      ComradeCraftDB.peers = ComradeCraftDB.peers or {}
      ComradeCraftDB.peers.pvF = { included = true }
      ComradeCraftDB.remote = ComradeCraftDB.remote or {}
      ComradeCraftDB.remote["Vez-Realm"] = ns.Sync.CleanRecord({ class = "DRUID", farm = { [2592] = 30 } })
      ComradeCraftDB.remote["Vez-Realm"].peer = "pvF"
      meF.bags = {}
      ns.FarmAssign(2589, 8)
      -- A shared character's record carries its assignments to the group.
      meF.shared = true
      sent = {}
      From({ t = "R", v = 1, id = "pvF", k = { "Test-Realm" } }, "Vez")
      local dF = OfType("D")[1]
      assert(dF and dF.msg.rec.farm and dF.msg.rec.farm[2589] == 8, "group plan: farm sent with the record")
      meF.shared = nil
      local gpl, gtot, gall, gany = ns.GroupPlan()
      local byItem = {}
      for _, r in ipairs(gpl) do byItem[r.item] = r end
      local wool, linen = byItem[2592], byItem[2589]
      assert(wool and wool.total == 50 and wool.spare == 20 and wool.toGet == 30 and wool.cost == nil
        and wool.farmers[1].key == "Vez-Realm", "group plan: wool row")
      assert(linen and linen.toGet == 8 and linen.cost == 800 and linen.farmers[1].own, "group plan: linen row")
      assert(gtot == 800 and gall == false and gany == true, "group plan: total 800, partial")
      local ptt = { lines = {}, AddLine = function() end }
      ptt.AddDoubleLine = function(self, l, r) self.lines[#self.lines + 1] = l .. "|" .. r end
      ns.AddPlanLines(ptt, wool)
      local pj = table.concat(ptt.lines, " / ")
      assert(pj:find("needs 50", 1, true) and pj:find("Spare-R", 1, false) == nil and pj:find("Spare", 1, true)
        and pj:find("Farmed by Vez|30", 1, true), "group plan: tooltip " .. pj)
      local itt = { lines = {}, AddLine = function() end, Show = function() end }
      itt.AddDoubleLine = function(self, l, r) self.lines[#self.lines + 1] = l .. "|" .. r end
      ns.AddNeeds(itt, 2592)
      assert(itt.lines[#itt.lines] == "Farmed by Vez|30", "group plan: item tooltip " .. tostring(itt.lines[#itt.lines]))
      if not ComradeCraftFrame:IsShown() then SlashCmdList.COMRADECRAFT("") end
      ComradeCraftDB.ui.sel = "groupplan"
      ns.RefreshWindow()
      assert(ComradeCraftDB.ui.sel == "groupplan" and ComradeCraftFrame.title.text == "Group plan", "group plan: view rendered")
      ComradeCraftDB.ui.sel = "manage"
      ns.RefreshWindow()
      ComradeCraftDB.ui.sel = "group"
      ns.RefreshWindow()
      ns.Alerts.Notify, ns.PriceSource = origNotifyF, oldPSF
      ComradeCraftDB.farm, ComradeCraftDB.remote["Vez-Realm"], ComradeCraftDB.peers.pvF = nil, nil, nil
      ComradeCraftDB.chars = savedF
      ns.RefreshFarm()

      -- Guild directory: opt-in per character, its own storage, validated, debounced, whispered catch-up.
      local dme = ns.CharData()
      local dSaved = { dme.professions, dme.known }
      dme.professions = { Tailoring = { skillLine = 197, rank = 80, max = 150 } }
      dme.known = { [197] = { [2963] = true } }
      local function FromD(msg, sender, dist) ns.Sync.OnMessage(ns.Sync.Encode(msg), dist or "GUILD", sender) end
      local function Dir() return OfType("G") end
      sent = {}
      ns.Directory.Flush()
      ns.Directory.Broadcast()
      FromD({ t = "P", v = 1, id = "gPing" }, "Pinger")
      assert(#Dir() == 0, "directory: nothing sent while no character is listed")
      SlashCmdList.COMRADECRAFT("list")
      local g1 = Dir()[1]
      assert(#Dir() == 1 and g1.dist == "GUILD" and g1.msg.c["Test-Realm"].r[197][1] == 2963
        and g1.msg.c["Test-Realm"].p[197][1] == 80, "directory: listing broadcasts on the guild")
      sent = {}
      dme.updated = (dme.updated or 0) + 10
      ns.Directory.MarkDirty()
      ns.Directory.Flush()
      assert(#Dir() == 0, "directory: a bag-only change does not rebroadcast")
      dme.known[197][2385] = true
      ns.Directory.Flush()
      assert(#Dir() == 1 and #Dir()[1].msg.c["Test-Realm"].r[197] == 2, "directory: a new recipe rebroadcasts")
      sent = {}
      ns.Directory.Broadcast() -- the login broadcast (PLAYER_LOGIN is not fired here)
      assert(#Dir() == 1 and Dir()[1].dist == "GUILD", "directory: login broadcast while listed")
      -- Account-wide SavedVariables: an alt listed in another guild is not sent, and entries
      -- received in guild A are hidden while playing in guild B.
      GetGuildInfo = function() return "GuildA" end
      ComradeCraftDB.chars["Alt-Realm"] = { listed = true, guild = "GuildB", class = "MAGE",
        professions = { Tailoring = { skillLine = 197, rank = 5, max = 75 } }, known = { [197] = { [2963] = true } } }
      sent = {}
      ns.Directory.Broadcast()
      assert(Dir()[1].msg.c["Test-Realm"] and not Dir()[1].msg.c["Alt-Realm"], "directory: alt of another guild not sent")
      FromD({ t = "G", v = 1, id = "gA", c = { ["Gil-Realm"] = { cl = "MAGE", p = { [197] = { 50, 75 } }, r = { [197] = { 2963 } } } } }, "Gil")
      ns.Directory.Flush()
      assert(ns.Directory.Index().chars["Gil-Realm"], "directory: guild A entry shown in guild A")
      GetGuildInfo = function() return "GuildB" end
      ns.handlers.PLAYER_GUILD_UPDATE()
      local idxB = ns.Directory.Index().chars
      assert(not idxB["Gil-Realm"] and idxB["Alt-Realm"], "directory: guild B shows its own entries only")
      GetGuildInfo = nil
      ComradeCraftDB.chars["Alt-Realm"], ComradeCraftDB.directory["Gil-Realm"] = nil, nil
      dme.guild = nil
      ns.Directory.Broadcast()
      sent = {}
      -- Received: cleaned, kept apart from the group data; own keys and malformed entries dropped.
      FromD({ t = "G", v = 1, id = "gAcc", c = {
        ["Mira-Realm"] = { cl = "MAGE", lv = 30, p = { [197] = { 120, 150, "Tailoring" } }, r = { [197] = { 2963, 999999, 2657 }, [164] = { 2663 } } },
        ["bad|key"] = { cl = "MAGE", p = {} }, ["Junk-Realm"] = "x", ["Test-Realm"] = { cl = "MAGE", p = {} } } }, "Mira")
      local dir = ComradeCraftDB.directory
      local dm = dir["Mira-Realm"]
      assert(dm and dm.peer == "gAcc" and dm.name == "Mira" and dm.r[2963] and not dm.r[999999] and not dm.r[2657]
        and not dm.r[2663] and dm.p[197][1] == 120 and dm.cl == "MAGE", "directory: entry cleaned (unknown spell, wrong skill line)")
      assert(not dir["bad|key"] and not dir["Junk-Realm"] and not dir["Test-Realm"], "directory: malformed and own keys dropped")
      assert(not ns.AllChars()["Mira-Realm"] and not ComradeCraftDB.remote["Mira-Realm"], "directory: never in the group data")
      FromD({ t = "G", v = 1, id = "gAcc2", c = "nope" }, "Bad")
      FromD({ t = "G", v = 1, id = "gAcc2", c = { ["Odd-Realm"] = { cl = "<b>", lv = "x", p = { [197] = "y" }, r = { [197] = { 2963 } } } } }, "Bad")
      assert(dir["Odd-Realm"] and dir["Odd-Realm"].cl == nil and not next(dir["Odd-Realm"].r), "directory: bad fields dropped")
      local many = {}
      for i = 1, 60 do many["C" .. i .. "-Realm"] = { cl = "MAGE", p = {} } end
      FromD({ t = "G", v = 1, id = "gAcc2", c = many }, "Bad")
      local nMany = 0
      for _, e in pairs(dir) do if e.peer == "gAcc2" then nMany = nMany + 1 end end
      assert(nMany == 50 and not dir["Odd-Realm"], "directory: 50 characters per account, replaced, got " .. nMany)
      -- Whispered entries only shortly after our own guild ping.
      local realTime = time
      time = function() return realTime() + 3600 end
      local wis = { t = "G", v = 1, id = "gW", c = { ["Wis-Realm"] = { cl = "MAGE", p = { [197] = { 1, 75 } }, r = {} } } }
      FromD(wis, "Wis", "WHISPER")
      assert(not dir["Wis-Realm"], "directory: whisper outside the ping window dropped")
      ns.Sync.Announce()
      FromD(wis, "Wis", "WHISPER")
      assert(not dir["Wis-Realm"], "directory: whisper from outside the guild roster dropped")
      GetNumGuildMembers, GetGuildRosterInfo = function() return 1 end, function() return "Wis-Realm" end
      FromD(wis, "Wis", "WHISPER")
      GetNumGuildMembers, GetGuildRosterInfo = nil, nil
      assert(dir["Wis-Realm"], "directory: whispered answer to our ping kept")
      time = realTime
      dir["Wis-Realm"].seen = time() - 31 * 86400
      FromD({ t = "G", v = 1, id = "gAcc3", c = {} }, "Other")
      assert(not dir["Wis-Realm"] and dir["Mira-Realm"], "directory: entries unseen for 30 days expire")
      -- Catch-up: a guildmate's login ping gets one whispered entry (cooldown).
      sent = {}
      FromD({ t = "P", v = 1, id = "gPing" }, "Pinger")
      FromD({ t = "P", v = 1, id = "gPing" }, "Pinger")
      FromD({ t = "P", v = 1, id = "gPing2" }, "Pinger2", "WHISPER")
      assert(#Dir() == 1 and Dir()[1].dist == "WHISPER" and Dir()[1].target == "Pinger", "directory: one whispered answer to a guild ping")
      sent = {} -- an alt not bound to gPing still gets the guild-public directory answer
      FromD({ t = "P", v = 1, id = "gPing" }, "PingerAlt")
      assert(ComradeCraftDB.peers.gPing.name == "Pinger" and #Dir() == 1 and Dir()[1].target == "PingerAlt",
        "directory: refused sender keeps the binding but gets the directory answer")
      -- Search, tooltip, whisper, view and commands.
      local bolt2 = ns.Recipes[2963][5]
      local found = ns.Directory.Search("item" .. bolt2)
      local fm = false
      for _, k in ipairs(found[1] and found[1].crafters or {}) do if k == "Mira-Realm" then fm = true end end
      assert(found[1] and found[1].spell == 2963 and fm, "directory: search by product name")
      local dtt = { lines = {}, AddDoubleLine = function() end, Show = function() end }
      dtt.AddLine = function(self, l) self.lines[#self.lines + 1] = l end
      ns.OnItemTooltip(dtt, bolt2)
      local dl = dtt.lines[#dtt.lines] or ""
      assert(dl:find("Guild crafters: ", 1, true) and dl:find("Mira", 1, true), "directory: tooltip line " .. dl)
      local opened
      ChatFrame_OpenChat = function(t) opened = t end
      ns.Directory.Whisper("Mira-Realm")
      assert(opened == "/w Mira " and not ns.Directory.WhisperTarget("Test-Realm") and not ns.Directory.CanRequest("Mira-Realm"),
        "directory: whisper the crafter, no request outside the group")
      ChatFrame_OpenChat = nil
      if not ComradeCraftFrame:IsShown() then SlashCmdList.COMRADECRAFT("") end
      ComradeCraftDB.ui.sel = "directory"
      ComradeCraftFrame.search.text = "item" .. bolt2
      ns.RefreshWindow()
      assert(ComradeCraftDB.ui.sel == "directory" and ComradeCraftFrame.title.text == "Guild directory", "directory: view rendered")
      ComradeCraftFrame.search.text = nil
      ns.RefreshWindow()
      ComradeCraftDB.ui.sel = "manage"
      ns.RefreshWindow()
      SlashCmdList.COMRADECRAFT("directory item" .. bolt2)
      SlashCmdList.COMRADECRAFT("directory")
      -- An empty entry removes that account's characters; unlisting sends one, then nothing.
      FromD({ t = "G", v = 1, id = "gAcc", c = {} }, "Mira")
      assert(not dir["Mira-Realm"], "directory: empty entry removes that account's characters")
      sent = {}
      SlashCmdList.COMRADECRAFT("list off")
      assert(#Dir() == 1 and Dir()[1].dist == "GUILD" and next(Dir()[1].msg.c) == nil, "directory: unlisting broadcasts an empty entry")
      sent = {}
      ns.Directory.Broadcast()
      ns.Directory.Flush()
      assert(#Dir() == 0, "directory: nothing more once unlisted")
      IsInGuild = function() return false end
      SlashCmdList.COMRADECRAFT("list")
      assert(#Dir() == 0, "directory: nothing sent outside a guild")
      IsInGuild = function() return true end
      dme.listed, ComradeCraftDB.directory, ComradeCraftDB.directoryAnnounced = nil, nil, nil
      dme.professions, dme.known = dSaved[1], dSaved[2]
      for _, id in ipairs({ "gAcc", "gAcc2", "gAcc3", "gW", "gPing", "gPing2" }) do ComradeCraftDB.peers[id] = nil end
      ComradeCraftDB.ui.sel = "group"
      ns.RefreshWindow()

      ;(function() -- Friends add flow + Bags highlight + Mail recipient focus + enriched tooltips.
      assert(not ns.Sync.AddByName("Test"), "sync: cannot add self")
      sent = {}
      assert(ns.Sync.AddByName("Nova"), "sync: pending add")
      local pend = ns.Sync.PendingAdds()
      assert(#pend == 1 and pend[1].name == "Nova", "sync: pending list")
      GetNumGroupMembers = function() return 1 end
      UnitExists = function(u) return u == "party1" end
      UnitName = function(u) return u == "party1" and "PartyPal" or "Test" end
      UnitClass = function() return "Mage", "MAGE" end
      C_FriendList = {
        GetNumFriends = function() return 2 end,
        GetFriendInfoByIndex = function(i)
          return i == 1 and { name = "FriendOnline", connected = true } or { name = "Nova", connected = true }
        end,
      }
      local qc = ns.Sync.QuickAddCandidates()
      assert(#qc == 2 and qc[1].name == "PartyPal" and qc[1].source == "party"
        and qc[2].name == "FriendOnline" and qc[2].source == "friend", "sync: quick add excludes pending, party first")
      ns.Sync.CancelAdd("nova")
      assert(#ns.Sync.PendingAdds() == 0, "sync: cancel pending add")
      -- Share all / none + autoShareNew for new alts.
      ComradeCraftDB.chars["Alt2-Realm"] = { class = "WARRIOR", level = 15 }
      SlashCmdList.COMRADECRAFT("share all")
      assert(ComradeCraftDB.chars["Test-Realm"].shared and ComradeCraftDB.chars["Alt2-Realm"].shared, "sync: share all")
      SlashCmdList.COMRADECRAFT("share none")
      assert(not ComradeCraftDB.chars["Test-Realm"].shared and not ComradeCraftDB.chars["Alt2-Realm"].shared, "sync: share none")
      ComradeCraftDB.settings.autoShareNew = true
      UnitName = function() return "FreshAlt" end
      assert(ns.CharData().shared == true, "core: autoShareNew shares newly created character")
      ComradeCraftDB.chars["FreshAlt-Realm"], ComradeCraftDB.chars["Alt2-Realm"], ComradeCraftDB.settings.autoShareNew = nil, nil, nil
      ComradeCraftDB.chars["Test-Realm"].shared = true
      -- Broken "Name-" and spaced vs normalized realm duplicates are merged (newest record kept with its own share flags).
      ComradeCraftDB.chars["Test-"] = { class = "MAGE", level = 26, listed = true, updated = 1 }
      ComradeCraftDB.chars["Dup-My Realm PvE"] = { class = "MAGE", level = 26, shared = true, updated = 100 }
      ComradeCraftDB.chars["Dup-MyRealmPvE"] = { class = "MAGE", level = 29, updated = 200 }
      f.onEvent(f, "PLAYER_ENTERING_WORLD")
      assert(ComradeCraftDB.chars["Test-"] == nil and not ComradeCraftDB.chars["Test-Realm"].listed,
        "core: broken trailing-dash char key merged and removed, listed flag not taken over")
      assert(ComradeCraftDB.chars["Dup-MyRealmPvE"] == nil and ComradeCraftDB.chars["Dup-My Realm PvE"]
        and ComradeCraftDB.chars["Dup-My Realm PvE"].level == 29 and not ComradeCraftDB.chars["Dup-My Realm PvE"].shared,
        "core: spaced vs normalized realm duplicate merged keeping newest level, survivor stays unshared")
      ComradeCraftDB.chars["Dup-My Realm PvE"] = nil
      ComradeCraftDB.chars["Test-Realm"].listed = nil
      -- Trainer refusal (GOSSIP_SHOW with 0 options) and scanned trainer spell filtering.
      local origProfsT = ComradeCraftDB.chars["Test-Realm"].professions
      ComradeCraftDB.chars["Test-Realm"].professions = { Tailoring = { skillLine = 197, rank = 115, max = 150 } }
      UnitGUID = function() return "Creature-0-562-0-1-1346-AAAFD0FD82" end
      UnitName = function(u) return u == "npc" and "Georgio Bolero" or "Test" end
      strsplit = function(sep, s)
        local t = {}
        for part in (s .. sep):gmatch("([^" .. sep .. "]*)" .. sep) do t[#t + 1] = part end
        return unpack(t)
      end
      C_GossipInfo = { GetOptions = function() return {} end }
      f.onEvent(f, "GOSSIP_SHOW")
      assert(ComradeCraftDB.trainerRefused and ComradeCraftDB.trainerRefused[1346], "trainer: refusal recorded")
      local has1346 = false
      for _, e in ipairs((ns.RecipeSources(3848) or {}).trainer and ns.RecipeSources(3848).trainer.list or {}) do
        if e.id == 1346 then has1346 = true end
      end
      assert(not has1346, "trainer: refused NPC excluded at current rank")
      ComradeCraftDB.chars["Test-Realm"].professions.Tailoring.rank = 125
      for _, e in ipairs((ns.RecipeSources(3848) or {}).trainer and ns.RecipeSources(3848).trainer.list or {}) do
        if e.id == 1346 then has1346 = true end
      end
      assert(has1346, "trainer: refused NPC eligible again after leveling up")
      ComradeCraftDB.trainerSpots = { [1346] = { name = "Georgio Bolero", line = 197, scanned = true, spells = { [2385] = true }, maxReq = 125 } }
      has1346 = false
      for _, e in ipairs((ns.RecipeSources(3848) or {}).trainer and ns.RecipeSources(3848).trainer.list or {}) do
        if e.id == 1346 then has1346 = true end
      end
      assert(not has1346, "trainer: scanned NPC without spell excluded")
      assert(ns.TrainerRecipes(197, 150, {})[3848] == nil, "trainer: absent from tier trainer excluded from plan")
      ComradeCraftDB.trainerSpots = nil
      ComradeCraftDB.skippedLearn = { [3848] = true }
      assert(ns.TrainerRecipes(197, 150, {})[3848] == nil, "trainer: user-skipped recipe excluded from plan")
      -- NEW_RECIPE_LEARNED immediately learns the recipe and clears skippedLearn.
      f.onEvent(f, "NEW_RECIPE_LEARNED", 3848)
      assert(ComradeCraftDB.chars["Test-Realm"].known[197][3848] and not ComradeCraftDB.skippedLearn[3848],
        "scan: NEW_RECIPE_LEARNED updates known recipes immediately")
      ComradeCraftDB.chars["Test-Realm"].known[197][3848] = nil
      ComradeCraftDB.skippedLearn = nil
      -- BoP items: no AH resale in Profitable, not shared/given to others.
      local origGetItemInfoB = GetItemInfo
      local origPSB = ns.PriceSource
      ns.PriceSource = function() return 50000 end
      GetItemInfo = function(id)
        if id == 99998 then return "BoPItem", "|Hitem:99998|h", 2, 20, 1, "", "", 1, "", 134400, 500, 0, 0, 1 end
        return origGetItemInfoB(id)
      end
      assert(ns.IsBoP(99998), "bop: detected via bindType 1")
      local bo = ns.ResaleOptions(99998)
      assert(bo.ah == nil and bo.vendor == 500, "bop: no AH resale, vendor price kept")
      assert(ns.GroupSupply(99998) == 0, "bop: never counted as shareable group supply")
      GetItemInfo, ns.PriceSource = origGetItemInfoB, origPSB
      ComradeCraftDB.trainerRefused, ComradeCraftDB.trainerSpots = nil, nil
      ComradeCraftDB.chars["Test-Realm"].professions = origProfsT
      UnitGUID, strsplit, C_GossipInfo = nil, nil, nil
      GetNumGroupMembers, UnitExists, C_FriendList = nil, nil, nil
      UnitName = function() return "Test" end

      local bMe = ns.CharData()
      local savedBags = bMe.bags
      bMe.bags = { [2592] = 15, [99999] = 1 }
      ComradeCraftDB.chars["Vez-Realm"] = { class = "DRUID", level = 20, professions = {},
        needs = { [197] = { name = "Tailoring", items = { [2592] = 10 }, when = { [2592] = 1 },
          plan = { { spell = 2963 } } } } }
      local savedNeedsB = bMe.needs
      bMe.needs = {} ns.ClearGiveCache() -- about Vez's needs: ours must not depend on earlier tests
      local stGive = ns.Bags.ItemState(2592)
      assert(stGive and stGive.mode == "give" and stGive.urgency == 1, "bags: spare item flagged for group")
      assert(ns.Bags.ItemState(99999) == nil, "bags: unneeded item not flagged")
      local recips = ns.Mail.Recipients()
      assert(#recips == 1 and recips[1].key == "Vez-Realm" and recips[1].items == 1, "mail: recipients list")
      MailFrame = MockWidget()
      SendMailFrame = MockWidget()
      SendMailNameEditBox = MockWidget()
      SendMailSubjectEditBox = MockWidget()
      f.onEvent(f, "MAIL_SHOW")
      SendMailNameEditBox:SetText("Vez")
      assert(ns.Mail.CurrentRecipient() == "Vez-Realm", "mail: active recipient from SendMailNameEditBox")
      local stFocus = ns.Bags.ItemState(2592, "Vez-Realm")
      assert(stFocus and stFocus.mode == "focus" and stFocus.entry.prof == "Tailoring" and stFocus.entry.spell == 2963,
        "bags: recipient focus includes profession and recipe")
      local mtt = { lines = {}, Show = function() end }
      mtt.AddLine = function(self, l) if l then self.lines[#self.lines + 1] = l end end
      mtt.AddDoubleLine = function(self, l, r) self.lines[#self.lines + 1] = l .. "|" .. r end
      ns.AddNeeds(mtt, 2592)
      local mj = table.concat(mtt.lines, " / ")
      assert(mj:find("Send x10 to Vez (Tailoring)", 1, true), "tooltip: recipient action line " .. mj)
      local btn1, btn2 = MockWidget(), MockWidget()
      btn1.GetBagID, btn1.GetID = function() return 0 end, function() return 1 end
      btn2.GetBagID, btn2.GetID = function() return 0 end, function() return 2 end
      local oldGetInfo = C_Container.GetContainerItemInfo
      C_Container.GetContainerItemInfo = function(_, slot)
        return slot == 1 and { itemID = 2592, stackCount = 15 } or { itemID = 99999, stackCount = 1 }
      end
      ContainerFrameCombinedBags = MockWidget()
      ContainerFrameCombinedBags.Items = { btn1, btn2 }
      ns.Bags.Refresh()
      ns.Mail.UpdatePanel()
      assert(rawget(btn1, "ccOverlay") == nil, "bags: no fields written onto Blizzard item button")
      f.onEvent(f, "MAIL_CLOSED")
      C_Container.GetContainerItemInfo = oldGetInfo
      ContainerFrameCombinedBags, MailFrame, SendMailFrame, SendMailNameEditBox, SendMailSubjectEditBox = nil, nil, nil, nil, nil
      bMe.bags = savedBags
      bMe.needs = savedNeedsB ns.ClearGiveCache()
      ComradeCraftDB.chars["Vez-Realm"] = nil
      ComradeCraftDB.ui.sel = "group"
      ns.RefreshWindow()
      end)()

      ;(function() -- Custom Forever recipes, live AH prices, inbox mail, Wishlist, Trade, Merchant, Baganator, Group sub-tabs.
      -- 1. Dynamic custom Forever recipe discovery via GetRecipeSchematic.
      local origTS = C_TradeSkillUI
      C_TradeSkillUI = {
        GetBaseProfessionInfo = function() return { professionID = 197, skillLevel = 115 } end,
        GetAllRecipeIDs = function() return { 999901 } end,
        GetRecipeInfo = function(id) return id == 999901 and { learned = true, relativeDifficulty = 1 } or nil end,
        GetRecipeSchematic = function(id)
          if id == 999901 then
            return { outputItemID = 999902, quantityMin = 1,
              reagentSlotSchematics = { { required = true, quantityRequired = 3, reagents = { { itemID = 2589 } } } } }
          end
        end,
      }
      f.onEvent(f, "TRADE_SKILL_LIST_UPDATE")
      assert(ns.Recipes[999901] and ns.Recipes[999901][5] == 999902 and ns.Recipes[999901][7][1] == 2589,
        "custom recipe: discovered dynamically via GetRecipeSchematic")
      ns.Recipes[999901], ComradeCraftDB.customRecipes = nil, nil
      C_TradeSkillUI = origTS

      -- 2. Live AH prices + TSM/Auctionator fallback.
      C_AuctionHouse = {
        GetBrowseResults = function() return { { itemKey = { itemID = 2589 }, minPrice = 42 } } end,
      }
      f.onEvent(f, "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
      assert(ns.LiveAHPrice(2589) == 42 and ns.PriceSource and ns.PriceSource(2589) == 42, "ah: live browse price captured")
      ComradeCraftDB.ahPrices, C_AuctionHouse = nil, nil
      ns.DetectPriceSource()
      do -- AH pricing fixes: benchmark excludes this scan, expiry purge, search events, deposits.
        local now, savedNeeds, savedAH = time(), ns.CharData().needs, C_AuctionHouse
        ns.CharData().needs = { [197] = { name = "Tailoring", items = { [77778] = 5 }, when = { [77778] = 1 } } }
        local savedGP = ns.GroupPlan
        ns.GroupPlan = function() return { { item = 77778, toGet = 5 } } end
        ComradeCraftDB.ahPrices = { [77778] = { price = 1000, t = now - 3600 } }
        C_AuctionHouse = { GetBrowseResults = function() return { { itemKey = { itemID = 77778 }, minPrice = 500 } } end }
        f.onEvent(f, "AUCTION_HOUSE_SHOW")
        f.onEvent(f, "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        f.onEvent(f, "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        assert(ns.LiveAHPrice(77778) == 500 and ns.ReferencePrice(77778) == 1000, "ah ref: previous scan kept as benchmark")
        local deals = ns.AuctionPanel.Bargains()
        assert(#deals == 1 and deals[1].item == 77778 and deals[1].pct == 50, "ah ref: deal fires despite Scan.lua writing first")
        f.onEvent(f, "AUCTION_HOUSE_CLOSED")
        ns.GroupPlan, ns.CharData().needs, ComradeCraftDB.ahSeen = savedGP, savedNeeds, nil
        -- Expired scans: no price source; past 7 days purged; PriceSourceIsComplete only for TSM/Auctionator.
        ComradeCraftDB.ahPrices = { [1] = { price = 5, t = now - 90000 }, [2] = { price = 5, t = now - 8 * 86400 } }
        ns.DetectPriceSource()
        assert(ns.PriceSource == nil and ComradeCraftDB.ahPrices[1] and ComradeCraftDB.ahPrices[2] == nil, "ah expiry: stale scans no source, old purged")
        assert(ns.PriceSourceIsComplete() == false, "ah complete: false without TSM/Auctionator")
        TSM_API = { GetCustomPriceValue = function() return nil end }
        assert(ns.PriceSourceIsComplete() == true, "ah complete: true with TSM")
        TSM_API = nil
        -- Commodity / item search results: exact buyouts replace a fresh browse minPrice (maybe a bid).
        ComradeCraftDB.ahPrices = { [2589] = { price = 10, t = now } }
        C_AuctionHouse = {
          GetCommoditySearchResultInfo = function(id, i) return i == 1 and { unitPrice = 30 } or nil end,
          GetNumItemSearchResults = function() return 3 end,
          GetItemSearchResultInfo = function(_, i)
            return ({ { bidAmount = 5 }, { buyoutAmount = 900, quantity = 1 }, { buyoutAmount = 700, quantity = 1 } })[i]
          end,
        }
        f.onEvent(f, "COMMODITY_SEARCH_RESULTS_UPDATED", 2589)
        assert(ns.LiveAHPrice(2589) == 30, "ah commodity: exact unit price beats browse minPrice")
        f.onEvent(f, "ITEM_SEARCH_RESULTS_UPDATED", { itemID = 2996 })
        assert(ns.LiveAHPrice(2996) == 700, "ah item search: lowest buyout, bid-only skipped")
        C_AuctionHouse.GetBrowseResults = function() return { { itemKey = { itemID = 2589 }, minPrice = 3 } } end
        f.onEvent(f, "AUCTION_HOUSE_BROWSE_RESULTS_ADDED", {})
        assert(ns.LiveAHPrice(2589) == 30, "ah browse added: handled, keeps the exact price")
        -- Deposits: never 0, and normalized to the 2 h basis.
        ns.LearnDeposit(2589, 5, 20)
        assert(ComradeCraftDB.deposits[2589] == 1 and ns.AuctionDeposit(2589) == 1, "deposit: floors to 1c, not 0")
        ns.LearnDeposit(2589, 500, 1, 1, true)
        assert(ComradeCraftDB.deposits[2589] == 100, "deposit: neutral AH (x5) normalized to faction AH")
        ComradeCraftDB.deposits[2589] = 0
        assert(ns.AuctionDeposit(2589) == math.max(ns.DEPOSIT_MIN, math.floor(ns.ItemPrices[2589][1] * ns.DEPOSIT_RATIO)),
          "deposit: stored 0 ignored, estimate used")
        ns.LearnDeposit(2589, 1200, 1, 3)
        assert(ComradeCraftDB.deposits[2589] == 100, "deposit: 24 h normalized to 2 h")
        assert(not ns.IsVendorItem(249409) and not ns.IsVendorItem(249430) and not ns.IsVendorItem(249431) and not ns.IsVendorItem(814),
          "vendor: Alchemy custom dyes & mob-drop Flask of Oil are NOT unlimited vendor items")
        assert(ns.IsVendorItem(18567) and ns.IsVendorItem(11291), "vendor: elemental flux & star wood remain vendor reagents")
        ComradeCraftDB.ahPrices, ComradeCraftDB.deposits, C_AuctionHouse = nil, nil, savedAH
        ns.DetectPriceSource()
      end
      do -- Price mats stepper: one search per click, next = needed + unpriced + non-vendor, done refreshes.
        local savedNeeds, savedAH, savedRR = ns.CharData().needs, C_AuctionHouse, ns.RequestRefresh
        ns.CharData().needs = {
          [197] = { items = { [77781] = 2, [77782] = 1, [2320] = 5, [77784] = 3 } },
          [0] = { items = { [77783] = 1 } },
        }
        ComradeCraftDB.ahPrices = { [77784] = { price = 9, t = time() } }
        local sends, ready, refreshes, lastSort, lastSep = {}, true, 0, nil, nil
        ns.RequestRefresh = function() refreshes = refreshes + 1 end
        C_AuctionHouse = {
          SendSearchQuery = function(key, sorts, sep) sends[#sends + 1] = key.itemID lastSort, lastSep = sorts, sep end,
          MakeItemKey = function(id) return { itemID = id } end,
          IsThrottledMessageSystemReady = function() return ready end,
          GetCommoditySearchResultInfo = function(id, i) return id == 77782 and i == 1 and { unitPrice = 50 } or nil end,
        }
        AuctionHouseFrame = MockWidget()
        f.onEvent(f, "AUCTION_HOUSE_SHOW")
        local btn = ComradeCraftAHPanel.priceBtn
        assert(btn:IsShown() and btn.text == "Price mats (1/4)", "price mats: shown, vendor skipped, priced counted")
        ready = false
        btn.scripts.OnClick(btn)
        assert(#sends == 0, "price mats: throttled click sends nothing")
        ready = true
        btn.scripts.OnClick(btn)
        assert(#sends == 1 and sends[1] == 77781, "price mats: one search, next needed unpriced item")
        assert(lastSort[1].sortOrder == 0 and lastSort[1].reverseSort == false and lastSep == false, "price mats: price sort, args")
        f.onEvent(f, "COMMODITY_SEARCH_RESULTS_UPDATED", 77782)
        btn.scripts.OnClick(btn)
        assert(#sends == 2 and sends[2] == 77783, "price mats: item priced by a result skipped, Wishlist included")
        assert(btn.text == "Mats priced (2/4)" and refreshes == 0, "price mats: done label, refresh waits for result")
        f.onEvent(f, "COMMODITY_SEARCH_RESULTS_UPDATED", 77783)
        btn.scripts.OnClick(btn)
        assert(#sends == 2 and refreshes == 1, "price mats: done refreshes once, no extra search")
        TSM_API = { GetCustomPriceValue = function() return nil end }
        ns.AuctionPanel.UpdatePanel()
        assert(not btn:IsShown(), "price mats: hidden when TSM prices everything")
        TSM_API = nil
        f.onEvent(f, "AUCTION_HOUSE_CLOSED")
        ns.CharData().needs, C_AuctionHouse, AuctionHouseFrame = savedNeeds, savedAH, nil
        ns.RequestRefresh, ComradeCraftDB.ahPrices = savedRR, nil
        ns.DetectPriceSource()
      end

      -- 3. Inbox mail counted in Surplus / owned.
      local me = ns.CharData()
      local oldBags, oldMail = me.bags, me.mail
      me.bags = {}
      GetInboxNumItems = function() return 1 end
      GetInboxItem = function(i, a) if i == 1 and a == 1 then return "Wool", 2592, 134400, 12 end end
      f.onEvent(f, "MAIL_INBOX_UPDATE")
      local oldNeedsM = me.needs
      me.needs = {} -- surplus of the mail itself, whatever our own route needs
      assert(me.mail and me.mail[2592] == 12 and ns.Surplus(me, 2592) == 12, "mail inbox: counted as owned")
      me.needs = oldNeedsM
      GetInboxNumItems, GetInboxItem = nil, nil
      me.mail = oldMail
      do -- Unpaid C.O.D. mail is not owned yet.
        GetInboxNumItems = function() return 1 end
        GetInboxItem = function(i, a) if a == 1 then return "Wool", 2592, 134400, 12 end end
        GetInboxHeaderInfo = function() return nil, nil, "Vez", "Wool", 0, 500 end
        f.onEvent(f, "MAIL_INBOX_UPDATE")
        assert(me.mail == nil, "mail inbox: unpaid C.O.D. not counted")
        GetInboxNumItems, GetInboxItem, GetInboxHeaderInfo = nil, nil, nil
        me.mail = oldMail
      end
      do -- Bank: rescanned while open (withdrawals), kept when unreadable at close; splits skip quivers.
        local oldBank, oldCC = me.bank, C_Container
        local bankItem = { itemID = 2592, stackCount = 5 }
        local placed
        C_Container = {
          GetContainerNumSlots = function(bag) return bag <= 1 and 1 or 0 end,
          GetContainerItemInfo = function(bag) if bag == -1 then return bankItem end end,
          GetContainerNumFreeSlots = function(bag)
            if bag == 0 or bag == 2 then return 1, 1 elseif bag == 1 then return 1, 0 end
            return 0, 0
          end,
          SplitContainerItem = function() end,
          PickupContainerItem = function(bag) placed = bag end,
        }
        f.onEvent(f, "BANKFRAME_OPENED")
        assert(me.bank[2592] == 5, "bank: scanned on open")
        bankItem = nil
        f.onEvent(f, "PLAYERBANKSLOTS_CHANGED")
        assert(me.bank[2592] == nil, "bank: withdrawal rescanned")
        bankItem = { itemID = 2592, stackCount = 3 }
        f.onEvent(f, "BAG_UPDATE_DELAYED")
        assert(me.bank[2592] == 3, "bank: bank-bag change rescanned")
        assert(ns.Bank.WithdrawItem(2592, 2) == 2 and placed == 1, "bank: split lands in a generic bag, not a quiver")
        local sizes = ns.ScanBagSizes()
        assert(sizes[1] == 1 and sizes[2] == nil, "bag sizes: quiver/soul bag skipped")
        C_Container = { GetContainerNumSlots = function() return 0 end, GetContainerItemInfo = function() end }
        f.onEvent(f, "BANKFRAME_CLOSED")
        assert(me.bank[2592] == 3, "bank: unreadable at close, last scan kept")
        f.onEvent(f, "BAG_UPDATE_DELAYED")
        assert(me.bank[2592] == 3, "bank: no rescan once closed")
        assert(ns.Audit.BagSize(14156) == 20 and ns.Audit.BagSize(253664) == nil, "audit: bag slots from ItemSparse")
        C_Container, me.bank = oldCC, oldBank
        me.bags = {}
      end

      -- 4. Wishlist: add, progress, needs injection, ready alert, tracker & UI view.
      me.bags = { [2589] = 4 }
      local w = ns.Wishlist.Add(2963, 2, "Vez", "pour ses sacs", true)
      assert(w and #ns.Wishlist.List() == 1, "wishlist: entry added")
      local prog = ns.Wishlist.Progress(w, me)
      assert(prog.bagReady and prog.ready, "wishlist: 4 linen covers 2x Bolt of Linen")
      ns.Wishlist.CheckReady()
      assert(w.readyAlerted, "wishlist: ready toast fired")
      me.bags = { [2589] = 1 }
      ns.UpdateNeeds(me)
      assert(me.needs[0] and me.needs[0].items[2589] == 3, "wishlist: missing mats injected into needs[0]")
      ComradeCraftDB.ui.sel = "wishlist"
      ns.RefreshWindow()
      assert(ComradeCraftFrame.title.text == "Wishlist", "wishlist: UI view rendered")
      ns.Wishlist.Remove(w.id)
      assert(#ns.Wishlist.List() == 0, "wishlist: removed cleanly")

      -- 5. Merchant auto-buy plan reagents.
      me.needs = { [197] = { name = "Tailoring", items = {}, vendor = { [2320] = 6 }, gross = {}, have = {} } }
      GetMerchantNumItems = function() return 1 end
      GetMerchantItemID = function() return 2320 end
      GetMerchantItemInfo = function() return "Coarse Thread", 134400, 10, 1, -1 end
      GetMerchantItemMaxStack = function() return 20 end
      GetMoney = function() return 10000 end
      local boughtCount = 0
      BuyMerchantItem = function(_, n) boughtCount = boughtCount + n end
      MerchantFrame = MockWidget()
      f.onEvent(f, "MERCHANT_SHOW")
      local mp, mTotal = ns.Merchant.PlanItems()
      assert(#mp == 1 and mp[1].need == 6 and mTotal == 60, "merchant: plan vendor items detected")
      assert(ns.Merchant.BuyAll() == 6 and boughtCount == 6, "merchant: bought exact missing vendor qty")
      do -- Purchases are split by the vendor's max stack.
        local chunks = {}
        BuyMerchantItem = function(_, n) chunks[#chunks + 1] = n end
        assert(ns.Merchant.BuyItem(1, 45, 1) == 45 and table.concat(chunks, ",") == "20,20,5",
          "merchant: split by max stack, got " .. table.concat(chunks, ","))
      end
      f.onEvent(f, "MERCHANT_CLOSED")
      GetMerchantNumItems, GetMerchantItemID, GetMerchantItemInfo, GetMerchantItemMaxStack, GetMoney, BuyMerchantItem, MerchantFrame = nil, nil, nil, nil, nil, nil, nil

      -- 6. Trade helper + Baganator integration.
      me.bags = { [2592] = 10 }
      me.needs = {}
      ComradeCraftDB.chars["Vez-Realm"] = { class = "DRUID", level = 20, professions = {},
        cooldowns = { [2963] = time() + 3600 },
        needs = { [197] = { name = "Tailoring", items = { [2592] = 8 }, when = { [2592] = 1 }, plan = { { spell = 2963 } } } } }
      local bagReg = false
      Baganator = { API = {
        RegisterCornerWidget = function(_, _, cb) bagReg = cb end,
        RequestItemButtonsRefresh = function() end,
      } }
      TradeFrame = MockWidget()
      UnitName = function(u) return u == "NPC" and "Vez" or "Test" end
      f.onEvent(f, "PLAYER_ENTERING_WORLD")
      assert(bagReg, "bags: Baganator corner widget registered")
      f.onEvent(f, "TRADE_SHOW")
      assert(ns.Trade.CurrentRecipient() == "Vez-Realm" and ns.Bags.ActiveRecipient() == "Vez-Realm",
        "trade: active recipient synced with Bags")
      do -- Corner widget: one index build per frame; no dimming when the recipient gets nothing.
        local corner = { dim = MockWidget(), glow = MockWidget(), badgeBg = MockWidget(), badge = MockWidget() }
        local oldBI, oldGT, oldIF, builds = ns.Bags.BuildIndex, GetTime, ns.Mail.ItemsFor, 0
        local forVez = { { item = 2592, inBags = 10 } }
        ns.Mail.ItemsFor = function(to) return to == "Vez-Realm" and forVez or {} end
        ns.Bags.BuildIndex = function(...) builds = builds + 1 return oldBI(...) end
        GetTime = function() return 777 end
        for _ = 1, 5 do assert(bagReg(corner, { itemID = 2592 }) == true, "bags: corner widget hit") end
        assert(builds == 1, "bags: corner widget reuses the frame's index, built " .. builds)
        local oldB = me.bags
        me.bags, forVez = { [99999] = 1 }, {}
        ns.Bags.Refresh()
        corner.dim:Hide()
        assert(bagReg(corner, { itemID = 99999 }) == false and not corner.dim:IsShown(),
          "bags: no dimming when nothing goes to the recipient")
        me.bags, ns.Bags.BuildIndex, GetTime, ns.Mail.ItemsFor = oldB, oldBI, oldGT, oldIF
      end
      do -- Alt+Right-click reserve menu stays shut while a merchant/bank/mail/trade window is open.
        local hooked, opened = nil, 0
        local btn = { HookScript = function(_, _, fn) hooked = fn end, GetID = function() return 1 end }
        local oldOpen, oldAlt = ns.Reserve.OpenMenu, IsAltKeyDown
        ns.Reserve.OpenMenu = function() opened = opened + 1 end
        IsAltKeyDown = function() return true end
        ns.Reserve.AttachButton(btn, 0)
        TradeFrame:Show()
        hooked(btn, "RightButton")
        assert(opened == 0, "reserve: no menu while trading")
        TradeFrame:Hide()
        hooked(btn, "RightButton")
        assert(opened == 1, "reserve: menu opens with no window shown")
        TradeFrame:Show()
        ns.Reserve.OpenMenu, IsAltKeyDown = oldOpen, oldAlt
      end
      f.onEvent(f, "TRADE_CLOSED")
      assert(ns.Trade.CurrentRecipient() == nil, "trade: cleared on close")

      -- 7. Group sub-tabs (overview / mats / upgrades / de) + cooldowns render cleanly.
      ComradeCraftDB.ui.sel = "group"
      for _, gt in ipairs({ "overview", "mats", "upgrades", "de" }) do
        ComradeCraftDB.ui.groupTab = gt
        ns.RefreshWindow()
      end
      ComradeCraftDB.ui.groupTab = "overview"
      Baganator, TradeFrame = nil, nil
      UnitName = function() return "Test" end
      ComradeCraftDB.chars["Vez-Realm"] = nil
      me.bags = oldBags
      ns.UpdateNeeds(me)
      ns.RefreshWindow()
      end)()

      ;(function() -- Trainer refusal deferral + Synergies + Audit + Loot + AH Panel + Buy-vs-Farm gold arbitrage.
      -- 1. Trainer refused at 115 defers unconfirmed ~110 recipes to 125 (so known crafts level 115->125).
      ComradeCraftDB.trainerRefused = { [1346] = { line = 197, rank = 115, name = "Georgio Bolero" } }
      local tr = ns.TrainerRecipes(197, 150, {})
      assert(tr[3848] == 125, "trainer deferral: req 110 deferred to 125 when refused at 115, got " .. tostring(tr[3848]))
      -- Eligibility uses the planned character's rank, not the logged-in one's (86 here).
      do
        local lib = LibStub("LibProfessionDB-1.0", true)
        local oldSrc = lib.GetRecipeSources
        lib.GetRecipeSources = function(self, s)
          if s == 3848 then return { trainer = { { id = 1346 } } } end
          return oldSrc(self, s)
        end
        local e0, e1 = ns.HasEligibleTrainer(3848), ns.HasEligibleTrainer(3848, 120)
        lib.GetRecipeSources = oldSrc
        assert(e0 == false and e1 == true, "trainer refusal: per planned rank, got " .. tostring(e0) .. ", " .. tostring(e1))
      end
      ComradeCraftDB.trainerRefused = nil

      -- 2. Group Upgrades Audit: small bags & missing enchants.
      local me = ns.CharData()
      local savedB, savedK, savedBS, savedEn, savedEq = me.bags, me.known, me.bagSizes, me.enchants, me.equipped
      me.known = { [197] = { [3755] = true, [2963] = true } } -- 3755 = Linen Bag / Woolen Bag check via 3813 (Woolen Bag 8-slot)
      if ns.Recipes[3813] then me.known[197][3813] = true end
      ComradeCraftDB.chars["Wo-Realm"] = { class = "MAGE", level = 10, bagSizes = { 6, 6, 6, 6 },
        professions = { Tailoring = { skillLine = 197, rank = 45, max = 75 } },
        needs = { [197] = { name = "Tailoring", items = { [2996] = 10 }, when = { [2996] = 1 } } } }
      local aud = ns.Audit.Run()
      local foundBag = false
      for _, grp in ipairs(aud) do
        if grp.targetKey == "Wo-Realm" then
          for _, u in ipairs(grp.items) do if u.kind == "bag" then foundBag = true end end
        end
      end
      assert(foundBag, "audit: small bags detected for Wo")

      -- 3. Cross-profession synergy: group spare Linen Cloth (2589) -> Test crafts Bolt (2996) for Wo.
      me.bags = { [2589] = 40 }
      me.needs = {}
      local syns = ns.Synergies.Find()
      assert(#syns >= 1 and syns[1].kind == "craft", "synergies: raw->intermediate synergy detected")

      -- 4. Gold-aware Buy vs Farm arbitrage.
      local oldPS = ns.PriceSource
      ns.PriceSource = function() return 100 end -- 1s each
      local cheapAdv = ns.FarmAdvice.Evaluate(2589, 10, 1000000) -- 10s vs 100g -> buy
      local expAdv = ns.FarmAdvice.Evaluate(2589, 10, 500)       -- 10s vs 5s -> farm
      assert(cheapAdv.action == "buy" and expAdv.action == "farm", "farm advice: respects player gold balance")
      ns.PriceSource = oldPS

      -- 5. Auction House side panel + 1-click search.
      me.needs = { [197] = { name = "Tailoring", items = { [2589] = 20 }, when = { [2589] = 1 } } }
      local searched
      C_AuctionHouse = { SendBrowseQuery = function(q) searched = q.searchString end }
      AuctionHouseFrame = MockWidget()
      f.onEvent(f, "AUCTION_HOUSE_SHOW")
      local ahItems = ns.AuctionPanel.Items()
      assert(#ahItems == 1 and ahItems[1].item == 2589, "ah panel: missing mats listed")
      assert(ns.AuctionPanel.SearchItem(2589) and searched == "Item2589", "ah panel: 1-click AH search")
      f.onEvent(f, "AUCTION_HOUSE_CLOSED")
      C_AuctionHouse, AuctionHouseFrame = nil, nil

      -- 6. Loot roll hint on urgent material.
      GetLootRollItemLink = function() return "|Hitem:2996|h[Bolt]|h" end
      local logBefore = #__log
      f.onEvent(f, "START_LOOT_ROLL", 1)
      assert(#__log > logBefore and __log[#__log]:find("Wo x10", 1, true), "loot: roll hint printed for urgent mat")
      GetLootRollItemLink = nil

      ComradeCraftDB.chars["Wo-Realm"] = nil
      me.bags, me.known, me.bagSizes, me.enchants, me.equipped = savedB, savedK, savedBS, savedEn, savedEq
      ns.UpdateNeeds(me)
      end)()

      -- BoP / soulbound gear: never suggest keeping for another player, never suggest AH sell,
      -- and only suggest disenchant when the holder themselves is an enchanter.
      ;(function()
        local me = ComradeCraftDB.chars["Test-Realm"]
        local savedB, savedBound, savedP = me.bags, me.bound, me.professions
        local savedGet = GetItemInfo
        local savedPS = ns.PriceSource
        ComradeCraftDB.chars["Acuponctus-Realm"] = {
          class = "MAGE", level = 29, equipped = {},
          professions = { Enchanting = { skillLine = 333, rank = 75, max = 150 } },
        }
        -- Item 281318: BoP (bindType=1) green off-hand (classID=4, sub=0, INVTYPE_HOLDABLE).
        -- Item 281319: BoE (bindType=2) green off-hand, but soulbound in bags via me.bound.
        GetItemInfo = function(id)
          if id == 281318 then
            return "Bouquet of Auberdine Flowers", "|Hitem:281318|h[Bouquet]|h", 2, 29, 25,
              "Armor", "Miscellaneous", 1, "INVTYPE_HOLDABLE", 1, 1578, 4, 0, 1
          elseif id == 281319 then
            return "Soulbound Offhand", "|Hitem:281319|h[Soulbound]|h", 2, 29, 25,
              "Armor", "Miscellaneous", 1, "INVTYPE_HOLDABLE", 1, 1578, 4, 0, 2
          end
          return savedGet(id)
        end
        ns.PriceSource = function() return 999999 end
        -- Case 1: holder IS an enchanter -> disenchant (not gear for Acuponctus, not AH sell, no enchanter redirect).
        me.professions = { Enchanting = { skillLine = 333, rank = 100, max = 150 } }
        me.bags = { [281318] = 1, [281319] = 1 }
        me.bound = { [281319] = true }
        local adv = ns.BagAdvice("Test-Realm")
        assert(#adv == 2, "bop advice (enchanter): expected 2 entries, got " .. #adv)
        for _, a in ipairs(adv) do
          assert(a.verdict == "disenchant" and a.to == nil and a.enchanter == nil,
            "bop advice (enchanter): got verdict=" .. tostring(a.verdict) .. " to=" .. tostring(a.to))
        end
        -- Case 2: holder is NOT an enchanter -> omitted (cannot give BoP/soulbound gear nor send to another enchanter).
        me.professions = { Tailoring = { skillLine = 197, rank = 115, max = 150 } }
        local adv2 = ns.BagAdvice("Test-Realm")
        assert(#adv2 == 0, "bop advice (non-enchanter): expected 0 entries, got " .. #adv2)
        ComradeCraftDB.chars["Acuponctus-Realm"] = nil
        me.bags, me.bound, me.professions = savedB, savedBound, savedP
        GetItemInfo, ns.PriceSource = savedGet, savedPS
      end)()

      -- GearScore & Craftable BiS: 2H vs 1H enchant subclass fix, spec weights (Frost Mage, etc.),
      -- 2H vs 1H+OH comparison, self-crafts, guild directory crafters, and top-5 per-slot BiS.
      ;(function()
        local GS = ns.GearScore
        assert(GS, "gearscore: module loaded")
        -- 1. Enchant subclass bug fix: 2H enchant (7793 / 13695) must NOT match a 1H dagger (class=2, sub=15).
        assert(not GS.EnchantMatchesItem(7793, 2, GS.INVTYPE.INVTYPE_WEAPON, 15), "enchant: 2H Lesser Int must not match dagger")
        assert(not GS.EnchantMatchesItem(13695, 2, GS.INVTYPE.INVTYPE_WEAPON, 15), "enchant: 2H Impact must not match dagger")
        assert(GS.EnchantMatchesItem(7793, 2, GS.INVTYPE.INVTYPE_2HWEAPON, 10), "enchant: 2H Lesser Int matches staff")
        assert(GS.EnchantMatchesItem(22749, 2, GS.INVTYPE.INVTYPE_WEAPON, 15), "enchant: Weapon Spell Power matches dagger")
        assert(GS.EnchantMatchesItem(21931, 2, GS.INVTYPE.INVTYPE_WEAPON, 15), "enchant: Winter's Might matches dagger")
        -- Shield enchant (13631, sub=64) must match shield (sub=6) and NOT cloth chest (sub=1) or off-hand (sub=0).
        assert(GS.EnchantMatchesItem(13631, 4, GS.INVTYPE.INVTYPE_SHIELD, 6), "enchant: Shield Stamina matches shield")
        assert(not GS.EnchantMatchesItem(13631, 4, GS.INVTYPE.INVTYPE_CHEST, 1), "enchant: Shield Stamina must not match chest")
        assert(not GS.EnchantMatchesItem(13631, 4, GS.INVTYPE.INVTYPE_HOLDABLE, 0), "enchant: Shield Stamina must not match holdable")
        assert(GS.EnchantMatchesItem(1219577, 4, GS.INVTYPE.INVTYPE_HOLDABLE, 0), "enchant: Off-Hand Superior Int matches holdable")

        -- 2. Spec enchant scoring: Frost Mage prefers Frost/Spell Power & rejects Striking/Fire/Mining.
        local frostMage = { class = "MAGE", spec = "Givre", level = 40 }
        local fireMage = { class = "MAGE", spec = "Fire", level = 40 }
        local armsWar = { class = "WARRIOR", spec = "Arms", level = 40 }
        local holyPri = { class = "PRIEST", spec = "Holy", level = 40 }
        assert(GS.GetSpec(frostMage) == "frost", "spec: French Givre -> frost")
        assert(GS.ScoreEnchant(21931, frostMage) > 0 and GS.ScoreEnchant(21931, fireMage) == 0, "enchant: Winter's Might for Frost only")
        assert(GS.ScoreEnchant(13693, frostMage) == 0 and GS.ScoreEnchant(13693, armsWar) > 0, "enchant: Striking for Warrior, not Mage")
        assert(GS.ScoreEnchant(25074, frostMage) > 0 and GS.ScoreEnchant(25078, frostMage) == 0, "enchant: Frost Gloves > Fire Gloves for Frost")
        assert(GS.ScoreEnchant(13612, frostMage) == 0, "enchant: Mining utility enchant skipped")
        assert(GS.ScoreEnchant(22750, holyPri) > GS.ScoreEnchant(22749, holyPri), "enchant: Healing Power > Spell Power for Holy Priest")

        -- 3. Standalone stat weights: Frost Spell Damage >> Intellect; Fire SP = 0 for Frost; 2H vs 1H+OH.
        local savedGet, savedStats = GetItemInfo, GetItemStats
        local items = {
          -- [id] = { name, ilvl, req, eqLoc, classID, subID, bind, stats }
          [99101] = { "Frost Gloves",   30, 28, "INVTYPE_HAND",     4, 1, 2, { ITEM_MOD_FROST_DAMAGE_DONE_SHORT = 10 } },
          [99102] = { "Int Gloves",     30, 28, "INVTYPE_HAND",     4, 1, 2, { ITEM_MOD_INTELLECT_SHORT = 10 } },
          [99103] = { "Fire Gloves",    30, 28, "INVTYPE_HAND",     4, 1, 2, { ITEM_MOD_FIRE_DAMAGE_DONE_SHORT = 15 } },
          [99104] = { "Worn Dagger",    25, 22, "INVTYPE_WEAPON",   2, 15, 1, { ITEM_MOD_INTELLECT_SHORT = 6, ITEM_MOD_FROST_DAMAGE_DONE_SHORT = 6, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 15 } },
          [99105] = { "Worn Offhand",   25, 22, "INVTYPE_HOLDABLE", 4, 0, 1, { ITEM_MOD_INTELLECT_SHORT = 5, ITEM_MOD_FROST_DAMAGE_DONE_SHORT = 7 } },
          [99106] = { "Weak Staff",     30, 28, "INVTYPE_2HWEAPON", 2, 10, 2, { ITEM_MOD_INTELLECT_SHORT = 10, ITEM_MOD_FROST_DAMAGE_DONE_SHORT = 8, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 30 } },
          [99107] = { "Strong Staff",   38, 35, "INVTYPE_2HWEAPON", 2, 10, 2, { ITEM_MOD_INTELLECT_SHORT = 15, ITEM_MOD_FROST_DAMAGE_DONE_SHORT = 20, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 32 } },
          [99108] = { "Magic Wand",     25, 20, "INVTYPE_RANGEDRIGHT", 2, 19, 2, { ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 20 } },
          [99109] = { "Melee Sword",    35, 30, "INVTYPE_WEAPON",   2, 7, 2, { ITEM_MOD_STRENGTH_SHORT = 10, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 40 } },
          [99110] = { "BoP Frost Robe", 38, 35, "INVTYPE_CHEST",    4, 1, 1, { ITEM_MOD_FROST_DAMAGE_DONE_SHORT = 22, ITEM_MOD_INTELLECT_SHORT = 10 } },
        }
        GetItemInfo = function(id)
          local nid = type(id) == "string" and tonumber(id:match("item:(%d+)")) or id
          local it = items[nid]
          if it then return it[1], "|Hitem:" .. nid .. "|h[" .. it[1] .. "]|h", 2, it[2], it[3], "", "", 1, it[4], 1, 0, it[5], it[6], it[7] end
          return savedGet(id)
        end
        GetItemStats = function(link)
          local nid = type(link) == "string" and tonumber(link:match("item:(%d+)")) or link
          return items[nid] and items[nid][8] or nil
        end
        local sFrost = GS.ScoreItem(99101, frostMage)
        local sInt = GS.ScoreItem(99102, frostMage)
        local sFire = GS.ScoreItem(99103, frostMage)
        assert(sFrost > sInt, "frost mage: +10 Frost SP (" .. tostring(sFrost) .. ") must beat +10 Int (" .. tostring(sInt) .. ")")
        assert(sFire == 0, "frost mage: Fire SP must score 0, got " .. tostring(sFire))
        assert(GS.ScoreItem(99103, fireMage) > GS.ScoreItem(99102, fireMage), "fire mage: Fire SP beats Int")
        assert(GS.ScoreItem(99109, frostMage) == 0, "frost mage: melee sword scores 0")
        assert(GS.ScoreItem(99109, armsWar) > 500, "arms warrior: melee sword scores high")

        -- 2H Staff vs Dagger + Off-Hand combined: Weak Staff loses, Strong Staff wins; Wand upgrades empty ranged.
        frostMage.equipped = { [10] = 99102, [16] = 99104, [17] = 99105 }
        assert(not ns.UpgradeFor(99106, frostMage), "2H vs 1H+OH: weak staff must NOT beat dagger + off-hand")
        assert(ns.UpgradeFor(99107, frostMage), "2H vs 1H+OH: strong staff beats dagger + off-hand")
        assert(ns.UpgradeFor(99101, frostMage), "frost gloves beat int gloves")
        assert(ns.UpgradeFor(99108, frostMage), "wand upgrades empty ranged slot")
        assert(not ns.UpgradeFor(99109, frostMage), "melee sword is not an upgrade for frost mage")

        -- Shield-tank Paladin/Warrior peer (e.g. Vezareth: Bronze Mace + Outrunner's Shield, no synced spec or early Ret talent):
        -- auto-infers protection, blocks 2H weapons, and honors explicit specOverride when manually set.
        items[2848]  = { "Bronze Mace",        21, 16, "INVTYPE_WEAPON",   2, 4, 2, { ITEM_MOD_STRENGTH_SHORT = 4, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 14.5 } }
        items[15504] = { "Outrunner's Shield", 22, 17, "INVTYPE_SHIELD",   4, 6, 2, { ITEM_MOD_STAMINA_SHORT = 5, RESISTANCE0_NAME = 410 } }
        items[99111] = { "Heavy 2H Greatsword",25, 20, "INVTYPE_2HWEAPON", 2, 8, 2, { ITEM_MOD_STRENGTH_SHORT = 12, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 26.0 } }
        items[99112] = { "Knightly 1H Mace",   24, 19, "INVTYPE_WEAPON",   2, 4, 2, { ITEM_MOD_STAMINA_SHORT = 6, ITEM_MOD_STRENGTH_SHORT = 4, ITEM_MOD_DAMAGE_PER_SECOND_SHORT = 18.5 } }
        local vezareth = { class = "PALADIN", level = 20, equipped = { [16] = 2848, [17] = 15504 } }
        assert(GS.GetSpec(vezareth) == "protection", "shield paladin peer without spec -> protection, got " .. tostring(GS.GetSpec(vezareth)))
        assert(not GS.ItemFits(99111, vezareth), "shield paladin peer must NOT fit 2H weapon")
        assert(not ns.UpgradeFor(99111, vezareth), "shield paladin peer must NOT get 2H weapon upgrade")
        assert(ns.UpgradeFor(99112, vezareth), "shield paladin peer still gets 1H mace upgrade")
        vezareth.spec = "Retribution" -- e.g. 5 early points in Benediction while tanking with a shield
        assert(GS.GetSpec(vezareth) == "protection", "shield paladin with auto Ret talent still infers protection")
        vezareth.specOverride = "retribution" -- explicit manual override wins
        assert(GS.GetSpec(vezareth) == "retribution" and GS.ItemFits(99111, vezareth), "manual specOverride=retribution allows 2H")

        -- 4. Audit end-to-end: Frost Mage with unenchanted dagger + off-hand never gets 2H enchant,
        -- gets Spell Power on dagger, gets self BoP robe & guild directory upgrade!
        local me = ns.CharData()
        local savedState = { c = me.class, l = me.level, s = me.spec, so = me.specOverride,
          eq = me.equipped, eql = me.equippedLinks, en = me.enchants, kn = me.known, b = me.bags, p = me.professions }
        local savedDir = ComradeCraftDB.directory
        ns.Recipes[999101] = { 197, 150, 200, 1, 99101, 1, { 2589, 1 } }
        ns.Recipes[999110] = { 197, 150, 200, 1, 99110, 1, { 2589, 1 } }
        me.class, me.level, me.spec, me.specOverride = "MAGE", 40, "Frost", nil
        me.equipped = { [10] = 99102, [16] = 99104, [17] = 99105 }
        me.equippedLinks = nil
        me.enchants = { [16] = 0, [17] = 0 }
        -- Me knows 2H Lesser Intellect (7793), Weapon Striking (13693), Weapon Spell Power (22749),
        -- Off-Hand Superior Int (1219577), and BoP Frost Robe (999110).
        me.known = { [333] = { [7793] = true, [13693] = true, [22749] = true, [1219577] = true }, [197] = { [999110] = true } }
        ComradeCraftDB.directory = {
          ["GuildTailor-Realm"] = { cl = "MAGE", lv = 45, p = { [197] = { 225, 225, "Tailoring" } },
            r = { [999101] = true }, seen = time() },
        }
        if ns.Directory then ns.Directory.OnEntry = ns.Directory.OnEntry end
        -- Force directory index rebuild by toggling guild update handler.
        f.onEvent(f, "PLAYER_GUILD_UPDATE")
        local aud = ns.Audit.Run()
        local myGrp
        for _, g in ipairs(aud) do if g.isMe then myGrp = g break end end
        assert(myGrp, "audit bis: found current char upgrades")
        local saw2H, sawSP, sawOH, sawSelfBoP, sawGuildGloves = false, false, false, false, false
        for _, u in ipairs(myGrp.items) do
          if u.spell == 7793 then saw2H = true end
          if u.kind == "enchant" and u.spell == 22749 then sawSP = true end
          if u.kind == "enchant" and u.spell == 1219577 then sawOH = true end
          if u.kind == "gear" and u.item == 99110 and u.ownCrafter then sawSelfBoP = true end
          if u.kind == "gear" and u.item == 99101 and u.guildCrafter then sawGuildGloves = true end
        end
        assert(not saw2H, "audit bis: must NEVER suggest 2H enchant on dagger!")
        assert(sawSP, "audit bis: must suggest Spell Power on dagger")
        assert(sawOH, "audit bis: must suggest Off-Hand enchant on holdable")
        assert(sawSelfBoP, "audit bis: self BoP craft included")
        assert(sawGuildGloves, "audit bis: guild directory Frost Gloves included")
        -- 5. Features #1-#7: Mats status, Request->Mail reagents, Talent-spell auto-spec & sync,
        --    Soon (+1..4 lvl) BiS, Spec consumables, Loot recipe tooltip BiS, Trainer panel highlights.
        -- #1 MatsStatus: me has 10 linen -> recipe 999110 (needs 1 linen) is ready!
        me.bags = { [2589] = 10 }
        local ms = ns.Audit.MatsStatus(999110, 1)
        assert(ms and ms.ready, "mats status: 10 linen covers 1 linen craft")
        -- #2 Outgoing request reagents appear in Mail.ItemsFor(crafter) automatically.
        ComradeCraftDB.peers = ComradeCraftDB.peers or {}
        ComradeCraftDB.peers["peerCr"] = { included = true, name = "Crafter" }
        ComradeCraftDB.remote = ComradeCraftDB.remote or {}
        ComradeCraftDB.remote["Crafter-Realm"] = { class = "MAGE", level = 40, peer = "peerCr", bags = {} }
        ComradeCraftDB.requests = ComradeCraftDB.requests or {}
        ComradeCraftDB.requests["req-mats-1"] = { id = "req-mats-1", from = ns.CharKey(), to = "Crafter-Realm",
          toPeer = "peerCr", spell = 2963, item = 2996, qty = 2, status = "pending", updated = time() }
        local mItems = ns.Mail.ItemsFor("Crafter-Realm")
        local foundLinen = false
        for _, it in ipairs(mItems) do if it.item == 2589 and it.n == 4 and it.request then foundLinen = true end end
        assert(foundLinen, "request->mail: 4 linen for outgoing 2x Bolt request attached for crafter")
        ComradeCraftDB.requests["req-mats-1"] = nil
        ComradeCraftDB.remote["Crafter-Realm"], ComradeCraftDB.peers["peerCr"] = nil, nil
        -- #3 Talent-spell spec auto-detection (Frost Mage via Ice Barrier 11426 + Cold Snap 12472) & Sync specOverride.
        IsPlayerSpell = function(id) return id == 11426 or id == 12472 end
        assert(GS.DetectSpecFromSpells("MAGE") == "frost", "spec detect: Frost talents -> frost")
        IsPlayerSpell = nil
        assert(ns.Sync.CleanRecord({ class = "MAGE", specOverride = "frost" }).specOverride == "frost", "sync: specOverride preserved")
        -- #6 Upcoming (+1..4 lvl) BiS: level 40 Frost Mage sees lvl 43 Frost Mantle in grp.soon.
        items[99111] = { "Frost Mantle", 45, 43, "INVTYPE_SHOULDER", 4, 1, 2, { ITEM_MOD_FROST_DAMAGE_DONE_SHORT = 18 } }
        ns.Recipes[999111] = { 197, 200, 230, 1, 99111, 1, { 2589, 2 } }
        me.known[197][999111] = true
        -- #7 Spec-matched consumables: Frost Mage knows Elixir of Frost Power (21923) + Lesser Wizard Oil (25126).
        me.known[171] = { [21923] = true }
        me.known[333][25126] = true
        local aud2 = ns.Audit.Run()
        local myGrp2
        for _, g in ipairs(aud2) do if g.isMe then myGrp2 = g break end end
        assert(myGrp2 and myGrp2.soon and #myGrp2.soon >= 1 and myGrp2.soon[1].item == 99111, "audit soon: lvl 43 Frost Mantle shown")
        local sawFrostElixir, sawWizOil = false, false
        for _, cn in ipairs(myGrp2.consumables or {}) do
          if cn.spell == 21923 then sawFrostElixir = true end
          if cn.spell == 25126 then sawWizOil = true end
        end
        assert(sawFrostElixir and sawWizOil, "audit consumables: Frost Elixir + Wizard Oil suggested")
        -- Two of your characters know the same elixir: equal scores tie-break on priority, no error.
        ComradeCraftDB.chars["Twin-Realm"] = { class = "MAGE", level = 40, known = { [171] = { [21923] = true } }, updated = time() + 5 }
        local okTie, errTie = pcall(ns.Audit.Run)
        assert(okTie, "audit consumables: tie on score, got " .. tostring(errTie))
        ComradeCraftDB.chars["Twin-Realm"] = nil
        -- #5 Trainer highlights: available trainer recipe crafting Frost Gloves (999101) flagged as upgrade!
        local oldSN = ns.SpellName
        ns.SpellName = function(sp) return sp == 999101 and "Frost Gloves" or oldSN(sp) end
        GetNumTrainerServices = function() return 1 end
        GetTrainerServiceInfo = function() return "Frost Gloves", nil, "available" end
        GetTrainerServiceSkillReq = function() return "Tailoring", 150, true end
        GetTrainerServiceCost = function() return 500 end
        me.professions = { Tailoring = { skillLine = 197, rank = 200, max = 225 } }
        local th = ns.Trainer.Highlights()
        assert(#th == 1 and th[1].spell == 999101 and th[1].prio == 2, "trainer: BiS upgrade recipe highlighted")
        ns.SpellName = oldSN
        do -- Trainer click re-resolves the service by name and cost (the list shifts after learning).
          local tl = { { "Linen Belt", 125 }, { "Frost Gloves", 500 } }
          GetNumTrainerServices = function() return #tl end
          GetTrainerServiceInfo = function(i) return tl[i] and tl[i][1], nil, "available" end
          GetTrainerServiceCost = function(i) return tl[i] and tl[i][2] end
          assert(ns.Trainer.ResolveService(1, "Frost Gloves", 500) == 2, "trainer: stale index re-resolved")
          assert(ns.Trainer.ResolveService(2, "Frost Gloves", 500) == 2, "trainer: current index kept")
          assert(ns.Trainer.ResolveService(1, "Frost Gloves", 900) == nil, "trainer: no match -> no buy")
        end
        GetNumTrainerServices, GetTrainerServiceInfo, GetTrainerServiceSkillReq, GetTrainerServiceCost = nil, nil, nil, nil
        ns.Recipes[999111] = nil

        -- #8 Postbox mailbox compatibility: anchors to PostboxFrame (UIParent child), switches to
        --    Postbox Send tab, fills ToBox/SubjectBox/BodyBox, and reads CurrentRecipient from ToBox.
        local pbSend = MockWidget()
        pbSend.shown = false
        pbSend.ToBox = MockWidget()
        pbSend.SubjectBox = MockWidget()
        pbSend.BodyBox = MockWidget()
        local pbSendBtn = MockWidget()
        pbSendBtn.Click = function() pbSend.shown = true end
        PostboxFrame = MockWidget()
        PostboxFrame.shown = true
        PostboxFrame.Tabs = { send = pbSend }
        PostboxFrame.TabButtons = { send = pbSendBtn }
        ComradeCraftDB.chars["Vez Stone-Realm"] = { class = "DRUID", level = 20 }
        f.onEvent(f, "MAIL_SHOW")
        assert(ComradeCraftMailPanel and ComradeCraftMailPanel:IsShown(), "postbox: mail panel visible")
        assert(ns.Mail.CurrentRecipient() == nil, "postbox: nil while on Collect tab")
        ns.Mail.SelectRecipient("Vez Stone-Realm")
        assert(pbSend:IsShown() and pbSend.ToBox:GetText() == "Vez Stone" and pbSend.SubjectBox:GetText() == "ComradeCraft",
          "postbox: SelectRecipient switched to send tab and filled full First Last + Subject")
        assert(ns.Mail.CurrentRecipient() == "Vez Stone-Realm", "postbox: CurrentRecipient reads Postbox ToBox")
        ns.Mail.PrepareRequest({ id = "pb-1", to = "Vez Stone-Realm", spell = 2963, qty = 2, note = "merci!" })
        assert(pbSend.SubjectBox:GetText():find("[CC:2963:2:pb-1]", 1, true) and pbSend.BodyBox:GetText() == "merci!",
          "postbox: PrepareRequest fills Postbox SubjectBox and BodyBox")
        -- Forever mail safety: legacy half-name ("LegacyOnly-Realm") must NEVER overwrite ToBox with a half-name,
        -- but MUST preserve an existing matching full name ("LegacyOnly Jenkins") already in ToBox!
        ComradeCraftDB.chars["LegacyOnly-Realm"] = { class = "HUNTER", level = 20 }
        pbSend.ToBox:SetText("")
        ns.Mail.SelectRecipient("LegacyOnly-Realm")
        assert(pbSend.ToBox:GetText() == "", "forever mail safety: refuses to fill half-name into ToBox")
        pbSend.ToBox:SetText("LegacyOnly Jenkins")
        ns.Mail.SelectRecipient("LegacyOnly-Realm")
        assert(pbSend.ToBox:GetText() == "LegacyOnly Jenkins", "forever mail safety: keeps full name already in ToBox")
        ComradeCraftDB.chars["LegacyOnly-Realm"], ComradeCraftDB.chars["Vez Stone-Realm"] = nil, nil
        -- Forever UnitFullName: joins 2 return values (first, surname) without dropping surname.
        local oldUN = UnitName
        UnitName = function() return "Jhf", "Mage" end
        assert(ns.UnitFullName("player") == "Jhf Mage", "forever fullname: joins First + Surname")
        UnitName = oldUN
        f.onEvent(f, "MAIL_CLOSED")
        assert(not ComradeCraftMailPanel:IsShown(), "postbox: mail panel hidden on MAIL_CLOSED")
        PostboxFrame = nil

        -- #9 Bagnon / BagBrother bag highlighting: real frames only (skips descriptors & cached alts),
        --    draws crisp border + mailbox badge in normal & focus modes!
        local bbBtn = MockWidget()
        bbBtn.info = { itemID = 2589 }
        bbBtn.bag = 0
        local bbFrame = MockWidget()
        bbFrame[0] = true
        bbFrame.shown = true
        bbFrame.IsCached = function() return false end
        bbFrame.ItemGroup = { buttons = { bbBtn } }
        Bagnon = { Frames = { Iterate = function() return ipairs({ { id = "bank" }, bbFrame }) end } }
        ComradeCraftDB.chars["Vez-Realm"] = { class = "DRUID", level = 20,
          needs = { [197] = { name = "Tailoring", items = { [2589] = 5 }, when = { [2589] = 1 } } } }
        me.bags = { [2589] = 10 }
        me.needs = {}
        ns.Bags.Refresh()
        assert(ns.Bags.ItemState(2589) and ns.Bags.ItemState(2589).urgency == 1, "bags: Bagnon item highlighted with urgency 1")
        -- #10 Forever two-part names ("Mirandaa Jenkins") + unknown recipe scroll in bags highlighted & mailable!
        ComradeCraftDB.chars["Mirandaa Jenkins-Realm"] = { class = "HUNTER", level = 25,
          professions = { Leatherworking = { skillLine = 165, rank = 95, max = 150 } }, known = { [165] = {} } }
        assert(ns.Mail.KeyForName("Mirandaa Jenkins") == "Mirandaa Jenkins-Realm", "mail: Forever 2-part name matched")
        assert(ns.Mail.KeyForName("Mirandaa") == "Mirandaa Jenkins-Realm", "mail: first-name fallback matched")
        -- Find any Leatherworking (165) recipe item from LibProfessionDB to test unknown pattern in bags.
        local lpdb = LibStub("LibProfessionDB-1.0")
        local lwPatternItem
        for sp, e in pairs(lpdb:GetRecipes(165) or {}) do
          if type(e) == "table" and e.itemId and e.itemId > 0 then lwPatternItem = e.itemId break end
        end
        assert(lwPatternItem, "test setup: found LW pattern item")
        me.bags[lwPatternItem] = 1
        local mirItems = ns.Mail.ItemsFor("Mirandaa Jenkins-Realm")
        local foundPat = false
        for _, it in ipairs(mirItems) do if it.item == lwPatternItem and it.recipe then foundPat = true end end
        assert(foundPat, "mail: unknown LW pattern included in Mail.ItemsFor(Mirandaa)")
        assert(ns.Bags.ItemState(lwPatternItem) ~= nil, "bags: unknown LW pattern highlighted in normal mode")
        assert(ns.Bags.ItemState(lwPatternItem, "Mirandaa Jenkins-Realm") ~= nil, "bags: unknown LW pattern highlighted in focus mode")
        me.bags[lwPatternItem] = nil
        -- #11 Bank-only items: flagged as inBank (inBags=0), not highlighted in bags, button disabled.
        local savedBank = me.bank
        me.bags = {}
        me.bank = { [2589] = 25 }
        local bItems = ns.Mail.ItemsFor("Vez-Realm")
        assert(#bItems == 1 and bItems[1].inBags == 0 and bItems[1].inBank == 5, "mail bank-only: 0 inBags, 5 inBank")
        assert(ns.Bags.ItemState(2589) == nil and ns.Bags.ItemState(2589, "Vez-Realm") == nil, "bags: bank-only not highlighted")
        me.bank = savedBank
        -- #12 Guild roster auto-migration of legacy 1-word alt keys + Expert/Artisan trainers!
        ComradeCraftDB.chars["AltOne-Realm"] = { class = "ROGUE", level = 22, shared = true }
        IsInGuild = function() return true end
        GetNumGuildMembers = function() return 1 end
        GetGuildRosterInfo = function() return "AltOne Shadow-Realm" end
        f.onEvent(f, "GUILD_ROSTER_UPDATE")
        assert(ComradeCraftDB.chars["AltOne Shadow-Realm"] and not ComradeCraftDB.chars["AltOne-Realm"],
          "migration: legacy alt key auto-upgraded from guild roster without logging in")
        ComradeCraftDB.chars["AltOne Shadow-Realm"] = nil
        IsInGuild, GetNumGuildMembers, GetGuildRosterInfo = nil, nil, nil
        -- Expert & Artisan trainers for Alliance (incl. gathering professions like Herbalism/Mining/Skinning).
        UnitFactionGroup = function() return "Alliance" end
        local raTail = ns.RankAdvice({ skillLine = 197, rank = 150, max = 150 })
        assert(raTail and raTail.entries[1] and raTail.entries[1].label == "Georgio Bolero", "expert trainer: Alliance Tailoring = Georgio Bolero")
        local raEnch = ns.RankAdvice({ skillLine = 333, rank = 150, max = 150 })
        assert(raEnch and raEnch.entries[1] and raEnch.entries[1].label == "Kitta Firewind", "expert trainer: Alliance Enchanting = Kitta Firewind")
        local raHerb = ns.DescribeNeed({ skillLine = 182, rank = 140, max = 150 }, {})
        assert(raHerb and raHerb.rank and raHerb.rank.entries[1].label == "Firodren Mooncaller", "expert trainer: gathering Herbalism = Firodren Mooncaller")
        local raArtLW = ns.RankAdvice({ skillLine = 165, rank = 225, max = 225 })
        assert(raArtLW and raArtLW.entries[1] and raArtLW.entries[1].label == "Drakk Stonehand", "artisan trainer: Alliance LW = Drakk Stonehand")
        -- Horde Expert & Artisan trainers + Expert rank books (Cooking 16072, First Aid 16084, Fishing 16083).
        UnitFactionGroup = function() return "Horde" end
        assert(ns.RankAdvice({ skillLine = 165, rank = 150, max = 150 }).entries[1].label == "Una", "horde expert LW = Una")
        assert(ns.RankAdvice({ skillLine = 171, rank = 150, max = 150 }).entries[1].label == "Doctor Herbert Halsey", "horde expert Alch")
        assert(ns.RankAdvice({ skillLine = 197, rank = 150, max = 150 }).entries[1].label == "Josef Gregorian", "horde expert Tailor")
        assert(ns.RankAdvice({ skillLine = 333, rank = 150, max = 150 }).entries[1].label == "Hgarth", "horde expert Ench")
        assert(ns.RankAdvice({ skillLine = 165, rank = 225, max = 225 }).entries[1].label == "Hahrana Ironhide", "horde artisan LW")
        assert(ns.RankAdvice({ skillLine = 171, rank = 225, max = 225 }).entries[1].label == "Rogvar", "horde artisan Alch")
        assert(ns.RankAdvice({ skillLine = 197, rank = 225, max = 225 }).entries[1].label == "Daryl Stack", "horde artisan Tailor")
        local raHordeCook = ns.RankAdvice({ skillLine = 185, rank = 150, max = 150 })
        assert(raHordeCook.entries[1].item == 16072 and raHordeCook.entries[1].detail:find("Wulan", 1, true),
          "horde expert cooking book 16072 from Wulan")
        local raHordeFA = ns.RankAdvice({ skillLine = 129, rank = 150, max = 150 })
        assert(raHordeFA.entries[1].item == 16084 and raHordeFA.entries[1].detail:find("Balai Lok'Wein", 1, true),
          "horde expert first aid book 16084 from Balai Lok'Wein")
        local raFish = ns.RankAdvice({ skillLine = 356, rank = 150, max = 150 })
        assert(raFish.entries[1].item == 16083 and raFish.entries[1].detail:find("Old Man Heming", 1, true),
          "expert fishing book 16083 from Old Man Heming")
        UnitFactionGroup = nil
        -- #13 Transformable items (3x Lesser Magic Essence 10938 <-> 1x Greater Magic Essence 10939).
        do
          local LESSER, GREATER = 10938, 10939
          -- PairBalance exactness (no double counting, reserves partial Lesser when Greater is missing).
          local hS, mS, spS, hB, mB, spB = ns.PairBalance(6, 0, 0, 2, 3)
          assert(hB == 2 and mB == 0 and spS == 0 and spB == 0, "transform: 6 Lesser covers 2 Greater")
          hS, mS, spS, hB, mB, spB = ns.PairBalance(2, 0, 0, 1, 3)
          assert(hB == 0 and mB == 1 and spS == 0, "transform: 2 Lesser reserved toward 1 Greater (not surplus)")
          hS, mS, spS, hB, mB, spB = ns.PairBalance(7, 0, 0, 2, 3)
          assert(hB == 2 and mB == 0 and spS == 1, "transform: 7 Lesser vs 2 Greater -> 1 Lesser spare")
          hS, mS, spS, hB, mB, spB = ns.PairBalance(0, 2, 5, 0, 3)
          assert(hS == 5 and mS == 0 and spB == 0, "transform: 2 Greater covers 5 Lesser")
          hS, mS, spS, hB, mB, spB = ns.PairBalance(3, 1, 3, 2, 3)
          assert(hS == 3 and mS == 0 and hB == 1 and mB == 1, "transform: mixed plan no double-count")
          -- UpdateNeeds: 6 Lesser satisfies a recipe needing 2 Greater (and 1 Greater satisfies 3 Lesser).
          ns.Recipes[999201] = { 999, 55, 100, 1, 0, 1, { GREATER, 2 } }
          ns.Recipes[999202] = { 999, 55, 100, 1, 0, 1, { LESSER, 3 } }
          local tc = { professions = { Enchanting = { skillLine = 999, rank = 50, max = 51 } },
            known = { [999] = { [999201] = true } }, bags = { [LESSER] = 6 }, bank = {}, mail = {} }
          ns.UpdateNeeds(tc)
          assert((tc.needs[999].items[GREATER] or 0) == 0 and tc.needs[999].have[GREATER] == 2,
            "transform UpdateNeeds: 6 Lesser covers 2 Greater")
          assert(ns.Surplus(tc, LESSER) == 0, "transform Surplus: 6 Lesser reserved for own 2 Greater need")
          tc.bags = { [LESSER] = 7 }
          ns.UpdateNeeds(tc)
          assert(ns.Surplus(tc, LESSER) == 1, "transform Surplus: 7 Lesser -> 1 spare")
          local tc2 = { professions = { Enchanting = { skillLine = 999, rank = 50, max = 51 } },
            known = { [999] = { [999202] = true } }, bags = { [GREATER] = 1 }, bank = {}, mail = {} }
          ns.UpdateNeeds(tc2)
          assert((tc2.needs[999].items[LESSER] or 0) == 0 and tc2.needs[999].have[LESSER] == 3,
            "transform UpdateNeeds: 1 Greater covers 3 Lesser")
          -- CraftableNow & Audit.MatsStatus across Lesser <-> Greater.
          assert(ns.CraftableNow(999201, { [LESSER] = 6 }) == 1, "transform CraftableNow: 6 Lesser -> 1x (2 Greater)")
          assert(ns.CraftableNow(999201, { [LESSER] = 5 }) == 0, "transform CraftableNow: 5 Lesser -> 0x (2 Greater)")
          assert(ns.CraftableNow(999202, { [GREATER] = 2 }) == 2, "transform CraftableNow: 2 Greater -> 2x (3 Lesser)")
          local ms = ns.Audit.MatsStatus(999201, 1, { [LESSER] = 6 })
          assert(ms and ms.ready, "transform Audit.MatsStatus: 6 Lesser marks 2 Greater recipe ready")
          -- GiveList / Mail / Bags / NeedRows / GroupSupply:
          -- Vez needs 2 Greater; we hold 1 Greater + 6 Lesser -> send 1 Greater + 3 Lesser (exact, no over-send!).
          ComradeCraftDB.chars["Vez-Realm"].needs = { [333] = { name = "Enchanting",
            items = { [GREATER] = 2 }, gross = { [GREATER] = 2 }, have = { [GREATER] = 0 },
            when = { [GREATER] = 1 }, plan = { { spell = 999201 } } } }
          ComradeCraftDB.chars["Vez-Realm"].bags = {}
          me.bags = { [GREATER] = 1, [LESSER] = 6 }
          me.bank = {}
          me.needs = {}
          local nr = ns.NeedRows(ComradeCraftDB.chars["Vez-Realm"], LESSER)
          assert(#nr == 1 and nr[1].n == 6 and nr[1].convertsTo == GREATER, "transform NeedRows: Lesser shows 6 -> Greater")
          assert(ns.NeedOf(ComradeCraftDB.chars["Vez-Realm"], LESSER) == 6, "transform NeedOf: 6 Lesser")
          local sup = ns.GroupSupply(GREATER, "Vez-Realm")
          assert(sup == 3, "transform GroupSupply: 1 Greater + 6 Lesser = 3 Greater supply")
          local gl = ns.GiveList(ns.CharKey())
          local byItem = {}
          for _, g in ipairs(gl) do if g.to == "Vez-Realm" then byItem[g.item] = g end end
          assert(byItem[GREATER] and byItem[GREATER].n == 1 and not byItem[GREATER].convertsTo,
            "transform GiveList: direct 1 Greater first")
          assert(byItem[LESSER] and byItem[LESSER].n == 3 and byItem[LESSER].convertsTo == GREATER,
            "transform GiveList: then 3 Lesser (not 6!) -> Greater")
          assert(ns.Bags.ItemState(LESSER, "Vez-Realm") ~= nil, "transform Bags: Lesser highlighted for Greater need")
          -- Reverse direction: Vez needs 5 Lesser; we hold 2 Lesser + 3 Greater -> send 2 Lesser + 1 Greater!
          ComradeCraftDB.chars["Vez-Realm"].needs = { [333] = { name = "Enchanting",
            items = { [LESSER] = 5 }, gross = { [LESSER] = 5 }, have = { [LESSER] = 0 },
            when = { [LESSER] = 1 }, plan = { { spell = 999202 } } } }
          me.bags = { [LESSER] = 2, [GREATER] = 3 }
          local gl2 = ns.GiveList(ns.CharKey())
          local byItem2 = {}
          for _, g in ipairs(gl2) do if g.to == "Vez-Realm" then byItem2[g.item] = g end end
          assert(byItem2[LESSER] and byItem2[LESSER].n == 2, "transform GiveList rev: direct 2 Lesser first")
          assert(byItem2[GREATER] and byItem2[GREATER].n == 1 and byItem2[GREATER].convertsTo == LESSER,
            "transform GiveList rev: then 1 Greater -> 3 Lesser")
          assert(ns.Bags.ItemState(GREATER, "Vez-Realm") ~= nil, "transform Bags rev: Greater highlighted for Lesser need")
          -- Clean up temp recipes.
          ns.Recipes[999201], ns.Recipes[999202] = nil, nil
        end
        -- #14 Mail panel closes cleanly when Postbox hides (even if Send tab OnHide fires after).
        do
          local pbShown, sendShown, pbHideFn, sendHideFn = true, true, nil, nil
          local pbSend = {
            IsShown = function() return sendShown end,
            ToBox = { GetText = function() return "" end, SetText = function() end },
            HookScript = function(_, ev, fn) if ev == "OnHide" then sendHideFn = fn end end,
          }
          PostboxFrame = {
            IsShown = function() return pbShown end,
            Tabs = { send = pbSend },
            HookScript = function(_, ev, fn) if ev == "OnHide" then pbHideFn = fn end end,
          }
          f.onEvent(f, "MAIL_SHOW")
          assert(ComradeCraftMailPanel and ComradeCraftMailPanel:IsShown(), "mail panel: opens on MAIL_SHOW with Postbox")
          pbShown, sendShown = false, false
          if pbHideFn then pbHideFn() end
          if sendHideFn then sendHideFn() end
          assert(not ComradeCraftMailPanel:IsShown(), "mail panel: stays hidden when Postbox + Send tab hide")
          PostboxFrame = nil
          f.onEvent(f, "MAIL_CLOSED")
        end
        -- #15 Never suggest mailing items to yourself (Forever surname-as-realm repair, remote shadow, used intermediates).
        do
          -- 1. Corrupted "Jhf Mage-Mage" key merges into "Jhf Mage-Realm" EVEN when GetRealmName() returns ""!
          local savedRealmFn = GetRealmName
          local savedUnitFn = UnitName
          GetRealmName = function() return "" end
          UnitName = function() return "Jhf", "Mage" end
          ComradeCraftDB.chars["Jhf Mage-Mage"] = { class = "MAGE", bags = { [2589] = 21 }, updated = 200 }
          ComradeCraftDB.chars["Jhf Mage-CAMWOW US1 Realm 3 PvE"] = { class = "MAGE", bank = { [2589] = 36 },
            known = { [197] = { [2963] = true } }, updated = 100 }
          f.onEvent(f, "PLAYER_ENTERING_WORLD")
          assert(ns.CharKey() == "Jhf Mage-CAMWOW US1 Realm 3 PvE",
            "self-mail fix: RealmName skips bogus surname 'Mage', got " .. tostring(ns.CharKey()))
          assert(ComradeCraftDB.chars["Jhf Mage-CAMWOW US1 Realm 3 PvE"] and not ComradeCraftDB.chars["Jhf Mage-Mage"],
            "self-mail fix: corrupted surname-as-realm key merged cleanly")
          assert(ComradeCraftDB.chars["Jhf Mage-CAMWOW US1 Realm 3 PvE"].known
            and ComradeCraftDB.chars["Jhf Mage-CAMWOW US1 Realm 3 PvE"].known[197]
            and ComradeCraftDB.chars["Jhf Mage-CAMWOW US1 Realm 3 PvE"].bank
            and ComradeCraftDB.chars["Jhf Mage-CAMWOW US1 Realm 3 PvE"].bank[2589] == 36,
            "self-mail fix: known recipes & bank preserved on merge")
          -- New alt with no usable realm at all: borrows the account's realm instead of never saving.
          UnitName = function() return "Aldric", "Stonebeard" end
          local savedCVar = GetCVar
          GetCVar = function() return "" end
          ComradeCraftDB.chars["Jhf Mage-CAMWOW US1 Realm 3 PvE"].updated = 2 ^ 40 -- latest character
          ns.ResetRealmCache()
          assert(ns.CharKey() == "Aldric Stonebeard-CAMWOW US1 Realm 3 PvE",
            "new alt: borrows the account realm, got " .. tostring(ns.CharKey()))
          ns.CharData()
          assert(ComradeCraftDB.chars["Aldric Stonebeard-CAMWOW US1 Realm 3 PvE"], "new alt: saved")
          ComradeCraftDB.chars["Aldric Stonebeard-CAMWOW US1 Realm 3 PvE"] = nil
          -- Friend's DB with only first-name keys and no realm from the game: logging in on
          -- "Naine Tincelle" upgrades the stale "Naine-<realm>" key instead of never saving.
          local savedChars = ComradeCraftDB.chars
          local RLM = "CAMWOW US1 Realm 3 PvE"
          ComradeCraftDB.chars = { ["Naine-" .. RLM] = { class = "MAGE", shared = true, updated = 50, level = 20 },
            ["Wo-" .. RLM] = { class = "PRIEST", shared = true, updated = 40 } }
          UnitName = function() return "Naine", "Tincelle" end
          ns.ResetRealmCache()
          f.onEvent(f, "PLAYER_ENTERING_WORLD")
          local nt = ComradeCraftDB.chars["Naine Tincelle-" .. RLM]
          assert(nt and nt.shared and not ComradeCraftDB.chars["Naine-" .. RLM] and ComradeCraftDB.chars["Wo-" .. RLM],
            "first-name keys: upgraded to the full name on login, others untouched")
          assert(ns.CharKey() == "Naine Tincelle-" .. RLM and ns.CharData() == nt, "first-name keys: same record kept")
          ComradeCraftDB.chars = savedChars
          GetCVar = savedCVar
          ns.ResetRealmCache()
          GetRealmName, UnitName = savedRealmFn, savedUnitFn
          -- 2. Remote peer entry for same character under normalized realm is shadowed by local char.
          ComradeCraftDB.peers = ComradeCraftDB.peers or {}
          ComradeCraftDB.peers["p-dup"] = { included = true, name = "Friend" }
          ComradeCraftDB.remote = ComradeCraftDB.remote or {}
          ComradeCraftDB.remote["Jhf Mage-CAMWOWUS1Realm3PvE"] = { peer = "p-dup", class = "MAGE",
            needs = { [197] = { name = "Tailoring", items = { [2589] = 215 }, gross = { [2589] = 215 }, when = { [2589] = 2 } } } }
          local allC = ns.AllChars()
          assert(allC["Jhf Mage-CAMWOW US1 Realm 3 PvE"] and not allC["Jhf Mage-CAMWOWUS1Realm3PvE"],
            "self-mail fix: remote duplicate shadowed")
          local glSelf = ns.GiveList("Jhf Mage-CAMWOW US1 Realm 3 PvE")
          for _, g in ipairs(glSelf) do
            assert(not ns.IsSameChar(g.to, "Jhf Mage-CAMWOW US1 Realm 3 PvE"), "self-mail fix: never give to self")
          end
          -- 3. Owned intermediates in need.used are reserved by Surplus (never marked spare).
          local ic = { bags = { [2996] = 21 }, needs = { [197] = { gross = { [2589] = 215 }, used = { [2996] = 21 } } } }
          assert(ns.Surplus(ic, 2996) == 0, "self-mail fix: owned intermediate in need.used has 0 surplus")
          ComradeCraftDB.chars["Jhf Mage-CAMWOW US1 Realm 3 PvE"], ComradeCraftDB.remote["Jhf Mage-CAMWOWUS1Realm3PvE"], ComradeCraftDB.peers["p-dup"] = nil, nil, nil
        end
        -- #16 Bank companion panel, essence conversion hints, BoE pattern AH search, 1-click chat share.
        do
          -- Bank.Items lists both step-1/Wishlist bank items and bank-only group sends.
          local savedBank, savedBags, savedNeeds = me.bank, me.bags, me.needs
          me.bags = {}
          me.bank = { [2589] = 15, [2318] = 8 }
          me.needs = { [197] = { name = "Tailoring", gross = { [2589] = 10 }, items = { [2589] = 10 }, when = { [2589] = 1 } } }
          ComradeCraftDB.chars["Vez-Realm"] = { class = "ROGUE", needs = { [165] = { name = "Leatherworking",
            items = { [2318] = 5 }, gross = { [2318] = 5 }, when = { [2318] = 1 } } } }
          local bi = ns.Bank.Items()
          local bMap = {}
          for _, it in ipairs(bi) do bMap[it.item] = it end
          assert(bMap[2589] and bMap[2589].n == 10, "bank: withdraws 10 Linen for own step-1 plan")
          assert(bMap[2318] and bMap[2318].n == 5, "bank: withdraws 5 Light Leather to send to Vez")
          me.bank, me.bags, me.needs = savedBank, savedBags, savedNeeds
          do -- Bank deposit: bag mats needed only at a later plan step, never now/reserved.
            local sBags, sBank, sNeeds, sRes, sCC, sReq = me.bags, me.bank, me.needs, me.reserved, C_Container, ComradeCraftDB.requests
            ComradeCraftDB.requests = {}
            me.bank = {}
            me.bags = { [2589] = 20, [2592] = 7, [2996] = 4, [4306] = 3 }
            me.needs = { [197] = { name = "Tailoring", gross = { [2589] = 10, [2592] = 7, [2996] = 4, [4306] = 3 },
              items = {}, when = { [2589] = 1, [2592] = 3, [2996] = 2, [4306] = 4 },
              plan = { { from = 1 }, { from = 45 }, { from = 75 }, { from = 125 } } } }
            me.reserved = nil
            ns.ClearGiveCache()
            local dl = {}
            for _, it in ipairs(ns.Bank.DepositItems()) do dl[it.item] = it end
            assert(dl[2996] and dl[2592], "bank deposit: unreserved later-step items listed")
            me.needs[164] = { name = "Blacksmithing", gross = {}, used = { [2592] = 2 }, when = { [2592] = 1 } }
            dl = {}
            for _, it in ipairs(ns.Bank.DepositItems()) do dl[it.item] = it end
            assert(not dl[2592], "bank deposit: needed now by another profession is kept")
            me.needs[164] = nil
            me.reserved = { [2996] = { to = "Vez-Realm", qty = 4, t = 0 } }
            ns.ClearGiveCache()
            dl = {}
            for _, it in ipairs(ns.Bank.DepositItems()) do dl[it.item] = it end
            assert(dl[2592] and dl[2592].n == 7 and dl[2592].skill == 75, "bank deposit: later-step item listed at its skill")
            assert(not dl[2589], "bank deposit: item needed at the current step is kept")
            assert(not dl[2996], "bank deposit: reserved item is kept")
            local slots = { { itemID = 2592, stackCount = 7 }, { itemID = 2589, stackCount = 20 }, { itemID = 4306, stackCount = 3 } }
            local used, bankFree = {}, 5
            C_Container = {
              GetContainerNumSlots = function(bag) return bag == 0 and 3 or 0 end,
              GetContainerItemInfo = function(bag, slot) if bag == 0 then return slots[slot] end end,
              GetContainerNumFreeSlots = function(bag)
                if bag == -1 then return bankFree, 0 elseif bag == 5 then return 9, 8 end
                return 0, 0
              end,
              UseContainerItem = function(bag, slot) used[#used + 1] = bag .. ":" .. slot end,
            }
            local ef = __frame
            ef.onEvent(ef, "BANKFRAME_OPENED")
            ns.Bank.DepositLater()
            assert(table.concat(used, ",") == "0:1,0:3", "bank deposit: uses only the listed slots, got " .. table.concat(used, ","))
            used, bankFree = {}, 1
            ns.Bank.DepositLater()
            assert(table.concat(used, ",") == "0:1", "bank deposit: capped to free generic bank slots (special bag ignored)")
            ef.onEvent(ef, "BANKFRAME_CLOSED")
            used = {}
            ns.Bank.DepositLater()
            assert(#used == 0, "bank deposit: nothing once the bank is closed")
            me.bags, me.bank, me.needs, me.reserved, C_Container, ComradeCraftDB.requests = sBags, sBank, sNeeds, sRes, sCC, sReq
            ns.ClearGiveCache()
          end
          -- ConversionHints: 3x Lesser -> 1x Greater and 1x Greater -> 3x Lesser.
          ns.Recipes[999301] = { 333, 50, 100, 1, 0, 1, { 10939, 1 } }
          ns.Recipes[999302] = { 333, 50, 100, 1, 0, 1, { 10938, 2 } }
          local h1 = ns.ConversionHints(999301, 1, { [10938] = 3 })
          assert(#h1 == 1 and h1[1].fromItem == 10938 and h1[1].fromQty == 3 and h1[1].toItem == 10939 and h1[1].toQty == 1,
            "conv hint: 3x Lesser -> 1x Greater")
          assert(ns.FormatConversionHints(h1):find("3x", 1, true), "conv hint: formatted")
          local h2 = ns.ConversionHints(999302, 1, { [10939] = 1 })
          assert(#h2 == 1 and h2[1].fromItem == 10939 and h2[1].fromQty == 1 and h2[1].toItem == 10938 and h2[1].toQty == 3,
            "conv hint: 1x Greater -> 3x Lesser")
          assert(#ns.ConversionHints(999301, 1, { [10939] = 1 }) == 0, "conv hint: none when direct essence owned")
          ns.Recipes[999301], ns.Recipes[999302] = nil, nil
          -- AuctionPanel.BoEPatterns: surfaces non-BoP recipeItem from Audit.Run().
          local savedAuditRun = ns.Audit.Run
          ns.Audit.Run = function()
            return { { targetKey = "Test-Realm", patterns = { { recipeItem = 7361, crafter = "Test-Realm" } } } }
          end
          local bp = ns.AuctionPanel.BoEPatterns()
          local found7361 = false
          for _, e in ipairs(bp) do if e.item == 7361 then found7361 = true end end
          assert(found7361, "AH BoE patterns: includes non-BoP recipe scroll")
          ns.Audit.Run = savedAuditRun
          -- ShareChat: posts to GUILD when in guild, strips color codes, caps <=240 chars.
          local sentMsg, sentChan
          IsInGuild = function() return true end
          SendChatMessage = function(m, c) sentMsg, sentChan = m, c end
          local ch = ns.ShareChat("|cff40ff40[ComradeCraft]|r test")
          assert(ch == "GUILD" and sentChan == "GUILD" and sentMsg == "[ComradeCraft] test", "share chat: sends clean guild msg")
          IsInGuild, SendChatMessage = nil, nil
        end
        -- #17 Mesh Sync relay, Guild channel pulse sync, Shared bank alt & bank item requests.
        do
          local Sync, Req = ns.Sync, ns.Requests
          local sent = {}
          local savedTransport = Sync.transport
          Sync.transport = function(txt, dist, target)
            sent[#sent + 1] = { msg = Sync.Decode(txt), dist = dist, target = target }
          end
          -- 1. Shared bank alt: 100% surplus, 0 leveling needs, auto-shared, synced in Record/Summary.
          ComradeCraftDB.chars["Banky-Realm"] = { class = "WARRIOR", level = 1, bags = { [2589] = 40 }, bank = { [4306] = 60 },
            professions = { Tailoring = { skillLine = 197, rank = 1, max = 75 } }, known = { [197] = { [2963] = true } } }
          Sync.SetBankAlt("Banky-Realm", true)
          local bc = ComradeCraftDB.chars["Banky-Realm"]
          assert(bc.bankAlt and bc.shared, "bankAlt: auto-shares and flags character")
          assert(not next(bc.needs or {}), "bankAlt: zero leveling needs")
          assert(ns.Surplus(bc, 2589) == 40 and ns.Surplus(bc, 4306) == 60, "bankAlt: 100% stock is surplus")
          -- Render Shared bank alt sheet without errors.
          ComradeCraftDB.ui.sel = "Banky-Realm"
          ns.RefreshWindow()
          -- 2. Mesh Sync: peer A relays peer B's newer bank alt snapshot to us (mutually included only!).
          ComradeCraftDB.peers["peerA"] = { included = true, name = "Alice", chars = {} }
          ComradeCraftDB.peers["peerB"] = { included = true, name = "Bob", chars = {} }
          ComradeCraftDB.peers["stranger"] = { included = false, name = "Mallory", chars = {} }
          sent = {}
          -- Peer A sends HELLO advertising Mesh index for peerB (newer ts=500) and stranger (must be ignored!).
          local hFromA = Sync.Encode({ t = "H", v = Sync.PROTO, id = "peerA", r = true, c = {},
            m = { peerB = { ["BobBank-Realm"] = 500 }, stranger = { ["Evil-Realm"] = 999 } } })
          Sync.OnMessage(hFromA, "WHISPER", "Alice")
          local reqMsg
          for _, s in ipairs(sent) do if s.msg and s.msg.t == "R" then reqMsg = s.msg end end
          assert(reqMsg and reqMsg.rk and #reqMsg.rk == 1 and reqMsg.rk[1].p == "peerB" and reqMsg.rk[1].k == "BobBank-Realm",
            "mesh sync: requests newer record for mutually trusted peerB, ignores untrusted stranger")
          -- Peer A sends relayed DATA (orig = peerB, bankAlt = true, 80 Silk Cloth).
          local dRelayed = Sync.Encode({ t = "D", v = Sync.PROTO, id = "peerA", orig = "peerB", key = "BobBank-Realm",
            rec = { class = "MAGE", level = 1, bankAlt = true, updated = 500, owned = { [4306] = 80 }, professions = {}, known = {} } })
          Sync.OnMessage(dRelayed, "WHISPER", "Alice")
          local rb = ComradeCraftDB.remote["BobBank-Realm"]
          assert(rb and rb.peer == "peerB" and rb.relayedBy == "peerA" and rb.bankAlt and rb.bags[4306] == 80,
            "mesh sync: stores relayed bankAlt under origin peerB")
          -- Relay security: peer A trying to spoof untrusted stranger is rejected.
          local dBad = Sync.Encode({ t = "D", v = Sync.PROTO, id = "peerA", orig = "stranger", key = "Evil-Realm",
            rec = { class = "MAGE", level = 1, updated = 999, owned = { [4306] = 99 }, professions = {}, known = {} } })
          Sync.OnMessage(dBad, "WHISPER", "Alice")
          assert(not ComradeCraftDB.remote["Evil-Realm"], "mesh sync security: rejects relay for non-included origin")
          -- 3. Guild channel pulse: peerA switches to a new alt "AliceAlt" -> sends guild P -> we reply to AliceAlt!
          --    Only an alt peerA announced (HELLO chars) may speak for it: account ids are public.
          sent = {}
          local gPulse = Sync.Encode({ t = "P", v = Sync.PROTO, id = "peerA", u = 900 })
          Sync.OnMessage(gPulse, "GUILD", "Mallory")
          assert(ComradeCraftDB.peers["peerA"].name == "Alice" and #sent == 0, "sync: unannounced name cannot claim an account id")
          ComradeCraftDB.peers["peerA"].chars = { ["AliceAlt-Realm"] = { u = 1, p = {} } } -- announced earlier
          Sync.OnMessage(Sync.Encode({ t = "H", v = Sync.PROTO, id = "peerA", r = true, c = {} }), "WHISPER", "Mallory")
          assert(ComradeCraftDB.peers["peerA"].chars["AliceAlt-Realm"], "sync: spoofed HELLO ignored")
          Sync.OnMessage(gPulse, "GUILD", "AliceAlt")
          assert(ComradeCraftDB.peers["peerA"].name == "AliceAlt", "guild sync: updates peer name on alt switch")
          local repliedToNewAlt = false
          for _, s in ipairs(sent) do if s.msg and s.msg.t == "H" and s.target == "AliceAlt" then repliedToNewAlt = true end end
          assert(repliedToNewAlt, "guild sync: whispers HELLO to peer's new alt immediately")
          -- A player in your group on a brand-new alt: you are asked, and decide.
          do
            local pa = ComradeCraftDB.peers["peerA"]
            local wasIncluded = pa.included
            pa.included = true
            Sync.OnMessage(gPulse, "GUILD", "AliceNew")
            assert(pa.pendingAlt == "AliceNew" and pa.name == "AliceAlt", "sync alt: unknown alt waits for your answer")
            Sync.AcceptAlt("peerA")
            Sync.OnMessage(gPulse, "GUILD", "AliceNew")
            assert(pa.pendingAlt == nil and pa.name == "AliceNew", "sync alt: accepted alt speaks for the account")
            Sync.OnMessage(gPulse, "GUILD", "Mallory")
            Sync.RefuseAlt("peerA")
            Sync.OnMessage(gPulse, "GUILD", "Mallory")
            assert(pa.pendingAlt == nil and pa.name == "AliceNew" and pa.refusedAlts.Mallory,
              "sync alt: refused name not asked again")
            ComradeCraftDB.peers["forgetMe"] = { included = true, name = "Old", names = { Old = true }, chars = {} }
            Sync.ForgetPeer("forgetMe")
            assert(ComradeCraftDB.peers["forgetMe"] == nil, "sync: forget a peer")
            pa.included = wasIncluded
          end
          -- 4. Bank item request (spell = 0, item = 4306) to remote Shared bank alt -> wire Clean + accept!
          local itemReq = Req.CreateItem("BobBank-Realm", 4306, 20, "need silk")
          assert(itemReq and itemReq.spell == 0 and itemReq.item == 4306 and itemReq.qty == 20, "bank request: created")
          local cleaned = Req.Clean({ rid = itemReq.id, from = itemReq.from, to = "Banky-Realm", spell = 0, item = 4306,
            qty = 20, status = "pending", u = 100, c = 100 })
          assert(cleaned and cleaned.spell == 0 and cleaned.item == 4306, "bank request: Clean accepts spell=0 + item")
          -- Cleanup.
          ComradeCraftDB.requests[itemReq.id] = nil
          ComradeCraftDB.chars["Banky-Realm"] = nil
          ComradeCraftDB.remote["BobBank-Realm"] = nil
          ComradeCraftDB.peers["peerA"], ComradeCraftDB.peers["peerB"], ComradeCraftDB.peers["stranger"] = nil, nil, nil
          Sync.transport = savedTransport
        end
        -- #18 Item Reserve ("for Mirandaa"), Baganator/BetterBags native categories, Favorites & Preferred Crafters.
        do
          local savedBags, savedBank, savedRes = me.bags, me.bank, me.reserved
          me.bags = { [4306] = 15 }
          me.bank = { [4306] = 10 }
          me.reserved = nil
          ComradeCraftDB.chars["Mirandaa Jenkins-Realm"] = { class = "DRUID", level = 20, shared = true, needs = {} }
          -- Reserve 12 Silk Cloth for Mirandaa -> violet lock badge, protected from vendor/AH, excluded from other surplus, queued in Mail.
          assert(ns.Reserve.Set(4306, "Mirandaa Jenkins-Realm", 12), "reserve: set 12 Silk for Mirandaa")
          assert(ns.Reserve.Get(4306).qty == 12, "reserve: stored on char")
          assert(ns.Surplus(me, 4306) == 13, "reserve: 25 owned - 12 reserved = 13 spare for others")
          local st = ns.Bags.ItemState(4306)
          assert(st and st.mode == "reserved" and st.reserved, "reserve: bag highlight uses reserved lock mode")
          local mItems = ns.Mail.ItemsFor("Mirandaa Jenkins-Realm")
          local foundRes
          for _, it in ipairs(mItems) do if it.item == 4306 and it.reserved then foundRes = it end end
          assert(foundRes and foundRes.inBags == 12, "reserve: auto-queued in Mail for Mirandaa")
          -- Recipient sees IncomingFor before mail is sent!
          local inc = ns.Reserve.IncomingFor("Mirandaa Jenkins-Realm", 4306)
          assert(#inc == 1 and inc[1].from == ns.CharKey() and inc[1].qty == 12, "reserve: recipient sees incoming reservation")
          -- Keep alert protects reserved items even when nobody has a leveling need for them.
          local wanted = ns.Alerts.Wanted(4306)
          assert(#wanted >= 1 and wanted[1].n == 12, "reserve: Keep alert protects reserved item from vendor/AH")
          -- Auto-prune clears reservation once item leaves bags+bank.
          me.bags, me.bank = {}, {}
          ns.Reserve.Prune()
          assert(ns.Reserve.Get(4306) == nil, "reserve: auto-pruned once sent")
          -- Favorites & Preferred Crafters.
          assert(ns.ToggleFavorite("Mirandaa Jenkins-Realm") == true and ns.IsFavorite("Mirandaa Jenkins-Realm"), "favorites: star on")
          assert(ns.ToggleFavorite("Mirandaa Jenkins-Realm") == false and not ns.IsFavorite("Mirandaa Jenkins-Realm"), "favorites: star off")
          -- Request full lifecycle: Progress (missing -> craft -> ship) + auto-crafting + auto-shipped on Mail/Trade!
          me.bags = {}
          me.bank = {}
          local rq = { id = "req-auto-1", from = "Mirandaa Jenkins-Realm", to = ns.CharKey(), fromPeer = "p-m",
            spell = 2963, item = 2996, qty = 2, status = "accepted", created = 100, updated = 100 }
          ComradeCraftDB.requests["req-auto-1"] = rq
          local pMiss = ns.Requests.Progress(rq)
          assert(pMiss and pMiss.state == "missing", "req progress: missing mats")
          me.bags = { [2589] = 10 }
          local pCraft = ns.Requests.Progress(rq)
          assert(pCraft and pCraft.state == "craft", "req progress: ready to craft")
          -- Casting the spell auto-advances accepted -> crafting!
          f.onEvent(f, "UNIT_SPELLCAST_SUCCEEDED", "player", "cast-1", 2963)
          assert(rq.status == "crafting", "req auto: spellcast advances accepted -> crafting")
          me.bags = { [2996] = 2 }
          local pShip = ns.Requests.Progress(rq)
          assert(pShip and pShip.state == "ship", "req progress: ready to ship")
          -- Mailing/trading the item auto-marks request as shipped!
          assert(ns.Requests.OnItemSent("Mirandaa Jenkins-Realm", 2996, 2) == 1 and rq.status == "shipped",
            "req auto: OnItemSent auto-marks request as shipped")
          -- Render Overview (Reserved banner), Materials, Upgrades (zebra + ownCrafter), Requests without errors.
          ComradeCraftDB.ui.sel, ComradeCraftDB.ui.groupTab = "group", "overview"
          ns.RefreshWindow()
          ComradeCraftDB.ui.sel = "requests"
          ns.RefreshWindow()
          -- #19 Blizzard Options, per-panel toggles, UI scale, ResetPositions, LDB, keybinding, active Forever recipe bounds.
          assert(ns.PanelEnabled("mail") and ns.PanelEnabled("bank"), "options: companion panels enabled by default")
          ns.SetPanelEnabled("merchant", false)
          assert(not ns.PanelEnabled("merchant"), "options: merchant panel disabled")
          ns.SetPanelEnabled("merchant", true)
          assert(ns.SetUIScale(1.15) == 1.15 and ns.UIScale() == 1.15, "options: UI scale stored and clamped")
          assert(ns.SetUIScale(2.0) == 1.25 and ns.SetUIScale(0.5) == 0.75, "options: UI scale bounds enforced")
          ns.SetUIScale(1.0)
          ns.ResetPositions()
          ns.PlaySound("lock")
          ComradeCraft_OnAddonCompartmentClick(nil, "LeftButton")
          if ns.UpdateLDB then ns.UpdateLDB() end
          -- Active Forever recipe difficulty bound calibration (ScanKnownRecipes -> ObserveRecipeBound).
          local savedRec2963 = { ns.Recipes[2963][2], ns.Recipes[2963][3] }
          C_TradeSkillUI = {
            GetChildProfessionInfo = function() return { parentProfessionID = 197, skillLevel = 80 } end,
            GetAllRecipeIDs = function() return { 2963 } end,
            GetRecipeInfo = function() return { learned = true, relativeDifficulty = 0 } end,
          }
          f.onEvent(f, "TRADE_SKILL_LIST_UPDATE")
          assert(ns.Recipes[2963][2] >= 81 and ComradeCraftDB.recipeBounds and ComradeCraftDB.recipeBounds[2963],
            "forever calibration: orange at rank 80 raises yellow bound >= 81")
          ns.Recipes[2963][2], ns.Recipes[2963][3] = savedRec2963[1], savedRec2963[2]
          ComradeCraftDB.recipeBounds, C_TradeSkillUI = nil, nil
          -- ResolveFullName: resolves 1-word legacy peer keys via PostboxDB history, peer names, and RememberFullName.
          PostboxDB = { config = { recipientHistory = { "Mirandaa Jenkins", "Naine Tincelle" } } }
          assert(ns.ResolveFullName("Mirandaa") == "Mirandaa Jenkins", "resolve full name: via PostboxDB recipientHistory")
          PostboxDB = nil
          assert(ns.ResolveFullName("Mirandaa") == "Mirandaa Jenkins", "resolve full name: cached in ComradeCraftDB.fullNames")
          ComradeCraftDB.fullNames = nil
          -- Expert Cookbook TomTom waypoint for Alliance (Shandrina, Ashenvale uiMap 1440) even without Questie!
          local wpMap, wpTitle
          local savedTT, savedFac = TomTom, UnitFactionGroup
          UnitFactionGroup = function() return "Alliance" end
          TomTom = { AddWaypoint = function(_, m, x, y, opts) wpMap, wpTitle = m, opts and opts.title end }
          local raCookA = ns.RankAdvice({ skillLine = 185, rank = 150, max = 150 })
          local eCook = raCookA and raCookA.entries[1]
          assert(eCook and eCook.npc == 3955 and eCook.fallbackPlace and eCook.fallbackPlace.uiMap == 1440,
            "shandrina: Expert Cookbook entry carries Shandrina npc + fallback coords")
          assert(ns.WaypointNpc(eCook.npc, eCook.npcName, eCook.zone, eCook.fallbackPlace) and wpMap == 1440,
            "shandrina: TomTom waypoint set to Ashenvale (1440)")
          -- Every Expert (150) & Artisan (225) trainer/vendor entry has fallback TomTom coords!
          for cap, byLine in pairs(ns.RANK_TRAINERS) do
            for ln, tlist in pairs(byLine) do
              for _, t in ipairs(tlist) do
                assert(t[5] and t[5].uiMap and t[5].x and t[5].y, "rank trainer coords missing: " .. tostring(t[2]))
              end
            end
          end
          -- PatternsForCrafter + Patterns tab render (self + group benefits, drop rates, waypoints).
          local savedEnchRank = me.professions.Enchanting
          me.professions.Enchanting = { skillLine = 333, rank = 270, max = 300 }
          me.known[333] = {}
          local pList = ns.Audit.PatternsForCrafter(ns.CharKey())
          assert(type(pList) == "table" and #pList >= 1, "patterns tab: surfaces unlearned valuable enchants/patterns")
          ComradeCraftDB.ui.sel, ComradeCraftDB.ui.tab = ns.CharKey(), "patterns"
          ns.RefreshWindow()
          -- Every grouping renders (Goldmaking with a what-if profession too).
          ComradeCraftDB.ui.goldWhatIf = 202
          for _, gm in ipairs({ "all", "char", "slot", "gold" }) do
            ComradeCraftDB.ui.patGroup = gm
            assert(ns.UI.RenderPatterns(ns.CharKey(), me, "") > 0, "patterns tab: renders grouped by " .. gm)
          end
          ComradeCraftDB.ui.goldWhatIf, ComradeCraftDB.ui.patGroup = nil, nil
          me.professions.Enchanting = savedEnchRank
          -- Expert Cookbook (16072) rank-book status: known once max >= 225, unknown when max == 150!
          local savedCook = me.professions.Cooking
          me.professions.Cooking = { skillLine = 185, rank = 150, max = 225 }
          ComradeCraftDB.chars["Naine-Realm"] = { class = "HUNTER", professions = { Cooking = { skillLine = 185, rank = 144, max = 150 } } }
          local stBook = ns.Loot.RecipeStatus(16072)
          assert(stBook and stBook.isRankBook and #stBook.known == 1 and stBook.known[1].key == ns.CharKey()
            and #stBook.unknown == 1 and stBook.unknown[1].key == "Naine-Realm",
            "rank book status: max 225 = known, max 150 = unknown")
          -- Embedded Classic drop rates (358 recipes) + optional live connector (ForeverDrops/Lootified).
          local drCount = 0
          for _ in pairs(ns.DropRates or {}) do drCount = drCount + 1 end
          assert(drCount >= 300, "droprates: embedded table has >= 300 recipe drop rates")
          ForeverDrops = { GetDropRate = function(id) return id == 99999 and 12.5 or nil end }
          assert(ns.DropRateText(99999) == "12.5%", "droprates: optional ForeverDrops connector")
          ForeverDrops = nil
          -- Cross-language profession names: localized via C_TradeSkillUI / spell API regardless of peer language.
          C_TradeSkillUI = { GetTradeSkillDisplayName = function(ln) return ln == 185 and "Cooking" or nil end }
          assert(ns.ProfName(185, "Cuisine") == "Cooking", "profname: translates peer French 'Cuisine' -> local 'Cooking'")
          C_TradeSkillUI = nil
          me.professions.Cooking = savedCook
          ComradeCraftDB.chars["Naine-Realm"] = nil
          TomTom, UnitFactionGroup = savedTT, savedFac
          ComradeCraftDB.requests["req-auto-1"] = nil
          me.bags, me.bank, me.reserved = savedBags, savedBank, savedRes
          ComradeCraftDB.chars["Mirandaa Jenkins-Realm"] = nil
        end
        Bagnon, ComradeCraftDB.chars["Vez-Realm"], ComradeCraftDB.chars["Mirandaa Jenkins-Realm"] = nil, nil, nil

        -- #20 v0.4.0 innovation suite: ForeverDB P2P, ZoneRadar, AH Bargains & Search, Craft Chains.
        do
          -- 1. ForeverDB P2P crowd-calibration: payload + remote merge + DropRate + Vendor + /comrade forever.
          ComradeCraftDB.recipeBounds = ComradeCraftDB.recipeBounds or {}
          ComradeCraftDB.foreverDrops = ComradeCraftDB.foreverDrops or {}
          ComradeCraftDB.foreverVendors = ComradeCraftDB.foreverVendors or {}
          ComradeCraftDB.recipeBounds[2963] = { y = 25, g = 45, b = ns.DataBuild() }
          ComradeCraftDB.foreverDrops[88881] = { d = 3, k = 30, npc = 5555, name = "Rare Wolf", map = 1440, x = 42, y = 61, rare = true }
          ComradeCraftDB.foreverVendors[16072] = { npc = 3413, name = "Shandrina", map = 1440, x = 49, y = 67, cost = 10000 }
          local fp = ns.ForeverDB.Payload()
          assert(fp and fp.t == "F" and fp.b[2963] and fp.d[88881] and fp.ve[16072], "foreverdb: payload built")
          local savedBounds, savedDrops, savedVend = ComradeCraftDB.recipeBounds, ComradeCraftDB.foreverDrops, ComradeCraftDB.foreverVendors
          ComradeCraftDB.recipeBounds, ComradeCraftDB.foreverDrops, ComradeCraftDB.foreverVendors = {}, {}, {}
          assert(ns.ForeverDB.OnRemote("peer-f1", fp), "foreverdb: OnRemote merges peer packet")
          local pct, kills = ns.ForeverDB.DropRate(88881)
          assert(math.abs(pct - 200 / 29) < 1e-9 and kills == 29, "foreverdb: peer DropRate (3-1)/(30-1), discovery excluded")
          assert(ns.DropRateText(88881) == "6.9%", "foreverdb: DropRateText uses peer ForeverDB rate")
          ComradeCraftDB.foreverDrops[88881] = { d = 1, k = 12 } -- local tally: 0 drops in 11 more kills
          pct, kills = ns.ForeverDB.DropRate(88881)
          assert(math.abs(pct - 5) < 1e-9 and kills == 40, "foreverdb: DropRate merges per-contributor (2+0)/(29+11)")
          ComradeCraftDB.foreverDrops[88881], ComradeCraftDB.foreverPeers["peer-f1"].drops[88881] = { d = 1, k = 1 }, nil
          assert(ns.ForeverDB.DropRate(88881) == nil, "foreverdb: first drop alone is no rate (was 100%)")
          assert(ns.ForeverDB.Vendor(16072) == nil, "foreverdb: single peer vendor must not pass QUORUM>=2")
          assert(ns.ForeverDB.OnRemote("peer-f2", fp, "PeerF2-Realm"), "foreverdb: second peer agrees on vendor")
          local fv = ns.ForeverDB.Vendor(16072)
          assert(fv and fv.name == "Shandrina" and fv.map == 1440, "foreverdb: peer Vendor lookup (QUORUM>=2)")
          SlashCmdList.COMRADECRAFT("forever")
          ComradeCraftDB.recipeBounds, ComradeCraftDB.foreverDrops, ComradeCraftDB.foreverVendors = savedBounds, savedDrops, savedVend
          ComradeCraftDB.foreverPeers["peer-f1"], ComradeCraftDB.foreverPeers["peer-f2"] = nil, nil

          -- 2. ZoneRadar: surfaces Ashenvale rank vendor (Shandrina) + ForeverDB rare mob drop in map 1440.
          local savedCook = me.professions.Cooking
          me.professions.Cooking = { skillLine = 185, rank = 145, max = 150 }
          local savedFac = UnitFactionGroup
          UnitFactionGroup = function() return "Alliance" end
          local zHits, zName = ns.ZoneRadar.Scan(1440)
          local hasRare, hasVend = false, false
          for _, h in ipairs(zHits) do
            if h.kind == "rare" and h.item == 88881 then hasRare = true end
            if h.kind == "vendor" and h.npcName == "Shandrina" then hasVend = true end
          end
          assert(hasRare and hasVend, "zoneradar: detects both rare mob drop and rank vendor in Ashenvale (1440)")
          me.professions.Cooking = savedCook
          UnitFactionGroup = savedFac
          ComradeCraftDB.foreverDrops[88881], ComradeCraftDB.foreverVendors[16072] = nil, nil

          -- 3. AH Bargain Radar + Auctionator MultiSearchExact + Blizzard SearchBar.
          local savedNeeds = me.needs
          me.needs = { [197] = { name = "Tailoring", items = { [77777] = 20 }, gross = { [77777] = 20 }, have = { [77777] = 0 }, when = { [77777] = 1 } } }
          ComradeCraftDB.ahSeen = { [77777] = { avg = 1000, n = 5 } }
          ns.AuctionPanel.ObserveListing(77777, 500) -- 50% below local avg!
          local deals = ns.AuctionPanel.Bargains()
          assert(#deals >= 1 and deals[1].item == 77777 and deals[1].pct == 50, "ah bargains: detects 50% underpriced group mat without TSM")
          local aucSearched
          Auctionator = { API = { v1 = { MultiSearchExact = function(_, terms) aucSearched = terms[1] end } } }
          AuctionatorShoppingFrame = { IsShown = function() return true end }
          f.onEvent(f, "AUCTION_HOUSE_SHOW")
          ns.AuctionPanel.SearchItem(2589)
          assert(aucSearched == "Item2589", "ah search: calls Auctionator.API.v1.MultiSearchExact when Shopping active")
          f.onEvent(f, "AUCTION_HOUSE_CLOSED")
          Auctionator, AuctionatorShoppingFrame, me.needs, ComradeCraftDB.ahSeen = nil, nil, savedNeeds, nil

          -- 4. Multi-profession Craft Chain: resolves missing intermediate Bolt (2996) -> final craft (2385).
          ComradeCraftDB.chars["PeerTailor-Realm"] = { peer = "p-chain", class = "MAGE", known = { [197] = { [2963] = true } }, bags = {} }
          ComradeCraftDB.chars["PeerFinisher-Realm"] = { peer = "p-fin", class = "PRIEST", known = { [197] = { [2385] = true } }, bags = {} }
          local savedMyBags, savedMyKnown = me.bags, me.known
          me.bags, me.known = {}, {}
          local chain = ns.Requests.BuildChain("PeerFinisher-Realm", 2385, 2)
          assert(#chain == 2 and chain[1].spell == 2963 and chain[1].to == "PeerTailor-Realm"
            and chain[1].deliverTo == "PeerFinisher-Realm"
            and chain[2].spell == 2385 and chain[2].to == "PeerFinisher-Realm",
            "craft chain: resolves missing intermediate Bolt -> final craft with direct deliverTo")
          me.bags, me.known = savedMyBags, savedMyKnown
          ComradeCraftDB.chars["PeerTailor-Realm"], ComradeCraftDB.chars["PeerFinisher-Realm"] = nil, nil
        end

        -- 20. Co-op Craft v0.4 suite: ForeverDB bounds+customRecipes+DE, Sync Delta+BankAlt+InTransit,
        --     Multi-prof needs deduction, Partial ship & Chain v2, Wishlist Kits+AutoDec, Bank reagents,
        --     Tracker OrdersQueue, and UI smoke renders.
        do
          local FDB = ns.ForeverDB
          -- 20a. ForeverDB recipeBounds round-trip + customRecipes P2P sync + calibrated DE.
          local origY, origG = ns.Recipes[2963][2], ns.Recipes[2963][3]
          ComradeCraftDB.recipeBounds[2963] = { y = origY + 7, g = origG + 11, b = ns.DataBuild() }
          ComradeCraftDB.customRecipes[999501] = { 197, 55, 80, 1, 2996, 1, { 2589, 3 } }
          ComradeCraftDB.disenchants = { raw = {} }
          for i = 1, 5 do
            ComradeCraftDB.disenchants.raw[i] = { item = 88801, reqLevel = 12, quality = 2, classID = 4, loot = { [10940] = 4 } }
          end
          ns.InvalidateDECache()
          local fpay = FDB.Payload()
          assert(fpay and fpay.b and fpay.b[2963] and fpay.b[2963][1] == origY + 7, "foreverdb: recipeBounds encoded from {y,g}")
          assert(fpay.cr and fpay.cr[999501] and fpay.cr[999501][1] == 197, "foreverdb: customRecipes encoded")
          assert(fpay.de and fpay.de["2:15:0"] and fpay.de["2:15:0"][1] == 5, "foreverdb: DE buckets encoded")
          -- Receive on a clean peer side: custom recipe & bounds applied once two senders agree.
          ns.Recipes[999501], ComradeCraftDB.customRecipes[999501], ComradeCraftDB.recipeBounds[2963] = nil, nil, nil
          assert(FDB.OnRemote("peer-fdb2", fpay, "Fdb2-Realm"), "foreverdb: OnRemote merges cr + bounds + de")
          assert(not ns.Recipes[999501] and not ComradeCraftDB.recipeBounds[2963], "foreverdb: one sender alone changes nothing")
          FDB.OnRemote("peer-fdb3", fpay, "Fdb3-Realm")
          assert(ns.Recipes[999501] and ns.Recipes[999501][1] == 197, "foreverdb: custom recipe injected into ns.Recipes")
          assert(ns.Recipes[2963][2] == origY + 7 and ns.Recipes[2963][3] == origG + 11, "foreverdb: ApplyRecipeBounds applied live")
          -- Empirical DE overrides Classic estimate once >= 5 samples.
          local prevGII = GetItemInfo
          GetItemInfo = function(id)
            if id == 88801 then return "Test Robe", "|Hitem:88801|h[Test Robe]|h", 2, 16, 12, nil, nil, nil, "INVTYPE_CHEST", nil, 100, 4, 1 end
            return prevGII(id)
          end
          local dy, cal, cnt = ns.DisenchantYield(88801)
          assert(cal and cnt >= 5 and dy and math.abs(dy[10940] - 4) < 0.01, "disenchant: uses calibrated Forever average")
          GetItemInfo = prevGII
          ns.Recipes[2963][2], ns.Recipes[2963][3] = origY, origG
          ns.Recipes[999501], ComradeCraftDB.customRecipes[999501], ComradeCraftDB.recipeBounds[2963] = nil, nil, nil
          ComradeCraftDB.disenchants = { raw = {} }
          if ComradeCraftDB.foreverPeers then ComradeCraftDB.foreverPeers["peer-fdb2"], ComradeCraftDB.foreverPeers["peer-fdb3"] = nil, nil end
          ns.InvalidateDECache()
          do -- DE bucket: reqLevel 0 falls back to item level; pre-fix peer buckets (no dv) are dropped.
            ComradeCraftDB.disenchants = { raw = { { item = 88802, ilvl = 58, reqLevel = 0, quality = 2, classID = 4,
              loot = { [16204] = 2 } } } }
            ns.InvalidateDECache()
            local st = ns.DisenchantBucketStats(true)
            assert(st["2:60:0"] and not st["2:10:0"], "disenchant: reqLevel 0 buckets by item level")
            local prevGII = GetItemInfo
            GetItemInfo = function(id)
              if id == 88802 then return "Old Robe", "|Hitem:88802|h", 2, 58, 0, nil, nil, nil, "INVTYPE_CHEST", nil, 100, 4, 1 end
              return prevGII(id)
            end
            assert(ns.DisenchantYield(88802)[16204], "disenchant: reqLevel 0 yield looked up by item level")
            assert(ns.DisenchantSkill(88802) == 225, "disenchant: reqLevel 0 skill by item level")
            GetItemInfo = prevGII
            FDB.OnRemote("peer-olddv", { t = "F", de = { ["2:10:0"] = { 9, { [10940] = 9 } } } })
            assert(not ns.DisenchantBucketStats(false)["2:10:0"], "foreverdb: DE buckets without dv ignored")
            ComradeCraftDB.foreverPeers["peer-olddv"].de = { ["2:10:0"] = { n = 9, mats = { [10940] = 9 } } }
            ComradeCraftDB.foreverPeers["peer-olddv"].dv = nil
            ns.InvalidateDECache()
            assert(not ns.DisenchantBucketStats(false)["2:10:0"], "disenchant: stored pre-fix peer buckets ignored")
            ComradeCraftDB.foreverPeers["peer-olddv"] = nil
            ComradeCraftDB.disenchants = { raw = {} }
            ns.InvalidateDECache()
          end
          do -- Trainer name twins (Classic 12048 / SoD 439086 Black Mageweave Vest).
            assert(ns.TrainerServiceSpells(1, { 439086, 12048 })[1] == 12048, "trainer: name twin -> lowest id")
            GetTrainerServiceItemLink = function() return "|Hitem:217246::|h[Black Mageweave Vest]|h" end
            assert(ns.TrainerServiceSpells(1, { 12048, 439086 })[1] == 439086, "trainer: name twin -> item it crafts")
            GetTrainerServiceItemLink = nil
          end
          do -- Sync.Decode caps the wire and inflated sizes.
            local S = ns.Sync
            assert(S.Decode(S.Encode({ t = "P", v = 1, id = "x" })).id == "x", "sync: normal message decodes")
            local bomb = S.Encode({ t = "P", v = 1, pad = string.rep("a", S.MAX_INFLATED + 1) })
            assert(#bomb < S.MAX_WIRE and S.Decode(bomb) == nil, "sync: inflated size capped")
            local noise = {}
            for i = 1, 6000 do noise[i] = math.random(1, 2 ^ 30) end
            local big = S.Encode({ t = "P", v = 1, pad = noise })
            assert(#big > S.MAX_WIRE and S.Decode(big) == nil, "sync: wire size capped")
          end
          do -- Sender binding: surname upgrade keeps the account; directory keys cannot be stolen.
            local S, dir = ns.Sync, ComradeCraftDB.directory or {}
            ComradeCraftDB.directory = dir
            local function Msg(m, d, who) S.OnMessage(S.Encode(m), d, who) end
            Msg({ t = "P", v = S.PROTO, id = "bindR", u = 1 }, "GUILD", "Rook-Realm")
            Msg({ t = "P", v = S.PROTO, id = "bindR", u = 2 }, "GUILD", "Rook Stone-Realm")
            assert(ComradeCraftDB.peers["bindR"].name == "Rook Stone-Realm", "sync: name gaining a surname keeps its account")
            Msg({ t = "P", v = S.PROTO, id = "bindR", u = 3 }, "GUILD", "Rook Thief-Realm")
            assert(ComradeCraftDB.peers["bindR"].name == "Rook Stone-Realm", "sync: surname upgrade is one-shot")
            Msg({ t = "G", v = S.PROTO, id = "bindR", c = { ["Rook Stone-Realm"] = { cl = "MAGE", p = {} } } }, "GUILD", "Rook Stone-Realm")
            Msg({ t = "G", v = S.PROTO, id = "bindX", c = { ["Rook Stone-Realm"] = { cl = "MAGE", p = {} } } }, "GUILD", "Thief-Realm")
            assert(dir["Rook Stone-Realm"] and dir["Rook Stone-Realm"].peer == "bindR", "directory: another account cannot take an entry")
            Msg({ t = "G", v = S.PROTO, id = "bindR", c = {} }, "GUILD", "Thief-Realm")
            assert(dir["Rook Stone-Realm"], "directory: spoofed empty entry cannot wipe an account")
            dir["Rook Stone-Realm"] = nil
            ComradeCraftDB.peers["bindR"], ComradeCraftDB.peers["bindX"] = nil, nil
          end
          do -- ForeverDB shares only local observations and validates incoming bounds.
            local savedB, savedCR = ComradeCraftDB.recipeBounds, ComradeCraftDB.customRecipes
            local r1, r2 = { ns.Recipes[2963][2], ns.Recipes[2963][3] }, { ns.Recipes[2385][2], ns.Recipes[2385][3] }
            ComradeCraftDB.recipeBounds, ComradeCraftDB.customRecipes = {}, {}
            local db = ns.DataBuild()
            local function Both(m) FDB.OnRemote("peer-val", m, "Val-Realm") FDB.OnRemote("peer-val2", m, "Val2-Realm") end
            Both({ t = "F", b = {
              [2963] = { 0, 60, db },              -- half bound: accepted
              [2385] = { 90, 40, db },             -- yellow > grey: rejected
              [2386] = { 10, 999, db },            -- above 450: rejected
              [2387] = { 10, 20, 2 ^ 31 - 1 },     -- far-future build: rejected
            }, cr = { [999601] = { 197, 50, 30, 1, 0, 1, { 2589, 1 } },     -- yellow > grey: rejected
                      [999602] = { 197, 30, 50, 1, 0, 1, { 2589, 1 } } } })
            local rb = ComradeCraftDB.recipeBounds
            assert(rb[2963] and rb[2963].g == 60 and rb[2963].peer, "foreverdb: half bound accepted, flagged peer")
            assert(not rb[2385] and not rb[2386] and not rb[2387], "foreverdb: invalid bounds / build rejected")
            assert(not ComradeCraftDB.customRecipes[999601] and ComradeCraftDB.customRecipes[999602], "foreverdb: custom bounds validated")
            ComradeCraftDB.recipeBounds[2385] = { y = 30, b = db }   -- own yellow, grey filled by a peer
            Both({ t = "F", b = { [2385] = { 0, 70, db } } })
            assert(rb[2385].g == 70 and rb[2385].pg, "foreverdb: peer half fills a local bound, flagged")
            local pay = FDB.Payload()
            assert(pay and pay.b and pay.b[2385] and pay.b[2385][1] == 30 and pay.b[2385][2] == 0
              and not pay.b[2963] and not (pay.cr and pay.cr[999602]), "foreverdb: peer data not re-broadcast")
            ns.Recipes[999602] = nil
            ns.Recipes[2963][2], ns.Recipes[2963][3], ns.Recipes[2385][2], ns.Recipes[2385][3] = r1[1], r1[2], r2[1], r2[2]
            ComradeCraftDB.recipeBounds, ComradeCraftDB.customRecipes = savedB, savedCR
            ComradeCraftDB.foreverPeers["peer-val"], ComradeCraftDB.foreverPeers["peer-val2"] = nil, nil
          end

          -- 20b. Sync Bank Alt non-ItemPrices + Stock Delta ("S") + Mail In-Transit.
          ComradeCraftDB.peers["p-delta"] = { included = true, name = "DeltaPeer", chars = {} }
          ComradeCraftDB.remote["DeltaBank-Realm"] = { peer = "p-delta", class = "WARRIOR", bankAlt = true, updated = 100,
            professions = {}, known = {}, bags = {} }
          local sEnc = ns.Sync.Encode({ t = "S", v = ns.Sync.PROTO, id = "p-delta", key = "DeltaBank-Realm",
            s = { u = 200, owned = { [998877] = 5 }, inTransit = {
              { t = ns.CharKey(), i = 2589, q = 12, s = time(), a = time() + 3000 }
            } } })
          ns.Sync.OnMessage(sEnc, "WHISPER", "DeltaPeer")
          assert(ComradeCraftDB.remote["DeltaBank-Realm"].bags[998877] == 5, "sync S: Bank Alt accepts item outside ItemPrices")
          local trTot, trList = ns.InTransitFor(ns.CharKey(), 2589)
          assert(trTot == 12 and #trList == 1, "inTransit: tracked from remote Stock Delta")
          ComradeCraftDB.remote["DeltaBank-Realm"], ComradeCraftDB.peers["p-delta"] = nil, nil

          -- 20c. Partial shipment on Requests.OnItemSent.
          local reqId = "partial-req-1"
          ComradeCraftDB.requests[reqId] = { id = reqId, from = "PartialPeer-Realm", to = ns.CharKey(), fromPeer = "p-partial",
            spell = 2963, item = 2996, qty = 5, status = "accepted", created = time(), updated = time() }
          ns.Requests.OnItemSent("PartialPeer-Realm", 2996, 2)
          assert(ComradeCraftDB.requests[reqId].status == "accepted" and ComradeCraftDB.requests[reqId].sentQty == 2,
            "requests: partial shipment keeps status accepted and tracks sentQty")
          ns.Requests.OnItemSent("PartialPeer-Realm", 2996, 3)
          assert(ComradeCraftDB.requests[reqId].status == "shipped" and ComradeCraftDB.requests[reqId].sentQty == 5,
            "requests: completing remaining qty marks shipped")
          ComradeCraftDB.requests[reqId] = nil

          -- 20d. Wishlist Kits + Auto-decrement on craft + Bank incoming request reagent withdraw + Tracker OrdersQueue.
          local savedWl = ComradeCraftDB.wishlist
          ComradeCraftDB.wishlist = {}
          ns.Wishlist.Add(2963, 2, "Vez", "kit test", true, ns.CharKey())
          assert(ns.Wishlist.SaveKit("Raid Kit"), "kits: SaveKit saves current wishlist")
          assert(ns.Wishlist.OnCrafted(2963) and ComradeCraftDB.wishlist[1].qty == 1, "wishlist: OnCrafted decrements qty")
          assert(ns.Wishlist.OnCrafted(2963) and #ComradeCraftDB.wishlist == 0, "wishlist: OnCrafted removes at 0")
          assert(ns.Wishlist.ApplyKit("Raid Kit", 2) == 1 and ComradeCraftDB.wishlist[1].qty == 4, "kits: ApplyKit x2 adds 4x")
          -- Bank withdraws missing reagents for an accepted incoming craft request.
          local savedBank, savedBags = me.bank, me.bags
          me.bags = {}
          me.bank = { [2589] = 10 }
          ComradeCraftDB.requests["bank-reag-1"] = { id = "bank-reag-1", from = "Vez-Realm", to = ns.CharKey(),
            fromPeer = "p-vez", spell = 2963, item = 2996, qty = 3, status = "accepted", created = time(), updated = time() }
          local bItems = ns.Bank.Items()
          local foundReag = false
          for _, bi in ipairs(bItems) do if bi.item == 2589 and bi.n >= 6 then foundReag = true end end
          assert(foundReag, "bank: queues reagents in bank for accepted incoming craft request")
          -- Tracker OrdersQueue lists incoming request + wishlist for Tailoring (197).
          local oq = ns.OrdersQueue(me, 197)
          assert(#oq == 1 and oq[1].spell == 2963 and oq[1].n == 7, "tracker: OrdersQueue merges request (3) + wishlist (4)")
          ComradeCraftDB.requests["bank-reag-1"] = nil
          me.bank, me.bags = savedBank, savedBags
          ns.Wishlist.DeleteKit("Raid Kit")
          ComradeCraftDB.wishlist = savedWl

          -- 20e. UI smoke render: Group unified search, Wishlist kits, Requests chains, Manage ForeverDB.
          ComradeCraftDB.ui.sel, ComradeCraftDB.ui.groupTab = "group", "overview"
          ns.UI.RenderGroup("linen")
          ComradeCraftDB.ui.sel = "wishlist"
          ns.RefreshWindow()
          ComradeCraftDB.ui.sel = "requests"
          ns.RefreshWindow()
          ComradeCraftDB.ui.sel = "manage"
          ns.RefreshWindow()

          -- 20f. Async item name resolution + locale-scoped SavedVariables cache (no stuck "item:2604").
          local reqLoaded = nil
          local savedGII2 = GetItemInfo
          local savedCItem = C_Item
          C_Item = { RequestLoadItemDataByID = function(id) reqLoaded = id end }
          GetItemInfo = function(id)
            if id == 2604 then return nil end
            return savedGII2(id)
          end
          assert(ns.ItemName(2604) == "item:2604", "item name: fallback while uncached")
          assert(reqLoaded == 2604 and ns.UI.missingItems[2604] == true, "item name: requests async load & tracks missing")
          GetItemInfo = function(id)
            if id == 2604 then return "Red Dye" end
            return savedGII2(id)
          end
          f.onEvent(f, "GET_ITEM_INFO_RECEIVED", 2604, true)
          assert(ns.UI.missingItems[2604] == nil and ns.CachedItemName(2604) == "Red Dye", "item name: resolves & caches on event")
          -- Even if WoW cache drops it next session, SavedVariables cache prevents "item:2604" flicker.
          GetItemInfo = function(id)
            if id == 2604 then return nil end
            return savedGII2(id)
          end
          assert(ns.ItemName(2604) == "Red Dye", "item name: returns persisted locale cache when uncached")
          GetItemInfo, C_Item = savedGII2, savedCItem

          -- 20g. Self-duplicate elimination on Forever (1-word w/ shared first name, realm variant, remote relay).
          local savedRU = RegionalUniqueNamesEnabled
          local savedUNU = UnitNameUnmodified
          local savedUC = UnitClass
          local savedUL = UnitLevel
          RegionalUniqueNamesEnabled = function() return true end
          UnitNameUnmodified = function() return "Jhf", "Mage" end
          UnitClass = function() return "Mage", "MAGE" end
          UnitLevel = function() return 34 end
          ComradeCraftDB.chars["Jhf Mage-Realm"] = { class = "MAGE", level = 34, updated = 2000, shared = true, bags = {}, professions = {}, known = {} }
          ComradeCraftDB.chars["Jhf Priest-Realm"] = { class = "PRIEST", level = 20, updated = 1500, bags = {}, professions = {}, known = {} }
          ComradeCraftDB.chars["Jhf-Realm"] = { class = "MAGE", level = 33, updated = 1000, listed = true, bags = {}, professions = {}, known = {} }
          ComradeCraftDB.chars["Jhf Mage-RealmAlias"] = { class = "MAGE", level = 33, updated = 900, bags = {}, professions = {}, known = {} }
          ComradeCraftDB.peers["p-dup"] = { included = true, name = "Alice", chars = {} }
          ComradeCraftDB.remote["Jhf Mage-OtherSpelling"] = { peer = "p-dup", class = "MAGE", level = 33, updated = 1200, bags = {}, professions = {}, known = {} }
          ComradeCraftDB.remote["Jhf-Realm"] = { peer = "p-dup", class = "MAGE", level = 33, updated = 1100, bags = {}, professions = {}, known = {} }
          -- Incoming peer DATA for our own char under another realm spelling must be ignored.
          local dupEnc = ns.Sync.Encode({ t = "D", v = ns.Sync.PROTO, id = "p-dup", key = "Jhf Mage-RelayRealm",
            rec = { class = "MAGE", level = 32, updated = 1300, professions = {}, known = {}, owned = {} } })
          ns.Sync.OnMessage(dupEnc, "WHISPER", "Alice")
          assert(ComradeCraftDB.remote["Jhf Mage-RelayRealm"] == nil, "sync D: refuses remote copy of own character")
          -- CleanBrokenCharKeys merges 1-word (class-disambiguated even with Jhf Priest!) + realm alias + purges remote.
          f.onEvent(f, "PLAYER_LOGIN")
          assert(ComradeCraftDB.chars["Jhf-Realm"] == nil, "dedup: merged 1-word Jhf (MAGE) into Jhf Mage despite Jhf Priest")
          assert(ComradeCraftDB.chars["Jhf Mage-RealmAlias"] == nil, "dedup: merged Forever realm-alias duplicate")
          assert(ComradeCraftDB.chars["Jhf Mage-Realm"].level == 34 and not ComradeCraftDB.chars["Jhf Mage-Realm"].listed,
            "dedup: kept newer level 34 record with its own flags")
          assert(ComradeCraftDB.chars["Jhf Priest-Realm"] ~= nil, "dedup: untouched distinct alt Jhf Priest")
          assert(ComradeCraftDB.remote["Jhf Mage-OtherSpelling"] == nil and ComradeCraftDB.remote["Jhf-Realm"] == nil,
            "dedup: purged stale remote copies of own character")
          local allNow, mageCount = ns.AllChars(), 0
          for k, rec in pairs(allNow) do
            if rec.class == "MAGE" and k:find("Jhf", 1, true) then mageCount = mageCount + 1 end
          end
          assert(mageCount == 1, "AllChars: active character appears strictly once")
          -- Cleanup test fixtures.
          ComradeCraftDB.chars["Jhf Mage-Realm"], ComradeCraftDB.chars["Jhf Priest-Realm"] = nil, nil
          ComradeCraftDB.peers["p-dup"] = nil
          RegionalUniqueNamesEnabled, UnitNameUnmodified, UnitClass, UnitLevel = savedRU, savedUNU, savedUC, savedUL

          -- 20h. ForeverDB.ObserveLoot tolerates secret string GUIDs (Midnight/Forever combat/instance API).
          local savedISV, savedGLSI, savedGNLI, savedGLSL = issecretvalue, GetLootSourceInfo, GetNumLootItems, GetLootSlotLink
          local secretVal = "Creature-0-0-0-0-1234-SECRET"
          issecretvalue = function(v) return v == secretVal end
          GetLootSourceInfo = function() return secretVal end
          GetNumLootItems = function() return 1 end
          GetLootSlotLink = function() return "|Hitem:2589|h[Linen]|h" end
          local okLoot, errLoot = pcall(ns.ForeverDB.ObserveLoot)
          assert(okLoot, "foreverdb: ObserveLoot must not error on secret GUID: " .. tostring(errLoot))
          issecretvalue, GetLootSourceInfo, GetNumLootItems, GetLootSlotLink = savedISV, savedGLSI, savedGNLI, savedGLSL

          -- 20i. Wishlist ready alert shows Right-click conversion hint (3x Lesser -> 1x Greater) and deduplicates.
          local savedNotify = ns.Alerts.Notify
          local alertsCaptured = {}
          ns.Alerts.Notify = function(t) alertsCaptured[#alertsCaptured + 1] = t end
          ns.Recipes[999601] = { 333, 150, 175, 1, 0, 1, { 11082, 1 } } -- requires 1x Greater Astral Essence
          local savedBags3, savedWl3 = me.bags, ComradeCraftDB.wishlist
          me.bags = { [10998] = 3 } -- 3x Lesser Astral Essence, 0 Greater
          ComradeCraftDB.wishlist = {
            { id = "conv-1", char = ns.CharKey(), spell = 999601, item = 0, qty = 1, forWho = "Jhf Mage", pinned = true },
            { id = "conv-2", char = ns.CharKey(), spell = 999601, item = 0, qty = 1, forWho = "Jhf Mage", pinned = true },
          }
          ns.Wishlist.CheckReady()
          assert(#alertsCaptured == 1, "wishlist alert: deduplicates identical spell+forWho toasts")
          assert(alertsCaptured[1].text:find("Right-click: 3x", 1, true) and alertsCaptured[1].text:find("1x", 1, true),
            "wishlist alert: includes 3x Lesser -> 1x Greater conversion hint: " .. tostring(alertsCaptured[1].text))
          ns.Alerts.Notify = savedNotify
          ns.Recipes[999601], me.bags, ComradeCraftDB.wishlist = nil, savedBags3, savedWl3

          -- 20j. ZoneRadar detects Expert/Artisan rank trainers in the current map ([cap][line] tuple shape).
          local savedUFG = UnitFactionGroup
          UnitFactionGroup = function() return "Alliance" end
          local savedProfsZR = me.professions
          me.professions = { Tailoring = { rank = 125, max = 150, skillLine = 197 } }
          local zHits = ns.ZoneRadar.Scan(1453) -- Stormwind (Georgio Bolero, Expert Tailoring)
          local foundTrainer = false
          for _, h in ipairs(zHits) do
            if h.npc == 1346 and h.x == 43.2 and h.y == 73.6 then foundTrainer = true end
          end
          assert(foundTrainer, "zoneradar: finds Expert Tailoring trainer Georgio Bolero in Stormwind")
          me.professions = savedProfsZR
          UnitFactionGroup = savedUFG
        end

        -- Spec switcher command & UI render.
        SlashCmdList.COMRADECRAFT("spec fire")
        assert(GS.GetSpec(me) == "fire", "spec cmd: switched to fire")
        GS.CycleSpec(ns.CharKey())
        assert(GS.GetSpec(me) == "frost", "spec cycle: fire -> frost")
        ComradeCraftDB.ui.sel, ComradeCraftDB.ui.groupTab = "group", "upgrades"
        ns.RefreshWindow()
        -- Restore state.
        ns.Recipes[999101], ns.Recipes[999110] = nil, nil
        me.class, me.level, me.spec, me.specOverride = savedState.c, savedState.l, savedState.s, savedState.so
        me.equipped, me.equippedLinks, me.enchants, me.known = savedState.eq, savedState.eql, savedState.en, savedState.kn
        me.bags = savedState.b
        me.professions = savedState.p
        ComradeCraftDB.directory = savedDir
        f.onEvent(f, "PLAYER_GUILD_UPDATE")
        GetItemInfo, GetItemStats = savedGet, savedStats
      end)()

      -- Audit fixes: transit multi-return, tooltip hook guards, sources, farm faction, cold cache.
      do (function() -- own function: the outer one is at the 200-locals limit
        local oldT = ns.InTransitFor
        ns.InTransitFor = function() return 3, { { from = "Aa-Realm", to = "Bb-Realm", qty = 3, left = 600, item = 424242 } } end
        local tl, heads, cleared = {}, 0, nil
        local tt = MockWidget()
        tt.AddDoubleLine = function(_, l, r) tl[#tl + 1] = l .. " | " .. r end
        tt.AddLine = function(_, s) if s == "ComradeCraft" then heads = heads + 1 end end
        local hidden
        tt.HookScript = function(_, ev, fn)
          if ev == "OnTooltipCleared" then cleared = fn end
          if ev == "OnHide" then hidden = fn end
        end
        ns.AddNeeds(tt, 424242)
        assert(tl[1] and tl[1]:find("In transit", 1, true) and tl[1]:find("3x Aa", 1, true),
          "transit: second return of InTransitFor reaches the tooltip: " .. tostring(tl[1]))
        heads = 0
        ns.TooltipHook(tt, 424242) ns.TooltipHook(tt, 424242)
        assert(heads == 1 and cleared, "tooltip hook: one block per item per tooltip")
        cleared(tt) ns.TooltipHook(tt, 424242)
        assert(heads == 2, "tooltip hook: shows again once the tooltip is cleared")
        -- Client 16001: stack to stack of the same item rebuilds without OnTooltipCleared.
        local nl = 10
        tt.NumLines = function() return nl end
        cleared(tt) ns.TooltipHook(tt, 424242)
        ns.TooltipHook(tt, 424242)
        assert(heads == 3, "tooltip hook: same tooltip, same lines: once")
        nl = 4
        ns.TooltipHook(tt, 424242)
        assert(heads == 4, "tooltip hook: rebuilt (fewer lines) without a clear: shown again")
        nl = 10
        hidden(tt) ns.TooltipHook(tt, 424242)
        assert(heads == 5, "tooltip hook: OnHide clears the mark")
        tt.NumLines = nil
        local ftt = MockWidget()
        ftt.IsForbidden = function() return true end
        ftt.AddLine = function() heads = heads + 1 end
        ns.TooltipHook(ftt, 424242)
        assert(heads == 5, "tooltip hook: forbidden tooltip skipped")
        local stt = MockWidget()
        stt.GetName = function() return "ShoppingTooltip1" end
        stt.AddLine = function() heads = heads + 1 end
        stt.AddDoubleLine = stt.AddLine
        ns.TooltipHook(stt, 424242)
        assert(heads == 5, "tooltip hook: compare (shift) tooltips left alone")
        ns.InTransitFor = oldT

        -- Observed Forever vendor without any lib source; container kind shown by item name.
        local lib = LibStub("LibProfessionDB-1.0")
        local oSrc, oItem, oVend = lib.GetRecipeSources, lib.GetRecipeItem, ns.ForeverDB.Vendor
        lib.GetRecipeSources = function() return nil end
        lib.GetRecipeItem = function() return 777001, false end
        ns.ForeverDB.Vendor = function(id) return id == 777001 and { npc = 5, name = "Vend", map = 1429, x = 40, y = 50 } or nil end
        local s1 = ns.RecipeSources(2963)
        assert(s1 and s1.vendor and s1.vendor.list[1].name == "Vend", "sources: observed vendor without lib vendor")
        ns.ForeverDB.Vendor = function() return nil end
        lib.GetRecipeSources = function() return { container = { { id = 4632 }, total = 1 } } end
        local s2 = ns.RecipeSources(2963)
        assert(s2 and s2.container and s2.container.list[1].name:find("4632") and not s2.container.list[1].place,
          "sources: container kind listed by item, no spawn place")
        lib.GetRecipeSources, lib.GetRecipeItem, ns.ForeverDB.Vendor = oSrc, oItem, oVend

        -- Patterns: Forever recipe with a teaching item but no lib source -> AH.
        local oRec, oKinds, oRS, oPS = lib.GetRecipes, lib.GetRecipeSourceKinds, ns.RecipeSources, ns.PriceSource
        local GS = ns.GearScore
        local oCons, oSC = GS.CONSUMABLES, GS.ScoreConsumable
        lib.GetRecipes = function(_, line) return line == 197 and { [2963] = { requiredSkill = 1, itemId = 777001 } } or {} end
        lib.GetRecipeSourceKinds = function() return nil end
        ns.RecipeSources, ns.PriceSource = function() return nil end, nil
        GS.CONSUMABLES, GS.ScoreConsumable = { [2963] = true }, function() return 10 end
        ComradeCraftDB.chars["Crafty-Realm"] = { class = "MAGE", level = 20, known = {},
          professions = { Tailoring = { skillLine = 197, rank = 50, max = 75 } } }
        local pl = ns.Audit.PatternsForCrafter("Crafty-Realm")
        ComradeCraftDB.chars["Crafty-Realm"] = nil
        lib.GetRecipes, lib.GetRecipeSourceKinds, ns.RecipeSources, ns.PriceSource = oRec, oKinds, oRS, oPS
        GS.CONSUMABLES, GS.ScoreConsumable = oCons, oSC
        assert(pl[1] and pl[1].spell == 2963 and pl[1].sourceText == "auction house" and pl[1].sourceKind == "ah",
          "patterns: custom recipe with teaching item, no source -> auction house")

        -- FarmAdvice: never the other faction's starting zone.
        local oQ, oFac = LibQuestieDB, UnitFactionGroup
        LibQuestieDB = { Item = { objectDrops = function() return { 1 } end },
          Object = { name = function() return "Vein" end,
            spawns = function() return { [14] = { { 50, 50 }, { 51, 51 }, { 52, 52 } }, [12] = { { 40, 40 } } } end } }
        UnitFactionGroup = function() return "Alliance" end
        assert(ns.FarmAdvice.Spot(2770).x == 40, "farm advice: Alliance not sent to Durotar")
        UnitFactionGroup = function() return "Horde" end
        assert(ns.FarmAdvice.Spot(2770).x == 50, "farm advice: Horde not sent to Elwynn")
        LibQuestieDB.Object.spawns = function() return { [40] = { { 10, 10 } }, [44] = { { 20, 20 } } } end
        assert(ns.FarmAdvice.Spot(2770) == nil, "farm advice: no pick when every zone ties")
        LibQuestieDB, UnitFactionGroup = oQ, oFac

        -- Cold cache: IsBoP unknown + requested; upgrade skipped while worn piece uncached.
        local oGet, oCI, oReq = GetItemInfo, C_Item, ns.RequestItemData
        local asked = {}
        ns.RequestItemData = function(id) asked[id] = true end
        C_Item = nil
        GetItemInfo = function(id)
          if id == 55555 then return nil end
          if id == 99001 then return "Robe", "|Hitem:99001|h", 2, 15, 15, "Armor", "Cloth", 1, "INVTYPE_CHEST", 0, 0, 4, 1 end
          return oGet(id)
        end
        assert(ns.IsBoP(55555) == nil and asked[55555], "isbop: uncached -> unknown, item requested")
        asked = {}
        assert(not ns.GearScore.UpgradeFor(99001, { class = "MAGE", level = 20, equipped = { [5] = 55555 } })
          and asked[55555], "upgrade: skipped until the worn piece is cached")
        GetItemInfo, C_Item, ns.RequestItemData = oGet, oCI, oReq

        -- Cold cache with ItemMeta (ItemSparse): real ids still answer, nothing requested.
        do
          local oGet2, oCI2, oReq2, oPS, oInst = GetItemInfo, C_Item, ns.RequestItemData, ns.PriceSource, GetItemInfoInstant
          local req = {}
          ns.RequestItemData = function(id) req[id] = true end
          C_Item, GetItemInfo = nil, function() return nil end
          assert(ns.IsBoP(918) == true and ns.IsBoP(2589) == false and not next(req), "itemmeta: bind when uncached")
          assert(ns.Audit.BagSize(4500) == 16 and ns.Audit.BagSize(22250) == nil and ns.Audit.BagSize(253664) == nil
            and ns.Audit.BagSize(2589) == nil, "itemmeta: plain bag slots; herb and reagent bags excluded")
          ns.Recipes[999851] = { 197, 1, 10, 1, 2996, 1, { 999833, 1 } }
          ns.Recipes[999852] = { 197, 1, 10, 1, 2580, 1, { 999833, 1 } }
          ns.PriceSource = function(i) return ({ [2996] = 3000, [2580] = 3000, [999833] = 100 })[i] end
          local e1, e2 = ns.CraftEconomics(999851, {}, {}, {}), ns.CraftEconomics(999852, {}, {}, {})
          assert(e1 and e1.stackable == true and e2 and e2.stackable == false and not next(req), "itemmeta: stackable")
          GetItemInfoInstant = function(id) if id == 2580 then return id, "Armor", "Cloth", "INVTYPE_CLOAK", 0, 4, 1 end end
          assert(ns.DisenchantYield(2580) and ns.DisenchantSkill(2580) == 1, "itemmeta: disenchant facts when uncached")
          ns.Recipes[999851], ns.Recipes[999852] = nil, nil
          GetItemInfo, C_Item, ns.RequestItemData, ns.PriceSource, GetItemInfoInstant = oGet2, oCI2, oReq2, oPS, oInst
        end

        -- Tools: an equipped tool counts.
        local oc, oi = ns.ToolCategories, ns.ToolItems
        ns.ToolCategories, ns.ToolItems = { [162] = { "Blacksmith Hammer", 24, 4 } }, { [5956] = 162 }
        assert(ns.HasTool({ equipped = { [16] = 5956 } }, 162) and ns.HasTool({ equipped = { [16] = 5956 } }, -5956)
          and not ns.HasTool({ equipped = { [16] = 1 } }, 162), "tools: equipped hammer counts")
        ns.ToolCategories, ns.ToolItems = oc, oi
      end)() end

      -- Inventory audit fixes: requests (tombstones, expiry, precedence, peer binding), wishlist
      -- shared stock, unscanned professions, shared cooldown toasts, inbox expiry, recipe-scan debounce.
      do (function() -- own function: the outer one is at the 200-locals limit
        local db, me, myKey = ComradeCraftDB, ns.CharData(), ns.CharKey()
        local oSend, oST, oNotify = ns.Sync.Send, GetServerTime, ns.Alerts.Notify
        local out = {}
        ns.Sync.Send = function(msg) out[#out + 1] = msg end
        local now = 2000000000
        GetServerTime = function() return now end
        db.peers["p-fx"] = { included = true, name = "Fixa", names = { Fixa = true, ["Fixa Old-Realm"] = true },
          chars = { ["Fixa Alt-Realm"] = { cl = "MAGE", lv = 20 } } }
        db.remote["Fixa-Realm"] = { peer = "p-fx", class = "MAGE", level = 20, updated = 1 }
        local savedRq = db.requests
        db.requests = {} -- (the prune below would wipe earlier fixtures)
        local rqs = db.requests
        local function Q(t)
          local q = { spell = 2963, qty = 1, u = now }
          for k, v in pairs(t) do q[k] = v end
          return q
        end
        -- 10. `from` must be the sender's character; an unknown deliverTo is dropped.
        ns.Requests.OnRemote("p-fx", Q({ rid = "fx-1", from = "Stranger-Realm", to = myKey, status = "pending" }), "Fixa")
        assert(not rqs["fx-1"], "requests: from a character the peer never announced: ignored")
        ns.Requests.OnRemote("p-fx", Q({ rid = "fx-2", from = "Fixa Alt-Realm", to = myKey, status = "pending",
          deliverTo = "Nobody-Realm" }), "Fixa")
        assert(rqs["fx-2"] and rqs["fx-2"].deliverTo == nil, "requests: announced alt accepted, unknown deliverTo dropped")
        ns.Requests.OnRemote("p-fx", Q({ rid = "fx-3", from = "Fixa-Realm", to = myKey, status = "pending",
          deliverTo = "Fixa-Realm" }), "Fixa")
        assert(rqs["fx-3"] and rqs["fx-3"].deliverTo == "Fixa-Realm", "requests: known deliverTo kept")
        ns.Requests.OnRemote("p-fx", Q({ rid = "fx-4", from = "Fixa Old-Realm", to = myKey, status = "pending",
          deliverTo = "Fixa Alt-Realm" }), "Fixa")
        assert(rqs["fx-4"] and rqs["fx-4"].deliverTo == "Fixa Alt-Realm",
          "requests: name bound to the peer accepted; deliverTo to an announced alt kept")
        -- 7. A cancel wins over a later accept, on both sides; a later shipment still lands.
        rqs["fx-r1"] = { id = "fx-r1", from = myKey, to = "Fixa-Realm", toPeer = "p-fx", spell = 2963, item = 2996,
          qty = 1, status = "cancelled", created = now - 100, updated = now - 100 }
        ns.Requests.OnRemote("p-fx", Q({ rid = "fx-r1", from = myKey, to = "Fixa-Realm", status = "accepted", u = now - 50 }), "Fixa")
        assert(rqs["fx-r1"].status == "cancelled", "requests: our cancel is not reopened by a later accept")
        ns.Requests.OnRemote("p-fx", Q({ rid = "fx-r1", from = myKey, to = "Fixa-Realm", status = "shipped", u = now - 40 }), "Fixa")
        assert(rqs["fx-r1"].status == "shipped", "requests: a shipment after our cancel still shows")
        rqs["fx-c1"] = { id = "fx-c1", from = "Fixa-Realm", to = myKey, fromPeer = "p-fx", spell = 2963, item = 2996,
          qty = 1, status = "accepted", created = now - 100, updated = now - 50 }
        ns.Requests.OnRemote("p-fx", Q({ rid = "fx-c1", from = "Fixa-Realm", to = myKey, status = "cancelled", u = now - 100 }), "Fixa")
        assert(rqs["fx-c1"].status == "cancelled", "requests: crafter honors a cancel older than its accept")
        -- 1 + 8. Removed and pruned ids stay gone; open requests expire after 60 days, mail ones by created.
        db.settings.mailRequests = true
        GetInboxNumItems = function() return 1 end
        GetInboxHeaderInfo = function() return nil, nil, "Fixa", "[CC:2963:2:fx-m1] Bolt" end
        ns.Requests.ScanInbox()
        assert(rqs["fx-m1"] and rqs["fx-m1"].updated == 0, "requests: mail request added")
        ns.Requests.Remove("fx-m1")
        ns.Requests.ScanInbox()
        assert(not rqs["fx-m1"], "requests: a removed mail request is not re-created from the inbox")
        GetInboxHeaderInfo = function() return nil, nil, "Fixa", "[CC:2963:2:fx-m2] Bolt" end
        ns.Requests.ScanInbox()
        rqs["fx-old"] = { id = "fx-old", from = "Fixa-Realm", to = myKey, fromPeer = "p-fx", spell = 2963, item = 2996,
          qty = 1, status = "pending", created = now - 70 * 86400, updated = now - 61 * 86400 }
        ns.Requests.Prune()
        assert(rqs["fx-m2"] and not rqs["fx-old"], "requests: open request pruned after 60 days; fresh mail one kept")
        ns.Requests.OnRemote("p-fx", Q({ rid = "fx-old", from = "Fixa-Realm", to = myKey, status = "pending" }), "Fixa")
        assert(not rqs["fx-old"], "requests: a resend of a pruned request stays gone")
        now = now + 36 * 86400
        ns.Requests.Prune()
        assert(not db.requestTombs["fx-m1"], "requests: tombstones expire after 35 days")
        db.settings.mailRequests, GetInboxNumItems, GetInboxHeaderInfo = nil, nil, nil
        for _, rid in ipairs({ "fx-2", "fx-3", "fx-r1", "fx-c1", "fx-m2" }) do rqs[rid] = nil end
        db.requestTombs, db.requests = nil, savedRq

        -- 2. Two wishlist entries share 10 bars: the first is ready, the second misses 10.
        ns.Recipes[999871] = { 197, 1, 10, 1, 999872, 1, { 999873, 10 } }
        local savedWl, savedBags, savedBank, savedMail, savedNeeds = db.wishlist, me.bags, me.bank, me.mail, me.needs
        db.wishlist, me.bags, me.bank, me.mail = {}, { [999873] = 10 }, {}, nil
        local wa = ns.Wishlist.Add(999871, 1, "A", "", true)
        local wb = ns.Wishlist.Add(999871, 1, "B", "", true)
        local pa, pb = ns.Wishlist.Progress(wa), ns.Wishlist.Progress(wb)
        assert(pa.ready and pa.bagReady and not pb.ready and not pb.bagReady and pb.missingCount == 10,
          "wishlist: entries share stock in list order")
        me.needs = {}
        ns.Wishlist.InjectNeeds(me, myKey)
        assert(me.needs[0] and me.needs[0].items[999873] == 10 and me.needs[0].have[999873] == 10,
          "wishlist: needs ask for the 10 the second entry misses")
        local notes = {}
        ns.Alerts.Notify = function(t) notes[#notes + 1] = t end
        ns.Wishlist.CheckReady()
        assert(#notes == 1, "wishlist: one ready toast for stock that covers one entry, got " .. #notes)
        ns.Alerts.Notify = oNotify
        db.wishlist, me.bags, me.bank, me.mail, me.needs = savedWl, savedBags, savedBank, savedMail, savedNeeds
        ns.Recipes[999871] = nil

        -- 3. An own character that never opened the profession: not "unknown by".
        local lib = LibStub("LibProfessionDB-1.0")
        local recItem, recSpell
        for spell, e in pairs(lib:GetRecipes(197) or {}) do
          if type(e) == "table" and e.itemId and e.itemId > 0 and not (lib.skillRankBooks and lib.skillRankBooks[spell]) then
            recItem, recSpell = e.itemId, spell break
          end
        end
        local prof = { Tailoring = { skillLine = 197, rank = 300, max = 300 } }
        db.chars["Blind-Realm"] = { class = "MAGE", professions = prof }
        db.chars["Seen-Realm"] = { class = "MAGE", professions = prof, known = { [197] = {} } }
        local st = recItem and ns.Loot.RecipeStatus(recItem)
        local inU, inS = {}, {}
        for _, u in ipairs(st and st.unknown or {}) do inU[u.key] = true end
        for _, u in ipairs(st and st.unscanned or {}) do inS[u.key] = true end
        assert(st and inU["Seen-Realm"] and not inU["Blind-Realm"] and inS["Blind-Realm"],
          "loot: unscanned profession is unknown status, scanned-without-it is unknown by")
        db.chars["Blind-Realm"], db.chars["Seen-Realm"] = nil, nil

        -- 4. Shared lock: one toast; first run after upgrade: past cooldowns seeded silently.
        local st4 = ComradeCraftDB.alerts
        local savedCd, savedAl, savedSeed = me.cooldowns, st4.cdAlerted, st4.cdSeeded
        me.cooldowns, st4.cdAlerted, st4.cdSeeded = { [17187] = now - 10, [25146] = now - 10 }, {}, nil
        notes = {}
        ns.Alerts.Notify = function(t) notes[#notes + 1] = t end
        ns.Alerts.CheckCooldowns()
        assert(#notes == 0, "alerts: first run after upgrade seeds past cooldowns silently")
        me.cooldowns[17187], me.cooldowns[25146] = now - 5, now - 5
        ns.Alerts.CheckCooldowns()
        assert(#notes == 1, "alerts: one toast per shared cooldown lock, got " .. #notes)
        ns.Alerts.Notify = oNotify
        me.cooldowns, st4.cdAlerted, st4.cdSeeded = savedCd, savedAl, savedSeed

        -- 6. Inbox stock expires with its mail.
        local oTime = time
        local t0 = oTime()
        savedMail = me.mail
        GetInboxNumItems = function() return 2 end
        GetInboxHeaderInfo = function(i) return nil, nil, "Fixa", "Hi", 0, 0, i == 1 and 0.5 or 10 end
        GetInboxItem = function(i, a) if a == 1 then return "x", i == 1 and 999881 or 999882, nil, 4 end end
        f.onEvent(f, "MAIL_INBOX_UPDATE")
        assert(me.mail and me.mail[999881] == 4 and me.mail[999882] == 4, "mail: inbox items counted")
        time = function() return t0 + 86400 end
        ns.PruneMail(me)
        time = oTime
        assert(me.mail and me.mail[999881] == nil and me.mail[999882] == 4, "mail: expired mail no longer counted")
        GetInboxNumItems, GetInboxHeaderInfo, GetInboxItem = nil, nil, nil
        me.mail, me.mailLots = savedMail, nil

        -- 9. A burst of TRADE_SKILL_LIST_UPDATE scans once.
        local oTS, oTimer = C_TradeSkillUI, C_Timer
        local scans, pend = 0, {}
        C_TradeSkillUI = { GetAllRecipeIDs = function() scans = scans + 1 return {} end, GetRecipeInfo = function() end }
        C_Timer = { After = function(_, fn) pend[#pend + 1] = fn end }
        for _ = 1, 3 do f.onEvent(f, "TRADE_SKILL_LIST_UPDATE") end
        for _, fn in ipairs(pend) do fn() end
        C_TradeSkillUI, C_Timer = oTS, oTimer
        assert(scans == 1, "scan: recipe scan debounced, got " .. scans)

        db.peers["p-fx"], db.remote["Fixa-Realm"] = nil, nil
        ns.Sync.Send, GetServerTime = oSend, oST
      end)() end

      -- Planner audit fixes (ids 9987xx).
      do (function() -- own function: the outer one is at the 200-locals limit
        local oPS = ns.PriceSource
        -- Custom recipes loaded after the index was built still show up in it.
        ns.RecipesOfLine(202)
        local oCR = ComradeCraftDB.customRecipes
        ComradeCraftDB.customRecipes = { [998790] = { 202, 1, 10, 1, 998791, 1, { 2589, 1 } } }
        ns.LoadCustomRecipes()
        local seen = false
        for _, s in ipairs(ns.RecipesOfLine(202)) do if s == 998790 then seen = true end end
        assert(seen, "producers: LoadCustomRecipes invalidates the recipe index")
        ns.Recipes[998790], ComradeCraftDB.customRecipes = nil, oCR
        ns.InvalidateProducers()
        ns.PriceSource = function(i) return ({ [998703] = 10, [998702] = 5000 })[i] end
        -- Producers index: no per-call count; rebuilt on InvalidateProducers or a new ns.Recipes.
        ns.Recipes[998701] = { 202, 1, 10, 1, 998702, 1, { 998703, 1 } }
        ns.InvalidateProducers()
        local _, via = ns.UnitCost(998702, { [998701] = true }, {})
        assert(via == 998701, "producers: a recipe added then invalidated is a producer")
        local oRec, copy = ns.Recipes, {}
        for k, v in pairs(oRec) do copy[k] = v end
        copy[998704] = { 202, 1, 10, 1, 998702, 2, { 998703, 1 } }
        ns.Recipes = copy
        _, via = ns.UnitCost(998702, { [998701] = true, [998704] = true }, {})
        assert(via == 998704, "producers: a replaced ns.Recipes table is re-indexed")
        ns.Recipes = oRec
        ns.Recipes[998701] = nil
        ns.InvalidateProducers()
        -- Calibration: memoized only during a pass (ns.UpdateNeeds clears it at the end).
        local oSk, oPeers = ComradeCraftDB.skillups, ComradeCraftDB.peers
        ComradeCraftDB.peers = {}
        ComradeCraftDB.skillups = { raw = {}, colors = { yellow = { n = 100, gained = 50, expected = 100 } } }
        ns.calibrationMemo = {}
        assert(ns.Calibration("yellow") == 0.5, "calibration: measured factor")
        ComradeCraftDB.skillups.colors.yellow.gained = 100
        assert(ns.Calibration("yellow") == 0.5 and ns.Calibration("green") == nil, "calibration: memo within a pass")
        ns.calibrationMemo = nil
        assert(ns.Calibration("yellow") == 1, "calibration: fresh outside a pass")
        ns.UpdateNeeds(ComradeCraftDB.chars["Test-Realm"])
        assert(ns.calibrationMemo == nil, "calibration: memo cleared after UpdateNeeds")
        ComradeCraftDB.skillups, ComradeCraftDB.peers = oSk, oPeers
        -- Restock with Auctionator: the search string (pcall's 2nd value) reaches the list.
        local oAuc, made = Auctionator, nil
        Auctionator = { API = { v1 = {
          ConvertToSearchString = function(_, t) return '"' .. t.searchString .. '"' end,
          CreateShoppingList = function(_, name, list) made = { name = name, list = list } end } } }
        ns.ShopItems("Test", { { item = 998703, n = 3 } })
        Auctionator = oAuc
        assert(made and #made.list == 1 and made.list[1] == '"Item998703"', "shop items: Auctionator list built")
        local oLC, oCtx, oIP = ns.RecipeLearnCost, ns.resaleCtx, ns.ItemPrices
        ns.resaleCtx = nil
        ns.ItemPrices = setmetatable({}, { __index = oIP })
        -- Peak: point 1 pays 100 of mats before its craft sells for 120.
        ns.Recipes[998711] = { 197, 20, 40, 1, 998712, 1, { 998713, 1 } }
        ns.ItemPrices[998712] = { 120, 0 }
        ns.PriceSource = function(i) return ({ [998713] = 100 })[i] end
        local _, _, _, pk = ns.ComputeNeeds(1, 2, { [998711] = true }, nil, {}, nil, "cheap")
        assert(math.abs((pk.peak or 0) - 100) < 1e-6, "peak: outlay measured before the point's own sale, got "
          .. tostring(pk.peak))
        ns.Recipes[998711] = nil
        -- Recipe price is per skill point: at 0.5 points per craft only mats double.
        -- Known 998721: 2 crafts x 100 = 200. Bought 998724: 2 x 50 + 1200/20 = 160 (was 220).
        ns.Recipes[998721] = { 197, 30, 70, 1, 998722, 1, { 998723, 1 } }
        ns.Recipes[998724] = { 197, 30, 70, 1, 998725, 1, { 998726, 1 } }
        ns.PriceSource = function(i) return ({ [998723] = 100, [998726] = 50 })[i] end
        ns.RecipeLearnCost = function(s) return s == 998724 and 1200 or nil end
        local oCal = ns.Calibration
        ns.Calibration = function() return nil end
        for _, mode in ipairs({ "cheap", "profit" }) do
          local _, _, fp = ns.ComputeNeeds(50, 51, { [998721] = true }, nil, {}, { [998724] = 10 }, mode)
          assert(fp[1] and fp[1].spell == 998724, "fixed: recipe price not scaled by crafts per point (" .. mode .. ")")
        end
        ns.Recipes[998721], ns.Recipes[998724] = nil, nil
        -- Intermediate-only recipe (998732 makes 998733, learn 500): in the outlay, once.
        ns.Recipes[998731] = { 197, 20, 40, 1, 998734, 1, { 998733, 1 } }
        ns.Recipes[998732] = { 197, 1, 1, 1, 998733, 1, { 998735, 1 } }
        ns.PriceSource = function(i) return ({ [998733] = 1000, [998735] = 10 })[i] end
        ns.RecipeLearnCost = function(s) return s == 998732 and 500 or nil end
        local _, ir, _, ii = ns.ComputeNeeds(1, 3, { [998731] = true }, nil, {}, { [998732] = 1 }, "cheap")
        assert(ir == 3 and math.abs((ii.peak or 0) - 520) < 1e-6, "outlay: intermediate recipe paid once, peak "
          .. tostring(ii.peak))
        ns.resaleCtx = { budget = 100, deBy = function() return nil end }
        local _, br, _, bi2 = ns.ComputeNeeds(1, 3, { [998731] = true }, nil, {}, { [998732] = 1 }, "cheap")
        assert(br == 1 and bi2.reason == "budget", "outlay: budget covers the intermediate's recipe")
        ns.resaleCtx = nil
        ns.Calibration = oCal
        ns.Recipes[998731], ns.Recipes[998732] = nil, nil
        -- Route cost: a sub's recipe known in another profession (Mining smelt) costs nothing.
        ns.RecipeLearnCost = function(s) return s == 998742 and 500 or nil end
        local rp = { { spell = 998741, from = 1, to = 2, subs = { [998742] = 1 }, back = 70 } }
        assert(ns.RouteNetCost({}, rp, { [998741] = true, [998742] = true }, "cheap") == 0
          and ns.RouteNetCost({}, rp, { [998741] = true }, "cheap") == 500
          and ns.RouteNetCost({}, rp, { [998741] = true }, "profit") == 430, "route cost: all professions' recipes known")
        -- Quest alternative in "profit": dearer mats but a product that sells back more.
        local lib = LibStub("LibProfessionDB-1.0")
        local oSrc = lib.GetRecipeSources
        ns.Recipes[998751] = { 197, 20, 40, 1, 998752, 1, { 998753, 1 } }
        ns.Recipes[998754] = { 197, 20, 40, 1, 998755, 1, { 998756, 1 } }
        ns.InvalidateProducers()
        ns.ItemPrices[998755] = { 10000, 0 }
        lib.GetRecipeSources = function(self, spell)
          if spell == 998754 then return { quest = { { id = 321 } } } end
          return oSrc(self, spell)
        end
        ns.PriceSource = function(i) return ({ [998753] = 2000, [998756] = 5000 })[i] end
        ns.RecipeLearnCost = function() return nil end
        local qk = { [998751] = true }
        local qg, qr, qp = ns.ComputeNeeds(1, 10, qk, qk, {}, {}, "profit")
        local qa = ns.QuestAlternatives({ skillLine = 197, rank = 1, max = 75 }, 10, qk, qk, {}, {}, "profit", nil, nil,
          { reached = qr, cost = ns.RouteNetCost(qg, qp, qk, "profit") })
        assert(qa and qa[1].spell == 998754 and qa[1].save > 50000, "quest alternative: profit compared net of resale")
        -- Same, through a sub known in another profession (998759, learn 50000): not charged.
        ns.Recipes[998757] = { 197, 20, 40, 1, 998752, 1, { 998758, 1 } }
        ns.Recipes[998759] = { 186, 1, 50, 1, 998758, 1, { 998756, 1 } }
        ns.InvalidateProducers()
        lib.GetRecipeSources = function(self, spell)
          if spell == 998757 then return { quest = { { id = 322 } } } end
          return oSrc(self, spell)
        end
        ns.PriceSource = function(i) return ({ [998753] = 3000, [998758] = 1000, [998756] = 10 })[i] end
        ns.RecipeLearnCost = function(s) return s == 998759 and 50000 or nil end
        local xa = { [998751] = true, [998759] = true }
        local xg, xr, xp = ns.ComputeNeeds(1, 10, qk, xa, {}, {}, "cheap")
        local xq = ns.QuestAlternatives({ skillLine = 197, rank = 1, max = 75 }, 10, qk, xa, {}, {}, "cheap", nil, nil,
          { reached = xr, cost = ns.RouteNetCost(xg, xp, xa, "cheap") })
        assert(xq and xq[1].spell == 998757, "quest alternative: sub known in another profession is free")
        lib.GetRecipeSources = oSrc
        ns.Recipes[998751], ns.Recipes[998754], ns.Recipes[998757], ns.Recipes[998759] = nil, nil, nil, nil
        ns.InvalidateProducers()
        -- Two known recipes make the intermediate 998762: the cheaper one is used, whatever pairs() order.
        ns.PriceSource = function(i) return ({ [998762] = 1000, [998763] = 10, [998764] = 300 })[i] end
        for _, ids in ipairs({ { 998765, 998766 }, { 998766, 998765 } }) do
          local cheapS, dearS = ids[1], ids[2]
          ns.Recipes[998761] = { 197, 20, 40, 1, 998767, 1, { 998762, 1 } }
          ns.Recipes[cheapS] = { 186, 1, 1, 1, 998762, 1, { 998763, 1 } }
          ns.Recipes[dearS] = { 186, 1, 1, 1, 998762, 1, { 998764, 1 } }
          local pk2 = { [998761] = true, [cheapS] = true, [dearS] = true }
          local _, _, pp = ns.ComputeNeeds(1, 2, { [998761] = true }, pk2, {}, nil, "cheap")
          assert(pp[1] and pp[1].subs[cheapS] and not pp[1].subs[dearS], "producers: cheapest known recipe, " .. cheapS)
        end
        ns.Recipes[998761], ns.Recipes[998765], ns.Recipes[998766] = nil, nil, nil
        -- Group stock: B and D spare 300 Linen; A (sorted first) needs 150, so C gets only 150.
        local oAll = ns.AllChars
        local gA = { needs = { [197] = { items = { [2589] = 150 } } } }
        local gC = { needs = {} }
        local gChars = { ["A-R"] = gA, ["B-R"] = { bags = { [2589] = 200 } }, ["C-R"] = gC,
          ["D-R"] = { bank = { [2589] = 100 } } }
        ns.AllChars = function() return gChars end
        local sA, sC = ns.GroupStock(gA)[2589], ns.GroupStock(gC)[2589]
        ns.AllChars = oAll
        assert(sA == 300 and sC == 150, "group stock: spare not promised twice, A " .. tostring(sA) .. " C " .. tostring(sC))
        -- Bind type unknown (uncached, no ItemMeta): not sold at the AH, not a goldmaker.
        local oGet = GetItemInfo
        GetItemInfo = function(id) if id == 998782 then return nil end return oGet(id) end
        ns.Recipes[998781] = { 202, 1, 10, 1, 998782, 1, { 998783, 1 } }
        ns.PriceSource = function(i) return ({ [998782] = 5000, [998783] = 10 })[i] end
        local ro = ns.ResaleOptions(998782)
        local ce = ns.CraftEconomics(998781, {}, {}, {})
        GetItemInfo = oGet
        ns.Recipes[998781] = nil
        assert(ro.ah == nil and ce == nil, "bop unknown: no AH resale, no goldmaker")
        assert(ns.ResaleOptions(998783).ah, "bop known false: AH resale kept")
        -- FarmAdvice: a merchant item answers before the (costly) farm spot lookup.
        local oSpot, spotCalls = ns.FarmAdvice.Spot, 0
        ns.FarmAdvice.Spot = function() spotCalls = spotCalls + 1 end
        local fa = ns.FarmAdvice.Evaluate(2320, 5, 100000)
        ns.FarmAdvice.Spot = oSpot
        assert(fa.action == "buy" and spotCalls == 0, "farm advice: vendor item skips Spot")
        ns.InvalidateProducers() -- test recipes removed above
        ns.PriceSource = oPS
        ns.ItemPrices, ns.RecipeLearnCost, ns.resaleCtx = oIP, oLC, oCtx
      end)() end

      -- UI audit: shared tooltip spy for panel rows (OnEnter re-run when a hovered row changes item).
      function __TooltipSpy() -- global: the outer function is at the 200-locals limit
        local tt, spy = MockWidget(), { items = {}, lines = {} }
        tt.IsOwned = function() return true end
        tt.SetItemByID = function(_, id) spy.items[#spy.items + 1] = id end
        tt.AddLine = function(_, s) spy.lines[#spy.lines + 1] = s end
        return tt, spy
      end

      do (function() -- Mail: surname-safe name match; hovered rows refresh their tooltip.
        local chars = ComradeCraftDB.chars
        chars["Mirandaa Jenkins-Realm"] = { class = "HUNTER", level = 25 }
        assert(ns.Mail.KeyForName("Mirandaa Smith") == nil, "mail name: stranger with same first name not matched")
        assert(ns.Mail.KeyForName("Mirandaa") == "Mirandaa Jenkins-Realm", "mail name: bare first name still matched")
        chars["Mirandaa Jenkins-Realm"], chars["Mirandaa-Realm"] = nil, { class = "HUNTER", level = 25 }
        assert(ns.Mail.KeyForName("Mirandaa Jenkins") == "Mirandaa-Realm", "mail name: pre-surname key still matched")
        chars["Mirandaa-Realm"] = nil
        local saved = { MailFrame, SendMailFrame, PostboxFrame, SendMailNameEditBox, GameTooltip,
          ns.Mail.CurrentRecipient, ns.Mail.ItemsFor, ns.Mail.NextRecipient }
        MailFrame, SendMailFrame, PostboxFrame, SendMailNameEditBox = nil, nil, nil, nil
        local tt, spy = __TooltipSpy()
        GameTooltip = tt
        local list = { { item = 2589, n = 2, inBags = 2, inBank = 0 } }
        ns.Mail.CurrentRecipient = function() return "Vez-Realm" end
        ns.Mail.ItemsFor = function() return list end
        ns.Mail.NextRecipient = function() return nil, 0 end
        f.onEvent(f, "MAIL_SHOW")
        spy.items = {}
        ns.Mail.UpdatePanel()
        assert(#spy.items == 0, "mail rows: unchanged row keeps its tooltip")
        list = { { item = 2592, n = 3, inBags = 3, inBank = 0 } }
        ns.Mail.UpdatePanel()
        assert(spy.items[1] == 2592, "mail rows: hovered row re-shows tooltip for its new item")
        f.onEvent(f, "MAIL_CLOSED")
        MailFrame, SendMailFrame, PostboxFrame, SendMailNameEditBox, GameTooltip,
          ns.Mail.CurrentRecipient, ns.Mail.ItemsFor, ns.Mail.NextRecipient = unpack(saved, 1, 8)
      end)() end

      do (function() -- Merchant: buy rows say so; no double purchase before needs refresh; rows refresh tooltip.
        local saved = { MerchantFrame, GameTooltip, C_Timer, BuyMerchantItem, GetMerchantItemMaxStack, GetMoney,
          ns.Merchant.PlanItems, ns.Merchant.RecipeItems }
        local timers, bought = {}, 0
        C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
        BuyMerchantItem = function(_, n) bought = bought + (n or 1) end
        GetMerchantItemMaxStack = function() return 20 end
        GetMoney = function() return 1000000 end
        MerchantFrame = MockWidget()
        local tt, spy = __TooltipSpy()
        tt.SetOwner = function(_, o) spy.owner = o end
        GameTooltip = tt
        local list = { { index = 1, item = 2320, need = 6, stackSize = 1, price = 10, cost = 60 } }
        ns.Merchant.PlanItems = function() return list, 60 end
        ns.Merchant.RecipeItems = function() return {} end
        f.onEvent(f, "MERCHANT_SHOW")
        list = { { index = 1, item = 2321, need = 4, stackSize = 1, price = 10, cost = 40 } }
        ns.Merchant.UpdatePanel()
        local buyLine = false
        for _, l in ipairs(spy.lines) do if tostring(l):find("buy", 1, true) then buyLine = true end end
        assert(spy.items[#spy.items] == 2321 and buyLine, "merchant rows: changed row re-shows tooltip with a buy line")
        local btn = ComradeCraftMerchantButton
        btn.scripts.OnClick(btn)
        btn.scripts.OnClick(btn)
        assert(bought == 4, "merchant: double click buys once before needs refresh, bought " .. bought)
        spy.owner.scripts.OnClick(spy.owner)
        assert(bought == 4, "merchant: row click ignored while a purchase is in flight")
        f.onEvent(f, "BAG_UPDATE_DELAYED")
        ns.Merchant.UpdatePanel() -- e.g. Window's item-info redraw: needs not recomputed yet
        btn.scripts.OnClick(btn)
        assert(bought == 4, "merchant: guard held until needs are recomputed")
        ns.UpdateNeeds(ns.CharData()) -- Core refresh after the bag update
        ns.Merchant.UpdatePanel()
        btn.scripts.OnClick(btn)
        assert(bought == 8, "merchant: buys again once needs were refreshed")
        for _, fn in ipairs(timers) do fn() end -- 1.5 s fallback releases without a bag update
        btn.scripts.OnClick(btn)
        assert(bought == 12, "merchant: timeout releases the guard")
        f.onEvent(f, "MERCHANT_CLOSED")
        MerchantFrame, GameTooltip, C_Timer, BuyMerchantItem, GetMerchantItemMaxStack, GetMoney,
          ns.Merchant.PlanItems, ns.Merchant.RecipeItems = unpack(saved, 1, 8)
      end)() end

      do (function() -- Bank: row click withdraws across stacks; slot events coalesced; rows refresh tooltip.
        local saved = { C_Container, GameTooltip, C_Timer, ns.Bank.Items, ns.Bank.DepositItems }
        local stacks, moved = { 20, 20, 5 }, 0
        C_Container = {
          GetContainerNumSlots = function(bag) return bag == -1 and 3 or 0 end,
          GetContainerItemInfo = function(bag, slot)
            if bag == -1 and stacks[slot] then return { itemID = 2592, stackCount = stacks[slot] } end
          end,
          UseContainerItem = function(_, slot) moved = moved + stacks[slot] stacks[slot] = nil end,
        }
        local tt, spy = __TooltipSpy()
        tt.SetOwner = function(_, o) spy.owner = o end
        GameTooltip = tt
        local calls = 0
        ns.Bank.Items = function() calls = calls + 1 return { { item = 2592, n = 45, reason = "plan" } } end
        ns.Bank.DepositItems = function() return {} end
        f.onEvent(f, "BANKFRAME_OPENED")
        assert(spy.owner, "bank test setup: row hovered")
        spy.items = {}
        ns.Bank.UpdatePanel()
        assert(#spy.items == 0, "bank rows: unchanged row keeps its tooltip")
        spy.owner.scripts.OnClick(spy.owner)
        assert(moved == 45, "bank: row click withdraws every stack needed, moved " .. moved)
        local timers = {}
        C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
        calls = 0
        for _ = 1, 5 do f.onEvent(f, "PLAYERBANKSLOTS_CHANGED") end
        assert(calls == 0, "bank: slot events coalesced, rebuilt " .. calls .. " times at once")
        for _, fn in ipairs(timers) do fn() end
        assert(calls >= 1 and calls <= 2, "bank: one coalesced rebuild, got " .. calls)
        C_Timer = saved[3]
        f.onEvent(f, "BANKFRAME_CLOSED")
        C_Container, GameTooltip, C_Timer, ns.Bank.Items, ns.Bank.DepositItems = unpack(saved, 1, 5)
      end)() end

      do (function() -- Trade: place every stack (6-slot cap); credit only a completed trade; rows refresh tooltip.
        local saved = { C_Container, GameTooltip, TradeFrame, GetTradePlayerItemInfo, GetTradePlayerItemLink,
          ClickTradeButton, ERR_TRADE_COMPLETE, ns.Mail.KeyForName, ns.Mail.ItemsFor, ns.Requests.OnItemSent }
        local bagItems = { { 2592, 20 }, { 2592, 20 }, { 2592, 5 }, { 2589, 1 }, { 2589, 1 }, { 2589, 1 }, { 2589, 1 } }
        local cursor, slots = nil, {}
        C_Container = {
          GetContainerNumSlots = function(bag) return bag == 0 and #bagItems or 0 end,
          GetContainerItemInfo = function(bag, slot)
            local b = bag == 0 and bagItems[slot]
            if b and b[2] > 0 then return { itemID = b[1], stackCount = b[2] } end
          end,
          PickupContainerItem = function(_, slot) cursor = { bagItems[slot][1], bagItems[slot][2] } bagItems[slot][2] = 0 end,
          SplitContainerItem = function(_, slot, n) cursor = { bagItems[slot][1], n } bagItems[slot][2] = bagItems[slot][2] - n end,
        }
        GetTradePlayerItemInfo = function(i) if slots[i] then return "Item", 134400, slots[i][2] end end
        GetTradePlayerItemLink = function(i) return slots[i] and ("item:" .. slots[i][1]) end
        ClickTradeButton = function(i) slots[i], cursor = cursor, nil end
        TradeFrame = MockWidget()
        local tt, spy = __TooltipSpy()
        tt.SetOwner = function(_, o) spy.owner = o end
        GameTooltip = tt
        local list = { { item = 2592, n = 45, inBags = 45, inBank = 0 } }
        ns.Mail.KeyForName = function() return "Vez-Realm" end
        ns.Mail.ItemsFor = function() return list end
        local credited = {}
        ns.Requests.OnItemSent = function(to, item, qty) credited[#credited + 1] = to .. ":" .. item .. "x" .. qty end
        ERR_TRADE_COMPLETE = "Trade complete."
        f.onEvent(f, "TRADE_SHOW")
        assert(spy.owner, "trade test setup: row hovered")
        spy.items = {}
        ns.Trade.UpdatePanel()
        assert(#spy.items == 0, "trade rows: unchanged row keeps its tooltip")
        spy.owner.scripts.OnClick(spy.owner)
        local placed = 0
        for i = 1, 6 do if slots[i] then placed = placed + slots[i][2] end end
        assert(placed == 45, "trade: row click places every stack needed, placed " .. placed)
        list = { { item = 2589, n = 4, inBags = 4, inBank = 0 } }
        ComradeCraftTradeButton.scripts.OnClick(ComradeCraftTradeButton)
        local used = 0
        for i = 1, 7 do if slots[i] then used = used + 1 end end
        assert(used == 6 and not slots[7], "trade: Place stops at the 6 trade slots, used " .. used)
        f.onEvent(f, "TRADE_PLAYER_ITEM_CHANGED")
        f.onEvent(f, "TRADE_ACCEPT_UPDATE", 1, 1)
        f.onEvent(f, "TRADE_CLOSED")
        assert(#credited == 0, "trade: not credited before the trade-complete message")
        f.onEvent(f, "UI_INFO_MESSAGE", 0, "Trade complete.")
        assert(#credited == 2, "trade: credited on trade complete, got " .. #credited)
        credited = {}
        f.onEvent(f, "TRADE_SHOW")
        f.onEvent(f, "TRADE_PLAYER_ITEM_CHANGED")
        f.onEvent(f, "TRADE_ACCEPT_UPDATE", 1, 1)
        f.onEvent(f, "TRADE_CLOSED")
        f.onEvent(f, "TRADE_SHOW") -- the trade failed: no complete message came
        f.onEvent(f, "UI_INFO_MESSAGE", 0, "Trade complete.")
        assert(#credited == 0, "trade: failed double-accept not credited")
        f.onEvent(f, "TRADE_PLAYER_ITEM_CHANGED")
        f.onEvent(f, "TRADE_ACCEPT_UPDATE", 1, 1)
        f.onEvent(f, "UI_INFO_MESSAGE", 0, "Trade complete.")
        f.onEvent(f, "TRADE_CLOSED")
        f.onEvent(f, "TRADE_CLOSED")
        assert(#credited == 2, "trade: message before close credits once, got " .. #credited)
        credited, ERR_TRADE_COMPLETE = {}, nil
        f.onEvent(f, "TRADE_SHOW")
        f.onEvent(f, "TRADE_PLAYER_ITEM_CHANGED")
        f.onEvent(f, "TRADE_ACCEPT_UPDATE", 1, 1)
        f.onEvent(f, "TRADE_CLOSED")
        assert(#credited == 2, "trade: no trade-complete constant falls back to crediting on close")
        C_Container, GameTooltip, TradeFrame, GetTradePlayerItemInfo, GetTradePlayerItemLink,
          ClickTradeButton, ERR_TRADE_COMPLETE, ns.Mail.KeyForName, ns.Mail.ItemsFor, ns.Requests.OnItemSent = unpack(saved, 1, 10)
      end)() end

      do (function() -- Trainer: hovered rows refresh their tooltip when the list shifts.
        local saved = { ClassTrainerFrame, GameTooltip, ns.Trainer.Highlights }
        ClassTrainerFrame = MockWidget()
        local tt, spy = __TooltipSpy()
        GameTooltip = tt
        local function Row(spell, item) return { index = 1, spell = spell, item = item, name = "R", cost = 0, prio = 1, reason = "x" } end
        local list = { Row(2963, 2996) }
        ns.Trainer.Highlights = function() return list end
        f.onEvent(f, "TRAINER_SHOW")
        spy.items = {}
        ns.Trainer.UpdatePanel()
        assert(#spy.items == 0, "trainer rows: unchanged row keeps its tooltip")
        list = { Row(2964, 2997) }
        ns.Trainer.UpdatePanel()
        assert(spy.items[1] == 2997, "trainer rows: hovered row re-shows tooltip for its new recipe")
        f.onEvent(f, "TRAINER_CLOSED")
        ClassTrainerFrame, GameTooltip, ns.Trainer.Highlights = unpack(saved, 1, 3)
      end)() end

      do (function() -- Tracker: DescribeNeed once per refresh in Plan mode, never in Orders mode.
        local origD, origO, origLine, origMode = ns.DescribeNeed, ns.OrdersQueue, ns.openLine, ComradeCraftDB.settings.trackerMode
        local calls = 0
        ns.DescribeNeed = function(...) calls = calls + 1 return origD(...) end
        ns.openLine = 197
        ComradeCraftTracker:Show()
        ns.RefreshTracker()
        assert(calls == 1, "tracker: DescribeNeed once per refresh, ran " .. calls)
        ns.OrdersQueue = function() return { { spell = 2963, item = 2996, label = "Bolt", n = 1, ready = 0 } } end
        ComradeCraftDB.settings.trackerMode, calls = "orders", 0
        ns.RefreshTracker()
        assert(calls == 0, "tracker: no DescribeNeed in Orders mode, ran " .. calls)
        ComradeCraftTracker:Hide()
        ns.DescribeNeed, ns.OrdersQueue, ns.openLine, ComradeCraftDB.settings.trackerMode = origD, origO, origLine, origMode
      end)() end

      do (function() -- ZoneRadar: Questie ZoneDB imported once per scan; DB errors stay inside the timer.
        local alerts = ComradeCraftDB.settings.alerts
        local saved = { LibQuestieDB, QuestieLoader, C_Map, ns.GroupPlan, alerts and alerts.zone }
        local imports = 0
        QuestieLoader = { ImportModule = function()
          imports = imports + 1
          return { GetUiMapIdByAreaId = function(_, a) return a end }
        end }
        LibQuestieDB = { Npc = { spawns = function() return { [1] = { { 10, 10 } } } end },
          Item = { npcDrops = function() return { 1, 2, 3, 4, 5 } end } }
        ns.GroupPlan = function() return { { item = 99901, toGet = 3, by = {} } } end
        ns.ZoneRadar.Scan(1999)
        assert(imports <= 1, "zoneradar: ZoneDB imported once per scan, got " .. imports)
        LibQuestieDB.Item.npcDrops = function() error("questie boom") end
        C_Map = { GetBestMapForUnit = function() return 1999 end }
        ns.Alerts.Set("zone", true)
        local ok, err = pcall(f.onEvent, f, "ZONE_CHANGED_NEW_AREA")
        assert(ok, "zoneradar: Questie error stays inside the zone timer: " .. tostring(err))
        LibQuestieDB, QuestieLoader, C_Map, ns.GroupPlan = unpack(saved, 1, 4)
        ns.Alerts.Set("zone", saved[5])
      end)() end

      do (function() -- AH panel: audit list reused by local redraws; seen prices counted once per visit, pruned.
        local saved = { AuctionHouseFrame, C_AuctionHouse, ns.Audit.Run, ns.Audit.PatternsForCrafter,
          ComradeCraftDB.ahSeen, ComradeCraftDB.ahPrices }
        local runs, now = 0, time()
        AuctionHouseFrame = MockWidget()
        ns.Audit.Run = function()
          runs = runs + 1
          return { { targetKey = "Test-Realm", patterns = { { recipeItem = 7361, crafter = "Test-Realm" } } } }
        end
        ns.Audit.PatternsForCrafter = function() return {} end
        C_AuctionHouse = { GetBrowseResults = function() return { { itemKey = { itemID = 113 }, minPrice = 5 } } end }
        ComradeCraftDB.ahSeen = { [111] = { avg = 5, n = 2 }, [112] = { avg = 5, n = 2, t = now - 40 * 86400 },
          [113] = { avg = 5, n = 2, t = now } }
        f.onEvent(f, "AUCTION_HOUSE_SHOW")
        assert(runs == 1, "ah panel: one audit pass per redraw, got " .. runs)
        local seen = ComradeCraftDB.ahSeen
        assert(seen[111] == nil and seen[112] == nil and seen[113], "ah seen: undated and 30-day-old entries pruned")
        f.onEvent(f, "BAG_UPDATE_DELAYED")
        for _ = 1, 3 do f.onEvent(f, "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED") end
        assert(runs == 1, "ah panel: bag/browse redraws reuse the audit list, got " .. runs)
        assert(seen[113].n == 3, "ah seen: same listing counted once per visit, n=" .. seen[113].n)
        ns.AuctionPanel.UpdatePanel() -- Core refresh: recompute
        assert(runs == 2, "ah panel: refresh recomputes the audit list")
        f.onEvent(f, "AUCTION_HOUSE_CLOSED")
        AuctionHouseFrame, C_AuctionHouse, ns.Audit.Run, ns.Audit.PatternsForCrafter,
          ComradeCraftDB.ahSeen, ComradeCraftDB.ahPrices = unpack(saved, 1, 6)
      end)() end

      -- Sync audit fixes: peer caps, Forever quorum, D integrity, queue, debounces, handlers.
      do (function()
        local S, FDB, db, fr = ns.Sync, ns.ForeverDB, ComradeCraftDB, __frame
        local fails = {}
        local function T(name, fn)
          local ok, err = pcall(fn)
          if not ok then fails[#fails + 1] = name .. ": " .. tostring(err) end
        end
        local oT, oTimer, oInst, oAmb = S.transport, C_Timer, IsInInstance, Ambiguate
        local sent = {}
        S.transport = function(text, dist, target) sent[#sent + 1] = { msg = S.Decode(text), dist = dist, target = target } end
        local function Now() C_Timer = { After = function(_, fn) fn() end } end
        Now()
        IsInInstance = function() return false end
        Ambiguate = function(n) return n end
        local function Msg(m, d, who) m.v = S.PROTO S.OnMessage(S.Encode(m), d, who) end
        local now = time()

        T("peer stubs capped and expire", function()
          local saved = db.peers
          db.peers = { inc = { included = true, name = "Inc-Realm", seen = 1, chars = {} },
            old = { included = false, name = "Old-Realm", seen = now - 31 * 86400, chars = {} } }
          for i = 1, 60 do Msg({ t = "P", id = "stub" .. i, u = 0 }, "GUILD", "Stub" .. i .. "-Realm") end
          local n = 0
          for _, p in pairs(db.peers) do if not p.included then n = n + 1 end end
          local ok = n <= 50 and db.peers.inc and not db.peers.old
          db.peers = saved
          assert(ok, "stubs <= 50, stale dropped, included kept (n=" .. n .. ")")
        end)

        T("hello from a stranger keeps no character data", function()
          local hc = { ["Strange-Realm"] = { u = 100, cl = "MAGE", lv = 10, p = {} } }
          Msg({ t = "H", id = "strH", c = hc }, "WHISPER", "Strange")
          local p = db.peers.strH
          assert(p and p.asked and not next(p.chars or {}), "stranger HELLO: stub only")
          sent = {}
          S.Include("strH")
          Msg({ t = "H", id = "strH", r = true, c = hc }, "WHISPER", "Strange")
          local req
          for _, m in ipairs(sent) do if m.msg.t == "R" then req = m end end
          assert(req and req.msg.k[1] == "Strange-Realm", "include, then their HELLO: data requested")
          Msg({ t = "D", id = "strH", key = "Strange-Realm", rec = { class = "MAGE", level = 10, updated = 100 } }, "WHISPER", "Strange")
          assert(db.remote["Strange-Realm"] and db.remote["Strange-Realm"].peer == "strH", "add flow: record stored")
        end)
        S.ForgetPeer("strH")

        T("forever: one sender cannot set recipes or bounds alone", function()
          local sB, sC, g0 = db.recipeBounds, db.customRecipes, ns.Recipes[2963][3]
          db.recipeBounds, db.customRecipes = {}, {}
          local bld = ns.DataBuild()
          local function FM(id) return { t = "F", id = id, cr = { [999701] = { 197, 30, 50, 1, 0, 1, { 2589, 1 } } },
            b = { [2963] = { 0, 77, bld } } } end
          local ok, err = pcall(function()
            Msg(FM("fq1"), "GUILD", "Liar-Realm")
            Msg(FM("fq2"), "GUILD", "Liar-Realm")
            assert(not ns.Recipes[999701] and not db.customRecipes[999701], "one sender, two ids: no recipe")
            assert(not (db.recipeBounds[2963] and db.recipeBounds[2963].g == 77), "one sender: no bound")
            Msg(FM("fq3"), "GUILD", "Honest-Realm")
            assert(ns.Recipes[999701] and db.customRecipes[999701] and db.customRecipes[999701].peer, "two senders: recipe")
            assert(db.recipeBounds[2963] and db.recipeBounds[2963].g == 77 and ns.Recipes[2963][3] == 77, "two senders: bound")
            local pay = FDB.Payload()
            assert(not (pay and pay.cr and pay.cr[999701]), "agreed peer recipe not re-shared")
            S.ForgetPeer("fq3")
            assert(not db.foreverPeers.fq3, "forget drops the forever store")
            assert(not ns.Recipes[999701] and not db.customRecipes[999701], "quorum lost: recipe removed")
          end)
          S.ForgetPeer("fq1") S.ForgetPeer("fq2") S.ForgetPeer("fq3")
          ns.Recipes[999701], ns.Recipes[2963][3] = nil, g0
          db.recipeBounds, db.customRecipes = sB, sC
          assert(ok, err)
        end)

        T("forever stores capped and expire", function()
          local saved = db.foreverPeers
          db.foreverPeers = { stale = { seen = now - 61 * 86400, from = "Z", bounds = {}, drops = {}, vendors = {}, de = {} } }
          for i = 1, 210 do FDB.OnRemote("fs" .. i, { t = "F", d = { [88883] = { 1, 20 } } }, "Fs" .. i .. "-Realm") end
          local n = 0
          for _ in pairs(db.foreverPeers) do n = n + 1 end
          local ok = n <= 200 and not db.foreverPeers.stale
          db.foreverPeers = saved
          assert(ok, "forever stores <= 200, stale dropped (n=" .. n .. ")")
        end)

        T("drop rate: one sender's many ids count once", function()
          local sP, sD = db.foreverPeers, db.foreverDrops
          db.foreverPeers, db.foreverDrops = {}, { [88884] = { d = 1, k = 51 } }
          for i = 1, 5 do Msg({ t = "F", id = "dr" .. i, d = { [88884] = { 500, 500 } } }, "GUILD", "Spam-Realm") end
          local pct = FDB.DropRate(88884)
          db.foreverPeers, db.foreverDrops = { rare = { from = "R", drops = { [88886] = { d = 6, k = 5001 } } } }, {}
          local rare = FDB.DropRate(88886)
          assert(rare and rare > 0 and rare < 1, "rare drop not scaled away: " .. tostring(rare))
          db.foreverPeers, db.foreverDrops = sP, sD
          for i = 1, 5 do db.peers["dr" .. i] = nil end
          assert(pct and pct < 70, "drop rate bounded: " .. tostring(pct))
        end)

        T("data: owner, announced keys, future dates, key cap", function()
          db.peers.dA = { included = true, name = "Da-Realm", names = { ["Da-Realm"] = true }, chars = { ["KeyA-Realm"] = { u = 100 } } }
          db.peers.dB = { included = true, name = "Db-Realm", names = { ["Db-Realm"] = true }, chars = {} }
          db.remote["KeyB-Realm"] = { peer = "dB", class = "WARRIOR", updated = 100 }
          local function R(u) return { class = "MAGE", level = 10, updated = u } end
          Msg({ t = "D", id = "dA", key = "KeyX-Realm", rec = R(100) }, "WHISPER", "Da-Realm")
          assert(not db.remote["KeyX-Realm"], "direct D for an unannounced key rejected")
          db.peers.dA.chars["KeyB-Realm"] = { u = 200 }
          Msg({ t = "D", id = "dA", key = "KeyB-Realm", rec = R(200) }, "WHISPER", "Da-Realm")
          assert(db.remote["KeyB-Realm"].peer == "dB", "direct D cannot take another owner's key")
          Msg({ t = "D", id = "dA", orig = "dB", key = "KeyB-Realm", rec = R(now + 3 * 86400) }, "WHISPER", "Da-Realm")
          assert(db.remote["KeyB-Realm"].updated == 100, "relayed D with a future date rejected")
          Msg({ t = "D", id = "dA", orig = "dB", key = "KeyB-Realm", rec = R(150) }, "WHISPER", "Da-Realm")
          assert(db.remote["KeyB-Realm"].updated == 150 and db.remote["KeyB-Realm"].peer == "dB", "relay still works")
          Msg({ t = "D", id = "dA", key = "KeyA-Realm", rec = R(100) }, "WHISPER", "Da-Realm")
          assert(db.remote["KeyA-Realm"], "direct D for an announced key stored")
          assert(S.CleanSummary({ u = now + 3 * 86400 }).u == 0, "future summary date zeroed")
          for i = 1, 60 do Msg({ t = "D", id = "dA", orig = "dB", key = "Relay" .. i .. "-Realm", rec = R(100) }, "WHISPER", "Da-Realm") end
          local n = 0
          for _, r in pairs(db.remote) do if r.peer == "dB" then n = n + 1 end end
          assert(n <= 50, "keys per owner capped: " .. n)
        end)
        S.ForgetPeer("dA") S.ForgetPeer("dB")

        T("instance queue keeps the latest message per type and target", function()
          IsInInstance = function() return true end
          local q0 = S.QueueSize()
          S.Send({ t = "S", v = S.PROTO, key = "K1", s = { u = 1 } }, "WHISPER", "Qa")
          S.Send({ t = "S", v = S.PROTO, key = "K1", s = { u = 2 } }, "WHISPER", "Qa")
          S.Send({ t = "H", v = S.PROTO, c = {} }, "WHISPER", "Qa")
          S.Send({ t = "H", v = S.PROTO, c = {} }, "WHISPER", "Qa")
          S.Send({ t = "D", v = S.PROTO, key = "K1" }, "WHISPER", "Qa")
          S.Send({ t = "D", v = S.PROTO, key = "K2" }, "WHISPER", "Qa")
          local n = S.QueueSize() - q0
          IsInInstance = function() return false end
          sent = {}
          S.Flush()
          local lastS
          for _, m in ipairs(sent) do if m.msg.t == "S" then lastS = m.msg.s.u end end
          assert(n == 4 and lastS == 2, "queue deduped: " .. n .. " queued, S u=" .. tostring(lastS))
        end)
        IsInInstance = function() return false end

        T("malformed reserved does not throw", function()
          local r = S.CleanRecord({ class = "MAGE", owned = { [999999] = 1 }, reserved = 5 })
          assert(r and not r.bags[999999], "reserved number ignored")
        end)

        T("quick add colors party members", function()
          local o = { GetNumGroupMembers, UnitExists, UnitIsUnit, UnitClass, UnitName }
          GetNumGroupMembers, UnitExists, UnitIsUnit = function() return 1 end, function() return true end, function() return false end
          UnitClass = function() return "Priest", "PRIEST" end
          UnitName = function(u) return u == "party1" and "Pally" or "Test" end
          local cls
          local ok, err = pcall(function()
            for _, q in ipairs(S.QuickAddCandidates()) do if q.name == "Pally" then cls = q.class end end
          end)
          GetNumGroupMembers, UnitExists, UnitIsUnit, UnitClass, UnitName = o[1], o[2], o[3], o[4], o[5]
          assert(ok and cls == "PRIEST", "party member class: " .. tostring(cls) .. " " .. tostring(err))
        end)

        T("one failing handler does not skip the next", function()
          local ran = false
          ns.On("CC_TEST_EVENT", function() error("first fails") end)
          ns.On("CC_TEST_EVENT", function() ran = true end)
          local n0 = #__errors
          pcall(fr.onEvent, fr, "CC_TEST_EVENT")
          local n1 = #__errors
          for i = n1, n0 + 1, -1 do table.remove(__errors, i) end
          assert(ran and n1 == n0 + 1, "second handler ran, error reported once")
        end)

        T("merge keeps the survivor's sharing flags", function()
          db.chars["Bobx-Realm"] = { class = "MAGE", updated = 200 }
          db.chars["Bobx-Re'alm"] = { class = "MAGE", updated = 100, shared = true, listed = true, bankAlt = true }
          fr.onEvent(fr, "FRIENDLIST_UPDATE")
          local c = db.chars["Bobx-Realm"]
          local ok = c and not c.shared and not c.listed and not c.bankAlt and not db.chars["Bobx-Re'alm"]
          db.chars["Bobx-Realm"], db.chars["Bobx-Re'alm"] = nil, nil
          assert(ok, "unshared survivor stays unshared")
        end)

        T("legacy key rename needs the same class", function()
          local o = { IsInGuild, GetNumGuildMembers, GetGuildRosterInfo }
          IsInGuild, GetNumGuildMembers = function() return true end, function() return 1 end
          GetGuildRosterInfo = function() return "Daxo Smith-Realm", nil, nil, nil, nil, nil, nil, nil, true, nil, "WARRIOR" end
          db.chars["Daxo-Realm"] = { class = "PRIEST", updated = 1 }
          fr.onEvent(fr, "GUILD_ROSTER_UPDATE")
          local ok = db.chars["Daxo-Realm"] and not db.chars["Daxo Smith-Realm"]
          db.chars["Daxo-Realm"], db.chars["Daxo Smith-Realm"] = nil, nil
          if db.renamed then db.renamed["Daxo-Realm"] = nil end
          IsInGuild, GetNumGuildMembers, GetGuildRosterInfo = o[1], o[2], o[3]
          assert(ok, "Priest not renamed to a Warrior guildmate")
        end)

        T("sync coalesces window refreshes", function()
          local q = {}
          C_Timer = { After = function(_, fn) q[#q + 1] = fn end }
          local oR, calls = ns.RefreshWindow, 0
          ns.RefreshWindow = function() calls = calls + 1 end
          S.FlushRefresh() -- earlier sections dropped their timers: start from a clean state
          calls = 0
          for i = 1, 3 do Msg({ t = "P", id = "rf1", u = i }, "GUILD", "Rf-Realm") end
          local before = calls
          for _, fn in ipairs(q) do fn() end
          ns.RefreshWindow = oR
          Now()
          db.peers.rf1 = nil
          assert(before == 0 and calls == 1, "refresh: " .. before .. " immediate, " .. calls .. " total")
        end)
        Now()

        T("guild roster updates are debounced", function()
          local q, scans = {}, 0
          C_Timer = { After = function(_, fn) q[#q + 1] = fn end }
          local o = { IsInGuild, GetNumGuildMembers, GetGuildRosterInfo }
          IsInGuild, GetGuildRosterInfo = function() return true end, function() end
          GetNumGuildMembers = function() scans = scans + 1 return 0 end
          for _ = 1, 5 do fr.onEvent(fr, "GUILD_ROSTER_UPDATE") end
          local before, nq = scans, #q
          for _, fn in ipairs(q) do fn() end
          IsInGuild, GetNumGuildMembers, GetGuildRosterInfo = o[1], o[2], o[3]
          Now()
          assert(before == 0 and nq == 1 and scans >= 1, "roster: " .. before .. " immediate scans, " .. nq .. " timers")
        end)
        Now()

        T("directory whisper only from guild members", function()
          local o = { IsInGuild, GetNumGuildMembers, GetGuildRosterInfo }
          IsInGuild, GetNumGuildMembers = function() return true end, function() return 1 end
          GetGuildRosterInfo = function() return "Member-Realm", nil, nil, nil, nil, nil, nil, nil, true, nil, "MAGE" end
          db.directory = db.directory or {}
          ns.Directory.NotePing()
          Msg({ t = "G", id = "dirX", c = { ["Outsider-Realm"] = { cl = "MAGE", p = {} } } }, "WHISPER", "Outsider-Realm")
          Msg({ t = "G", id = "dirM", c = { ["Member-Realm"] = { cl = "MAGE", p = {} } } }, "WHISPER", "Member-Realm")
          local ok1, ok2 = not db.directory["Outsider-Realm"], db.directory["Member-Realm"] ~= nil
          db.directory["Outsider-Realm"], db.directory["Member-Realm"], db.peers.dirX, db.peers.dirM = nil, nil, nil, nil
          IsInGuild, GetNumGuildMembers, GetGuildRosterInfo = o[1], o[2], o[3]
          assert(ok1 and ok2, "outsider rejected: " .. tostring(ok1) .. ", member accepted: " .. tostring(ok2))
        end)

        T("share now says when nothing was sent", function()
          db.peers.sn1 = { included = true, name = "Sn-Realm", chars = {} }
          db.foreverDrops = db.foreverDrops or {}
          db.foreverDrops[88885] = { d = 1, k = 1 }
          FDB.ShareNow()
          local n2 = FDB.ShareNow()
          local last = __log[#__log]
          db.peers.sn1, db.foreverDrops[88885] = nil, nil
          assert(n2 == 0 and last:find("Nothing", 1, true), "second share: " .. tostring(n2) .. " " .. tostring(last))
        end)

        T("exclude tells the peer to drop our characters", function()
          db.peers.ex1 = { included = true, name = "Ex-Realm", chars = { ["ExC-Realm"] = { u = 1 } } }
          sent = {}
          S.Exclude("ex1")
          local h = sent[1]
          local ok = h and h.target == "Ex-Realm" and h.msg.t == "H" and h.msg.r and not next(h.msg.c)
          local dropped = not next(db.peers.ex1.chars or {})
          db.peers.ex2 = { included = false, name = "Stub-Realm", chars = {} }
          sent = {}
          S.Exclude("ex2")
          ok = ok and #sent == 0
          db.peers.ex2 = nil
          db.peers.ex1 = nil
          assert(ok and dropped, "empty HELLO sent, summaries dropped")
        end)

        T("disenchant cancelled: no sample", function()
          local oScan, oN, oL, oI = ns.ScanBagContents, GetNumLootItems, GetLootSlotLink, GetLootSlotInfo
          local oDE, bag, q = db.disenchants, {}, {}
          ns.ScanBagContents = function() return bag end
          GetNumLootItems, GetLootSlotLink = function() return 1 end, function() return "|Hitem:10940:0|h" end
          GetLootSlotInfo = function() return nil, nil, 1 end
          db.disenchants = { raw = {} }
          C_Timer = { After = function(_, fn) q[#q + 1] = fn end }
          local function Run() local t = q q = {} for _, fn in ipairs(t) do fn() end end
          local function Ev(e, g) fr.onEvent(fr, e, "player", g, 13262) end
          local function Cast(evs)
            bag = { [90003] = 1, [159] = 5 }
            for _, e in ipairs(evs) do Ev(e[1], e[2]) end
            Run()
            bag = { [159] = 4 }
            fr.onEvent(fr, "LOOT_OPENED") fr.onEvent(fr, "LOOT_CLOSED")
            Run()
            return #db.disenchants.raw
          end
          local ok, err = pcall(function()
            assert(Cast({ { "UNIT_SPELLCAST_START", "c1" }, { "UNIT_SPELLCAST_INTERRUPTED", "c1" } }) == 0, "interrupted")
            assert(Cast({ { "UNIT_SPELLCAST_START", "c2" }, { "UNIT_SPELLCAST_FAILED", "c2" } }) == 0, "failed")
            assert(Cast({ { "UNIT_SPELLCAST_START", "c3" }, { "UNIT_SPELLCAST_STOP", "c3" } }) == 0, "stopped, no success")
            assert(Cast({ { "UNIT_SPELLCAST_START", "c4" }, { "UNIT_SPELLCAST_FAILED", "c9" },
              { "UNIT_SPELLCAST_STOP", "c4" }, { "UNIT_SPELLCAST_SUCCEEDED", "c4" } }) == 1, "stop then success")
            assert(Cast({ { "UNIT_SPELLCAST_START", "c5" }, { "UNIT_SPELLCAST_SUCCEEDED", "c5" },
              { "UNIT_SPELLCAST_STOP", "c5" } }) == 2, "success then stop")
          end)
          ns.ScanBagContents, GetNumLootItems, GetLootSlotLink, GetLootSlotInfo = oScan, oN, oL, oI
          db.disenchants = oDE
          Now()
          assert(ok, err)
        end)
        Now()

        T("AllChars memo: one build per frame, writes visible", function()
          local oGT = GetTime
          GetTime = function() return 4242 end
          local ok, err = pcall(function()
            assert(ns.AllChars() == ns.AllChars(), "same frame: same table")
            db.peers.mm1 = { included = true, name = "Mm-Realm", names = { ["Mm-Realm"] = true }, chars = { ["Memo-Realm"] = { u = 5 } } }
            Msg({ t = "D", id = "mm1", key = "Memo-Realm", rec = { class = "MAGE", level = 5, updated = 5 } }, "WHISPER", "Mm-Realm")
            assert(ns.AllChars()["Memo-Realm"], "new key visible in the same frame")
            S.ForgetPeer("mm1")
            assert(not ns.AllChars()["Memo-Realm"], "forget visible in the same frame")
          end)
          GetTime = oGT
          db.peers.mm1, db.remote["Memo-Realm"] = nil, nil
          assert(ok, err)
        end)

        S.transport, C_Timer, IsInInstance, Ambiguate = oT, oTimer, oInst, oAmb
        assert(#fails == 0, "sync audit fixes: " .. table.concat(fails, " // "))
      end)() end

      -- Follow-ups: legacy peer rows kept, future dates reset, owned keys not re-requested,
      -- partial known set, unknown bind not offered to the group.
      do (function() -- own function: the outer one is at the 200-locals limit
        local db, FDB, S = ComradeCraftDB, ns.ForeverDB, ns.Sync
        -- Saves from before the quorum rule stay valid.
        local sC, sB, sV = db.customRecipes, db.recipeBounds, db.consensusV
        db.customRecipes = { [999790] = { 197, 1, 2, 1, 0, 1, { 2589, 1 }, peer = true } }
        db.recipeBounds = { [2963] = { y = 1, g = 99, peer = true } }
        db.consensusV = nil
        FDB.MarkLegacy()
        FDB.ApplyConsensus()
        assert(db.customRecipes[999790] and db.recipeBounds[2963] and db.recipeBounds[2963].g == 99,
          "forever: single-source rows saved before the quorum rule are kept")
        db.consensusV = 1
        db.customRecipes = { [999791] = { 197, 1, 2, 1, 0, 1, { 2589, 1 }, peer = true } }
        FDB.ApplyConsensus()
        assert(not db.customRecipes[999791], "forever: new single-source rows still need the quorum")
        db.customRecipes, db.recipeBounds, db.consensusV = sC, sB, sV
        if ns.Recipes[999790] then ns.Recipes[999790] = nil end
        if ns.Recipes[999791] then ns.Recipes[999791] = nil end
        if ns.InvalidateProducers then ns.InvalidateProducers() end

        -- A far-future date saved by an older version is reset so the owner can update it.
        db.remote["Future-Realm"] = { peer = "pfut", updated = time() + 10 * 86400 }
        db.remote["Normal-Realm"] = { peer = "pfut", updated = 100 }
        S.ResetFutureDates()
        assert(db.remote["Future-Realm"].updated == 0 and db.remote["Normal-Realm"].updated == 100,
          "sync: far-future dates reset at login, others kept")
        db.remote["Future-Realm"], db.remote["Normal-Realm"] = nil, nil

        -- A character owned by another account is not re-requested on every HELLO.
        local oT, oTimer, oAmb = S.transport, C_Timer, Ambiguate
        local sent = {}
        S.transport = function(text, dist, target) sent[#sent + 1] = S.Decode(text) end
        C_Timer = { After = function(_, fn) fn() end }
        Ambiguate = function(n) return n end
        local savedPeers = db.peers
        db.peers = { pown = { included = true, name = "Owner-Realm", seen = time(), chars = {}, names = { ["Owner-Realm"] = true } } }
        db.remote["Taken-Realm"] = { peer = "pother", updated = 100 }
        local m = { t = "H", v = S.PROTO, id = "pown", r = true,
          c = { ["Taken-Realm"] = { u = 500, cl = "MAGE", lv = 10, p = {} }, ["Own-Realm"] = { u = 500, cl = "MAGE", lv = 10, p = {} } } }
        S.OnMessage(S.Encode(m), "WHISPER", "Owner-Realm")
        local asked = {}
        for _, x in ipairs(sent) do
          if x and x.t == "R" then for _, k in ipairs(x.k or {}) do asked[k] = true end end
        end
        assert(asked["Own-Realm"] and not asked["Taken-Realm"], "sync: another owner's character is not requested")
        db.peers, db.remote["Taken-Realm"], db.remote["Own-Realm"] = savedPeers, nil, nil
        S.transport, C_Timer, Ambiguate = oT, oTimer, oAmb

        -- Learning one recipe in a never-opened profession does not make it "scanned".
        local me = ns.CharData()
        local sKnown, sPart = me.known, me.knownPartial
        me.known, me.knownPartial = {}, nil
        __frame.onEvent(__frame, "NEW_RECIPE_LEARNED", 2963)
        local line = ns.Recipes[2963][1]
        assert(me.known[line] and me.known[line][2963] and me.knownPartial and me.knownPartial[line],
          "scan: a recipe learned in a never-opened profession marks it partial")
        me.known, me.knownPartial = sKnown, sPart

        -- Unknown bind (not cached, not in ItemMeta): not offered as group stock until it loads.
        local oGet = GetItemInfo
        GetItemInfo = function(id) if id == 999795 then return nil end return oGet(id) end
        local oCI = C_Item
        C_Item = nil
        ns.bindUnknown = nil
        db.chars["Giver-Realm"] = { class = "MAGE", bags = { [999795] = 5 } }
        if ns.InvalidateAllChars then ns.InvalidateAllChars() end
        local total = ns.GroupSupply(999795)
        db.chars["Giver-Realm"] = nil
        if ns.InvalidateAllChars then ns.InvalidateAllChars() end
        assert(total == 0 and ns.bindUnknown and ns.bindUnknown[999795], "group: unknown bind not offered, replan queued")
        GetItemInfo, C_Item = oGet, oCI
        ns.bindUnknown = nil
      end)() end

      -- Pattern not listed at the AH: a complete search marks it, the route drops it for a day,
      -- seeing it again clears the mark; the step names the recipe used instead.
      do (function() -- own function: the outer one is at the 200-locals limit
        local rb = ns.ForeverDB.RecipeSpellForItem(12697)
        local oPS, oN, oI, oRR = ns.PriceSource, GetNumAuctionItems, GetAuctionItemInfo, ns.RequestRefresh
        local function Stub() ns.PriceSource = function(item) return item == 12697 and 30000 or nil end end
        Stub()
        local refreshes = 0
        ns.RequestRefresh = function() refreshes = refreshes + 1 end
        assert(ns.AuctionRecipes(164, 300, {})[rb] and ns.ahRecipeItems[12697] == rb, "ah missing: pattern watched")
        local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
        local nm = get and get(12697)
        assert(type(nm) == "string", "ah missing: a name to search")
        local list, total = {}, nil
        GetNumAuctionItems = function() return #list, total or #list end
        GetAuctionItemInfo = function(_, i)
          return nil, nil, 1, nil, nil, nil, nil, nil, nil, 500, nil, nil, nil, nil, nil, nil, list[i]
        end
        local function Search(text)
          ns.SetAHQueryForTest(text)
          __frame.onEvent(__frame, "AUCTION_ITEM_LIST_UPDATE")
          Stub() -- the scan re-detects the price source
        end
        ComradeCraftDB.ahMissing = nil
        total = 60
        Search(nm)
        assert(not ns.AHRecipeMissing(12697), "ah missing: a partial page proves nothing")
        total = nil
        Search("zzz no such pattern")
        assert(not ns.AHRecipeMissing(12697), "ah missing: another search leaves it")
        Search(nm)
        assert(ns.AHRecipeMissing(12697) and not ns.AuctionRecipePrice(rb) and not ns.AuctionRecipes(164, 300, {})[rb]
          and refreshes == 1, "ah missing: searched and not listed, out of the route and replanned")
        list = { 12697 }
        Search(nm)
        assert(not ns.AHRecipeMissing(12697) and ns.AuctionRecipePrice(rb) == 30000 and refreshes == 2,
          "ah missing: listed again, back in the route")
        ComradeCraftDB.ahMissing = { [12697] = time() - 86400 }
        assert(not ns.AHRecipeMissing(12697), "ah missing: forgotten after a day")
        ns.SetAHQueryForTest(nil)
        ComradeCraftDB.ahMissing = nil
        if ComradeCraftDB.ahPrices then ComradeCraftDB.ahPrices[12697] = nil end
        GetNumAuctionItems, GetAuctionItemInfo, ns.RequestRefresh = oN, oI, oRR

        -- The step says what replaces the pattern if it is not listed.
        local vp = { skillLine = 164, rank = 190, max = 300 }
        local vc = { level = 40, known = { [164] = {} }, needs = { [164] = { name = "Blacksmithing",
          plan = { { spell = rb, from = 190, to = 200, crafts = 10, subs = {}, learn = true } }, reached = 200,
          target = 200, cap = 300, items = {}, vendor = {}, gross = {}, milestones = {},
          ahFallback = { [rb] = { spell = 2963, extra = 500, reached = 195 } } } } }
        local e = ns.DescribeNeed(vp, vc).steps[1].entries[1]
        assert(e.ah and e.recipeItem == 12697 and e.detail:find(ns.SpellName(2963), 1, true)
          and e.detail:find("195", 1, true), "ah fallback: named on the step, got " .. tostring(e.detail))
        ns.PriceSource = oPS

        -- AHFallbacks: the route without the AH recipe, and what it costs more.
        local oTB, oIV, oARP, oLC = ns.TaughtByItem, ns.IsVendorRecipe, ns.AuctionRecipePrice, ns.RecipeLearnCost
        local oPS2 = ns.PriceSource
        ns.Recipes[999861] = { 197, 30, 60, 1, 999862, 1, { 999863, 4 } }
        ns.Recipes[999864] = { 197, 30, 60, 1, 999865, 1, { 999863, 1 } }
        ns.InvalidateProducers()
        ns.PriceSource = function(item) return item == 999863 and 100 or nil end
        ns.TaughtByItem = function(sp) return sp == 999864 end
        ns.IsVendorRecipe = function() return false end
        ns.AuctionRecipePrice = function(sp) return sp == 999864 and 2000 or nil end
        ns.RecipeLearnCost = ns.AuctionRecipePrice
        local known, learn = { [999861] = true }, { [999864] = 10 }
        local g, r, pl = ns.ComputeNeeds(1, 30, known, known, {}, learn, "cheap")
        local uses = false
        for _, st in ipairs(pl) do if st.spell == 999864 then uses = true end end
        local fb = ns.AHFallbacks(1, 30, known, known, {}, learn, "cheap", nil, nil, g, pl)
        assert(uses and fb and fb[999864] and fb[999864].spell == 999861 and fb[999864].extra > 0
          and fb[999864].reached >= r and learn[999864] == 10, "ah fallback: route without it, dearer")
        ns.TaughtByItem, ns.IsVendorRecipe, ns.AuctionRecipePrice, ns.RecipeLearnCost = oTB, oIV, oARP, oLC
        ns.PriceSource = oPS2
        ns.Recipes[999861], ns.Recipes[999864] = nil, nil
        ns.InvalidateProducers()
      end)() end

      -- Full names: a friend's old client sends "First-<realm>"; labels and the mail form use
      -- "First Last" from their sender name or a remembered one, never the bare first name.
      do (function() -- own function: the outer one is at the 200-locals limit
        local db = ComradeCraftDB
        local sR, sP, sF = db.remote, db.peers, db.fullNames
        db.remote = { ["Vezareth-"] = { peer = "pv", class = "PALADIN" },
          ["Naine-Realm"] = { peer = "pn", class = "MAGE" }, ["Wo-Realm"] = { peer = "pn" },
          ["Mini-Realm"] = { peer = "pn" } }
        db.peers = { pv = { name = "Vezareth Ironcrest", included = true }, pn = { name = "Naine Tincelle", included = true } }
        db.fullNames = { wo = "Wo Dalf", naine = "Naine Autre" } -- a stale remembered name: their own sender name wins
        assert(ns.DisplayName("Vezareth-") == "Vezareth Ironcrest" and ns.DisplayName("Naine-Realm") == "Naine Tincelle"
          and ns.DisplayName("Wo-Realm") == "Wo Dalf" and ns.DisplayName("Mini-Realm") == "Mini"
          and ns.DisplayName("Jhf Mage-Realm") == "Jhf Mage", "names: full name shown when known")
        assert(ns.ClassColored("Vezareth-", "PALADIN"):find("Vezareth Ironcrest", 1, true), "names: class-colored label")
        -- Mail form: the To: box gets the full name.
        local oTP, oBox, oSub, oFrame = ns.TwoPartNames, SendMailNameEditBox, SendMailSubjectEditBox, SendMailFrame
        local function Box() return { text = "", SetText = function(b, t) b.text = t end, GetText = function(b) return b.text end,
          SetFocus = function() end, IsShown = function() return true end, Show = function() end, Hide = function() end } end
        ns.TwoPartNames = function() return true end
        SendMailNameEditBox, SendMailSubjectEditBox, SendMailFrame = Box(), Box(), Box()
        __frame.onEvent(__frame, "MAIL_SHOW")
        ns.Mail.SelectRecipient("Vezareth-")
        assert(SendMailNameEditBox.text == "Vezareth Ironcrest", "mail: full name filled, got " .. tostring(SendMailNameEditBox.text))
        SendMailNameEditBox.text = ""
        ns.Mail.SelectRecipient("Naine-Realm")
        assert(SendMailNameEditBox.text == "Naine Tincelle", "mail: full name from the sender, got " .. tostring(SendMailNameEditBox.text))
        __frame.onEvent(__frame, "MAIL_CLOSED")
        ns.TwoPartNames, SendMailNameEditBox, SendMailSubjectEditBox, SendMailFrame = oTP, oBox, oSub, oFrame
        -- Bare names learn their surname: seen in the guild roster, or as the sender of a message.
        local oIG, oN, oR = IsInGuild, GetNumGuildMembers, GetGuildRosterInfo
        IsInGuild, GetNumGuildMembers = function() return true end, function() return 1 end
        GetGuildRosterInfo = function() return "Mini Bravo-Realm" end
        ns.LearnFullNames()
        IsInGuild, GetNumGuildMembers, GetGuildRosterInfo = oIG, oN, oR
        assert(ns.DisplayName("Mini-Realm") == "Mini Bravo", "names: learned from the guild roster")
        db.remote["Jesus-Realm"] = { peer = "pn" }
        ns.Sync.OnMessage(ns.Sync.Encode({ t = "H", v = ns.Sync.PROTO, id = "pjx", c = {} }), "WHISPER", "Jesus Alpha")
        assert(ns.DisplayName("Jesus-Realm") == "Jesus", "names: a stranger's sender name is not learned")
        db.peers.pjx = { included = true, names = {} }
        ns.Sync.OnMessage(ns.Sync.Encode({ t = "H", v = ns.Sync.PROTO, id = "pjx", c = {} }), "WHISPER", "Jesus Alpha")
        assert(ns.DisplayName("Jesus-Realm") == "Jesus Alpha", "names: learned from an added player's sender name")
        db.fullNames.wo = "Wo Dalf"
        ns.Sync.OnMessage(ns.Sync.Encode({ t = "H", v = ns.Sync.PROTO, id = "pjx", c = {} }), "WHISPER", "Wo Smith")
        assert(db.fullNames.wo == "Wo Dalf", "names: a known full name is never replaced by a sender")
        db.peers.pjx = nil
        db.remote, db.peers, db.fullNames = sR, sP, sF
      end)() end

      -- Resale realism (Star Belt case): neutral AH scans ignored, resale = lowest market figure,
      -- sales cap = your house's share over 2 days, crowded by listings, gear at most 5.
      do (function() -- own function: the outer one is at the 200-locals limit
        local db = ComradeCraftDB
        local oUFG, oUE, oCAH, oTSM, oPS = UnitFactionGroup, UnitExists, C_AuctionHouse, TSM_API, ns.PriceSource
        local sAH, sSR = db.ahPrices, db.saleRates
        -- Neutral AH: browse results are not recorded.
        db.ahPrices = {}
        UnitFactionGroup, UnitExists = function() return nil end, function() return true end
        C_AuctionHouse = { GetBrowseResults = function() return { { itemKey = { itemID = 4329 }, minPrice = 43200, totalQuantity = 1 } } end }
        __frame.onEvent(__frame, "AUCTION_HOUSE_SHOW")
        assert(ns.IsNeutralAH(), "neutral ah: detected from the auctioneer")
        __frame.onEvent(__frame, "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        assert(not db.ahPrices[4329], "neutral ah: its prices are not your market")
        __frame.onEvent(__frame, "AUCTION_HOUSE_CLOSED")
        UnitFactionGroup = function() return "Alliance" end
        __frame.onEvent(__frame, "AUCTION_HOUSE_SHOW")
        assert(not ns.IsNeutralAH(), "neutral ah: faction AH")
        C_AuctionHouse.GetBrowseResults = function() return { { itemKey = { itemID = 4329 }, minPrice = 24259, totalQuantity = 58 } } end
        __frame.onEvent(__frame, "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
        assert(db.ahPrices[4329] and db.ahPrices[4329].price == 24259 and ns.ListingCount(4329) == 58,
          "faction ah: price and listing count recorded")
        __frame.onEvent(__frame, "AUCTION_HOUSE_CLOSED")
        UnitFactionGroup, UnitExists, C_AuctionHouse = oUFG, oUE, oCAH

        -- Resale: the lowest of live, TSM market, region sale avg x1.15. Buying keeps the live price.
        TSM_API = { GetCustomPriceValue = function(expr, key)
          if key ~= "i:4329" then return nil end
          return ({ DBMarket = 19592, DBRegionSaleAvg = 18400, ["DBRegionSoldPerDay*1000"] = 11004 })[expr]
        end }
        ns.PriceSource = function(item) return item == 4329 and 43200 or nil end
        assert(ns.ResalePrice(4329) == 19592 and ns.PriceSource(4329) == 43200, "resale: market value, not the spike")
        ns.PriceSource = function(item) return item == 4329 and 15000 or nil end
        assert(ns.ResalePrice(4329) == 15000, "resale: a lower live price wins")
        ns.PriceSource = function() return nil end
        assert(ns.ResalePrice(4329) == nil, "resale: no price source, no AH resale")

        -- Sales cap: 11/day region x 0.18 x 2 days = 3.96; 58 listings up -> 0; gear at most 5.
        local oGet = GetItemInfo
        GetItemInfo = function(id)
          if id == 4329 then return "Star Belt", "|Hitem:4329|h", 2, 40, 35, "", "", 1, "INVTYPE_WAIST", 0, 2120, 4, 1 end
          return oGet(id)
        end
        db.saleRates = nil
        db.ahPrices = { [4329] = { price = 24259, t = time() } }
        assert(ns.SaleCap(4329) == 3, "sales cap: region figure scaled to your house, got " .. ns.SaleCap(4329))
        db.ahPrices[4329].n = 58
        assert(ns.SaleCap(4329) == 0, "sales cap: 58 listings already up, got " .. ns.SaleCap(4329))
        db.ahPrices[4329].n = nil
        db.saleRates = { [4329] = { perDay = 10, t = time() } }
        assert(ns.SaleCap(4329) == 5, "sales cap: gear at most 5, got " .. ns.SaleCap(4329))
        GetItemInfo = oGet
        TSM_API, ns.PriceSource, db.ahPrices, db.saleRates = oTSM, oPS, sAH, sSR

        -- Browse filters that can hide a pattern: no "absent" verdict through them.
        assert(ns.BrowseFiltersHide({ 1 }) and ns.BrowseFiltersHide({ 6 }) and not ns.BrowseFiltersHide({ 5, 6, 7, 8 })
          and not ns.BrowseFiltersHide({}) and select(2, ns.BrowseFiltersHide({ 3 })), "browse filters: hiding ones detected")

        -- Each step says how its crafts are sold (what its resale counts).
        ns.Recipes[999871] = { 197, 1, 30, 1, 999872, 1, { 2589, 1 } }
        ns.InvalidateProducers()
        local oIP = ns.ItemPrices[999872]
        ns.ItemPrices[999872] = { 50, 0 }
        ns.PriceSource = function(item) return item == 2589 and 10 or nil end
        local _, _, pl = ns.ComputeNeeds(1, 10, { [999871] = true }, nil, {}, nil, "cheap")
        local st = pl[1]
        assert(st and st.sales and math.abs(st.sales.vendor + st.sales.ah + st.sales.de - st.crafts) < 1e-6
          and st.sales.vendor > 0, "step sales: every craft accounted for, merchant here")
        ns.PriceSource, ns.ItemPrices[999872], ns.Recipes[999871] = oPS, oIP, nil
        ns.InvalidateProducers()
      end)() end

      -- Simple route: cheap hops to a recipe for a point or two to save a few copper; simple stays.
      do (function() -- own function: the outer one is at the 200-locals limit
        local oPS, oCtx = ns.PriceSource, ns.resaleCtx
        ns.resaleCtx = nil
        -- A: 20c, orange to 14; B: 20.5c, cheapest only around 15; C: 21c, lasts to 34.
        ns.Recipes[999881] = { 197, 14, 35, 1, 0, 0, { 2589, 2 } }
        ns.Recipes[999882] = { 197, 15, 20, 1, 0, 0, { 4306, 1 } }
        ns.Recipes[999883] = { 197, 30, 34, 1, 0, 0, { 2592, 2 } }
        ns.InvalidateProducers()
        ns.PriceSource = function(item) return ({ [2589] = 1000, [4306] = 2050, [2592] = 1050 })[item] end
        local known = { [999881] = true, [999882] = true, [999883] = true }
        local function Mats(g) local n = 0 for _ in pairs(g) do n = n + 1 end return n end
        local gC, rC, pC = ns.ComputeNeeds(1, 30, known, nil, {}, nil, "cheap")
        local gS, rS, pS = ns.ComputeNeeds(1, 30, known, nil, {}, nil, "simple")
        local cC, cS = ns.RouteNetCost(gC, pC, known, "cheap"), ns.RouteNetCost(gS, pS, known, "simple")
        assert(#pC == 3 and pC[2].spell == 999882 and pC[2].to - pC[2].from <= 2,
          "simple: fixture, cheap hops to B for a point or two (" .. #pC .. " steps)")
        assert(rS == rC and #pS < #pC and Mats(gS) < Mats(gC), "simple: fewer steps and mats, as far")
        assert(cS <= cC * 1.12, "simple: a little more gold at most, " .. cC .. " -> " .. cS)
        -- Short-step merge: with no surcharge the short B step comes back; the merge removes it.
        local o1, o2, o3 = ns.SIMPLE_SWITCH, ns.SIMPLE_NEW_MAT, ns.SIMPLE_SWITCH_MIN
        local o4 = ns.SIMPLE_NEW_MAT_MIN
        ns.SIMPLE_SWITCH, ns.SIMPLE_NEW_MAT, ns.SIMPLE_SWITCH_MIN, ns.SIMPLE_NEW_MAT_MIN = 0, 0, 0, 0
        local g0, r0, p0, i0 = ns.ComputeNeeds(1, 30, known, nil, {}, nil, "simple")
        assert(#p0 == 3, "merge: fixture without surcharges has the short step")
        local g1, r1, p1, _, ban = ns.DropShortSteps(1, 30, known, nil, {}, {}, "simple", nil, nil, g0, r0, p0, i0)
        assert(#p1 == 2 and r1 == r0 and ban and ban[999882] and ns.routeBan == nil, "merge: short step dropped")
        ns.SIMPLE_SWITCH, ns.SIMPLE_NEW_MAT, ns.SIMPLE_SWITCH_MIN, ns.SIMPLE_NEW_MAT_MIN = o1, o2, o3, o4
        -- The cheap route is untouched by the simple route's settings.
        local _, _, pC2 = ns.ComputeNeeds(1, 30, known, nil, {}, nil, "cheap")
        assert(#pC2 == #pC and pC2[2].spell == pC[2].spell and pC2[2].to == pC[2].to, "simple: cheap unchanged")
        -- A recipe to fetch (trainer here) must save more than its friction: simple keeps the known one.
        ns.Recipes[999884] = { 197, 40, 60, 1, 0, 0, { 2589, 2 } } -- known, 20c
        ns.Recipes[999886] = { 197, 40, 60, 1, 0, 0, { 2589, 1, 2592, 1 } } -- to learn: 10c, its Wool is in the bags
        ns.InvalidateProducers()
        ns.PriceSource = function(item) return ({ [2589] = 1000, [2592] = 990 })[item] end
        local _, _, pl1 = ns.ComputeNeeds(1, 20, { [999884] = true }, nil, { [2592] = 100 }, { [999886] = 1 }, "cheap")
        local _, _, pl2 = ns.ComputeNeeds(1, 20, { [999884] = true }, nil, { [2592] = 100 }, { [999886] = 1 }, "simple")
        assert(pl1[1] and pl1[1].spell == 999886 and pl2[1] and pl2[1].spell == 999884 and #pl2 == 1,
          "simple: a known recipe beats fetching one for a few copper")
        ns.Recipes[999884], ns.Recipes[999886] = nil, nil
        ns.InvalidateProducers()
        -- Route choice: kept, synced, labeled.
        assert(ns.RouteMode({ route = "simple" }) == "simple" and ns.RouteMode({ route = "x" }) == "cheap",
          "simple: route mode")
        local rec = ns.Sync.CleanRecord({ class = "MAGE", level = 10, updated = 1, route = "simple" })
        assert(rec and rec.route == "simple", "simple: synced")
        assert(ns.UI.RouteName("simple") == ns.L["Simplest"], "simple: label")
        ns.PriceSource, ns.resaleCtx = oPS, oCtx
        ns.Recipes[999881], ns.Recipes[999882], ns.Recipes[999883] = nil, nil, nil
        ns.InvalidateProducers()
      end)() end

      -- Synergies: disenchant what the plan does not sell at the AH (whole plan), to its disenchanter.
      do (function() -- own function: the outer one is at the 200-locals limit
        local db = ComradeCraftDB
        local saved = db.chars
        local oY, oBoP = ns.DisenchantYield, ns.IsBoP
        ns.Recipes[999891] = { 197, 40, 60, 1, 999892, 1, { 2589, 2 } }
        ns.DisenchantYield = function(item) return item == 999892 and { [10940] = 1.2 } or nil end
        ns.IsBoP = function(item) if item == 999892 then return false end return oBoP(item) end
        local function Chars(sales)
          db.chars = {
            ["Cr-Realm"] = { class = "WARRIOR", level = 20, professions = { Tailoring = { skillLine = 197, rank = 40, max = 75 } },
              needs = { [197] = { name = "Tailoring", items = {}, sales = sales,
                plan = { { spell = 999891, from = 40, to = 45, crafts = 4 }, { spell = 999891, from = 45, to = 60, crafts = 11 } } } } },
            ["En-Realm"] = { class = "MAGE", level = 20, professions = { Enchanting = { skillLine = 333, rank = 50, max = 75 } },
              needs = { [333] = { name = "Enchanting", items = { [10940] = 30 } } } },
          }
          if ns.InvalidateAllChars then ns.InvalidateAllChars() end
          for _, x in ipairs(ns.Synergies.Find()) do if x.kind == "de" and x.item == 999892 then return x end end
        end
        local x = Chars({ [999892] = { ah = 3, de = 10, vendor = 2, deBy = "En-Realm" } })
        assert(x and x.qty == 12 and x.to == "En-Realm", "synergies: AH units left out, whole plan counted, got "
          .. tostring(x and x.qty))
        assert(not Chars({ [999892] = { ah = 15, de = 0, vendor = 0 } }), "synergies: all sold at the AH, nothing to disenchant")
        local old = Chars(nil)
        assert(old and old.qty == 4, "synergies: plan from an older version, first step's crafts")
        db.chars, ns.DisenchantYield, ns.IsBoP, ns.Recipes[999891] = saved, oY, oBoP, nil
        if ns.InvalidateAllChars then ns.InvalidateAllChars() end
      end)() end

      -- Disenchant value: the dust your enchanter still lacks at its buy price, the surplus at its sale price.
      do (function() -- own function: the outer one is at the 200-locals limit
        local oPS, oCtx, oY, oDE, oIP = ns.PriceSource, ns.resaleCtx, ns.DisenchantYield, ns.DisenchantEstimate, ns.ItemPrices[999894]
        ns.Recipes[999893] = { 197, 40, 60, 1, 999894, 1, { 2589, 1 } }
        ns.ItemPrices[999894] = { 1, 0 }
        ns.InvalidateProducers()
        ns.PriceSource = function(item) return ({ [2589] = 10, [10940] = 100 })[item] end
        ns.DisenchantYield = function(item) return item == 999894 and { [10940] = 1 } or nil end
        ns.DisenchantEstimate = function(item) return item == 999894 and 100 or nil end
        local function Back(ctx)
          ns.resaleCtx = ctx
          local _, _, pl = ns.ComputeNeeds(1, 11, { [999893] = true }, nil, {}, nil, "cheap")
          return pl[1] and pl[1].back, pl[1] and pl[1].crafts
        end
        local deBy = function() return "En-Realm" end
        local full, n = Back({ deBy = deBy })
        local split = Back({ deBy = deBy, deNeed = function() return function(mat) return mat == 10940 and 6 or 0 end end })
        local o = ns.ResaleOptions(10940)
        local sell = math.max(o.vendor or 0, o.ah or 0)
        assert(n == 10 and math.abs(full - 1000) < 1e-6, "dust: no known need, full buy price, got " .. tostring(full))
        assert(sell < 100 and math.abs(split - (600 + 4 * sell)) < 1e-6,
          "dust: 6 needed at buy price, 4 surplus at sale price, got " .. tostring(split))
        ns.PriceSource, ns.resaleCtx, ns.DisenchantYield, ns.DisenchantEstimate = oPS, oCtx, oY, oDE
        ns.ItemPrices[999894], ns.Recipes[999893] = oIP, nil
        ns.InvalidateProducers()
      end)() end

      -- Deposit loss from the sales rate: p = exp(-perDay/12) per 2 h auction, p/(1-p) reposts, capped.
      do (function()
        local sSR, oTSM = ComradeCraftDB.saleRates, TSM_API
        TSM_API = nil
        ComradeCraftDB.saleRates = { [999895] = { perDay = 24, t = time() }, [999896] = { perDay = 2, t = time() },
          [999897] = { perDay = 0, t = time() } }
        local e2 = math.exp(-2)
        assert(ns.DepositLoss(999898) == ns.DEPOSIT_LOSS, "deposit: no sales rate, fixed share")
        assert(math.abs(ns.DepositLoss(999895) - e2 / (1 - e2)) < 1e-9, "deposit: 24/day sells fast, ~0.16 deposit lost")
        assert(ns.DepositLoss(999896) == ns.DEPOSIT_RELISTS and ns.DepositLoss(999897) == ns.DEPOSIT_RELISTS,
          "deposit: slow or no sales, capped reposts")
        ComradeCraftDB.saleRates, TSM_API = sSR, oTSM
      end)() end

      -- Enchanter's shopping list: dust another character's plan disenchants for it is not bought.
      do (function() -- own function: the outer one is at the 200-locals limit
        local db = ComradeCraftDB
        local saved, oY, oBoP = db.chars, ns.DisenchantYield, ns.IsBoP
        ns.Recipes[999891] = { 197, 40, 60, 1, 999892, 1, { 2589, 2 } }
        ns.DisenchantYield = function(item) return item == 999892 and { [10940] = 1.5 } or nil end
        ns.IsBoP = function(item) if item == 999892 then return false end return oBoP(item) end
        local en = { class = "MAGE", level = 20, professions = { Enchanting = { skillLine = 333, rank = 50, max = 75 } },
          known = { [333] = {} },
          needs = { [333] = { name = "Enchanting", items = { [10940] = 30, [10938] = 4 }, plan = {}, reached = 50, target = 75,
            cap = 75, gross = {}, vendor = {}, milestones = {} } } }
        db.chars = {
          ["Cr-Realm"] = { class = "WARRIOR", level = 20, professions = { Tailoring = { skillLine = 197, rank = 40, max = 75 } },
            needs = { [197] = { name = "Tailoring", items = {}, sales = { [999892] = { ah = 2, de = 10, vendor = 0, deBy = "En-Realm" } },
              plan = { { spell = 999891, from = 40, to = 50, crafts = 12 } } } } },
          ["En-Realm"] = en,
        }
        ns.InvalidateAllChars()
        local net = { [10940] = 30, [10938] = 4 }
        local inc = ns.ApplyIncomingDE(net, "En-Realm")
        assert(net[10940] == 15 and net[10938] == 4 and inc and inc[10940].n == 15
          and math.abs(inc[10940].by["Cr-Realm"] - 15) < 1e-9, "incoming dust: 10 x 1.5 off the list, by Cr")
        en.needs[333].items, en.needs[333].incoming = net, inc
        assert(ns.NeedOf(en, 10940) == 15 and ns.DENeedFor(en, 10940, "Cr-Realm") == 30
          and ns.DENeedFor(en, 10940, "Other-Realm") == 15, "incoming dust: the sender's own share counted back")
        local x
        for _, y in ipairs(ns.Synergies.Find()) do if y.kind == "de" and y.item == 999892 then x = y end end
        assert(x and x.to == "En-Realm" and x.qty == 10, "incoming dust: the synergy still tells Cr to send them")
        local d = ns.DescribeNeed({ skillLine = 333, rank = 50, max = 75 }, en)
        assert(d.incoming and d.incoming:find("15", 1, true), "incoming dust: shown in the enchanter's plan")
        local net2 = { [10940] = 5 }
        local inc2 = ns.ApplyIncomingDE(net2, "En-Realm")
        assert(net2[10940] == nil and inc2[10940].n == 5 and math.abs(inc2[10940].by["Cr-Realm"] - 5) < 1e-9,
          "incoming dust: more coming than needed, nothing left to buy")
        en.needs[333].items, en.needs[333].incoming = net2, inc2
        ns.InvalidateAllChars()
        local x2
        for _, y in ipairs(ns.Synergies.Find()) do if y.kind == "de" and y.item == 999892 then x2 = y end end
        assert(x2 and x2.to == "En-Realm", "incoming dust: fully covered by Cr, the synergy stays")
        db.chars, ns.DisenchantYield, ns.IsBoP, ns.Recipes[999891] = saved, oY, oBoP, nil
        ns.InvalidateAllChars()
      end)() end

      -- Smart Economics & VendorStackCount regression: vials divided by 5, Wildvine not vendor,
      -- Wishlist Make-vs-Buy intermediate, and cheaper 14-slot bag alternative.
      do
        assert(ns.BuyCost(18256, 1) == 6000, "vials: Imbued Vial per-unit 60s (not 3g stack)")
        assert(ns.BuyCost(8925, 1) == 500, "vials: Crystal Vial per-unit 5s")
        assert(ns.BuyCost(3371, 1) == 4, "vials: Empty Vial per-unit 4c")
        assert(not ns.IsVendorItem(8153), "vendor: Wildvine never vendor")
        local oPS = ns.PriceSource
        -- Runecloth Bag (spell 18405 -> item 14046, 5x Bolt 14048 + 2x Rugged 8170 + 1x Rune Thread 14341 + Forever dyes)
        -- Bolt of Runecloth (spell 18401 -> item 14048, 5x Runecloth 14047)
        ns.PriceSource = function(id)
          return ({ [14047] = 1800, [14048] = 6000, [8170] = 5000, [249430] = 1200, [249409] = 1200, [14046] = 55000, [10051] = 18000 })[id]
        end
        assert(ns.ShouldBuyIntermediate(14048, 18401), "make-vs-buy: 60s AH bolt beats 5x18s=90s cloth")
        local alt = ns.EvaluateSmartAlternative(18405, { known = { [197] = { [18401] = true, [18405] = true } } })
        assert(alt and alt.kind == "cheaper_bag" and alt.item == 10051 and alt.slots == 14,
          "smart alt: Red Mageweave Bag (1g80s) flagged against Runecloth Bag craft")
        local txt = ns.FormatSmartAlternative(alt)
        assert(type(txt) == "string" and txt:find("14", 1, true), "smart alt: formatted warning")
        ns.PriceSource = oPS
      end

      -- Anti-flicker & cold-cache stability:
      -- 1)IsGear uses ItemMeta[5] (maxStack) when GetItemInfo is cold so bags (22248) stay capped at 5.
      do
        local oGet = GetItemInfo
        GetItemInfo = function() return nil end
        assert(ns.SaleCap(22248) <= 5, "cold cache: bag 22248 must still respect GEAR_SALE_CAP <= 5")
        -- 2) Non-existent stub item IDs mark bindFailed and never re-arm bindUnknown on later IsBoP calls.
        assert(ns.IsBoP(999999123) == nil and ns.bindUnknown[999999123] == true, "unknown stub queued once")
        f.onEvent(f, "GET_ITEM_INFO_RECEIVED", 999999123, false)
        assert(ns.bindFailed and ns.bindFailed[999999123] == true, "failed stub marked bindFailed")
        assert(ns.IsBoP(999999123) == nil and not (ns.bindUnknown and ns.bindUnknown[999999123]),
          "failed stub must never re-arm bindUnknown loop")
        GetItemInfo = oGet
      end

      -- Standalone ExternalProviders, ahBook OptimalBatchQty, AutoPriceAH, Demand LIFO, Group C.O.D. Bids.
      do (function()
        -- A. ExternalProviders (getBook, getVendorSell, getSaleRate) + standalone ComradeCraftDB.ahBook & vendorSell.
        local oBook, oVS, oPS = ComradeCraftDB.ahBook, ComradeCraftDB.vendorSell, ns.PriceSource
        ComradeCraftDB.ahBook = {
          [999730] = { p1 = 1000, q1 = 20, p2 = 1000, qty = 100, t = time() },
          [999731] = { p1 = 100, q1 = 20, p2 = 220, qty = 220, t = time(),
            levels = { { price = 100, qty = 20 }, { price = 220, qty = 200 } } },
        }
        ComradeCraftDB.vendorSell = { [999730] = 333 }
        ns.Recipes[999732] = { 197, 200, 250, 1, 999730, 1, { 999731, 5 } }
        ns.InvalidateProducers()
        ns.PriceSource = function(id)
          return ({ [999730] = 1000, [999731] = 100 })[id]
        end
        local econ = ns.CraftEconomics(999732, { [999732] = true }, { [999732] = true }, {})
        assert(econ and econ.optimalBatch == 4, "standalone OptimalBatchQty via ahBook: expected q*=4, got " .. tostring(econ and econ.optimalBatch))
        local lp = ns.Solver.LiquidationProfile(999730)
        assert(lp and lp.vendorSell == 333, "standalone vendorSell fallback from ComradeCraftDB.vendorSell")
        ComradeCraftAPI.RegisterExternalProvider("ext_demo", {
          getBook = function(id, h) return (id == 999730 and h == 117) and { p1 = 900, q1 = 5, p2 = 900, qty = 5 } or nil end,
          getVendorSell = function(id) return id == 999733 and 444 or nil end,
          getSaleRate = function(id) return id == 999733 and 12.5 or nil end,
        })
        assert(ns.Solver.GetBookEntry(999730, 117).p1 == 900, "ext provider getBook")
        assert(ns.Solver.LiquidationProfile(999733).vendorSell == 444, "ext provider getVendorSell")
        assert(ns.RealmSoldPerDay(999733) == 12.5, "ext provider getSaleRate")
        ComradeCraftAPI.UnregisterExternalProvider("ext_demo")
        ns.Recipes[999732] = nil
        ns.InvalidateProducers()
        ComradeCraftDB.ahBook, ComradeCraftDB.vendorSell, ns.PriceSource = oBook, oVS, oPS

        -- B. Opt-In Background AH Pricer (v0.8.1 P0 anti-throttle): default OFF, strict 1-in-flight lock,
        --    >= 2.0s spacing, 6s timeout 2-strike 60s circuit breaker, throttle-drop/queued hooks, external pricer guard.
        local oCAH, oAHF, oGet = C_AuctionHouse, AuctionHouseFrame, GetItemInfo
        local sentKeys, readyFlag = {}, true
        C_AuctionHouse = {
          IsThrottledMessageSystemReady = function() return readyFlag end,
          MakeItemKey = function(id) return { itemID = id } end,
          SendSearchQuery = function(k) sentKeys[#sentKeys + 1] = k.itemID end,
          GetNumCommoditySearchResults = function() return 6 end,
          GetCommoditySearchResultInfo = function(id, idx)
            local rows = {
              { unitPrice = 100, quantity = 10 },
              { unitPrice = 100, quantity = 5 },
              { unitPrice = 150, quantity = 20 },
              { unitPrice = 200, quantity = 30 },
              { unitPrice = 250, quantity = 40 },
              { unitPrice = 300, quantity = 50 },
            }
            return rows[idx]
          end,
        }
        AuctionHouseFrame = MockWidget()
        GetItemInfo = function(id)
          if id == 2589 then return "Linen Cloth", "|Hitem:2589|h", 1, 5, 1, "Trade Goods", "Cloth", 20, "", 0, 13, 7, 5, 0 end
          return oGet(id)
        end
        -- Reset throttle state cleanly for deterministic timestamps.
        local gThr = ns.EnsureAHThrottle()
        gThr.lastQueryAt, gThr.inFlightOwner, gThr.inFlightItem, gThr.inFlightSince = 0, nil, nil, 0
        gThr.yieldUntil, gThr.trippedUntil, gThr.consecTimeouts = 0, 0, 0
        -- 1. Default OFF (opt-in only): opening AH sends 0 background queries.
        local oWL = ComradeCraftDB.wishlist
        ComradeCraftDB.wishlist = {
          { char = ns.CharKey(), item = 2589, n = 1 },
          { char = ns.CharKey(), item = 2592, n = 1 },
          { char = ns.CharKey(), item = 4306, n = 1 },
        }
        assert(ns.AutoPriceEnabled() == false, "autoprice: default OFF")
        ComradeCraftDB.ahPrices, ComradeCraftDB.ahBook, ComradeCraftDB.vendorSell = {}, {}, {}
        f.onEvent(f, "AUCTION_HOUSE_SHOW")
        assert(not ns.AutoPriceStep(1000) and #sentKeys == 0, "autoprice: default OFF sends 0 queries")
        -- 2. Opt-in via slash command enables background pricer.
        SlashCmdList.COMRADECRAFT("autoprice on")
        assert(ns.AutoPriceEnabled() == true, "autoprice: slash on")
        local done0, tot0 = ns.AutoPriceStatus()
        assert(tot0 >= 3 and done0 == 0, "autoprice: queue populated (>=3) when opted in")
        readyFlag = false
        assert(not ns.AutoPriceStep(1000), "autoprice: respects IsThrottledMessageSystemReady=false")
        readyFlag = true
        ns.YieldAutoPrice(8, 1000)
        assert(not ns.AutoPriceStep(1005), "autoprice: yields during 8s player interaction window")
        assert(ns.AutoPriceStep(1009) and #sentKeys == 1, "autoprice: sends query #1 after 8s yield")
        -- 3. Strict single-in-flight lock: refuses query #2 while query #1 has no server response yet.
        assert(not ns.AutoPriceStep(1012) and #sentKeys == 1, "autoprice: single-in-flight lock blocks query #2 before response")
        -- Simulate commodity search result arriving: clears in-flight lock + captures top-5 levels in ahBook + vendorSell.
        f.onEvent(f, "COMMODITY_SEARCH_RESULTS_UPDATED", sentKeys[1])
        local bk = ComradeCraftDB.ahBook and ComradeCraftDB.ahBook[sentKeys[1]]
        assert(bk and bk.p1 == 100 and bk.q1 == 15 and bk.p2 == 150 and bk.qty == 155 and #bk.levels == 5,
          "ahBook: captures aggregated top-5 levels")
        if sentKeys[1] == 2589 then
          assert(ComradeCraftDB.vendorSell and ComradeCraftDB.vendorSell[2589] == 13,
            "vendorSell: captures live GetItemInfo sellPrice")
        end
        -- 4. Minimum >= 2.0s spacing even after response arrives immediately.
        assert(not ns.AutoPriceStep(1010.5) and #sentKeys == 1, "autoprice: enforces >= 2.0s spacing after response")
        -- 5. Unconditional 2-strike 6.0s timeout trips 60s circuit breaker.
        assert(ns.AutoPriceStep(1012) and #sentKeys == 2, "autoprice: sends query #2 after >= 2.0s spacing")
        -- Strike 1: 6s elapsed with no response clears in-flight and allows 1 retry.
        assert(ns.AutoPriceStep(1019) and #sentKeys == 3, "autoprice: timeout strike 1 allows query #3")
        -- Strike 2: 6s elapsed with no response trips 60s circuit breaker.
        assert(not ns.AutoPriceStep(1026) and #sentKeys == 3, "autoprice: timeout strike 2 trips circuit breaker")
        local paused, rem = ns.AutoPricePaused(1030)
        assert(paused and rem >= 55, "autoprice: paused for 60s after 2 consecutive timeouts")
        -- 6. AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED trips breaker immediately; QUEUED yields 10s.
        gThr.trippedUntil, gThr.consecTimeouts, gThr.inFlightOwner, gThr.yieldUntil = 0, 0, nil, 0
        f.onEvent(f, "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED")
        assert(gThr.yieldUntil > 0, "autoprice: THROTTLED_MESSAGE_QUEUED yields")
        f.onEvent(f, "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED")
        local pDrop = ns.AutoPricePaused()
        assert(pDrop == true, "autoprice: THROTTLED_MESSAGE_DROPPED trips circuit breaker immediately")
        -- 7. External auto-pricer provider coexistence guard disables ComradeCraft auto-pricer cleanly.
        ComradeCraftAPI.RegisterExternalProvider("ext_pricer_test", { ownsAutoPrice = true })
        assert(ns.AutoPriceEnabled() == false and ns.HasExternalAutoPricer() == true, "autoprice: yields to external pricer")
        ComradeCraftAPI.UnregisterExternalProvider("ext_pricer_test")
        SlashCmdList.COMRADECRAFT("autoprice off")
        assert(ns.AutoPriceEnabled() == false, "autoprice: slash off")
        gThr.lastQueryAt, gThr.inFlightOwner, gThr.inFlightItem, gThr.inFlightSince = 0, nil, nil, 0
        gThr.yieldUntil, gThr.trippedUntil, gThr.consecTimeouts = 0, 0, 0
        ComradeCraftDB.wishlist = oWL
        f.onEvent(f, "AUCTION_HOUSE_CLOSED")
        C_AuctionHouse, AuctionHouseFrame, GetItemInfo = oCAH, oAHF, oGet

        -- C. Standalone Demand.lua (LIFO vanished-lot + commodity buckets + WP6 single-unit guard + <=120 cap + Sync + Tooltip).
        local oLots, oPD, oTSM, oSR = ComradeCraftDB.ahLots, ComradeCraftDB.peerDemand, TSM_API, ComradeCraftDB.saleRates
        ComradeCraftDB.ahLots, ComradeCraftDB.peerDemand, TSM_API, ComradeCraftDB.saleRates = {}, {}, nil, nil
        -- C1. Commodity bucket partial fill + swept level on stackable item 2589.
        local tNow = time()
        ns.Demand.ObserveCommodity(2589, { { unitPrice = 100, quantity = 10 }, { unitPrice = 120, quantity = 20 } }, tNow - 3600)
        ns.Demand.ObserveCommodity(2589, { { unitPrice = 120, quantity = 14 } }, tNow) -- 1h later: 10 swept + 6 partial = 16/h = 384/d
        local r2589, single2589, src2589 = ns.Demand.Rate(2589, tNow)
        assert(r2589 and math.abs(r2589 - 384) < 1 and not single2589 and src2589 == "local",
          "demand commodity: expected ~384/d, got " .. tostring(r2589))
        assert(ns.RealmSoldPerDay(2589) and math.abs(ns.RealmSoldPerDay(2589) - r2589) < 1e-6,
          "pricing: RealmSoldPerDay falls back to Demand.Rate")
        -- C2. WP6 Guard: single-unit item (1-unit lots) ignores unreached head disappearance, counts only reached/certain!
        local oG2 = GetItemInfo
        GetItemInfo = function(id)
          if id == 88001 then return "BoE Sword", "|Hitem:88001|h", 2, 40, 35, "Weapon", "Sword", 1, "INVTYPE_WEAPON", 0, 500, 2, 7, 0 end
          return oG2(id)
        end
        ns.Demand.ObserveItemLots(88001, {
          { auctionID = 200, unitPrice = 5000, quantity = 1, timeLeft = 3 },
          { auctionID = 100, unitPrice = 5000, quantity = 1, timeLeft = 3 },
        }, 20000)
        -- Lot 200 vanishes at same price (unreached head disappearance on single-unit item): WP6 guard => visible_lo == 0!
        ns.Demand.ObserveItemLots(88001, {
          { auctionID = 100, unitPrice = 5000, quantity = 1, timeLeft = 3 },
        }, 23600)
        assert(ns.Demand.Rate(88001, 23600) == nil, "WP6 guard: unreached 1-unit disappearance emits 0 (no inflation)")
        -- Now price sweeps strictly above 5000 (lot 100 cleared at non-expired timeLeft=3 -> visible_lo = 1 unit/h = 24/d)
        ns.Demand.ObserveItemLots(88001, {
          { auctionID = 300, unitPrice = 6000, quantity = 1, timeLeft = 3 },
        }, 27200)
        local rSingle, isS = ns.Demand.Rate(88001, 27200)
        assert(isS == true and rSingle and rSingle > 0, "WP6 guard: reached sweep on 1-unit item reports conservative visible_lo")
        -- C3. Expiry-clock guard: Short timeLeft=0 lot vanishing is NOT counted as a sale.
        ns.Demand.ObserveItemLots(88002, {
          { auctionID = 400, unitPrice = 1000, quantity = 5, timeLeft = 0 },
          { auctionID = 401, unitPrice = 1500, quantity = 5, timeLeft = 3 },
        }, 30000)
        ns.Demand.ObserveItemLots(88002, {
          { auctionID = 401, unitPrice = 1500, quantity = 5, timeLeft = 3 },
        }, 31200)
        assert(ns.Demand.Rate(88002, 31200) == nil, "expiry guard: timeLeft=0 Short lot vanishing not counted as sale")
        -- C4. Tooltip wording check (exact required wording, zero forbidden claims).
        local dLines = {}
        local dtt = { AddLine = function(_, s) dLines[#dLines + 1] = s end, Show = function() end }
        ns.Demand.AddTooltip(dtt, 2589)
        assert(#dLines == 1 and dLines[1]:find("Est. sales/day:", 1, true)
          and dLines[1]:find("(LIFO rule, validated on stacks)", 1, true),
          "demand tooltip: exact LIFO wording, got " .. tostring(dLines[1]))
        -- C5. Peer demand summary sync & Exclude cleanup.
        local payload = ns.Demand.SyncPayload(tNow)
        assert(payload and payload[2589] and payload[2589][1] > 0, "demand sync: compact payload built")
        ComradeCraftDB.peers = ComradeCraftDB.peers or {}
        ComradeCraftDB.peers["p-demand"] = { included = true, name = "Friend" }
        ns.Demand.OnPeerRates("p-demand", { [77701] = { 45, time(), 0 } })
        assert(math.abs((ns.Demand.Rate(77701) or 0) - 4.5) < 1e-6, "demand sync: included peer rate used")
        ns.Demand.ForgetPeer("p-demand")
        assert(ns.Demand.Rate(77701) == nil, "demand sync: ForgetPeer clears rates")
        ComradeCraftDB.peers["p-demand"] = nil
        -- C6. Memory cap <= 120 tracked items.
        for k = 1, 140 do
          ns.Demand.ObserveCommodity(900000 + k, { { unitPrice = 100, quantity = 5 } }, 40000 + k)
        end
        local lotCount = 0
        for _ in pairs(ComradeCraftDB.ahLots) do lotCount = lotCount + 1 end
        assert(lotCount <= 120, "demand memory cap: expected <= 120, got " .. tostring(lotCount))
        GetItemInfo = oG2
        ComradeCraftDB.ahLots, ComradeCraftDB.peerDemand, TSM_API, ComradeCraftDB.saleRates = oLots, oPD, oTSM, oSR

        -- D. Opt-In Group Standing C.O.D. Buy Bids (default OFF, 97% AH math, 48h expiry, Tooltip, Mail.PrepareCod).
        local oPS2 = ns.PriceSource
        local meC = ComradeCraftDB.chars[ns.CharKey()]
        local oNeeds, oBags = meC.needs, meC.bags
        meC.needs = { [197] = { name = "Tailoring", items = { [2589] = 15 } } }
        meC.bags = { [2589] = 20 }
        ns.PriceSource = function(id) return id == 2589 and 1000 or nil end
        assert(ns.Requests.CodBidsOn() == false, "cod bids: default OFF")
        assert(ns.Requests.BuildLocalCodBids(ns.CharKey()) == nil, "cod bids: none advertised when OFF")
        assert(ns.Requests.CodBidUnitPrice(2589) == 970, "cod bids: exact 97% AH math (1000 -> 970)")
        ns.Requests.SetCodBids(true)
        assert(ns.Requests.CodBidsOn() == true, "cod bids: opt-in toggle ON")
        local myBids = ns.Requests.BuildLocalCodBids(ns.CharKey(), time())
        assert(myBids and myBids[2589] and myBids[2589].p == 970 and myBids[2589].q == 15, "cod bids: built when opted in")
        ns.Requests.SetCodBids(false)
        -- Peer C.O.D. bids: active (<48h) shown in Tooltip & Mail, expired (>48h) ignored!
        local nowCod = time()
        ComradeCraftDB.peers = ComradeCraftDB.peers or {}
        ComradeCraftDB.peers["p-cod"] = { included = true, name = "Buddy Stone-Realm" }
        ComradeCraftDB.remote = ComradeCraftDB.remote or {}
        ComradeCraftDB.remote["Buddy Stone-Realm"] = {
          peer = "p-cod", class = "MAGE", updated = nowCod,
          codBids = {
            [2589] = { qty = 10, unit = 970, t = nowCod - 3600 },        -- 1h old: ACTIVE
            [2592] = { qty = 5, unit = 500, t = nowCod - (49 * 3600) },  -- 49h old: EXPIRED!
          },
        }
        ns.InvalidateAllChars()
        local active2589 = ns.Requests.PeerCodBids(2589, nowCod)
        local expired2592 = ns.Requests.PeerCodBids(2592, nowCod)
        assert(#active2589 == 1 and active2589[1].unit == 970, "cod bids: active peer bid visible")
        assert(#expired2592 == 0, "cod bids: >48h stale bid expired")
        -- Tooltip displays "Group C.O.D. Bid: <Peer> @ 97% AH"
        local cLines = {}
        local ctt = { AddLine = function(_, s) cLines[#cLines + 1] = s end, Show = function() end }
        ns.Requests.AddCodTooltip(ctt, 2589)
        assert(#cLines == 1 and cLines[1]:find("Group C.O.D. Bid: Buddy Stone @ 97% AH", 1, true),
          "cod tooltip: expected Group C.O.D. Bid line, got " .. tostring(cLines[1]))
        -- Mail.PrepareCod sets recipient, queues attachments, fills C.O.D. copper box, NEVER calls SendMail!
        local codCopperSet, codClicked, sendCalled = 0, false, false
        local oSM, oMIFC, oCODB, oSMM, oNameBox, oSubjBox = SendMail, MoneyInputFrame_SetCopper, SendMailCODButton, SendMailMoney, SendMailNameEditBox, SendMailSubjectEditBox
        local oCSMI, oGSMI, oPCI, oSCI = ClickSendMailItemButton, GetSendMailItem, C_Container.PickupContainerItem, C_Container.SplitContainerItem
        SendMail = function() sendCalled = true end
        MoneyInputFrame_SetCopper = function(_, c) codCopperSet = c end
        SendMailCODButton = { Click = function() codClicked = true end }
        SendMailMoney = {}
        SendMailNameEditBox = MockWidget()
        SendMailSubjectEditBox = MockWidget()
        ClickSendMailItemButton = function() end
        GetSendMailItem = function() return nil end
        C_Container.PickupContainerItem = function() end
        C_Container.SplitContainerItem = function() end
        f.onEvent(f, "MAIL_SHOW")
        local okCod, totCopper, sentQty = ns.Mail.PrepareCod("Buddy Stone-Realm", 2589, 10, 970)
        assert(okCod and sentQty == 10 and totCopper == 9700, "mail cod: expected 10x970=9700c, got " .. tostring(totCopper))
        assert(codClicked and codCopperSet == 9700 and not sendCalled, "mail cod: fills C.O.D. box, NEVER auto-sends")
        f.onEvent(f, "MAIL_CLOSED")
        SendMail, MoneyInputFrame_SetCopper, SendMailCODButton, SendMailMoney, SendMailNameEditBox, SendMailSubjectEditBox =
          oSM, oMIFC, oCODB, oSMM, oNameBox, oSubjBox
        ClickSendMailItemButton, GetSendMailItem, C_Container.PickupContainerItem, C_Container.SplitContainerItem = oCSMI, oGSMI, oPCI, oSCI
        ComradeCraftDB.remote["Buddy Stone-Realm"], ComradeCraftDB.peers["p-cod"] = nil, nil
        meC.needs, meC.bags = oNeeds, oBags
        ns.InvalidateAllChars()
        ns.PriceSource = oPS2

        -- E. Value-Balanced Top Trading Cycles (BarterTTC): 3-player A->B->C->A where pairwise swaps find 0.
        local oPSB = ns.PriceSource
        ns.PriceSource = function(id)
          return ({ [2589] = 100, [2592] = 200, [4306] = 500 })[id]
        end
        local barterChars = {
          ["Alpha-Realm"] = {
            class = "MAGE",
            bags = { [2589] = 20 }, -- surplus 20x Linen @ 100c = 2000c
            needs = { [197] = { items = { [4306] = 4 } } }, -- wants 4x Silk @ 500c = 2000c
          },
          ["Beta-Realm"] = {
            class = "PRIEST",
            bags = { [2592] = 10 }, -- surplus 10x Wool @ 200c = 2000c
            needs = { [197] = { items = { [2589] = 20 } } }, -- wants 20x Linen @ 100c = 2000c
          },
          ["Gamma-Realm"] = {
            class = "WARLOCK",
            bags = { [4306] = 4 }, -- surplus 4x Silk @ 500c = 2000c
            needs = { [197] = { items = { [2592] = 10 } } }, -- wants 10x Wool @ 200c = 2000c
          },
        }
        local pairOnly = ns.BarterTTC.SolveCycles({ chars = barterChars, maxHops = 2 })
        assert(#pairOnly == 0, "barter ttc: pairwise swaps must find 0 cycles, got " .. #pairOnly)
        local cyc3 = ns.BarterTTC.SolveCycles({ chars = barterChars, maxHops = 4 })
        assert(#cyc3 == 1 and cyc3[1].hops == 3 and cyc3[1].maxImbalance <= 0.15 and cyc3[1].totalValue == 6000,
          "barter ttc: expected 1 balanced 3-player cycle (6000c), got " .. #cyc3)
        local legA = ns.BarterTTC.MyLeg(cyc3[1], "Alpha-Realm")
        assert(legA and legA.to == "Beta-Realm" and legA.item == 2589 and legA.qty == 20,
          "barter ttc: Alpha sends 20x Linen to Beta")
        assert(ns.BarterTTC.FormatPath(cyc3[1]):find("->", 1, true), "barter ttc: formatted path")
        ns.PriceSource = oPSB

        -- F. 2-Hop Witnessed Quorum Gossip + Compact Top-150 Price/Velocity Sketch (trimmed median >= 3 senders).
        local oPeersF, oSketchF, oAhP, oLotsF, oPSF, oPNF = ComradeCraftDB.foreverPeers, ComradeCraftDB.foreverPriceSketch,
          ComradeCraftDB.ahPrices, ComradeCraftDB.ahLots, ns.PriceSource, ns.PriceSourceName
        local oSetParty = ComradeCraftDB.settings and ComradeCraftDB.settings.partySync
        ComradeCraftDB.foreverPeers, ComradeCraftDB.foreverPriceSketch = {}, {}
        ComradeCraftDB.ahPrices, ComradeCraftDB.ahLots = {}, {}
        ns.PriceSource, ns.PriceSourceName = nil, nil
        assert(ns.ForeverDB.PartySyncOn() == true, "partySync: default ON")
        ns.ForeverDB.SetPartySync(false)
        assert(ns.ForeverDB.PartySyncOn() == false, "partySync: toggle OFF")
        ns.ForeverDB.SetPartySync(true)
        -- 2 honest senders (< 3 quorum): rejected (nil).
        ns.ForeverDB.OnRemote("p1", { ps = { [2589] = { 100, 50 } } }, "Honest1-Realm")
        ns.ForeverDB.OnRemote("p2", { ps = { [2589] = { 100, 50 } } }, "Honest2-Realm")
        assert(ns.ForeverDB.SketchPrice(2589) == nil, "price sketch: <3 senders must not activate")
        -- 3 honest senders + 1 attacker spoofing 9999999c -> trimmed interquartile median stays exact 100c (0c drift!).
        ns.ForeverDB.OnRemote("p3", { ps = { [2589] = { 100, 50 } } }, "Honest3-Realm")
        ns.ForeverDB.OnRemote("evil", { ps = { [2589] = { 9999999, 999999 } } }, "Spoofer-Realm")
        local spP, spN = ns.ForeverDB.SketchPrice(2589)
        local spR = ns.ForeverDB.SketchRate(2589)
        assert(spP == 100 and spN == 4, "price sketch: 9999999c spoof must cause 0c drift, got " .. tostring(spP))
        assert(spR == 5.0, "price sketch: trimmed velocity rate expected 5.0, got " .. tostring(spR))
        -- Fallback in Pricing.lua ONLY when no fresh (<6h) local AH scan exists.
        ns.DetectPriceSource()
        assert(ns.PriceSource and ns.PriceSource(2589) == 100, "pricing: falls back to P2P sketch when no local AH scan")
        assert(ns.RealmSoldPerDay(2589) == 5.0, "pricing: RealmSoldPerDay falls back to P2P sketch")
        ComradeCraftDB.ahPrices[2589] = { price = 135, t = time() - 60 } -- 1m old (< 6h) local scan wins!
        ns.ClearPriceMemo()
        assert(ns.PriceSource(2589) == 135, "pricing: fresh (<6h) local AH scan overrides P2P sketch")
        ComradeCraftDB.ahPrices[2589] = { price = 135, t = time() - (7 * 3600) } -- 7h old (> 6h) stale scan -> P2P sketch wins!
        ns.ClearPriceMemo()
        assert(ns.PriceSource(2589) == 100, "pricing: stale (>6h) local AH scan defers to fresh P2P sketch")
        -- Restore cleanly.
        ComradeCraftDB.foreverPeers, ComradeCraftDB.foreverPriceSketch = oPeersF, oSketchF
        ComradeCraftDB.ahPrices, ComradeCraftDB.ahLots = oAhP, oLotsF
        if ComradeCraftDB.settings then ComradeCraftDB.settings.partySync = oSetParty end
        ns.DetectPriceSource()
        ns.PriceSource, ns.PriceSourceName = oPSF, oPNF

        -- G. WoW Forever 1.60.1 deployable single-use profession stations (Iron Oven & all 11 focuses).
        local oPSG = ns.PriceSource
        local stPrices = { [13760] = 431, [4603] = 200, [13759] = 500, [159] = 5, [279982] = 6900 }
        ns.PriceSource = function(id) return stPrices[id] end
        ns.ClearPriceMemo()
        -- 1. All 11 Forever deployable focuses map cleanly & ObserveStation never saves them as permanent map spots.
        local expectedDeploy = {
          [663] = 279990, [2248] = 279970, [2249] = 279941, [2250] = 279943, [2257] = 279982,
          [2259] = 279952, [2261] = 279955, [2264] = 279945, [2265] = 279959, [2266] = 279987, [2267] = 279989,
        }
        for fid, iid in pairs(expectedDeploy) do
          assert(ns.StationDeployItem(fid) == iid, "deployable station map mismatch for focus " .. fid)
          assert(ns.DEPLOYABLE_STATION_ITEMS[iid] == fid, "reverse deployable station map mismatch for item " .. iid)
        end
        assert(ns.StationDeployItem(4) == nil and ns.StationDeployItem(1) == nil, "Cooking Fire & Anvil are not deployables")
        local oStations = ComradeCraftDB.stations
        ComradeCraftDB.stations = {}
        ns.ObserveStation(18244) -- Poached Sunscale Salmon (Iron Oven 2257)
        assert(not ComradeCraftDB.stations[2257], "ObserveStation must never save deployable Iron Oven as permanent spot")
        ComradeCraftDB.stations = oStations

        -- 2a. Cooking 290->295 with 10x Raw Sunscale Salmon + 20x Spotted Yellowtail, 0x Iron Oven (69s at AH).
        --     Both 'simple' and 'cheap' pick Spotted Yellowtail (18238, free Cooking Fire) over Poached Sunscale Salmon (18244).
        local knownCook = { [18244] = true, [18238] = true }
        local bagsNoOven = { [13760] = 10, [4603] = 20 }
        for _, mode in ipairs({ "simple", "cheap" }) do
          local gNo, rNo, pNo = ns.ComputeNeeds(290, 295, knownCook, knownCook, bagsNoOven, {}, mode, bagsNoOven)
          assert(rNo == 295 and #pNo == 1 and pNo[1].spell == 18238,
            "deployable (" .. mode .. "): without Iron Oven, must pick Spotted Yellowtail (18238), got " .. tostring(pNo[1] and pNo[1].spell))
          assert(not gNo[279982], "deployable (" .. mode .. "): must not add Iron Oven when avoiding it")
        end

        -- 2b. Exact user screenshot band (Cooking 297->300): Nightfin Soup (18243, free fire, 5s mats) vs
        --     Poached Sunscale Salmon (18244, 10x fish in bags, 0x Iron Oven @ 69s) -> Nightfin Soup wins (~18s < 69s)!
        local known297 = { [18244] = true, [18243] = true }
        for _, mode in ipairs({ "simple", "cheap" }) do
          local gN, rN, pN = ns.ComputeNeeds(297, 300, known297, known297, bagsNoOven, {}, mode, bagsNoOven)
          assert(rN == 300 and #pN == 1 and pN[1].spell == 18243,
            "deployable 297 (" .. mode .. "): without Iron Oven, Nightfin Soup (18243) must beat 69s Iron Oven, got " .. tostring(pN[1] and pN[1].spell))
        end

        -- 3. With 1x Iron Oven (279982) already in bags: StationBuyCost == 0, Poached Sunscale Salmon (18244)
        --    wins cleanly at 297->300 using the fish already in bags (0c outlay)!
        local bagsWithOven = { [13760] = 10, [4603] = 20, [279982] = 1 }
        assert(ns.StationBuyCost(2257, bagsWithOven) == 0, "owned Iron Oven costs 0c")
        assert(ns.MissingStationItem({ bags = bagsWithOven }, 18244) == nil, "owned Iron Oven not missing")
        local gOwn, rOwn, pOwn = ns.ComputeNeeds(297, 300, known297, known297, bagsWithOven, {}, "cheap", bagsWithOven)
        assert(rOwn == 300 and #pOwn == 1 and pOwn[1].spell == 18244,
          "deployable: with Iron Oven in bags, Poached Sunscale Salmon (18244) wins at 297->300, got " .. tostring(pOwn[1] and pOwn[1].spell))

        -- 4. When Poached Sunscale Salmon is the ONLY known recipe (0x Iron Oven):
        --    - ComputeNeeds adds 1x Iron Oven (279982) to gross shopping list
        --    - CraftQueue flags missingStation = 279982, NextCraft blocks instead of offering Craft Next
        --    - Alerts.CheckMats() suppresses the false "Your bags hold everything" alert!
        --    - DescribeNeed shows deployable station text instead of "Location not known yet"
        local knownOnlySalmon = { [18244] = true }
        local gOnly, rOnly, pOnly, iOnly = ns.ComputeNeeds(297, 300, knownOnlySalmon, knownOnlySalmon, bagsNoOven, {}, "simple", bagsNoOven)
        assert(rOnly == 300 and gOnly[279982] == 1, "deployable: sole Iron Oven route must add 1x Iron Oven (279982) to gross")
        local cookChar = {
          bags = bagsNoOven, bank = {}, mail = {},
          professions = { Cooking = { skillLine = 185, rank = 297, max = 300 } },
          known = { [185] = knownOnlySalmon },
          needs = { [185] = { plan = pOnly, gross = gOnly, items = { [279982] = 1 }, have = { [13760] = 10 }, reached = rOnly, target = 300, mode = "simple", info = iOnly } },
        }
        local dCook = ns.DescribeNeed(cookChar.professions.Cooking, cookChar, true)
        local sawDeployText = false
        for _, st in ipairs(dCook.steps or {}) do
          for _, e in ipairs(st.entries or {}) do
            if e.kind == "station" and e.focus == 2257 and e.detail and e.detail:find("deployable", 1, true) then
              sawDeployText = true
            end
          end
        end
        assert(sawDeployText, "deployable: DescribeNeed must describe Iron Oven as single-use deployable")
        local qCook = ns.CraftQueue(cookChar, cookChar.professions.Cooking, "step", dCook)
        assert(#qCook == 1 and qCook[1].missingStation == 279982 and qCook[1].missingFocus == 2257,
          "deployable: CraftQueue must flag missing Iron Oven")
        local nxtCook, blkCook = ns.NextCraft(qCook)
        assert(nxtCook == nil and blkCook and blkCook.missingStation == 279982,
          "deployable: NextCraft must block when Iron Oven is missing")
        local logBefore = #__log
        local oMe = ComradeCraftDB.chars[ns.CharKey()]
        ComradeCraftDB.chars[ns.CharKey()] = cookChar
        ns.Alerts.CheckMats()
        ComradeCraftDB.chars[ns.CharKey()] = oMe
        local emittedFalseReady = false
        for li = logBefore + 1, #__log do
          if __log[li]:find("Your bags hold everything", 1, true) then emittedFalseReady = true end
        end
        assert(not emittedFalseReady, "deployable: Alerts.CheckMats must NOT claim bags hold everything when Iron Oven is missing!")
        ns.PriceSource = oPSG
        ns.ClearPriceMemo()
      end)() end

      -- Log: commands and their output are kept, colors stripped; errors logged then re-raised.
      local log = ComradeCraftDB.log
      local joined = table.concat(log, " / ")
      assert(joined:find("> /comrade stats", 1, true), "log: command line")
      assert(joined:find("crafts recorded", 1, true), "log: output line")
      assert(not joined:find("|c", 1, true), "log: color codes stripped")
      ns.commands.boom = function() error("kaboom") end
      local ok = pcall(SlashCmdList.COMRADECRAFT, "boom")
      assert(not ok, "log: error must be re-raised")
      assert(log[#log]:find("ERROR", 1, true) and log[#log]:find("kaboom", 1, true), "log: error line")

      -- v0.9.0 standalone engines + Zone Radar options & anti-spam filter (wrapped to avoid 200-local Lua 5.1 cap)
      do (function()
        assert(type(ns.CanariHotfix) == "table" and type(ns.CanariHotfix.IsVendorFloorQuarantined) == "function", "v0.9.0: CanariHotfix loaded")
        assert(type(ns.GalloMultiHop) == "table" and type(ns.GalloMultiHop.Solve) == "function", "v0.9.0: GalloMultiHop loaded")
        assert(type(ns.HyperFlowBOM) == "table" and type(ns.EngineBridge) == "table", "v0.9.0: HyperFlowBOM & EngineBridge loaded")
        local sol = ns.GalloMultiHop.Solve({
          recipes = {},
          books111 = { [10938] = 500, [10939] = 3000 }, -- 3x Lesser Magic (1500c) < 1x Greater Magic (3000c)
          vendorBuy = {},
        })
        local minC, hops = ns.GalloMultiHop.QueryMinCost(10939)
        assert(sol and minC == 1500 and hops >= 1, "v0.9.0: Gallo 3:1 essence fold saves 50%")

        assert(ns.ZoneRadar.Enabled() == true and ns.ZoneRadar.FriendsOn() == true, "v0.9.0: ZoneRadar defaults ON")
        ns.ZoneRadar.SetEnabled(false)
        assert(ns.ZoneRadar.Enabled() == false and not ns.Alerts.On("zone"), "v0.9.0: ZoneRadar toggle syncs alerts")
        ns.ZoneRadar.SetEnabled(true)
        assert(ns.ZoneRadar.Enabled() == true and ns.Alerts.On("zone"), "v0.9.0: ZoneRadar re-enabled")
        -- Idle friend Cooking (L35, rank 5/75) must NOT spam ZoneRadar ForeverDB vendor alerts
        local oldPeer = ComradeCraftDB.peers["IdleCookFriend-Realm"]
        ComradeCraftDB.peers["IdleCookFriend-Realm"] = {
          included = true,
          chars = {
            ["IdleCookFriend-Realm"] = {
              peer = "IdleCookFriend-Realm", class = "WARRIOR", level = 35,
              professions = { Cooking = { skillLine = 185, rank = 5, max = 75 } },
              known = { [185] = {} },
            },
          },
        }
        ComradeCraftDB.foreverDB = ComradeCraftDB.foreverDB or {}
        ComradeCraftDB.foreverDB.vendors = ComradeCraftDB.foreverDB.vendors or {}
        ComradeCraftDB.foreverDB.vendors[2697] = { npc = 99991, name = "Test Cook Vendor", map = 1429, x = 50, y = 50 } -- Recipe: Goretusk Liver Pie (Cooking 55)
        ns.ZoneRadar.Invalidate()
        local zh = ns.ZoneRadar.Scan(1429)
        local sawIdleCook = false
        for _, h in ipairs(zh) do if h.item == 2697 and tostring(h.who):find("IdleCookFriend", 1, true) then sawIdleCook = true end end
        assert(not sawIdleCook, "v0.9.0: idle friend Cooking must not spam ZoneRadar")
        ComradeCraftDB.peers["IdleCookFriend-Realm"] = oldPeer
        if ComradeCraftDB.foreverDB and ComradeCraftDB.foreverDB.vendors then ComradeCraftDB.foreverDB.vendors[2697] = nil end
        -- Dual colon/dot-safe shared _G.ComradeAHThrottle contract
        local th = ns.EnsureAHThrottle()
        th.BeginQuery("external_owned", 0, 1000)
        assert(th.inFlightOwner == "external_owned", "v0.9.0: dot BeginQuery works")
        th.Yield(8.0, 1000)
        assert(th.yieldUntil >= 1008, "v0.9.0: dot Yield works")
        th.EndQuery("external_owned", 0, 1001)
        assert(th.inFlightOwner == nil, "v0.9.0: dot EndQuery works")
        th:BeginQuery("ComradeCraft", 2589, 1002)
        assert(th.inFlightOwner == "ComradeCraft" and th.inFlightItem == 2589, "v0.9.0: colon BeginQuery works")
        th:EndQuery("ComradeCraft", 2589, 1003)
        th.yieldUntil, th.lastQueryAt = 0, 0
      end)() end

      -- Audit 2026-12-15 N1: a pending add matches only the authenticated sender, and only for 7 days.
      do (function()
        local Sync, db = ns.Sync, ComradeCraftDB
        local savedPending, savedTransport = db.pendingAdd, Sync.transport
        Sync.transport = function() end
        local function Hello(id, sender, chars)
          Sync.OnMessage(Sync.Encode({ t = "H", v = Sync.PROTO, id = id, c = chars or {} }), "WHISPER", sender)
          return db.peers[id]
        end
        local summary = { ["Friendo-Realm"] = { u = 1, cl = "MAGE", lv = 20, p = {} } }
        db.pendingAdd = { friendo = { name = "Friendo", t = time() } }
        local evil = Hello("n1evil", "Mallory", summary)
        assert(evil and not evil.included, "N1: stranger listing a pending name in its HELLO chars is not included")
        assert(db.pendingAdd.friendo, "N1: stranger HELLO leaves the pending invite in place")
        local good = Hello("n1good", "Friendo", summary)
        assert(good and good.included, "N1: the invited player answering is included")
        db.pendingAdd = { friendo = { name = "Friendo", t = time() - 8 * 86400 } }
        local stale = Hello("n1stale", "Friendo", summary)
        assert(stale and not stale.included, "N1: a pending invite older than 7 days does not auto-include")
        for _, id in ipairs({ "n1evil", "n1good", "n1stale" }) do db.peers[id] = nil end
        for k, r in pairs(db.remote) do if r.peer == "n1good" then db.remote[k] = nil end end
        db.pendingAdd, Sync.transport = savedPending, savedTransport
      end)() end

      -- Audit 2026-12-15 N1b: a first-name-only invite never auto-includes someone who merely shares it.
      do (function()
        local Sync, db = ns.Sync, ComradeCraftDB
        local savedPending, savedTransport = db.pendingAdd, Sync.transport
        local o = { IsInGuild, GetNumGuildMembers, GetGuildRosterInfo }
        local targets = {}
        Sync.transport = function(_, dist, target) if dist == "WHISPER" then targets[#targets + 1] = target end end
        local function Hello(id, sender)
          Sync.OnMessage(Sync.Encode({ t = "H", v = Sync.PROTO, id = id, c = {} }), "WHISPER", sender)
          return db.peers[id]
        end
        db.pendingAdd = { quorra = { name = "Quorra", t = time() } }
        local other = Hello("n1b_other", "Quorra Smith")
        assert(other and not other.included, "N1b(a): bare pending Quorra does not include sender Quorra Smith")
        assert(other.asked, "N1b(a): Quorra Smith is shown as asking to join")
        assert(db.pendingAdd.quorra, "N1b(a): the bare pending invite stays in place")
        db.pendingAdd = { ["quorra jenkins"] = { name = "Quorra Jenkins", t = time() } }
        local same = Hello("n1b_same", "Quorra Jenkins")
        assert(same and same.included and not db.pendingAdd["quorra jenkins"], "N1b(b): exact invited name is included")
        db.peers.n1b_same, db.peers.n1b_other = nil, nil
        for k, r in pairs(db.remote) do if r.peer == "n1b_same" then db.remote[k] = nil end end
        -- (c) resolve a bare first name only from one guild-mate; two guild-mates keep it bare.
        local roster = { "Quorra Moon-Realm" }
        IsInGuild = function() return true end
        GetNumGuildMembers = function() return #roster end
        GetGuildRosterInfo = function(i) return roster[i], nil, nil, nil, nil, nil, nil, nil, true, nil, "MAGE" end
        db.pendingAdd, targets = {}, {}
        assert(Sync.AddByName("Quorra"), "N1b(c): add by first name")
        assert(db.pendingAdd["quorra moon"] and db.pendingAdd["quorra moon"].name == "Quorra Moon"
          and targets[#targets] == "Quorra Moon", "N1b(c): one guild-mate Quorra Moon resolves the bare name")
        roster = { "Quorra Moon-Realm", "Quorra Star-Realm" }
        db.pendingAdd, targets = {}, {}
        assert(Sync.AddByName("Quorra"), "N1b(c2): add by first name")
        assert(db.pendingAdd.quorra and db.pendingAdd.quorra.name == "Quorra" and targets[#targets] == "Quorra",
          "N1b(c2): two guild-mates named Quorra keep the bare name")
        -- (d) a specific player (target, quick list, right-click) is never swapped for a namesake guild-mate.
        roster = { "Quorra Moon-Realm" }
        db.pendingAdd, targets = {}, {}
        assert(Sync.AddByName("Quorra", true), "N1b(d): add a specific player by bare name")
        assert(db.pendingAdd.quorra and db.pendingAdd.quorra.name == "Quorra" and targets[#targets] == "Quorra",
          "N1b(d): a specific player's bare name is not resolved to guild-mate Quorra Moon")
        -- (e) a stranger stub (it sent us a HELLO) is neither included nor used to resolve the name.
        IsInGuild = function() return false end
        db.pendingAdd = {}
        assert(Hello("n1b_other", "Quorra Smith") and not db.peers.n1b_other.included, "N1b(e): stub setup")
        assert(Sync.AddByName("Quorra"), "N1b(e): add by first name")
        assert(not db.peers.n1b_other.included, "N1b(e): stranger stub Quorra Smith is not included by a bare add")
        assert(db.pendingAdd.quorra and db.pendingAdd.quorra.name == "Quorra", "N1b(e): a stub is not a resolver source")
        -- (f) accepting the namesake by hand settles the bare invite; an exact invite to someone else stays.
        db.pendingAdd = {
          quorra = { name = "Quorra", t = time() },
          ["quorra jenkins"] = { name = "Quorra Jenkins", t = time() },
        }
        Sync.Include("n1b_other")
        assert(db.peers.n1b_other.included, "N1b(f): accepted by hand")
        assert(not db.pendingAdd.quorra, "N1b(f): the bare invite she answered is settled, not whispered at every login")
        assert(db.pendingAdd["quorra jenkins"], "N1b(f): an exact invite to another player stays pending")
        db.peers.n1b_other = nil
        IsInGuild, GetNumGuildMembers, GetGuildRosterInfo = o[1], o[2], o[3]
        db.pendingAdd, Sync.transport = savedPending, savedTransport
      end)() end

      -- Audit 2026-12-15 N11: one "R" with a repeated or oversized key list sends each record once, capped.
      do (function()
        local Sync, db = ns.Sync, ComradeCraftDB
        local me = db.chars[ns.CharKey()]
        local savedTransport, savedShared = Sync.transport, me.shared
        local dSent = 0
        Sync.transport = function(txt)
          local m = Sync.Decode(txt)
          if m and m.t == "D" then dSent = dSent + 1 end
        end
        me.shared = true
        db.peers.n11p = { included = true, name = "Pal", names = { Pal = true }, chars = {} }
        db.peers.n11o = { included = true, name = "Orig", names = { Orig = true }, chars = {} }
        local k = {}
        for i = 1, 200 do k[i] = ns.CharKey() end
        Sync.OnMessage(Sync.Encode({ t = "R", v = Sync.PROTO, id = "n11p", k = k }), "WHISPER", "Pal")
        assert(dSent == 1, "N11: repeated key in R sends the record once, got " .. dSent)
        local own = {}
        for i = 1, 60 do
          own[i] = "N11Own" .. i .. "-Realm"
          db.chars[own[i]] = { class = "MAGE", level = 10, shared = true, updated = 100 }
        end
        dSent = 0
        Sync.OnMessage(Sync.Encode({ t = "R", v = Sync.PROTO, id = "n11p", k = own }), "WHISPER", "Pal")
        for i = 1, 60 do db.chars[own[i]] = nil end
        assert(dSent == 50, "N11: own-record requests capped at 50, got " .. dSent)
        local rk = {}
        for i = 1, 60 do
          local key = "N11Char" .. i .. "-Realm"
          db.remote[key] = { peer = "n11o", class = "MAGE", level = 10, updated = 100 }
          rk[#rk + 1] = { p = "n11o", k = key }
          rk[#rk + 1] = { p = "n11o", k = key }
        end
        dSent = 0
        Sync.OnMessage(Sync.Encode({ t = "R", v = Sync.PROTO, id = "n11p", rk = rk }), "WHISPER", "Pal")
        assert(dSent == 50, "N11: relay requests deduped and capped at 50 records, got " .. dSent)
        for i = 1, 60 do db.remote["N11Char" .. i .. "-Realm"] = nil end
        db.peers.n11p, db.peers.n11o = nil, nil
        Sync.transport, me.shared = savedTransport, savedShared
      end)() end

      -- Audit 2026-12-15 N12: a peer-supplied crdt table is never merged into SavedVariables.
      do (function()
        local Sync, db = ns.Sync, ComradeCraftDB
        local savedTransport, savedState = Sync.transport, db.crdtState
        Sync.transport = function() end
        db.crdtState = nil
        db.peers.n12p = { included = true, name = "Crdt", names = { Crdt = true },
          chars = { ["CrdtAlt-Realm"] = { u = 1, p = {} } } }
        Sync.OnMessage(Sync.Encode({ t = "D", v = Sync.PROTO, id = "n12p", key = "CrdtAlt-Realm",
          rec = { class = "MAGE", level = 10, updated = 100, owned = { [2589] = 1 }, professions = {}, known = {} },
          crdt = { clock = 5, entries = { junk = { value = "x", ts = 5, node = "evil" } } } }), "WHISPER", "Crdt")
        assert(db.remote["CrdtAlt-Realm"] and db.remote["CrdtAlt-Realm"].peer == "n12p", "N12: the D record itself is stored")
        assert(db.crdtState == nil, "N12: peer crdt payload is not merged into db.crdtState")
        db.remote["CrdtAlt-Realm"], db.peers.n12p = nil, nil
        Sync.transport, db.crdtState = savedTransport, savedState
      end)() end

      -- Audit 2026-12-15 N9: GuildOrders validates every incoming field and caps stored orders.
      do (function()
        local GO, db = ns.GuildOrders, ComradeCraftDB
        local savedGO, savedOn, savedReq, savedTr = db.guildOrders, db.settings.guildOrders, GO.requireGuild, GO.transport
        db.guildOrders = nil
        GO.SetEnabled(true)
        GO.requireGuild = false
        local wire
        GO.transport = function(t) wire = t return true end
        local own = GO.PostOrder(2963, { qty = 2, tipCopper = 500, now = 1000, buyer = "Buyer-Realm" })
        assert(own and wire, "N9: PostOrder broadcasts a wire")
        db.guildOrders.orders[own.id] = nil
        local okRT = GO.OnMessage(wire, "GUILD", "Buyer", { now = 1001 })
        assert(okRT and GO.GetOrder(own.id) and GO.GetOrder(own.id).qty == 2, "N9: a real PostOrder wire is accepted")
        local function Feed(msg, now)
          local base = { v = 1, op = "POST", id = "n9", buyer = "B-Realm", spell = 2963, item = 0, qty = 1, tip = 0,
            matCost = 0, matsMode = "crafter", status = "OPEN", claimExp = 0, ts = 1, node = "B-Realm", created = 0 }
          for k, v in pairs(msg) do base[k] = v end
          local ok, res = pcall(GO.OnMessage, ns.Sync.Encode(base), "GUILD", "B", { now = now or 2000 })
          return ok, res
        end
        local ok1, r1 = Feed({ id = "n9s", spell = "abc" })
        assert(ok1 and r1 == false and not GO.GetOrder("n9s"), "N9: string spell dropped without a Lua error")
        local ok2, r2 = Feed({ id = "n9t", ts = "zz" })
        assert(ok2 and r2 == false and not GO.GetOrder("n9t"), "N9: string ts dropped without a Lua error")
        local ok3, r3 = Feed({ id = string.rep("x", 100) })
        assert(ok3 and r3 == false and not GO.GetOrder(string.rep("x", 100)), "N9: over-long id dropped")
        local ok4, r4 = Feed({ id = { 1 } })
        assert(ok4 and r4 == false, "N9: table id dropped")
        local ok5, r5 = Feed({ id = "n9q", qty = 1e9 })
        assert(ok5 and r5 == false and not GO.GetOrder("n9q"), "N9: out-of-range qty dropped")
        local ok6, r6 = Feed({ id = "n9b", buyer = { "x" } })
        assert(ok6 and r6 == false and not GO.GetOrder("n9b"), "N9: non-string buyer dropped")
        for i = 1, 250 do Feed({ id = "n9c" .. i }, 3000 + i) end
        local n = 0
        for _ in pairs(db.guildOrders.orders) do n = n + 1 end
        assert(n == 200, "N9: stored orders capped at 200, got " .. n)
        assert(GO.GetOrder("n9c250") and not GO.GetOrder("n9c1") and not GO.GetOrder(own.id), "N9: oldest orders evicted first")
        db.guildOrders, db.settings.guildOrders, GO.requireGuild, GO.transport = savedGO, savedOn, savedReq, savedTr
      end)() end

      -- Audit 2026-12-15 C4: inside a price-memo window IsBoP keeps false / true / nil on repeat lookups.
      do (function()
        local oGII = GetItemInfo
        GetItemInfo = function(id)
          if id == 99997 then return "BoP", "|Hitem:99997|h", 2, 20, 1, "", "", 1, "", 134400, 500, 0, 0, 1 end
          if id == 99996 then return nil end
          return oGII(id)
        end
        ns.BeginPriceMemo()
        local f1, f2 = ns.IsBoP(2589), ns.IsBoP(2589)
        local t1, t2 = ns.IsBoP(99997), ns.IsBoP(99997)
        local u1, u2 = ns.IsBoP(99996), ns.IsBoP(99996)
        ns.EndPriceMemo()
        GetItemInfo = oGII
        if ns.bindUnknown then ns.bindUnknown[99996] = nil end
        assert(f1 == false and f2 == false, "C4: memoized non-BoP stays false, got " .. tostring(f2))
        assert(t1 == true and t2 == true, "C4: memoized BoP stays true")
        assert(u1 == nil and u2 == nil, "C4: memoized unknown stays nil")
      end)() end

      -- Audit 2026-12-15 C1: "skip this recipe" and "Reset skipped" recompute the cached plan.
      do (function()
        local db, me = ComradeCraftDB, ns.CharData()
        local savedSel, savedTab, savedSkip = db.ui.sel, db.ui.tab, db.skippedLearn
        local wasShown = ComradeCraftFrame.shown
        db.skippedLearn = nil
        db.ui.sel, db.ui.tab = ns.CharKey(), "plan"
        ComradeCraftFrame:Show()
        ns.UpdateNeeds(me, true)
        ns.RefreshWindow()
        local hit = me.needs
        ns.UpdateNeeds(me)
        assert(me.needs == hit, "C1 precondition: an unforced update reuses the cached plan")
        local pool, step = ns.UI.pools.steps, nil
        for i = 1, pool.n or 0 do
          local s = pool[i]
          if s.own and s.entry and s.entry.kind == "learn" and s.entry.spell and ns.Recipes[s.entry.spell] then step = s break end
        end
        assert(step, "C1: own plan shows a learn step")
        local spell, before = step.entry.spell, me.needs
        step.scripts.OnClick(step, "RightButton")
        assert(db.skippedLearn and db.skippedLearn[spell], "C1: right-click marks the recipe skipped")
        assert(me.needs ~= before, "C1: skipping a recipe recomputes the plan")
        local reset
        for i = 1, ns.UI.pools.actionBtns.n or 0 do
          local b = ns.UI.pools.actionBtns[i]
          if b.shown and type(b.text) == "string" and b.text:find("^Reset skipped") then reset = b end
        end
        assert(reset and reset.fn, "C1: Reset skipped button shown")
        before = me.needs
        reset.fn()
        assert(not db.skippedLearn[spell] and me.needs ~= before, "C1: Reset skipped recomputes the plan")
        db.skippedLearn, db.ui.sel, db.ui.tab = savedSkip, savedSel, savedTab
        ns.UpdateNeeds(me, true)
        if not wasShown then ComradeCraftFrame:Hide() end
      end)() end

      -- Audit 2026-12-15 C2: wishlist add / quantity / pin / remove invalidate the current character's plan.
      do (function()
        local db, me = ComradeCraftDB, ns.CharData()
        local savedWl = db.wishlist
        db.wishlist = {}
        ns.UpdateNeeds(me, true)
        local hit = me.needs
        ns.UpdateNeeds(me)
        assert(me.needs == hit and not me.needs[0], "C2 precondition: warm cache, no wishlist needs")
        local e = { id = "c2", char = ns.CharKey(), spell = 2963, item = 2996, qty = 2, pinned = true, created = 1 }
        db.wishlist[1] = e
        ns.UpdateNeeds(me)
        assert(me.needs[0] and me.needs[0].gross[2589] == 4, "C2: added wishlist entry reaches needs[0]")
        e.qty = 20
        ns.UpdateNeeds(me)
        assert(me.needs[0] and me.needs[0].gross[2589] == 40, "C2: wishlist quantity change recomputes needs[0]")
        local before = me.needs
        e.pinned = false
        ns.UpdateNeeds(me)
        assert(me.needs ~= before, "C2: wishlist pin change recomputes the plan")
        table.remove(db.wishlist, 1)
        ns.UpdateNeeds(me)
        assert(not me.needs[0], "C2: removed wishlist entry leaves needs[0]")
        db.wishlist = savedWl
        ns.UpdateNeeds(me, true)
      end)() end

      assert(#__errors == 0, "event handler errors: " .. table.concat(__errors, " / "))
      local n = 0 for _ in pairs(ns.Recipes) do n = n + 1 end
      return n
    end""")
    try:
        n = run(ns)
        with open(os.path.join(ROOT, "tools", "check_consensus.lua"), encoding="utf-8") as tests:
            consensus_cases = lua.execute(tests.read(), ns, name="@tools/check_consensus.lua")
        with open(os.path.join(ROOT, "tools", "check_audit.lua"), encoding="utf-8") as tests:
            audit_cases = lua.execute(tests.read(), ns, name="@tools/check_audit.lua")
        live_ah_lua = None
        tel_path = os.environ.get("COMRADECRAFT_TELEMETRY_JSON") or os.path.join(ROOT, "tools", "fixtures", "live_telemetry.json")
        if tel_path and os.path.exists(tel_path):
            tel = json.load(open(tel_path, encoding="utf-8"))
            lah_src = tel.get("liveAH", {})
            live_ah_lua = lua.table()
            for hid in ("111", "117"):
                hmap = lah_src.get(hid)
                if isinstance(hmap, dict) and hmap:
                    ht = lua.table()
                    for k, v in hmap.items():
                        if not isinstance(v, dict) or not v.get("p1"):
                            continue
                        e = lua.table(p1=v["p1"], q1=v.get("q1", 1), p2=v.get("p2", v["p1"]), qty=v.get("qty", 1))
                        if isinstance(v.get("levels"), list) and v["levels"]:
                            lvs = lua.table()
                            for idx, lv in enumerate(v["levels"], 1):
                                lvs[idx] = lua.table(price=lv["price"], qty=lv["qty"])
                            e["levels"] = lvs
                        try:
                            ht[int(k)] = e
                        except ValueError:
                            ht[k] = e
                    live_ah_lua[int(hid)] = ht
        with open(os.path.join(ROOT, "tools", "check_solver.lua"), encoding="utf-8") as tests:
            solver_cases, bench = lua.execute(tests.read(), ns, live_ah_lua, name="@tools/check_solver.lua")
    except lupa.LuaError as e:
        print(f"RUN {e}")
        return 1
    print(f"OK: {len(files)} files, {n} recipes, smoke test passed, {consensus_cases} consensus migration cases passed, {audit_cases} audit regression cases passed, {solver_cases} solver cases passed (Tailoring 1->231: {bench['pathMs']:.1f}ms, gross {bench['grossGold']:.2f}g, liq {bench['liqGold']:.2f}g [AH {bench['liqAHGold']:.2f}g / DE {bench['liqDEGold']:.2f}g / vend {bench['liqVendGold']:.2f}g], net {bench['netGold']:.2f}g; Mooncloth @0.89 exit={bench['mcCouponGold']:.2f}g/d -> simple {bench['simpleDays']:.2f}d | swap+time {bench['swapTimeDays']:.2f}d | fresh L35 {bench['freshPaybackDays']:.1f}d [DO NOT ROLL]; Bolt q*={bench['boltQStar']})")
    for m in lua.globals().__log.values():
        print("  chat:", re.sub(r"\|c\w{8}|\|r", "", m))
    return 0


if __name__ == "__main__":
    sys.exit(main())
