-- Regression suite for v0.5.2 audit fixes (SV v2 migration, Forever names/sync, crashes, data integrity).
-- Run from tools/check_lua.py with its loaded addon and WoW stubs.
local ns = ...

local savedDB = ComradeCraftDB
local savedRecipes = ns.Recipes
local savedTime = time
local savedPS, savedPSName = ns.PriceSource, ns.PriceSourceName
local savedUnitName, savedUnitNameUnmod, savedUnitClass = UnitName, UnitNameUnmodified, UnitClass
local savedGetRealm, savedGetProf, savedGetProfInfo = GetRealmName, GetProfessions, GetProfessionInfo
local savedCContainer, savedTomTom = C_Container, TomTom
local savedOpenChat, savedSendTell = ChatFrame_OpenChat, ChatFrame_SendTell
local savedTimer = C_Timer

local failures, count = {}, 0

local function Restore()
  ComradeCraftDB = savedDB
  ns.Recipes = savedRecipes
  time = savedTime
  ns.PriceSource, ns.PriceSourceName = savedPS, savedPSName
  UnitName, UnitNameUnmodified, UnitClass = savedUnitName, savedUnitNameUnmod, savedUnitClass
  GetRealmName, GetProfessions, GetProfessionInfo = savedGetRealm, savedGetProf, savedGetProfInfo
  C_Container, TomTom = savedCContainer, savedTomTom
  ChatFrame_OpenChat, ChatFrame_SendTell = savedOpenChat, savedSendTell
  C_Timer = savedTimer
  if ns.ResetRealmCache then ns.ResetRealmCache() end
  if ns.InvalidateAllChars then ns.InvalidateAllChars() end
  if ns.InvalidateFullNameCache then ns.InvalidateFullNameCache() end
  if ns.ClearGiveCache then ns.ClearGiveCache() end
end

