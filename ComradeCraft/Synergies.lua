-- Synergies: cross-profession group recommendations.
--   1. Craft -> Disenchant: when a character's leveling plan crafts BoE green+ items whose
--      disenchant mats (dust/essence/shards) are needed by an enchanter/member in the group.
--   2. Raw -> Intermediate: when a character holds spare raw mats (e.g. Ore, Cloth) that a
--      crafter in the group can turn into an intermediate (Bars, Bolts) another member needs.
local _, ns = ...
local L = ns.L

local Synergies = {}
ns.Synergies = Synergies

local function ShortName(key) return ns.DisplayName(key) end

local function ItemName(id)
  if ns.ItemName then return ns.ItemName(id) end
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  return get and get(id) or ("item:" .. id)
end

-- Finds all active cross-profession synergies across the group (top useful first).
-- Returns { { kind = "de"|"craft", from, to, crafter, item, qty, spell, detail, score }, ... }.
function Synergies.Find()
  local chars = ns.AllChars()
  local out = {}
  -- Who in the group is an enchanter, and total group need per enchanting material.
  local enchanters = {}
  for key, c in pairs(chars) do
    for _, p in pairs(c.professions or {}) do
      if p.skillLine == ns.ENCHANTING then
        enchanters[#enchanters + 1] = { key = key, class = c.class, rank = p.rank or 0 }
      end
    end
  end
  table.sort(enchanters, function(a, b) return a.rank > b.rank end)

  -- 1. Craft -> Disenchant synergies from active leveling plans (skip Wishlist line 0).
  if #enchanters > 0 and ns.DisenchantYield then
    local seen = {}
    for key, c in pairs(chars) do
      for line, need in pairs(c.needs or {}) do
        if line ~= 0 then
          for _, step in ipairs(need.plan or {}) do
            local r = ns.Recipes[step.spell]
            local item = r and r[5]
            if item and item ~= 0 and not seen[key .. "|" .. item] and ns.IsBoP(item) == false then
              local reqSkill = ns.DisenchantSkill and ns.DisenchantSkill(item) or 1
              local eligible = {}
              for _, en in ipairs(enchanters) do
                if en.rank >= reqSkill then eligible[#eligible + 1] = en end
              end
              local yield = #eligible > 0 and ns.DisenchantYield(item) or nil
              -- Units the plan does not sell at the AH (whole plan: need.sales), else (plan saved by
              -- an older version) the step's crafts.
              local sold = need.sales and need.sales[item]
              local qty = sold and math.floor((sold.de or 0) + (sold.vendor or 0) + 0.5)
                or math.max(1, math.ceil((step.crafts or 1) * math.max(1, r[6] or 1) - 1e-9))
              if yield and qty > 0 then
                -- Sum group demand across all characters (not first arbitrary pairs() match).
                local matParts, score, byChar = {}, 0, {}
                for mat, perItem in pairs(yield) do
                  local est = math.floor(perItem * qty + 0.5)
                  if est > 0 then
                    local totalWant = 0
                    for okey, oc in pairs(chars) do
                      local want = ns.DENeedFor(oc, mat, key)
                      if want > 0 then
                        totalWant = totalWant + want
                        byChar[okey] = (byChar[okey] or 0) + math.min(est, want)
                      end
                    end
                    if totalWant > 0 then
                      score = score + math.min(est, totalWant)
                      matParts[#matParts + 1] = ("~%d %s"):format(est, ItemName(mat))
                    end
                  end
                end
                if score > 0 then
                  seen[key .. "|" .. item] = true
                  -- The plan's disenchanter (if skilled enough), else the skilled enchanter needing most, else highest rank.
                  local target, bestEnchNeed = eligible[1].key, -1
                  for _, en in ipairs(eligible) do
                    local needScore = byChar[en.key] or 0
                    if needScore > bestEnchNeed or (needScore == bestEnchNeed and en.key < target) then
                      target, bestEnchNeed = en.key, needScore
                    end
                  end
                  if sold and sold.deBy and chars[sold.deBy] then
                    for _, en in ipairs(eligible) do
                      if en.key == sold.deBy then target = en.key break end
                    end
                  end
                  local tClass = chars[target] and chars[target].class
                  local verb = target == key and L["Disenchant %dx %s (%s)"]
                    or L["Send %dx %s to %s to disenchant (%s)"]
                  local detail = target == key
                    and verb:format(qty, ItemName(item), table.concat(matParts, ", "))
                    or verb:format(qty, ItemName(item), ShortName(target), table.concat(matParts, ", "))
                  out[#out + 1] = {
                    kind = "de", from = key, fromClass = c.class, to = target, toClass = tClass,
                    item = item, qty = qty, spell = step.spell, detail = detail, score = score,
                  }
                end
              end
            end
          end
        end
      end
    end
  end

  -- 2. Raw -> Intermediate cross-player synergies (e.g. spare Ore -> Smelter -> Bar needed by Blacksmith).
  local producers = {} -- [outItem] = { { key, spell, rawItem, rawPer, outQty } }
  for key, c in pairs(chars) do
    for _, set in pairs(c.known or {}) do
      for spell in pairs(set) do
        local r = ns.Recipes[spell]
        local isCd = (ns.COOLDOWN_RECIPES and ns.COOLDOWN_RECIPES[spell])
          or (ns.RecipeCooldowns and (ns.RecipeCooldowns[spell] or 0) >= (ns.MIN_COOLDOWN or 600))
        if r and r[5] and r[5] ~= 0 and r[7] and #r[7] == 2
          and ns.IsBoP(r[5]) == false and not isCd then
          local outItem = r[5]
          producers[outItem] = producers[outItem] or {}
          producers[outItem][#producers[outItem] + 1] = {
            key = key, spell = spell, rawItem = r[7][1], rawPer = r[7][2], outQty = math.max(1, r[6] or 1),
          }
        end
      end
    end
  end
  local seenConv = {}
  for needKey, nc in pairs(chars) do
    for _, need in pairs(nc.needs or {}) do
      for outItem, want in pairs(need.items or {}) do
        if want > 0 and producers[outItem] then
          for _, p in ipairs(producers[outItem]) do
            if p.key ~= needKey and not seenConv[p.key .. "|" .. outItem .. "|" .. needKey] then
              local rawSupply = ns.GroupSupply(p.rawItem)
              local canMake = math.floor(rawSupply / p.rawPer) * p.outQty
              if canMake > 0 then
                local n = math.min(want, canMake)
                seenConv[p.key .. "|" .. outItem .. "|" .. needKey] = true
                out[#out + 1] = {
                  kind = "craft", from = p.key, fromClass = chars[p.key] and chars[p.key].class,
                  to = needKey, toClass = nc.class, item = outItem, qty = n, spell = p.spell,
                  detail = L["%s can craft %dx %s from group's %s for %s"]:format(
                    ShortName(p.key), n, ItemName(outItem), ItemName(p.rawItem), ShortName(needKey)),
                  score = n,
                }
                break
              end
            end
          end
        end
      end
    end
  end

  table.sort(out, function(a, b)
    if a.score ~= b.score then return a.score > b.score end
    return a.item < b.item
  end)
  return out
end

-- Helper for Plan step hints: returns an enchanter short name if this crafted item should be
-- sent to a group enchanter to disenchant instead of vendored.
function Synergies.DisenchantTarget(crafterKey, item)
  if not (item and item ~= 0 and ns.DisenchantYield) or ns.IsBoP(item) ~= false then return nil end
  local yield = ns.DisenchantYield(item)
  if not yield then return nil end
  local reqSkill = ns.DisenchantSkill and ns.DisenchantSkill(item) or 1
  local chars = ns.AllChars()
  local enchanter, bestRank, needed = nil, -1, false
  for key, c in pairs(chars) do
    for _, p in pairs(c.professions or {}) do
      local rk = p.rank or 0
      if p.skillLine == ns.ENCHANTING and rk >= reqSkill then
        local better = rk > bestRank
          or (rk == bestRank and (key ~= crafterKey) and enchanter == crafterKey)
          or (rk == bestRank and (key ~= crafterKey) == (enchanter ~= crafterKey) and (not enchanter or key < enchanter))
        if better then enchanter, bestRank = key, rk end
      end
    end
    for mat in pairs(yield) do
      if ns.NeedOf(c, mat) > 0 then needed = true end
    end
  end
  if needed and enchanter then return enchanter end
end
