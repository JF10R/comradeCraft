-- SkillLog: records every craft (rank, color, skill gained) to measure Forever's real
-- skill-up chances, and calibrates ns.SkillUpChance once a color has enough samples.
local _, ns = ...
local Print = ns.Print

local MAX_RAW = 2000      -- raw samples kept (oldest dropped)
local MIN_SAMPLES = 50    -- crafts per color before calibration replaces the Classic formula
local SETTLE = 2          -- seconds to wait for the skill update when no next craft comes

local GAME_COLOR = { [0] = "orange", [1] = "yellow", [2] = "green", [3] = "grey",
  optimal = "orange", medium = "yellow", easy = "green", trivial = "grey" }

-- Live rank and cap of a skill line, read from the profession API (nil if not found).
local function LiveRank(line)
  if not (GetProfessions and GetProfessionInfo) then return nil end
  for _, idx in pairs({ GetProfessions() }) do
    if idx then
      local _, _, rank, maxRank, _, _, skillLine = GetProfessionInfo(idx)
      if skillLine == line then return rank, maxRank end
    end
  end
end
ns.LiveRank = LiveRank

local function DB()
  local s = ComradeCraftDB and ComradeCraftDB.skillups
  if type(s) ~= "table" then
    s = { raw = {}, colors = {} }
    if ComradeCraftDB then ComradeCraftDB.skillups = s end
  else
    if type(s.raw) ~= "table" then s.raw = {} end
    if type(s.colors) ~= "table" then s.colors = {} end
  end
  return s
end

-- Pure: adds one finished sample to the aggregate tables.
function ns.RecordSample(s, sample)
  if type(s) ~= "table" or type(sample) ~= "table" then return end
  if type(s.raw) ~= "table" then s.raw = {} end
  if type(s.colors) ~= "table" then s.colors = {} end
  local raw = s.raw
  raw[#raw + 1] = sample
  if #raw > MAX_RAW then table.remove(raw, 1) end
  local c = s.colors[sample.color]
  if type(c) ~= "table" then
    c = { n = 0, gained = 0, expected = 0 }
    s.colors[sample.color] = c
  end
  c.n = (tonumber(c.n) or 0) + 1
  c.gained = (tonumber(c.gained) or 0) + (sample.gain > 0 and 1 or 0)
  c.expected = (tonumber(c.expected) or 0) + (tonumber(sample.expected) or 0)
end

local pending -- the last craft, waiting for its skill update

local function Finish(rankAfter)
  local p = pending
  pending = nil
  if not p then return end
  if type(p.maxRank) == "number" and p.maxRank > 0 and p.rank >= p.maxRank then return end
  rankAfter = rankAfter or LiveRank(p.line)
  if not rankAfter or rankAfter < p.rank then return end -- unlearned/reset: drop it
  local gain = rankAfter - p.rank
  ns.RecordSample(DB(), {
    spell = p.spell, rank = p.rank, gain = gain, color = p.color,
    game = p.game, lpdb = p.lpdb, expected = p.expected, t = p.t,
  })
end
ns.FinishPendingCraft = Finish

function ns.OnCraft(spell)
  local r = ns.Recipes and ns.Recipes[spell]
  if not r then return end
  local line = r[1]
  local rank, maxRank = LiveRank(line)
  -- The rank before this craft is the rank after the previous craft of the same line.
  if pending then Finish(pending.line == line and rank or nil) end
  if not rank or (type(maxRank) == "number" and maxRank > 0 and rank >= maxRank) then return end
  local game
  if C_TradeSkillUI and C_TradeSkillUI.GetRecipeInfo then
    local info = C_TradeSkillUI.GetRecipeInfo(spell)
    game = info and GAME_COLOR[info.relativeDifficulty]
  end
  pending = {
    spell = spell, line = line, rank = rank, maxRank = maxRank, t = time(),
    color = ns.RecipeColor(spell, rank),
    lpdb = ns.LPDBColor and ns.LPDBColor(spell, rank),
    game = game,
    expected = ns.FormulaChance(spell, rank),
  }
  local mine = pending
  if C_Timer then
    C_Timer.After(SETTLE, function() if pending == mine then Finish() end end)
  end
end

ns.On("UNIT_SPELLCAST_SUCCEEDED", function(unit, _, spell)
  if unit == "player" then ns.OnCraft(spell) end
end)

-- Totals for a color: this account's crafts plus those shared by players in the group.
function ns.SkillupTotals(color)
  local n, gained, expected = 0, 0, 0
  local s = ComradeCraftDB and ComradeCraftDB.skillups
  local c = type(s) == "table" and type(s.colors) == "table" and s.colors[color]
  if type(c) == "table" and type(c.n) == "number" and type(c.gained) == "number" and type(c.expected) == "number" then
    n, gained, expected = c.n, c.gained, c.expected
  end
  for _, peer in pairs(ComradeCraftDB and ComradeCraftDB.peers or {}) do
    local p = type(peer) == "table" and peer.included and type(peer.skillups) == "table" and peer.skillups[color]
    if type(p) == "table" and type(p.n) == "number" and type(p.gained) == "number" and type(p.expected) == "number" then
      n, gained, expected = n + p.n, gained + p.gained, expected + p.expected
    end
  end
  return n, gained, expected
end

-- Calibration factor per color: observed skill-ups / formula expectation (group-wide).
-- ns.calibrationMemo: per-pass memo set by ns.UpdateNeeds (totals do not change mid-pass).
function ns.Calibration(color)
  local memo = ns.calibrationMemo
  if memo and memo[color] ~= nil then return memo[color] or nil end
  local n, gained, expected = ns.SkillupTotals(color)
  local f = n >= MIN_SAMPLES and expected > 0 and gained / expected or false
  if memo then memo[color] = f end
  return f or nil
end

-- Text lines of the measured skill-up rates (group-wide), for /comrade stats and the window.
function ns.SkillupStatsLines()
  local lines = { ns.L["%d crafts recorded (calibration from %d per color)"]:format(#DB().raw, MIN_SAMPLES) }
  for _, color in ipairs({ "orange", "yellow", "green", "grey" }) do
    local n, gained, expected = ns.SkillupTotals(color) -- includes players in the group
    if n > 0 then
      local f = ns.Calibration(color)
      lines[#lines + 1] = ns.L["  %s: %d crafts, %d points (expected %.1f)%s"]:format(ns.L[color], n, gained,
        expected, f and ns.L[" -> factor %.2f applied"]:format(f) or "")
    end
  end
  return lines
end

ns.commands.stats = function()
  local s = DB()
  for _, l in ipairs(ns.SkillupStatsLines()) do Print(l) end
  local seen, ours, lp = 0, 0, 0
  for _, x in ipairs(s.raw) do
    if x.game then
      seen = seen + 1
      if x.game == x.color then ours = ours + 1 end
      if x.game == x.lpdb then lp = lp + 1 end
    end
  end
  if seen > 0 then
    Print(ns.L["  game color known on %d crafts: our table %d right, LibProfessionDB %d right"]
      :format(seen, ours, lp))
  end
end