local function Case(name, fn)
  local startErrs = #__errors
  local ok, err = pcall(fn)
  Restore()
  if #__errors > startErrs then ok, err = false, table.concat(__errors, " / ", startErrs + 1) end
  if not ok then failures[#failures + 1] = name .. ": " .. tostring(err) end
  count = count + 1
end

-- 1. SV v2 migration: resets polluted fullNames & capped skillups, cleans offline needs & strips need.alts.
Case("SV v2 migration cleans polluted fullNames and skillups", function()
  ComradeCraftDB = {
    version = 1,
    accountId = "acct-self",
    chars = {
      ["Dorin Mage-Realm"] = {
        class = "MAGE", level = 60, updated = 100,
        professions = { Tailoring = { skillLine = 197, rank = 100, max = 150 } },
        needs = {
          [197] = {
            name = "Tailoring", items = {}, gross = {}, plan = {}, reached = 150, target = 150,
            alts = { { mode = "profit" } },
          },
          [333] = { name = "BrokenOld" }, -- missing items/gross/plan
        },
      },
    },
    remote = {
      ["Bob-Realm"] = { peer = "p-included", class = "WARRIOR", updated = 50 },
      ["Ghost-Realm"] = { peer = "p-excluded", class = "ROGUE", updated = 50 },
    },
    peers = {
      ["p-included"] = { included = true, name = "Bob Smith", names = { ["Bob Smith"] = true }, chars = {} },
      ["p-excluded"] = { included = false, name = "Ghost", chars = { ["Ghost-Realm"] = { u = 50 } } },
    },
    fullNames = {
      stranger = "Stranger Danger",
      dorin = "Dorin Impostor", -- conflicts with local Dorin Mage
      bob = "Bob Smith",    -- valid included peer
    },
    skillups = { raw = { { spell = 1 } }, colors = { orange = { n = 100, gained = 0, expected = 100 } } },
  }
  UnitName = function() return "Dorin", "Mage" end
  UnitNameUnmodified = function() return "Dorin", "Mage" end
  UnitClass = function() return "Mage", "MAGE" end
  GetRealmName = function() return "Realm" end
  ns.handlers.ADDON_LOADED("ComradeCraft")
  assert(ComradeCraftDB.version == 2, "version bumped to 2")
  assert(ComradeCraftDB.fullNames.stranger == nil, "stranger purged from fullNames")
  assert(ComradeCraftDB.fullNames.dorin == nil, "conflicting dorin purged from fullNames")
  assert(ComradeCraftDB.fullNames.bob == "Bob Smith", "valid peer bob preserved")
  assert(not next(ComradeCraftDB.skillups.colors), "poisoned skillups.colors reset on v2")
  assert(ComradeCraftDB.remote["Ghost-Realm"] == nil, "excluded peer remote record dropped")
  assert(ComradeCraftDB.chars["Dorin Mage-Realm"].needs[197].alts == nil, "persisted need.alts stripped")
  assert(ComradeCraftDB.chars["Dorin Mage-Realm"].needs[333] == nil, "malformed old need removed")
end)

-- 2. RememberFullName never overwrites existing or ambiguous first names.
Case("RememberFullName ambiguity guard", function()
  ComradeCraftDB = { chars = { ["Dorin Mage-Realm"] = { class = "MAGE" }, ["Dorin Priest-Realm"] = { class = "PRIEST" } }, fullNames = {} }
  ns.RememberFullName("Dorin Mage")
  assert(ComradeCraftDB.fullNames.dorin == nil, "ambiguous local first name not stored")
  ns.RememberFullName("Mira Jenkins")
  assert(ComradeCraftDB.fullNames.mira == "Mira Jenkins", "unique full name stored")
  ns.RememberFullName("Mira Stranger")
  assert(ComradeCraftDB.fullNames.mira == "Mira Jenkins", "existing full name never overwritten")
end)

-- 3. CleanBrokenCharKeys never hijacks local alt using C_FriendList.
Case("CleanBrokenCharKeys ignores friends list", function()
  local savedFL = C_FriendList
  C_FriendList = {
    GetNumFriends = function() return 1 end,
    GetFriendInfoByIndex = function() return { name = "Alex Jenkins", connected = true } end,
  }
  ComradeCraftDB = {
    version = 2,
    chars = {
      ["Hero One-Realm"] = { class = "MAGE", level = 60, updated = 200 },
      ["Alex-Realm"] = { class = "MAGE", level = 20, updated = 100 },
    },
    remote = {
      ["Alex Jenkins-Realm"] = { peer = "p1", class = "WARRIOR", updated = 150 },
    },
    peers = { p1 = { included = true, name = "Alex Jenkins", names = { ["Alex Jenkins"] = true } } },
  }
  UnitName = function() return "Hero", "One" end
  UnitNameUnmodified = function() return "Hero", "One" end
  UnitClass = function() return "Mage", "MAGE" end
  GetRealmName = function() return "Realm" end
  __frame.onEvent(__frame, "PLAYER_LOGIN")
  C_FriendList = savedFL
  assert(ComradeCraftDB.chars["Alex-Realm"] ~= nil, "local alt not hijacked by friend name")
  assert(ComradeCraftDB.chars["Alex Jenkins-Realm"] == nil, "friend name not created in local chars")
  assert(ComradeCraftDB.remote["Alex Jenkins-Realm"] ~= nil, "real peer not purged from remote")
end)

-- 4. Directory.Whisper uses ChatFrame_SendTell on two-part names (spaces).
Case("Directory.Whisper handles two-part names", function()
  local opened, told = nil, nil
  ChatFrame_OpenChat = function(txt) opened = txt end
  ChatFrame_SendTell = function(who) told = who end
  ComradeCraftDB = {
    chars = {},
    peers = { p1 = { included = true, name = "Dorin Mage" } },
    directory = { ["Dorin Mage-Realm"] = { peer = "p1", name = "Dorin Mage", seen = time(), p = {}, r = {} } },
  }
  ns.Directory.Invalidate()
  ns.Directory.Whisper("Dorin Mage-Realm")
  assert(told == "Dorin Mage" and opened == nil, "SendTell used instead of broken /w split")
end)

-- 5. Sync: class-aware UpgradedKey + Mesh Sync refuses unshared zombie + AcceptAlt updates peer.name.
Case("Sync UpgradedKey class disambiguation, Mesh unshare guard, AcceptAlt", function()
  local chars = {
    ["Dorin Mage-Realm"] = { cl = "MAGE", u = 200 },
    ["Dorin Priest-Realm"] = { cl = "PRIEST", u = 200 },
  }
  assert(ns.Sync.UpgradedKey("Dorin-Realm", chars, {}, "MAGE") == "Dorin Mage-Realm", "UpgradedKey disambiguates by class")
  assert(ns.Sync.UpgradedKey("Dorin-Realm", chars, {}, "PRIEST") == "Dorin Priest-Realm", "UpgradedKey picks Priest")
  assert(ns.Sync.UpgradedKey("Dorin-Realm", chars, {}, nil) == nil, "ambiguous without class returns nil")

  -- AcceptAlt updates peer.name and sends HELLO to the new alt.
  local sent = {}
  local oldT = ns.Sync.transport
  ns.Sync.transport = function(txt, dist, target) sent[#sent + 1] = { dist = dist, target = target } end
  ComradeCraftDB = {
    accountId = "me-id",
    chars = { ["Me One-Realm"] = { shared = true, class = "MAGE", updated = 100 } },
    peers = { p1 = { included = true, name = "Old Alt", names = { ["Old Alt"] = true }, pendingAlt = "New Alt" } },
    remote = {},
  }
  ns.Sync.AcceptAlt("p1")
  ns.Sync.transport = oldT
  assert(ComradeCraftDB.peers.p1.name == "New Alt", "AcceptAlt updates peer.name")
  assert(ComradeCraftDB.peers.p1.names["New Alt"], "AcceptAlt binds new alt name")
  assert(#sent >= 1 and sent[1].target == "New Alt", "AcceptAlt sends HELLO to new alt")
end)

-- 6. SkillLog ignores crafts when profession is at cap (rank >= maxRank).
Case("SkillLog skips capped profession crafts", function()
  ComradeCraftDB = { chars = {}, skillups = { raw = {}, colors = {} } }
  GetProfessions = function() return 1 end
  GetProfessionInfo = function() return "Tailoring", 1, 300, 300, 0, 0, 197 end
  local cappedSpell
  for sp, r in pairs(ns.Recipes) do
    if r[1] == 197 and r[3] > 300 then cappedSpell = sp break end
  end
  assert(cappedSpell, "found recipe with grey > 300")
  ns.OnCraft(cappedSpell)
  ns.FinishPendingCraft(300)
  assert(#ComradeCraftDB.skillups.raw == 0, "capped craft at 300/300 not logged")
end)

-- 7. Pricing.ItemValue uses vendor buy price before inflated AH price.
Case("Pricing.ItemValue prefers vendor price over inflated AH", function()
  ns.PriceSource = function() return 20000 end -- 2g inflated AH listing
  local v = ns.ItemValue(2321) -- Fine Thread (vendor item)
  local p = ns.ItemPrices[2321]
  assert(p and p[2] > 0 and v == p[2], "ItemValue uses vendor price (" .. tostring(p and p[2]) .. "), got " .. tostring(v))
end)

-- 8. Wishlist ready keeps c.needs[0] so Surplus protects mats; reserved subtracted from Needs/Wishlist.
Case("Wishlist ready protects mats from Surplus and respects reserved", function()
  ComradeCraftDB = {
    version = 2,
    chars = {
      ["Test-Realm"] = {
        class = "MAGE", level = 60, updated = 100,
        bags = { [2589] = 20 }, -- 20 Linen Cloth
        professions = { Tailoring = { skillLine = 197, rank = 300, max = 300 } },
        known = { [197] = { [2963] = true } }, -- Bolt of Linen Cloth (2x 2589)
        reserved = { [2589] = { to = "Friend-Realm", qty = 10 } },
      },
    },
    wishlist = { { id = "w1", char = "Test-Realm", spell = 2963, item = 2996, qty = 5, pinned = true } },
  }
  ns.InvalidateAllChars()
  local c = ComradeCraftDB.chars["Test-Realm"]
  ns.UpdateNeeds(c)
  -- 20 Linen - 10 reserved = 10 left; Wishlist needs 10 (5x Bolt = 10 Linen) -> ready, missing=0, gross[2589]=10.
  assert(c.needs[0] ~= nil and c.needs[0].gross[2589] == 10, "ready Wishlist kept c.needs[0] with gross=10")
  assert(ns.Surplus(c, 2589) == 0, "Surplus is 0 (10 reserved + 10 for ready Wishlist)")
end)

-- 9. PairBalance preserves leftover Lesser Essences when splitting Greater -> Lesser.
Case("PairBalance keeps leftover Lesser after split", function()
  local hS, mS, sS, hB, mB, sB = ns.PairBalance(0, 1, 1, 0, 3)
  assert(hS == 1 and mS == 0 and sS == 2 and sB == 0, "1 Greater for 1 Lesser leaves 2 Lesser spare, got " .. tostring(sS))
end)

-- 10. Multi-yield sub-craft queues crafts (not output items) in CraftQueue.
Case("CraftQueue queues crafts for multi-yield sub-craft", function()
  -- Find a sub-craft with yield > 1 (e.g. Silver Contact 3973 yields 5)
  local subSpell = 3973
  assert(ns.Recipes[subSpell] and ns.Recipes[subSpell][6] == 5, "3973 yields 5")
  local mainSpell
  for sp, r in pairs(ns.Recipes) do
    if r[1] == 202 then
      for i = 1, #r[7], 2 do
        if r[7][i] == ns.Recipes[subSpell][5] then mainSpell = sp break end
      end
    end
    if mainSpell then break end
  end
  assert(mainSpell, "found recipe using Silver Contact")
  local c = {
    class = "MAGE", level = 60, bags = {}, bank = {}, mail = {},
    professions = { Engineering = { skillLine = 202, rank = 100, max = 150 } },
    known = { [202] = { [subSpell] = true, [mainSpell] = true } },
    needs = {
      [202] = {
        name = "Engineering", reached = 105, target = 150, items = {}, vendor = {}, gross = {}, have = {},
        plan = { { from = 100, to = 105, spell = mainSpell, crafts = 1, subs = { [subSpell] = 1 } } },
      },
    },
  }
  local q = ns.CraftQueue(c, c.professions.Engineering, "step")
  assert(q[1] and q[1].spell == subSpell and q[1].n == 1, "expected 1 craft of Silver Contact (not 5), got " .. tostring(q[1] and q[1].n))
end)

-- 11. RefreshTracker at rank cap with higher target does not crash (first.range nil).
Case("RefreshTracker handles rankCap step without crashing", function()
  local c = ComradeCraftDB and ComradeCraftDB.chars and ComradeCraftDB.chars[ns.CharKey()]
  if c then
    local savedNeeds, savedProfs, savedKnown, savedTargets = c.needs, c.professions, c.known, c.targets
    c.professions = { Tailoring = { skillLine = 197, rank = 150, max = 150 } }
    c.known = { [197] = { [2963] = true } }
    c.targets = { [197] = 225 }
    c.needs = {
      [197] = {
        name = "Tailoring", reached = 160, target = 225, cap = 150, rankCaps = { 150 },
        items = {}, vendor = {}, gross = {}, have = {},
        plan = { { from = 150, to = 160, spell = 2963, crafts = 10 } },
      },
    }
    ns.openLine = 197
    ns.RefreshTracker()
    local q = ns.CraftQueue(c, c.professions.Tailoring, "step")
    assert(q[1] and q[1].spell == 2963, "CraftQueue skipped rankCap step to reach craft step")
    c.needs, c.professions, c.known, c.targets = savedNeeds, savedProfs, savedKnown, savedTargets
  end
end)

-- 12. BANKFRAME_CLOSED does not wipe c.bank when GetContainerNumSlots(-1) still returns 24.
Case("BANKFRAME_CLOSED preserves saved c.bank", function()
  local c = ns.CharData()
  local savedBank = c.bank
  c.bank = { [2589] = 50 }
  C_Container = {
    GetContainerNumSlots = function(b) return b == -1 and 24 or 0 end,
    GetContainerItemInfo = function() return nil end,
  }
  __frame.onEvent(__frame, "BANKFRAME_CLOSED")
  assert(c.bank and c.bank[2589] == 50, "c.bank preserved across BANKFRAME_CLOSED")
  c.bank = savedBank
end)

-- 13. ShoppingAction with TSM + Wishlist line 0 does not crash.
Case("ShoppingAction TSM + Wishlist line 0 no crash", function()
  local oldTSM = TSM_API
  TSM_API = { GetCustomPriceValue = function() return 100 end }
  ComradeCraftDB = {
    chars = {
      ["Test-Realm"] = {
        class = "MAGE",
        needs = { [0] = { name = "Wishlist", items = { [2589] = 10 }, gross = { [2589] = 10 } } },
      },
    },
  }
  ns.InvalidateAllChars()
  local ok, err = pcall(ns.ShoppingAction, "Test-Realm", 0)
  TSM_API = oldTSM
  assert(ok, "ShoppingAction on Wishlist line 0 crashed: " .. tostring(err))
end)

-- 14. Sources.WaypointRecipe does not crash on zone-only EXTRA_VENDORS (x=nil, y=nil).
Case("WaypointRecipe guards nil x/y before TomTom division", function()
  local savedQ = LibQuestieDB
  LibQuestieDB = nil
  TomTom = { AddWaypoint = function() return true end }
  local ok, err = pcall(ns.WaypointRecipe, 19791)
  LibQuestieDB = savedQ
  assert(ok, "WaypointRecipe crashed on nil coords: " .. tostring(err))
end)

-- 15. Tooltip.ReagentText / DescribeNeed guard missing recipes.
Case("Tooltip guards missing ns.Recipes entry", function()
  assert(ns.ReagentText(9999999, 1) == "", "ReagentText returns empty string for missing recipe")
  local ok = pcall(ns.RecipeCost, 9999999, 1)
  assert(ok, "RecipeCost does not crash on missing recipe")
end)

-- 16. GearScore: ITEM_MOD_MELEE_ATTACK_POWER_SHORT scores for Warriors, and ilvl doesn't downgrade statted gear.
Case("GearScore melee AP + no statless ilvl downgrade", function()
  local oldGet, oldStats, oldCI = GetItemInfo, GetItemStats, C_Item
  C_Item = nil
  GetItemInfo = function(id)
    if id == 99001 then return "Statted Blade", "|Hitem:99001|h", 2, 20, 15, "Weapon", "Sword", 1, "INVTYPE_WEAPON", 1, 100, 2, 7, 2 end
    if id == 99002 then return "Statless Stick", "|Hitem:99002|h", 1, 35, 15, "Weapon", "Sword", 1, "INVTYPE_WEAPON", 1, 100, 2, 7, 2 end
    return oldGet(id)
  end
  GetItemStats = function(link)
    if link == "|Hitem:99001|h" then return { ITEM_MOD_MELEE_ATTACK_POWER_SHORT = 20 } end
    return {}
  end
  local war = { class = "WARRIOR", level = 20, spec = "Arms", equipped = { [16] = 99001, [17] = 99001 } }
  local s = ns.GearScore.ScoreItem(99001, war, false)
  assert(s and s > 0, "Warrior scores ITEM_MOD_MELEE_ATTACK_POWER_SHORT, got " .. tostring(s))
  local up = ns.GearScore.UpgradeFor(99002, war)
  GetItemInfo, GetItemStats, C_Item = oldGet, oldStats, oldCI
  assert(not up, "statless higher-ilvl weapon must not downgrade statted weapon")
end)

-- 17. Tools.ObserveStation skips temporary Basic Campfires (focus == 4).
Case("ObserveStation skips Basic Campfire focus 4", function()
  local cookSpell
  for sp, f in pairs(ns.RecipeFocus or {}) do
    if f == 4 then cookSpell = sp break end
  end
  if cookSpell then
    ComradeCraftDB = { chars = {}, stations = {} }
    ns.ObserveStation(cookSpell)
    assert(not (ComradeCraftDB.stations and ComradeCraftDB.stations[4]), "Basic Campfire not saved to stations")
  end
end)

-- 18. Goldmaking.UnitCost does not poison memo at depth 4.
Case("Goldmaking.UnitCost depth-4 does not poison memo", function()
  ComradeCraftDB = { chars = {} }
  ns.InvalidateAllChars()
  local memo = {}
  local can = { [2963] = true } -- Bolt of Linen Cloth (2x 2589 -> 1x 2996)
  ns.PriceSource = function(id)
    if id == 2589 then return 10 end
    if id == 2996 then return 500 end
  end
  local d4 = ns.UnitCost(2996, can, memo, 4)
  assert(d4 == 500, "at depth 4 returns BuyCost 500")
  local d0, via = ns.UnitCost(2996, can, memo, 0)
  assert(d0 == 20 and via == 2963, "at depth 0 crafts for 20 (memo not poisoned by depth 4), got " .. tostring(d0))
end)

-- 19. Farm.GroupPlan allocates convertible essence surplus once across Lesser & Greater rows.
Case("Farm.GroupPlan does not double-count convertible essence surplus", function()
  ComradeCraftDB = {
    chars = {
      ["Ench1-Realm"] = {
        class = "MAGE", bags = {},
        needs = { [333] = { name = "Enchanting", items = { [10938] = 3, [10939] = 1 }, gross = { [10938] = 3, [10939] = 1 } } },
      },
      ["Alt1-Realm"] = {
        class = "WARRIOR", bags = { [10939] = 1 }, needs = {},
      },
    },
  }
  ns.InvalidateAllChars()
  local rows = ns.GroupPlan()
  local totalToGet = 0
  for _, r in ipairs(rows) do
    if r.item == 10938 or r.item == 10939 then totalToGet = totalToGet + (r.toGet or 0) end
  end
  assert(totalToGet > 0, "1 spare Greater cannot satisfy BOTH 3 Lesser and 1 Greater simultaneously")
end)

-- 20. Trade.PlaceAll paces multiple single-stack items via C_Timer instead of colliding slot 1.
Case("Trade.PlaceAll paces multi-item placement", function()
  local timers, clicks = {}, {}
  C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
  local bagItems = { { 2589, 5 }, { 2592, 5 } }
  C_Container = {
    GetContainerNumSlots = function(b) return b == 0 and #bagItems or 0 end,
    GetContainerItemInfo = function(b, s)
      local x = b == 0 and bagItems[s]
      if x and x[2] > 0 then return { itemID = x[1], stackCount = x[2] } end
    end,
    PickupContainerItem = function(_, s) bagItems[s][2] = 0 end,
  }
  local oG, oC, oIF = GetTradePlayerItemInfo, ClickTradeButton, ns.Mail.ItemsFor
  GetTradePlayerItemInfo = function() return nil end
  ClickTradeButton = function(slot) clicks[#clicks + 1] = slot end
  ns.Mail.ItemsFor = function() return { { item = 2589, inBags = 5 }, { item = 2592, inBags = 5 } } end
  local oUnit = UnitName
  UnitName = function(u) return u == "NPC" and "Bob" or "Me" end
  ComradeCraftDB = { chars = { ["Me-Realm"] = {}, ["Bob-Realm"] = {} } }
  ns.InvalidateAllChars()
  __frame.onEvent(__frame, "TRADE_SHOW")
  ns.Trade.PlaceAll()
  local firstFrameClicks = #clicks
  __frame.onEvent(__frame, "TRADE_CLOSED")
  GetTradePlayerItemInfo, ClickTradeButton, ns.Mail.ItemsFor, UnitName = oG, oC, oIF, oUnit
  assert(firstFrameClicks == 1 and #timers >= 1, "PlaceAll placed 1 item in frame 1 and deferred the rest, clicks=" .. firstFrameClicks)
end)

-- 21. Sync.CollectOwned excludes soulbound BoEs, bankBound items, and cold-cache nil BoP on bank alts.
Case("Sync.CollectOwned filters soulbound BoEs, bankBound, and cold-cache nil BoP", function()
  local oldBoP, oldPrices = ns.IsBoP, ns.ItemPrices
  ns.ItemPrices = setmetatable({
    [98001] = { 100, 0 }, -- tradable mat/crafted BoE
    [98002] = { 100, 0 }, -- soulbound crafted BoE in bags
    [98003] = { 100, 0 }, -- genuine BoP crafting reagent
  }, { __index = oldPrices })
  ns.IsBoP = function(id)
    if id == 98001 or id == 98002 or id == 98004 or id == 98005 then return false end
    if id == 98003 then return true end
    if id == 98006 then return nil end -- cold-cache uncached item
    return oldBoP and oldBoP(id)
  end
  local c = {
    bankAlt = true,
    bags = { [98001] = 7, [98002] = 1, [98003] = 2, [98004] = 1 },
    bound = { [98002] = true, [98003] = true },
    bank = { [98005] = 1, [98006] = 3 },
    bankBound = { [98005] = true },
  }
  local ok, owned = pcall(ns.Sync.CollectOwned, c)
  ns.IsBoP, ns.ItemPrices = oldBoP, oldPrices
  assert(ok and type(owned) == "table", "CollectOwned succeeded")
  assert(owned[98001] == 7, "unbound mat kept")
  assert(owned[98002] == nil, "soulbound non-BoP item in ItemPrices excluded")
  assert(owned[98003] == 2, "own BoP crafting reagent kept for remote UpdateNeeds")
  assert(owned[98004] == 1, "unbound confirmed non-BoP bankAlt BoE kept")
  assert(owned[98005] == nil, "bankBound item excluded on bankAlt")
  assert(owned[98006] == nil, "cold-cache nil IsBoP item excluded on bankAlt")
end)

-- 22. MergeCharRecords keeps bankBound separate from bag bound so unbound bag stacks stay tradable.
Case("MergeCharRecords does not copy bankBound into bag bound", function()
  ComradeCraftDB = {
    version = 2,
    chars = {
      ["Hero-Realm"] = {
        class = "MAGE", level = 20, updated = 100,
        bank = { [2589] = 5 }, bankBound = { [2589] = true },
      },
      ["Hero One-Realm"] = {
        class = "MAGE", level = 25, updated = 200,
        bags = { [2589] = 10 },
      },
    },
  }
  UnitName = function() return "Hero", "One" end
  UnitNameUnmodified = function() return "Hero", "One" end
  UnitClass = function() return "Mage", "MAGE" end
  GetRealmName = function() return "Realm" end
  __frame.onEvent(__frame, "PLAYER_LOGIN")
  local merged = ComradeCraftDB.chars["Hero One-Realm"]
  assert(merged and merged.bankBound and merged.bankBound[2589] == true, "bankBound preserved")
  assert(not (merged.bound and merged.bound[2589]), "bankBound did not contaminate bag bound")
  assert(ns.Surplus(merged, 2589) == 10, "unbound 10x in bags remains spare, got " .. tostring(ns.Surplus(merged, 2589)))
end)

-- 23. Goldmaking.UnitCost returns exact memoized entries even when queried at depth >= 4.
Case("Goldmaking.UnitCost reads exact memo at depth 4 without truncating", function()
  ComradeCraftDB = { chars = {} }
  ns.InvalidateAllChars()
  local memo = {}
  local can = { [2963] = true }
  ns.PriceSource = function(id)
    if id == 2589 then return 10 end
    if id == 2996 then return 500 end
  end
  local d0, via0, tr0 = ns.UnitCost(2996, can, memo, 0)
  assert(d0 == 20 and via0 == 2963 and not tr0, "depth 0 memoized exact cost 20")
  local d4, via4, tr4 = ns.UnitCost(2996, can, memo, 4)
  assert(d4 == 20 and via4 == 2963 and tr4 == false, "depth 4 hit exact memo (20, truncated=false), got " .. tostring(d4) .. " tr=" .. tostring(tr4))
end)

-- 24. GearScore.UpgradeFor 2H vs MH + statless common OH stays on stat scale (never raw ilvl fallback).
Case("GearScore.UpgradeFor 2H vs statted MH + statless white OH", function()
  local oldGet, oldStats, oldCI = GetItemInfo, GetItemStats, C_Item
  C_Item = nil
  GetItemInfo = function(id)
    if id == 99101 then return "Caster Blade", "|Hitem:99101|h", 3, 35, 30, "Weapon", "Sword", 1, "INVTYPE_WEAPONMAINHAND", 1, 100, 2, 7, 1 end
    if id == 99102 then return "Plain Lantern", "|Hitem:99102|h", 1, 18, 10, "Armor", "Misc", 1, "INVTYPE_HOLDABLE", 1, 100, 4, 0, 2 end
    if id == 99103 then return "Brawler Staff", "|Hitem:99103|h", 2, 36, 31, "Weapon", "Staff", 1, "INVTYPE_2HWEAPON", 1, 100, 2, 10, 2 end
    if id == 99104 then return "Archmage Staff", "|Hitem:99104|h", 3, 34, 29, "Weapon", "Staff", 1, "INVTYPE_2HWEAPON", 1, 100, 2, 10, 2 end
    return oldGet(id)
  end
  GetItemStats = function(link)
    if link == "|Hitem:99101|h" then return { ITEM_MOD_INTELLECT_SHORT = 18 } end
    if link == "|Hitem:99103|h" then return { ITEM_MOD_STRENGTH_SHORT = 8 } end
    if link == "|Hitem:99104|h" then return { ITEM_MOD_INTELLECT_SHORT = 26 } end
    return {}
  end
  local mage = { class = "MAGE", level = 35, spec = "Frost", equipped = { [16] = 99101, [17] = 99102 } }
  local badUp = ns.GearScore.UpgradeFor(99103, mage)
  local goodUp, gain, how, slot = ns.GearScore.UpgradeFor(99104, mage)
  GetItemInfo, GetItemStats, C_Item = oldGet, oldStats, oldCI
  assert(not badUp, "higher-ilvl +STR 2H staff must NEVER beat +18 INT MH + white lantern via ilvl fallback")
  assert(goodUp and gain > 0 and how == "stats" and slot == 16, "stronger +26 INT 2H staff beats +18 INT MH + white lantern on stats scale")
end)

-- 25. Cooking Fire ignores stale/peer SV sightings, suggests Basic Campfire, and never syncs focus 4.
Case("Cooking Fire ignores stale campfires and suggests Basic Campfire", function()
  local oldMap, oldStationData = C_Map, ns.StationData
  ComradeCraftDB = {
    chars = {},
    stations = { [4] = { { 1455, 35, 69 } }, [1] = { { 1455, 50, 50 } } },
    foreverPeers = { peer1 = { stations = { [4] = { { 1455, 36, 70 } } } } },
  }
  ns.StationData = {}
  C_Map = {
    GetBestMapForUnit = function() return 1434 end, -- Stranglethorn / Booty Bay
    GetPlayerMapPosition = function() return { x = 0.27, y = 0.77 } end,
    GetMapInfo = function(m) return { name = m == 1434 and "Stranglethorn Vale" or "Ironforge" } end,
  }
  assert(#ns.StationSpots(4) == 0, "StationSpots(4) ignores stale SV and peer campfires")
  local pay = ns.ForeverDB.Payload()
  assert(not (pay and pay.st and pay.st[4]), "ForeverDB.Payload skips stations[4]")
  local cookSpell
  for sp, f in pairs(ns.RecipeFocus or {}) do
    if f == 4 and ns.Recipes and ns.Recipes[sp] and ns.Recipes[sp][1] == 185 then cookSpell = sp break end
  end
  if cookSpell then
    local c = {
      class = "MAGE", level = 35,
      professions = { Cooking = { skillLine = 185, rank = 199, max = 225 } },
      known = { [185] = { [cookSpell] = true } },
      needs = { [185] = { name = "Cooking", reached = 225, target = 225, items = {}, vendor = {}, gross = {}, have = {},
        plan = { { from = 199, to = 225, spell = cookSpell, crafts = 10 } } } },
    }
    local d = ns.DescribeNeed(c.professions.Cooking, c)
    local st
    for _, step in ipairs(d.steps or {}) do
      for _, e in ipairs(step.entries or {}) do
        if e.kind == "station" and e.focus == 4 then st = e end
      end
    end
    assert(st and st.detail == ns.CampfireName() and not st.detail:find("Ironforge", 1, true),
      "Cooking Fire shows Basic Campfire instead of Ironforge, got: " .. tostring(st and st.detail))
  end
  C_Map, ns.StationData = oldMap, oldStationData
end)

-- 26. NearestStation never suggests distant zones/continents for common stations (Anvil/Forge/Fire),
-- while still finding same-zone common stations and distant unique stations (Black Anvil).
Case("NearestStation locality guard for common vs rare stations", function()
  local oldMap, oldStationData = C_Map, ns.StationData
  ComradeCraftDB = {
    chars = {},
    stations = {
      [1] = { { 1455, 50, 50 } },   -- Anvil in Ironforge
      [623] = { { 1428, 35, 85 } }, -- Black Anvil in Burning Steppes/BRD
    },
  }
  ns.StationData = { [4] = { { 1455, 35, 69 }, { 1434, 27, 77 } } }
  C_Map = {
    GetBestMapForUnit = function() return 1434 end, -- Booty Bay / STV
    GetPlayerMapPosition = function() return { x = 0.27, y = 0.77 } end,
    GetMapInfo = function(m) return { name = tostring(m) } end,
  }
  assert(ns.NearestStation(1) == nil, "Anvil in Ironforge is not suggested when standing in Booty Bay")
  local nearFire = ns.NearestStation(4)
  assert(nearFire and nearFire.uiMap == 1434, "Same-zone permanent Cooking Fire IS returned")
  local rare = ns.NearestStation(623)
  assert(rare and rare.uiMap == 1428, "Unique Black Anvil still returned across zones")
  C_Map, ns.StationData = oldMap, oldStationData
end)

assert(#failures == 0, table.concat(failures, "\n"))
return count
