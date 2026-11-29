-- Run from tools/check_lua.py with its loaded addon and WoW stubs.
local ns = ...
local FDB, Sync, build = ns.ForeverDB, ns.Sync, ns.DataBuild()
local spell = 999810
local function Recipe()
  return { 197, 20, 65, 1, 0, 1, { 2589, 1 } }
end
local function Bounds(sender, y, g)
  local packet = { t = "F", v = Sync.PROTO, id = sender, b = { [spell] = { y, g, build } } }
  Sync.OnMessage(Sync.Encode(packet), "GUILD", sender .. "-Realm")
end
local function Login()
  __frame.onEvent(__frame, "PLAYER_LOGIN")
end
local function ObserveYellow(rank)
  GetBuildInfo = function() return "1.60.1", tostring(build), "", 16001 end
  C_TradeSkillUI = {
    GetChildProfessionInfo = function() return { parentProfessionID = 197, skillLevel = rank } end,
    GetAllRecipeIDs = function() return { spell } end,
    GetRecipeInfo = function() return { learned = true, relativeDifficulty = 1 } end,
  }
  __frame.onEvent(__frame, "TRADE_SKILL_LIST_UPDATE")
end
local savedDB, savedRecipes, savedTime = ComradeCraftDB, ns.Recipes, time
local savedBuildInfo, savedTradeUI = GetBuildInfo, C_TradeSkillUI
local now, failures, count = savedTime(), {}, 0
local function Case(name, test)
  ComradeCraftDB = { chars = {}, accountId = "Observer", recipeBounds = {}, customRecipes = {}, foreverPeers = {} }
  ns.Recipes = { [spell] = Recipe() }
  local startErrors = #__errors
  local ok, err = pcall(test, ComradeCraftDB)
  GetBuildInfo, C_TradeSkillUI = savedBuildInfo, savedTradeUI
  if #__errors > startErrors then ok, err = false, table.concat(__errors, " / ", startErrors + 1) end
  if not ok then failures[#failures + 1] = name .. ": " .. tostring(err) end
  count = count + 1
end
time = function() return now end

for _, first in ipairs({ "y", "g" }) do
  Case("legacy " .. first .. " and Forget", function(db)
    local other = first == "y" and "g" or "y"
    local old = first == "y" and 25 or 80
    local y, g = 25, 80
    db.recipeBounds[spell] = { [first] = old, b = build, peer = true }
    local custom = Recipe()
    custom.peer = true
    db.customRecipes[spell + 1] = custom
    Login()
    Bounds("Vez", y, g)
    Bounds("Vez", y, g)
    assert(not db.recipeBounds[spell][other], "repeat from one player filled the missing half")
    Bounds("JP", y, g)
    assert(db.recipeBounds[spell].y == y and db.recipeBounds[spell].g == g, "two reports did not fill both halves")
    assert(ns.Recipes[spell][2] == y and ns.Recipes[spell][3] == g, "planner did not receive both halves")
    local payload = FDB.Payload()
    assert(not (payload and payload.b and payload.b[spell]), "observer shared peers' bounds as their own")
    Login() -- the new half must not become legacy on the next login
    Sync.ForgetPeer("JP")
    assert(not db.foreverPeers.JP and db.recipeBounds[spell][first] == old, "Forget removed the historical half")
    assert(not db.recipeBounds[spell][other], "Forget kept the newly agreed half")
    local base = Recipe()
    local slot = other == "y" and 2 or 3
    assert(ns.Recipes[spell][slot] == base[slot], "planner kept the withdrawn half")
    assert(db.customRecipes[spell + 1] == custom and ns.Recipes[spell + 1] == custom, "lost an old recipe")
  end)
end

Case("rolling snapshots", function(db)
  db.recipeBounds[spell] = { [1] = 25, b = build } -- own yellow, old positional format
  db.foreverPeers.Vez = { seen = now, bounds = { [spell] = { g = 80, b = build } } } -- no sender until next sync
  Login()
  Bounds("JP", 0, 80)
  assert(not db.recipeBounds[spell].g, "pre-quorum store voted")
  Bounds("Vez", 0, 80)
  assert(ns.Recipes[spell][3] == 80, "missing second vote")
  assert(FDB.Payload().b[spell][1] == 25 and FDB.Payload().b[spell][2] == 0, "mixed row re-shared peer grey")
  Bounds("Vez", 0, 90)
  assert(not db.recipeBounds[spell].g and ns.Recipes[spell][3] == 65, "disagreement left the old grey active")
  Bounds("JP", 0, 90)
  assert(ns.Recipes[spell][3] == 90, "second agreement did not update grey")
  Bounds("JP", 40, 0)
  assert(ns.Recipes[spell][2] == 25 and ns.Recipes[spell][3] == 65, "missing grey in next snapshot did not withdraw it")
end)

Case("expiry during a session", function(db)
  db.recipeBounds[spell] = { y = 25, b = build, peer = true }
  Login()
  Bounds("Vez", 0, 80)
  Bounds("JP", 0, 80)
  now = now + 60 * 86400
  Bounds("JP", 0, 80)
  assert(db.foreverPeers.Vez and ns.Recipes[spell][3] == 80, "expired at exactly 60 days")
  now = now + 1
  Bounds("JP", 0, 80)
  assert(not db.foreverPeers.Vez, "expired vote counted on an existing player's update")
  assert(db.recipeBounds[spell].y == 25 and not db.recipeBounds[spell].g and ns.Recipes[spell][3] == 65,
    "expiry kept grey or removed historical yellow")
end)

Case("already migrated save", function(db)
  db.consensusV = 1
  db.recipeBounds[spell] = { y = 25, g = 80, peer = true, pg = true, legacy = true, b = build }
  db.recipeBounds[spell + 1] = { g = 90, peer = true, b = build }
  ns.Recipes[spell + 2] = Recipe()
  db.recipeBounds[spell + 2] = { [1] = 26, py = true, legacy = true, b = build }
  Login()
  assert(db.recipeBounds[spell].y == 25 and db.recipeBounds[spell].g == 80, "discarded ambiguous 0.5.1 history")
  assert(not db.recipeBounds[spell + 1], "grandfathered an ordinary 0.5.1 row")
  assert(db.recipeBounds[spell + 2][1] == 26 and ns.Recipes[spell + 2][2] == 26,
    "discarded an old peer half on a mixed positional row")
end)

Case("custom recipe base across reload", function(db)
  local custom = Recipe()
  db.customRecipes[spell], ns.Recipes[spell] = custom, nil
  Login()
  Bounds("Vez", 0, 80)
  Bounds("JP", 0, 80)
  assert(ns.Recipes[spell][3] == 80, "custom recipe did not use agreed grey")
  assert(custom[3] == 65 and FDB.Payload().cr[spell][3] == 65, "peer bound overwrote saved discovery")
  ns.Recipes = {} -- rebuild live recipes from the save as on a fresh client
  db.foreverPeers.Vez.seen = now - 60 * 86400 - 1
  Login()
  assert(not db.recipeBounds[spell] and ns.Recipes[spell][3] == 65, "custom recipe lost its base on reload")
end)

Case("first sync before login", function(db)
  db.recipeBounds[spell] = { y = 25, b = build, peer = true }
  Bounds("Vez", 0, 80)
  Login()
  assert(db.recipeBounds[spell] and db.recipeBounds[spell].y == 25, "early sync erased pre-quorum data")
  assert(not db.recipeBounds[spell].g, "single new vote became legacy")
end)

Case("local refinement of a mixed bound", function(db)
  db.recipeBounds[spell] = { y = 25, b = build, peer = true }
  Login()
  Bounds("Vez", 0, 80)
  Bounds("JP", 0, 80)
  ObserveYellow(22)
  local sent = FDB.Payload().b[spell]
  assert(sent[1] == 22 and sent[2] == 0, "local yellow refinement re-shared the peer grey")
  Sync.ForgetPeer("JP")
  assert(ns.Recipes[spell][2] == 22 and ns.Recipes[spell][3] == 65, "lost local refinement or kept peer grey")
end)

Case("first scan of a migrated save before login", function(db)
  db.consensusV = 1
  db.recipeBounds[spell] = { y = 25, g = 80, b = build, peer = true, legacy = true }
  ObserveYellow(22)
  Login()
  local sent = FDB.Payload().b[spell]
  assert(sent[1] == 22 and sent[2] == 0, "first scan changed provenance of the historical grey")
  assert(ns.Recipes[spell][3] == 80, "first scan lost the historical grey")
end)

Case("withdraw a calibrated peer recipe", function(db)
  ns.Recipes[spell] = nil
  Login()
  for _, sender in ipairs({ "Vez", "JP" }) do
    FDB.OnRemote(sender, { cr = { [spell] = Recipe() }, b = { [spell] = { 25, 80, build } } }, sender .. "-Realm")
  end
  assert(ns.Recipes[spell][3] == 80 and db.customRecipes[spell][3] == 65, "peer recipe base was overwritten")
  Sync.ForgetPeer("Vez")
  assert(not ns.Recipes[spell] and not db.customRecipes[spell] and not db.recipeBounds[spell],
    "live copy survived withdrawal of its source recipe")
end)

ComradeCraftDB, ns.Recipes, time = savedDB, savedRecipes, savedTime
assert(#failures == 0, table.concat(failures, "\n"))
return count
