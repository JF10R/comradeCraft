-- UI/Plan: character Plan tab (leveling steps, milestones, mats, next rank) and Can Craft tab.
local _, ns = ...
local L = ns.L
local U = ns.UI
local P = U.pools
local LIST_W, PROF_W, RIGHT_W, MAT_H, MAT_COLS, MAT_W, ROW_PAD, RECIPE_H =
  U.LIST_W, U.PROF_W, U.RIGHT_W, U.MAT_H, U.MAT_COLS, U.MAT_W, U.ROW_PAD, U.RECIPE_H
local COL_GROUP, COL_GROUP_W, COL_TYPE, COL_TYPE_W, COL_COST_W =
  U.COL_GROUP, U.COL_GROUP_W, U.COL_TYPE, U.COL_TYPE_W, U.COL_COST_W
local rows = P.rows
local Acquire, ItemInfo, SortedKeys, ShortName, LineVisible =
  U.Acquire, U.ItemInfo, U.SortedKeys, U.ShortName, U.LineVisible
local Collapsed, SetAllCollapsed, AllCollapsed, FoldTexture =
  U.Collapsed, U.SetAllCollapsed, U.AllCollapsed, U.FoldTexture
local Label, ShortMoney, PlaceStep, CreateRow, PlaceMat, PlaceRecipe =
  U.Label, U.ShortMoney, U.PlaceStep, U.CreateRow, U.PlaceMat, U.PlaceRecipe
local Toggle, Action, Head = U.Toggle, U.Action, U.Head
local SectionBar = U.SectionBar

local function LayoutProfession(y, name, p, c, own, key)
  local r = Acquire(rows, CreateRow)
  r:ClearAllPoints()
  r:SetPoint("TOPLEFT", U.content, "TOPLEFT", 0, y)
  r:SetWidth(LIST_W)
  r.icon:SetTexture(p.icon or 134400)
  r.name:SetText(ns.ProfName and ns.ProfName(p.skillLine, name) or name)
  local need = p.skillLine and c.needs and c.needs[p.skillLine]
  local rank, maxRank = p.rank or 0, p.max or 0
  local target = ns.TargetFor(c, p) or maxRank
  r.level:SetText(target ~= maxRank and ("%d / %d  > %d"):format(rank, maxRank, target)
    or ("%d / %d"):format(rank, maxRank))
  r.bar:SetMinMaxValues(0, math.max(1, maxRank))
  r.bar:SetValue(rank)
  if maxRank > 0 and rank >= maxRank then
    r.bar:SetStatusBarColor(0.204, 0.827, 0.600) -- Emerald #34D399
  else
    r.bar:SetStatusBarColor(0.220, 0.741, 0.973) -- Cyan #38BDF8
  end

  r.shop.key, r.shop.line = key, p.skillLine
  r.tLabel:Hide() r.tBox:Hide() r.tHint:Hide() r.tMax:Hide()
  r.bLabel:Hide() r.bBox:Hide() r.bHint:Hide()
  r.shop:SetShown(ns.CanShop() and need ~= nil and next(need.items or {}) ~= nil)

  -- Folding only makes sense with every profession listed ("All"); a filtered view is open.
  local filtered = ComradeCraftDB.ui.prof ~= nil
  local collapsed = not filtered and Collapsed(p.skillLine)
  r.icon:ClearAllPoints()
  r.icon:SetPoint("TOPLEFT", filtered and 6 or 20, -6)
  r.hit.line = p.skillLine
  r.hit:SetShown(not filtered)
  r.fold:SetShown(not filtered)
  r.fold:SetTexture(FoldTexture(collapsed))
  local d = ns.DescribeNeed(p, c, not collapsed)
  if collapsed then
    -- Folded: one summary line, nothing else.
    r.shop:Hide()
    local first = d.steps and d.steps[1]
    local last = first and first.entries[#first.entries]
    r.top:SetText("|cff9d9d9d" .. (d.status or (last and L["Next: %s"]:format(last.text))
      or L["Click to expand."]) .. "|r")
    r.mid:SetText("")
    r.bottom:SetText("")
    local h = math.max(48, 16 + (r.top:GetStringHeight() or 12))
    r:SetHeight(h)
    return h
  end
  local top = {}
  if d.status then top[#top + 1] = "|cff9d9d9d" .. d.status .. "|r" end
  if d.steps and #d.steps > 0 then top[#top + 1] = "|cffffd100" .. L["What to craft:"] .. "|r" end
  r.top:SetText(table.concat(top, "\n"))
  local yy = 8 + (#top > 0 and (r.top:GetStringHeight() + 4) or 0)

  -- Target skill: an editable box. On a friend's character it is your own plan (e.g. a
  -- leveling kit to send), kept on your side only.
  if p.skillLine and not ns.GATHERING[p.skillLine] and (c.known and c.known[p.skillLine]) then
    r.tLabel:ClearAllPoints()
    r.tLabel:SetPoint("TOPLEFT", r, "TOPLEFT", PROF_W, -(yy + 3))
    r.tLabel:SetText(L["Target:"])
    r.tLabel:Show()
    local b = r.tBox
    b:ClearAllPoints()
    b:SetPoint("LEFT", r.tLabel, "RIGHT", 10, 0)
    b.key, b.line, b.value = key, p.skillLine, target
    if not b:HasFocus() then b:SetText(tostring(target)) end
    b:Show()
    local atCap = target == maxRank
    local hint = atCap and L["(cap) - click to change, Enter to apply"] or L["click to change, Enter to apply"]
    if c.peer then hint = hint .. " " .. L["(your side only)"] end
    r.tHint:SetText(hint)
    r.tHint:Show()
    r.tMax.key, r.tMax.line = key, p.skillLine
    r.tMax:ClearAllPoints()
    r.tMax:SetPoint("LEFT", r.tHint, "RIGHT", 8, 0)
    r.tMax:SetShown(not atCap)
    yy = yy + 24
    r.bLabel:ClearAllPoints()
    r.bLabel:SetPoint("TOPLEFT", r, "TOPLEFT", PROF_W, -(yy + 3))
    r.bLabel:Show()
    local bb, budget = r.bBox, ns.BudgetFor(key)
    bb:ClearAllPoints()
    bb:SetPoint("LEFT", r.bLabel, "RIGHT", 10, 0)
    bb.key, bb.value = key, budget and tostring(math.floor(budget / 10000)) or ""
    if not bb:HasFocus() then bb:SetText(bb.value) end
    bb:Show()
    r.bHint:SetText(budget and L["Enter to apply"] or L["no limit - type gold, Enter to apply"])
    r.bHint:Show()
    yy = yy + 24
  end

  -- Budget banner: how far the budget goes, then the greyed rest and a way to drop the budget.
  local bannerDone = false
  local function BudgetBanner()
    if bannerDone or not d.budgetStop then return end
    bannerDone = true
    local bs = d.budgetStop
    local _, bh = Label(PROF_W, y - yy - 4, "|cffffd100" .. L["With your budget you can reach %d (target %d)."]:format(bs.reached, bs.target)
      .. "|r\n|cffb0b0b0" .. L["Filtered by the budget: the greyed steps need about %s more."]:format(bs.more) .. "|r",
      "GameFontNormal", RIGHT_W - 130)
    local lineKey = key
    Action(PROF_W + RIGHT_W - 124, y - yy - 2, L["Remove budget"], function() ns.SetBudget(lineKey, nil) end):SetWidth(122)
    yy = yy + math.max(bh, 24) + 10
  end
  for _, step in ipairs(d.steps or {}) do
    if step.over then BudgetBanner() end
    yy = yy + 4 + PlaceStep(PROF_W, y - yy - 2, RIGHT_W, { kind = "range", from = step.from, to = step.to,
      cost = step.cost, header = step.header, dim = step.over, back = step.back, net = step.net,
      costOk = step.copperOk }, own)
    if step.warn then
      local _, wh = Label(PROF_W + 4, y - yy - 2, "|cffff9933" .. step.warn .. "|r", nil, RIGHT_W - 4)
      yy = yy + wh + 4
    end
    for _, n in ipairs(step.notes or {}) do
      local _, nh = Label(PROF_W + 4, y - yy - 2, "|cff9d9d9d" .. n .. "|r", nil, RIGHT_W - 4)
      yy = yy + nh + 4
    end
    for idx, e in ipairs(step.entries) do
      if e.kind == "craft" and e.item and e.item ~= 0 then
        local hint
        local deTo = ns.Synergies and ns.Synergies.DisenchantTarget and ns.Synergies.DisenchantTarget(key, e.item)
        local deText = deTo and (deTo == key and L["Disenchant for your enchanting plan"]
          or L["Send to %s to disenchant"]:format(ShortName(deTo)))
        local s = e.spell == step.spell and step.sales
        if s then
          -- What the step's resale actually counts: "1 at the AH, disenchant 25 with you".
          local function R(x) return math.floor(x + 0.5) end
          local parts = {}
          if R(s.ah) > 0 then parts[#parts + 1] = L["%d at the AH"]:format(R(s.ah)) end
          if R(s.de) > 0 then
            parts[#parts + 1] = deText and (deText .. " (" .. R(s.de) .. ")")
              or L["disenchant %d with %s"]:format(R(s.de), s.deBy == key and L["you"] or ShortName(s.deBy or "?"))
          end
          if R(s.vendor) > 0 then parts[#parts + 1] = L["%d to a merchant"]:format(R(s.vendor)) end
          hint = #parts > 0 and table.concat(parts, ", ") or nil
        elseif not step.sales then
          hint = deText -- plan saved by an older version: no split known
        end
        if hint then
          e = { kind = e.kind, spell = e.spell, item = e.item, n = e.n, label = e.label, text = e.text, dim = e.dim,
            detail = (e.detail and e.detail ~= "" and (e.detail .. "  -  ") or "") .. "|cff80ff80" .. hint .. "|r" }
        end
      end
      yy = yy + PlaceStep(PROF_W + 4, y - yy, RIGHT_W - 4, e, own, idx % 2 == 0)
    end
  end
  BudgetBanner() -- no greyed step to put it before: at the end

  -- Totals to the target, both routes: gross | to buy | resale | net (hover: details).
  if d.totals then
    local t = d.totals
    local goal = need and need.target or target
    yy = yy + 4 + PlaceStep(PROF_W, y - yy - 2, RIGHT_W, { kind = "range",
      header = L["Total %d to %d (%s prices)"]:format(rank, goal, ns.PriceSourceName or "?") }, own)
    local lay = U.TOTAL_COLS
    yy = yy + PlaceStep(PROF_W, y - yy, RIGHT_W, { kind = "milestone", layout = lay, cols = {
      "|cff8f8f8f" .. L["Route"] .. "|r", "|cff8f8f8f" .. L["Gross"] .. "|r", "|cff8f8f8f" .. L["To buy"] .. "|r",
      "|cff8f8f8f" .. L["Resale"] .. "|r", "|cff8f8f8f" .. L["Net"] .. "|r" } }, own)
    local TM = ns.TotalMoney
    for i, rt in ipairs(t.routes) do
      local name = U.RouteName(rt.mode)
      if (rt.reached or goal) < goal then name = name .. " (" .. rt.reached .. ")" end
      name = rt.active and ("|cffffd100" .. name .. "|r") or ("|cffb0b0b0" .. name .. "|r")
      -- Unknown prices make a cost a minimum (">") but a profit a maximum ("<").
      local net = rt.net < 0 and ("|cff40ff40+" .. (rt.netOk and "" or "<") .. ns.Money(math.floor(-rt.net)) .. "|r")
        or TM(rt.net, rt.netOk)
      local tip = { { L["Gross"], TM(rt.brut, rt.brutOk) }, { L["To buy"], TM(rt.buy, rt.buyOk) },
        { L["Resale"], ShortMoney(rt.resale) },
        { L["Trainer & recipes"], rt.noTrainer and L["not counted"] or TM(rt.trainer, t.trainerOk) }, { L["Net"], net } }
      if rt.steps then tip[#tip + 1] = { L["Steps"], tostring(rt.steps) } end
      if rt.nBuy then tip[#tip + 1] = { L["Different mats to buy"], tostring(rt.nBuy) } end
      if (rt.reached or goal) < goal then tip[#tip + 1] = { L["Stops at"], tostring(rt.reached) } end
      yy = yy + PlaceStep(PROF_W, y - yy, RIGHT_W, { kind = "milestone", layout = lay, tip = tip, cols = {
        name, TM(rt.brut, rt.brutOk), TM(rt.buy, rt.buyOk), ShortMoney(rt.resale), net } }, own, i % 2 == 0)
    end
    local note = L["+ Trainer & recipes: %s (in the net). To buy = missing mats (AH + merchant); net = to buy - resale + trainer & recipes."]
      :format(TM(t.trainer, t.trainerOk))
    if #t.routes > 1 then note = note .. " " .. L["Other route: trainer not counted."] end
    if not (t.routes[1].brutOk and t.routes[1].buyOk and t.trainerOk) then
      note = note .. " " .. L["> = some prices are unknown: a cost is a minimum, a profit (+<) a maximum."]
    end
    local _, nh = Label(PROF_W, y - yy - 2, "|cff7f7f7f" .. note .. "|r", "GameFontDisableSmall", RIGHT_W)
    yy = yy + nh + 8
    if d.peak then
      local _, ph = Label(PROF_W, y - yy, "|cff7f7f7f" .. d.peak .. "|r", "GameFontDisableSmall", RIGHT_W)
      yy = yy + ph + 6
    end
    if d.sales and #d.sales > 0 then
      local _, sh = Label(PROF_W, y - yy, "|cffffd100" .. L["Sell the crafts:"] .. "|r\n" .. table.concat(d.sales, "\n"),
        "GameFontHighlightSmall", RIGHT_W)
      yy = yy + sh + 8
    end
  end

  local extra = {}
  if d.cost and not d.totals then extra[#extra + 1] = "|cffffd100" .. d.cost .. "|r" end
  if d.used then extra[#extra + 1] = "|cff80c080" .. d.used .. "|r" end
  if d.knownOnly then extra[#extra + 1] = "|cff9d9d9d" .. d.knownOnly .. "|r" end
  if d.incoming then extra[#extra + 1] = "|cff80ff80" .. d.incoming .. "|r" end
  for _, a in ipairs(d.alternatives or {}) do extra[#extra + 1] = "|cff66ccff" .. a .. "|r" end
  r.mid:ClearAllPoints()
  r.mid:SetPoint("TOPLEFT", r, "TOPLEFT", PROF_W, -(yy + 4))
  r.mid:SetText(table.concat(extra, "\n"))
  if #extra > 0 then yy = yy + 8 + r.mid:GetStringHeight() end
  yy = yy + 4

  -- Cost per milestone: collapsed behind a button by default so the plan stays easy to scan.
  local ms = ns.MilestoneRows(need)
  if ms then
    local ui = ComradeCraftDB.ui
    local showMs = ui.showMilestones and p.skillLine and ui.showMilestones[p.skillLine]
    local lineId = p.skillLine
    local mb = Action(PROF_W, y - yy - 2, showMs and L["Hide route comparison"] or L["Compare routes"], function()
      ui.showMilestones = ui.showMilestones or {}
      ui.showMilestones[lineId] = not ui.showMilestones[lineId] or nil
      ns.RefreshWindow()
    end)
    mb:SetWidth(155)
    yy = yy + 28
    if showMs then
      yy = yy + 2 + PlaceStep(PROF_W, y - yy, RIGHT_W, { kind = "range", from = 0, to = 0, header = ms.header }, own)
      yy = yy + PlaceStep(PROF_W, y - yy, RIGHT_W, { kind = "milestone", cols = { "|cff8f8f8f" .. L["Skill"] .. "|r",
        "|cff8f8f8f" .. L["Route"] .. "|r", "|cff8f8f8f" .. L["Mats"] .. "|r", "|cff8f8f8f" .. L["Sold back"] .. "|r",
        "|cff8f8f8f" .. L["Net cost"] .. "|r" } }, own)
      local mi = 0
      for _, row in ipairs(ms.rows) do
        for i, rt in ipairs(row.routes) do
          mi = mi + 1
          local name = U.RouteName(rt.mode)
          name = rt.active and ("|cffffd100" .. name .. "|r") or ("|cffb0b0b0" .. name .. "|r")
          local cols, tip = { i == 1 and ("%d-%d"):format(row.from, row.to) or "", name, "-", "-", "-" }, nil
          local m = rt.m
          if m then
            local net = rt.net
            cols[3] = ShortMoney(m.mats)
            cols[4] = m.best > 0 and ShortMoney(m.best) or ("|cff6f6f6f" .. L["nothing"] .. "|r")
            cols[5] = net < 0 and ("|cff40ff40+" .. ShortMoney(-net) .. "|r") or ShortMoney(net)
            local function Way(k)
              if k ~= "vendor" and m[k] == 0 and m[k .. "Missing"] then return L["unknown"] end
              return (m[k .. "Missing"] and ">" or "") .. ShortMoney(m[k])
            end
            tip = { { L["Mats"], ShortMoney(m.mats) }, { L["Sold to a merchant"], Way("vendor") },
              { L["Disenchanted"], Way("de") }, { L["At the auction house (-5%, deposit risk)"], Way("ah") },
              { L["Best way per item"], ShortMoney(m.best) }, { L["Net cost"], cols[5] } }
          end
          yy = yy + PlaceStep(PROF_W, y - yy, RIGHT_W, { kind = "milestone", cols = cols, tip = tip }, own, mi % 2 == 0)
        end
      end
      local _, nh = Label(PROF_W, y - yy - 2, "|cff7f7f7f" .. L["Net cost = mats minus the best resale of each item. A green + is a profit. Hover a line for the details."] .. "|r", "GameFontDisableSmall", RIGHT_W)
      yy = yy + nh + 8
    end
  end

  local items = need and SortedKeys(need.items) or {}
  for i, item in ipairs(items) do
    local col, line = (i - 1) % MAT_COLS, math.floor((i - 1) / MAT_COLS)
    local spare = ns.GroupSupply(item, key)
    PlaceMat(PROF_W + col * (MAT_W + 4), y - yy - line * (MAT_H + 4), item, need.items[item],
      L["Owned: %d / %d"]:format(need.have[item] or 0, need.gross[item] or 0)
        .. (spare > 0 and ("  |cff80ccff" .. L["group: %d"]:format(spare) .. "|r") or ""))
  end
  if #items > 0 then yy = yy + math.ceil(#items / MAT_COLS) * (MAT_H + 4) + 2 end

  local bottom = {}
  if d.vendor then bottom[#bottom + 1] = "|cffb0b0b0" .. d.vendor .. "|r" end
  if d.blocked then bottom[#bottom + 1] = "|cffff9933" .. d.blocked .. "|r" end
  r.bottom:ClearAllPoints()
  r.bottom:SetPoint("TOPLEFT", r, "TOPLEFT", PROF_W, -yy)
  r.bottom:SetText(table.concat(bottom, "\n"))
  if #bottom > 0 then yy = yy + r.bottom:GetStringHeight() + 4 end

  -- Next rank: the book (hover: vendors; click: waypoint) or where to learn it.
  if d.rank then
    yy = yy + 4 + PlaceStep(PROF_W, y - yy, RIGHT_W, { kind = "range", header = d.rank.title }, own)
    for _, e in ipairs(d.rank.entries) do yy = yy + PlaceStep(PROF_W + 4, y - yy, RIGHT_W - 4, e, own) end
    for _, n in ipairs(d.rank.notes) do
      local _, nh = Label(PROF_W + 4, y - yy - 2, "|cff9d9d9d" .. n .. "|r", nil, RIGHT_W - 4)
      yy = yy + nh + 6
    end
  end

  if own and p.skillLine and ComradeCraftDB and ComradeCraftDB.skippedLearn then
    local nSkip = 0
    for sp in pairs(ComradeCraftDB.skippedLearn) do
      if ns.Recipes[sp] and ns.Recipes[sp][1] == p.skillLine then nSkip = nSkip + 1 end
    end
    if nSkip > 0 then
      local line = p.skillLine
      local rb = Action(PROF_W, y - yy - 4, L["Reset skipped (%d)"]:format(nSkip), function()
        for sp in pairs(ComradeCraftDB.skippedLearn or {}) do
          if ns.Recipes[sp] and ns.Recipes[sp][1] == line then ComradeCraftDB.skippedLearn[sp] = nil end
        end
        ns.UpdateNeeds(ns.CharData(), true) -- skippedLearn is not in the plan-cache signature
        ns.RefreshWindow()
      end)
      rb:SetWidth(140)
      yy = yy + 28
    end
  end

  local h = math.max(r.shop:IsShown() and 76 or 48, yy + ROW_PAD)
  r:SetHeight(h)
  return h
end

function U.RenderPlan(key, c)
  local y = 0
  -- Route type of this character: cheapest (default), simplest or profitable (products sold
  -- back). Only its owner can change it; everything else (tooltips, give list, mail) follows it.
  local mode = ns.RouteMode(c)
  Label(0, y - 5, L["Route:"], "GameFontNormal", 60)
  Toggle(60, y, L["Cheapest"], mode == "cheap", not c.peer, function() ns.SetRouteMode(key, "cheap") end)
  Toggle(174, y, L["Simplest"], mode == "simple", not c.peer, function() ns.SetRouteMode(key, "simple") end)
  Toggle(288, y, L["Profitable"], mode == "profit", not c.peer, function() ns.SetRouteMode(key, "profit") end)
  local visibleLines = {}
  local plist = SortedKeys(c.professions or {})
  for _, pname in ipairs(plist) do
    local line = c.professions[pname].skillLine
    if LineVisible(line) and line then visibleLines[#visibleLines + 1] = line end
  end
  local canFoldAll = #visibleLines > 1 and not ComradeCraftDB.ui.prof
  local why = mode == "profit"
    and L["Picks recipes whose products sell back well. More crafts, so more mats: tooltips, the give list, mail and shopping all follow this route."]
    or mode == "simple" and L["Fewer recipe switches, fewer different mats, fewer recipes to fetch, for a little more gold."]
    or L["Spends the least gold, once your crafts are sold to a merchant."]
  if c.peer then why = why .. " " .. L["Chosen by its owner."] end
  if canFoldAll then
    local folded = AllCollapsed(visibleLines)
    Action(LIST_W - 100, y, folded and L["Expand all"] or L["Collapse all"],
      function() SetAllCollapsed(visibleLines, not folded) end)
  end
  -- Explanation on its own line under the three buttons (too narrow beside them).
  local _, hh = Label(60, y - 30, "|cff9d9d9d" .. why .. "|r", nil, LIST_W - 60)
  y = y - (30 + hh + 10)
  local own = key == ns.CharKey()
  if #plist == 0 then
    local _, h = Label(0, y, "|cff9d9d9d" .. L["No profession data. Open your profession windows."] .. "|r")
    return -y + h
  end
  local shown = 0
  for _, pname in ipairs(plist) do
    if LineVisible(c.professions[pname].skillLine) then
      shown = shown + 1
      y = y - LayoutProfession(y, pname, c.professions[pname], c, own, key)
    end
  end
  if shown == 0 then
    local _, h = Label(0, y, "|cff9d9d9d" .. L["No profession matches the filter."] .. "|r")
    return -y + h
  end
  return -y
end

function U.Matches(e, filter)
  if filter == "" then return true end
  local name = (e.name or ""):lower()
  local item = e.item ~= 0 and (ItemInfo(e.item) or ""):lower() or ""
  return name:find(filter, 1, true) or item:find(filter, 1, true)
end

-- Tags shown after a recipe: who needs its product, who it fits, its category.
function U.RecipeTags(e)
  local t = {}
  for _, n in ipairs(e.needers) do
    t[#t + 1] = ("|cff80ff80%s : %s|r"):format(ShortName(n.key), L["needs %d"]:format(n.n))
  end
  for _, u in ipairs(e.fits) do
    local rounded = u.gain and math.floor(u.gain + 0.5) or 0
    t[#t + 1] = "|cff66ccff" .. (rounded > 0 and L["upgrade for %s (+%d)"]:format(ShortName(u.key), rounded)
      or L["gear for %s"]:format(ShortName(u.key))) .. "|r"
  end
  -- Two lines fit in a row; the rest is summed up.
  if #t > 2 then t = { t[1], L["+%d more"]:format(#t - 1) } end
  return table.concat(t, "\n")
end
local Matches, RecipeTags = U.Matches, U.RecipeTags


function U.RenderCraft(key, c, filter)
  local y = 0
  local own = key == ns.CharKey()
  local byLine, nameOf = {}, {}
  for pname, p in pairs(c.professions or {}) do
    if p.skillLine then nameOf[p.skillLine] = ns.ProfName and ns.ProfName(p.skillLine, pname) or pname end
  end
  for _, e in ipairs(ns.CraftCatalog(key)) do
    if Matches(e, filter) and LineVisible(e.line) then
      byLine[e.line] = byLine[e.line] or {}
      table.insert(byLine[e.line], e)
    end
  end
  local lines = SortedKeys(byLine, function(a, b) return (nameOf[a] or "") < (nameOf[b] or "") end)
  if #lines == 0 then
    local _, h = Label(0, y, "|cff9d9d9d" .. L["No recipe matches."] .. "|r")
    return h
  end
  if #lines > 1 and not ComradeCraftDB.ui.prof then
    local folded = AllCollapsed(lines)
    Action(LIST_W - 100, y, folded and L["Expand all"] or L["Collapse all"],
      function() SetAllCollapsed(lines, not folded) end)
    y = y - 26
  end
  for _, line in ipairs(lines) do
    local list = byLine[line]
    y = y - Head(y, line, ("|cffffd100%s|r  |cff9d9d9d%s|r"):format(nameOf[line] or tostring(line),
      ns.Plural(#list, "%d recipe", "%d recipes")))
    if Collapsed(line) then list = {} end
    if #list > 0 then
      -- Column titles.
      Label(8 + 30, y, "|cff8f8f8f" .. L["Recipe and mats"] .. "|r", "GameFontDisableSmall", 200)
      Label(8 + COL_GROUP, y, "|cff8f8f8f" .. L["For the group"] .. "|r", "GameFontDisableSmall", COL_GROUP_W)
      Label(8 + COL_TYPE, y, "|cff8f8f8f" .. L["Type"] .. "|r", "GameFontDisableSmall", COL_TYPE_W)
      local ct = Label(LIST_W - 4 - COL_COST_W, y, "|cff8f8f8f" .. L["Mats cost"] .. "|r", "GameFontDisableSmall", COL_COST_W)
      ct:SetJustifyH("RIGHT")
      y = y - 16
    end
    for idx, e in ipairs(list) do
      PlaceRecipe(8, y, e, RecipeTags(e), L[e.category], own, idx % 2 == 0, key).requestTo = c.peer and key or nil
      y = y - RECIPE_H
    end
    y = y - 8
  end
  return -y
end

-- Shared bank alt view: searchable inventory of every item stored on this character (bags +
-- bank + mail), needed-by-you first, with 1-click Request buttons for remote bank alts.
function U.RenderBankAlt(key, c, filter)
  local y = 0
  local _, bh = Label(0, y, "|cff80ccff" .. L["Shared bank alt: all items on this character (bags, bank, mail) appear as available to your group, and members can request them via the addon."] .. "|r")
  y = y - bh - 10
  local stock = {}
  for _, src in ipairs({ c.bags or {}, c.bank or {}, c.mail or {} }) do
    for item, n in pairs(src) do
      if n > 0 and ns.IsBoP(item) == false then
        stock[item] = (stock[item] or 0) + n
      end
    end
  end
  local me = ns.CharData and ns.CharData()
  local list = {}
  for item, n in pairs(stock) do
    local name = ItemInfo(item) or ("item:" .. item)
    if filter == "" or name:lower():find(filter, 1, true) then
      local myNeed = me and ns.NeedOf and ns.NeedOf(me, item) or 0
      list[#list + 1] = { item = item, n = n, name = name, need = myNeed }
    end
  end
  if #list == 0 then
    local _, h = Label(0, y, "|cff9d9d9d" .. L["No items stored yet."] .. "|r")
    return -y + h
  end
  table.sort(list, function(a, b)
    if (a.need > 0) ~= (b.need > 0) then return a.need > 0 end
    if a.need ~= b.need then return a.need > b.need end
    if a.n ~= b.n then return a.n > b.n end
    return a.name < b.name
  end)
  local canReq = c.peer ~= nil and ns.Requests and ns.Requests.ShowItemDialog
  local cols = canReq and 2 or 3
  local w = math.floor((LIST_W - (cols - 1) * 4) / cols)
  local rowH = MAT_H + 4
  for i, it in ipairs(list) do
    local col, line = (i - 1) % cols, math.floor((i - 1) / cols)
    local x = col * (w + 4)
    local yy = y - line * rowH
    local sub = it.need > 0 and ("|cff40ff40" .. L["needs %d"]:format(it.need) .. "|r") or L["Shared bank alt"]
    local tileW = canReq and (w - 86) or w
    PlaceMat(x, yy, it.item, it.n, sub, tileW)
    if canReq then
      local itemId, want = it.item, it.need > 0 and math.min(it.n, it.need) or 1
      local br = Action(x + tileW + 4, yy - 9, L["Request"], function()
        ns.Requests.ShowItemDialog(key, itemId, want)
      end)
      br:SetWidth(80)
    end
  end
  return -y + math.ceil(#list / cols) * rowH + 4
end

-- Unlearned high-value patterns for this character (for yourself and your group):
-- shows who benefits, where to buy/farm (with drop rate when known & AH price if BoE), and 1-click Waypoint.
local PAT_H = 38
local function CreatePatternRow()
  local b = CreateFrame("Button", nil, U.content)
  b:SetHeight(PAT_H)
  b:SetWidth(LIST_W)
  b:SetHighlightTexture("Interface\\Buttons\\UI-Listbox-Highlight2", "ADD")
  b.bg = b:CreateTexture(nil, "BACKGROUND")
  b.bg:SetAllPoints()
  b.selfBar = b:CreateTexture(nil, "ARTWORK")
  b.selfBar:SetWidth(2)
  b.selfBar:SetPoint("TOPLEFT", 0, 0)
  b.selfBar:SetPoint("BOTTOMLEFT", 0, 0)
  b.selfBar:SetColorTexture(0.35, 0.88, 0.55, 0.9)
  b.selfBar:Hide()
  b.icon = b:CreateTexture(nil, "ARTWORK")
  b.icon:SetSize(26, 26)
  b.icon:SetPoint("LEFT", 6, 0)
  b.line1 = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  b.line1:SetPoint("TOPLEFT", 38, -4)
  b.line1:SetPoint("RIGHT", -102, 0)
  b.line1:SetJustifyH("LEFT")
  b.line1:SetWordWrap(false)
  b.line2 = b:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  b.line2:SetPoint("TOPLEFT", 38, -20)
  b.line2:SetPoint("RIGHT", -102, 0)
  b.line2:SetJustifyH("LEFT")
  b.line2:SetWordWrap(false)
  b:SetScript("OnEnter", function(self)
    local p = self.pat
    if not p then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    if p.item and p.item ~= 0 then GameTooltip:SetItemByID(p.item)
    elseif p.spell and GameTooltip.SetSpellByID then GameTooltip:SetSpellByID(p.spell) end
    if ns.AddSourceLines then ns.AddSourceLines(GameTooltip, p.spell) end
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  b:SetScript("OnClick", function(self)
    local p = self.pat
    if not p then return end
    if p.gold then -- a known money maker: open it (own character), shift-click links it
      if p.item and p.item ~= 0 and U.LinkOnShiftClick and U.LinkOnShiftClick(p.item) then return end
      if p.own then ns.OpenRecipe(p.spell) end
      return
    end
    if p.recipeItem and U.LinkOnShiftClick and U.LinkOnShiftClick(p.recipeItem) then return end
    if p.item and p.item ~= 0 and U.LinkOnShiftClick and U.LinkOnShiftClick(p.item) then return end
    if ns.WaypointRecipe then ns.WaypointRecipe(p.spell) end
  end)
  return b
end

function U.RenderPatterns(key, c, filter)
  local y = 0
  local _, ih = Label(0, y, "|cff9d9d9d" .. L["Valuable unlearned patterns for yourself and your group: where to buy or farm them, drop rate when known, and 1-click waypoints."] .. "|r")
  y = y - ih - 6
  local ui = ComradeCraftDB and ComradeCraftDB.ui or {}
  local groupMode = ui.patGroup or "all" -- "all" | "char" | "slot"
  Label(0, y - 5, L["Group by:"], "GameFontNormalSmall", 68)
  local function SetGroup(m)
    ComradeCraftDB.ui = ComradeCraftDB.ui or {}
    ComradeCraftDB.ui.patGroup = m
    ns.RefreshWindow()
  end
  Toggle(70, y, L["All"], groupMode == "all", true, function() SetGroup("all") end):SetWidth(72)
  Toggle(146, y, L["Character"], groupMode == "char", true, function() SetGroup("char") end):SetWidth(94)
  Toggle(244, y, L["Slot"], groupMode == "slot", true, function() SetGroup("slot") end):SetWidth(76)
  Toggle(324, y, L["Goldmaking"], groupMode == "gold", true, function() SetGroup("gold") end):SetWidth(104)
  y = y - 28
  if groupMode == "gold" then return U.RenderGold(key, c, filter, y) end

  local list = ns.Audit and ns.Audit.PatternsForCrafter and ns.Audit.PatternsForCrafter(key) or {}
  local filtered = {}
  for _, p in ipairs(list) do
    if LineVisible(p.line) then
      local name = (p.item and p.item ~= 0 and (ItemInfo(p.item))) or ns.SpellName(p.spell)
      local whoPlain = {}
      for i = 1, math.min(3, #p.forList) do whoPlain[#whoPlain + 1] = ShortName(p.forList[i].key) end
      local haystack = (name .. " " .. (p.sourceText or "") .. " " .. table.concat(whoPlain, " ") .. " " .. (p.prof or "")):lower()
      if filter == "" or haystack:find(filter, 1, true) then
        filtered[#filtered + 1] = p
      end
    end
  end

  local shown = 0
  local function DrawPatternRow(p)
    shown = shown + 1
    local name = (p.item and p.item ~= 0 and (ItemInfo(p.item))) or ns.SpellName(p.spell)
    local whoParts = {}
    for i = 1, math.min(3, #p.forList) do
      local f = p.forList[i]
      local sn = ShortName(f.key)
      whoParts[#whoParts + 1] = f.isSelf and ("|cff66e89a" .. sn .. "|r") or ns.ClassColored(f.key, f.class)
    end
    local row = Acquire(P.patternRows, CreatePatternRow)
    row.pat = p
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", U.content, "TOPLEFT", 0, y)
    local even = (shown % 2 == 0)
    if p.helpsSelf then
      row.bg:SetColorTexture(0.09, 0.19, 0.13, even and 0.50 or 0.34)
      row.selfBar:Show()
    else
      row.bg:SetColorTexture(even and 0.12 or 0.07, even and 0.12 or 0.07, even and 0.16 or 0.09, even and 0.44 or 0.24)
      row.selfBar:Hide()
    end
    local ico = (p.item and p.item ~= 0 and select(3, ItemInfo(p.item)))
      or (C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(p.spell)) or 134400
    row.icon:SetTexture(ico)
    if U.ApplyQualityBorder then U.ApplyQualityBorder(row, row.icon, p.item) end
    local skillTag = p.canLearn and ("|cff40ff40" .. L["can learn now"] .. "|r")
      or ("|cffffd100" .. L["needs skill %d"]:format(p.req) .. "|r")
    local more = #p.forList > 3 and (" +" .. (#p.forList - 3)) or ""
    row.line1:SetText(("|cffffffff%s|r  |cff9d9d9d(%s - %s)|r  %s: %s%s"):format(
      name, p.prof, skillTag, L["For"], table.concat(whoParts, ", "), more))
    row.line2:SetText("|cffc8d8ff" .. (p.sourceText or "") .. "|r")
    local spell = p.spell
    local bw = Action(LIST_W - 94, y - 7, L["Waypoint"], function()
      if ns.WaypointRecipe then ns.WaypointRecipe(spell) end
    end)
    bw:SetWidth(88)
    if bw.SetFrameLevel and row.GetFrameLevel then bw:SetFrameLevel(row:GetFrameLevel() + 2) end
    -- Skill too low: one click sets the profession's target to the pattern's required skill.
    local rank
    for _, pr in pairs(c.professions or {}) do if pr.skillLine == p.line then rank = pr.rank end end
    local canTarget = not p.canLearn and p.req and rank and p.req > rank
    row.line1:SetPoint("RIGHT", canTarget and -194 or -102, 0)
    row.line2:SetPoint("RIGHT", canTarget and -194 or -102, 0)
    if canTarget then
      local line, req = p.line, p.req
      local bt = Action(LIST_W - 186, y - 7, L["Target %d"]:format(req), function() ns.SetTarget(key, line, req) end)
      bt:SetWidth(88)
      if bt.SetFrameLevel and row.GetFrameLevel then bt:SetFrameLevel(row:GetFrameLevel() + 2) end
    end
    y = y - PAT_H - 2
  end

  if groupMode == "char" then
    local byChar, order = {}, {}
    for _, p in ipairs(filtered) do
      local f = p.forList[1]
      if f then
        if not byChar[f.key] then
          byChar[f.key] = { key = f.key, class = f.class, isSelf = f.isSelf, level = f.level or 1, items = {} }
          order[#order + 1] = byChar[f.key]
        end
        byChar[f.key].items[#byChar[f.key].items + 1] = p
      end
    end
    table.sort(order, function(a, b)
      if a.isSelf ~= b.isSelf then return a.isSelf end
      if a.level ~= b.level then return a.level > b.level end
      return a.key < b.key
    end)
    for _, g in ipairs(order) do
      y = y - SectionBar(0, y, LIST_W, ns.ClassColored(g.key, g.class), L["Lvl %d"]:format(g.level)) - 4
      for _, p in ipairs(g.items) do DrawPatternRow(p) end
      y = y - 6
    end
  elseif groupMode == "slot" then
    local SLOT_CATS = {
      { "Weapon", L["Weapon"] }, { "Armor", L["Armor"] }, { "Enchants", L["Enchants"] },
      { "Bags", L["Bags"] }, { "Consumables", L["Consumables"] }, { "Other", L["Other"] },
    }
    local byCat = {}
    for _, p in ipairs(filtered) do
      local sg = p.slotGroup or "Other"
      byCat[sg] = byCat[sg] or {}
      byCat[sg][#byCat[sg] + 1] = p
    end
    for _, def in ipairs(SLOT_CATS) do
      local items = byCat[def[1]]
      if items and #items > 0 then
        y = y - SectionBar(0, y, LIST_W, "|cffffd100" .. def[2] .. "|r", tostring(#items)) - 4
        for _, p in ipairs(items) do DrawPatternRow(p) end
        y = y - 6
      end
    end
  else
    for _, p in ipairs(filtered) do DrawPatternRow(p) end
  end

  if shown == 0 then
    local _, eh = Label(0, y, "|cff9d9d9d" .. L["No unlearned upgrade patterns found for this character right now."] .. "|r")
    y = y - eh
  end
  return -y + 4
end


-- Goldmaking: per profession, the known crafts that earn the most per day at the AH's pace and
-- the unlearned recipes worth buying (price, payback); what-if for a profession you lack.
local CRAFT_LINES = { 171, 164, 185, 333, 202, 129, 165, 197 }
local function GoldDetail(e)
  local parts = { L["net %s per craft"]:format(ns.Money(math.floor(e.net))) }
  if e.vendor then
    parts[#parts] = L["net %s per craft at a merchant"]:format(ns.Money(math.floor(e.net)))
  elseif e.perDay then parts[#parts + 1] = L["~%d sold per day"]:format(math.floor(e.perDay + 0.5)) end
  if e.vendor then -- no market limit
  elseif e.daily then
    parts[#parts + 1] = L["~%s per day"]:format(ns.Money(math.floor(e.daily)))
  elseif e.cooldown then
    parts[#parts + 1] = L["once per cooldown"]
  else
    parts[#parts + 1] = L["sales volume unknown"]
  end
  for _, s in ipairs(e.subs or {}) do
    local name = ItemInfo(s.item) or ("#" .. s.item)
    parts[#parts + 1] = (s.known and L["craft the %s yourself"] or L["craft the %s yourself (recipe to learn)"]):format(name)
  end
  if e.optimalBatch and e.optimalBatch > 0 then
    parts[#parts + 1] = L["optimal batch q*=%d"]:format(e.optimalBatch)
  end
  return table.concat(parts, " - ")
end

function U.RenderGold(key, c, filter, y)
  local own = key == ns.CharKey()
  local _, ih = Label(0, y, "|cff9d9d9d" .. L["Crafts that earn the most at the auction house, at the pace it buys them (mats bought or crafted, whichever is cheaper; after the cut and deposit)."] .. "|r")
  y = y - ih - 6
  if not ns.PriceSource then
    local _, h = Label(0, y, "|cff9d9d9d" .. L["No auction prices yet: scan the auction house or install TSM or Auctionator."] .. "|r")
    y = y - h - 6
  elseif ns.Solver and ns.Solver.EvaluateCooldownPortfolio then
    local pf = ns.Solver.EvaluateCooldownPortfolio({ skipAltPayback = true })
    if pf and (pf.readyCount > 0 or pf.soon2hCount > 0 or pf.totalDailyCoupon > 0) then
      local _, ch = Label(0, y, "|cff40ff80" .. L["Cooldown portfolio: %d ready (%s), %d within 2h, ~%s/day total"]:format(
        pf.readyCount, ns.Money(math.floor(pf.readyValueCopper + 0.5)),
        pf.soon2hCount, ns.Money(math.floor(pf.totalDailyCoupon + 0.5))) .. "|r")
      y = y - ch - 6
    end
  end
  local shown = 0
  local function Row(e, line1, line2, waypoint, buttons)
    shown = shown + 1
    local row = Acquire(P.patternRows, CreatePatternRow)
    row.pat = { spell = e.spell, item = e.item, gold = not waypoint, own = own }
    row:ClearAllPoints()
    row:SetPoint("TOPLEFT", U.content, "TOPLEFT", 0, y)
    local even = (shown % 2 == 0)
    row.bg:SetColorTexture(even and 0.12 or 0.07, even and 0.12 or 0.07, even and 0.16 or 0.09, even and 0.44 or 0.24)
    row.selfBar:Hide()
    row.icon:SetTexture((e.item and e.item ~= 0 and select(3, ItemInfo(e.item))) or 134400)
    if U.ApplyQualityBorder then U.ApplyQualityBorder(row, row.icon, e.item) end
    row.line1:SetText(line1)
    row.line2:SetText(line2)
    local right = waypoint and -102 or buttons and (own and -194 or -102) or -6
    row.line1:SetPoint("RIGHT", right, 0)
    row.line2:SetPoint("RIGHT", right, 0)
    if buttons then
      local br = Action(LIST_W - 94, y - 7, L["Restock"], function() ns.RestockGoldCraft(key, e) end)
      br:SetWidth(88)
      if br.SetFrameLevel and row.GetFrameLevel then br:SetFrameLevel(row:GetFrameLevel() + 2) end
      if own then
        local bq = Action(LIST_W - 186, y - 7, L["Queue"], function() ns.QueueGoldCraft(e) end)
        bq:SetWidth(88)
        if bq.SetFrameLevel and row.GetFrameLevel then bq:SetFrameLevel(row:GetFrameLevel() + 2) end
      end
    end
    if waypoint then
      local spell = e.spell
      local bw = Action(LIST_W - 94, y - 7, L["Waypoint"], function() ns.WaypointRecipe(spell) end)
      bw:SetWidth(88)
      if bw.SetFrameLevel and row.GetFrameLevel then bw:SetFrameLevel(row:GetFrameLevel() + 2) end
    end
    y = y - PAT_H - 2
  end
  local function Kind(e)
    if e.stackable == nil then return "" end
    return e.stackable and ("  |cff80c0ff" .. L["stackable"] .. "|r") or ("  |cffb0b0b0" .. L["one by one"] .. "|r")
  end
  local function Match(e)
    local name = (ItemInfo(e.item) or ns.SpellName(e.spell) or ""):lower()
    return filter == "" or name:find(filter, 1, true)
  end
  local have = {}
  for _, p in pairs(c.professions or {}) do
    if p.skillLine and not ns.GATHERING[p.skillLine] then have[p.skillLine] = true end
  end
  for pname, p in pairs(c.professions or {}) do
    local line = p.skillLine
    if line and not ns.GATHERING[line] and LineVisible(line) then
      local prof = ns.ProfName(line, pname)
      local shuffles = ns.VendorShuffles(c, line)
      if #shuffles > 0 then
        y = y - SectionBar(0, y, LIST_W, "|cffffd100" .. prof .. "|r", L["No risk: sell to a merchant"]) - 4
        for _, e in ipairs(shuffles) do
          if Match(e) then
            Row(e, ("|cffffffff%s|r"):format(ItemInfo(e.item) or ns.SpellName(e.spell)),
              "|cffc8d8ff" .. GoldDetail(e) .. "|r", false, true)
          end
        end
      end
      y = y - SectionBar(0, y, LIST_W, "|cffffd100" .. prof .. "|r", L["Repeat goldmakers"]) - 4
      local n0 = shown
      for _, e in ipairs(ns.PriceSource and ns.Goldmakers(c, line) or {}) do
        if Match(e) then
          Row(e, ("|cffffffff%s|r%s"):format(ItemInfo(e.item) or ns.SpellName(e.spell), Kind(e)),
            "|cffc8d8ff" .. GoldDetail(e) .. "|r", false, true)
        end
      end
      if shown == n0 then
        local _, h = Label(0, y, "|cff9d9d9d" .. L["No known recipe makes money at current prices."] .. "|r")
        y = y - h - 4
      end
      local cds = ns.PriceSource and ns.Goldmakers(c, line, false, true) or {}
      if #cds > 0 then
        y = y - SectionBar(0, y, LIST_W, "|cffffd100" .. prof .. "|r", L["Cooldown goldmakers"]) - 4
        for _, e in ipairs(cds) do
          if Match(e) then
            local readyAt = c.cooldowns and c.cooldowns[e.spell]
            local nowS = (GetServerTime and GetServerTime()) or time()
            local left = readyAt and readyAt - nowS or 0
            local dur = left > 60 and U.FormatDuration(left):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") or nil
            local state = dur and ("|cffff8040" .. L["ready in %s"]:format(dur) .. "|r")
              or ("|cff40ff40" .. L["ready"] .. "|r")
            Row(e, ("|cffffffff%s|r  %s"):format(ItemInfo(e.item) or ns.SpellName(e.spell), state),
              "|cffc8d8ff" .. GoldDetail(e) .. "|r")
          end
        end
      end
      local recipes = ns.PriceSource and ns.ProfitableRecipes(c, line, p.rank) or {}
      if #recipes > 0 then
        y = y - SectionBar(0, y, LIST_W, "|cffffd100" .. prof .. "|r", L["Recipes worth buying"]) - 4
        for _, e in ipairs(recipes) do
          if Match(e) then
            local tag = e.canLearn and ("|cff40ff40" .. L["can learn now"] .. "|r")
              or ("|cffffd100" .. L["needs skill %d"]:format(e.req or 0) .. "|r")
            Row(e, ("|cffffffff%s|r  |cff9d9d9d(%s)|r  %s"):format(ns.SpellName(e.spell), tag,
              L["recipe %s, paid back in %d crafts"]:format(ns.Money(e.price), e.payback)),
              "|cffc8d8ff" .. GoldDetail(e) .. "|r", true)
          end
        end
      end
      y = y - 6
    end
  end
  -- What-if: a crafting profession this character does not have.
  local ui = ComradeCraftDB.ui or {}
  local x = 0
  local _, wh = Label(0, y - 5, L["What if I learned:"], "GameFontNormalSmall", 120)
  x = 124
  for _, line in ipairs(CRAFT_LINES) do
    if not have[line] then
      local l = line
      local b = Toggle(x, y, ns.ProfName(line, tostring(line)), ui.goldWhatIf == line, true, function()
        ComradeCraftDB.ui = ComradeCraftDB.ui or {}
        ComradeCraftDB.ui.goldWhatIf = ComradeCraftDB.ui.goldWhatIf ~= l and l or nil
        ns.RefreshWindow()
      end, true)
      b:SetWidth(96)
      x = x + 100
      if x > LIST_W - 96 then x, y = 124, y - 26 end
    end
  end
  y = y - math.max(wh, 26) - 4
  local wi = ui.goldWhatIf
  if wi and not have[wi] and ns.PriceSource then
    local n0 = shown
    for _, e in ipairs(ns.Goldmakers(c, wi, true)) do
      if Match(e) then
        Row(e, ("|cffffffff%s|r%s  |cffffd100%s|r"):format(ItemInfo(e.item) or ns.SpellName(e.spell), Kind(e),
          L["needs skill %d"]:format(e.req or 0)), "|cffc8d8ff" .. GoldDetail(e) .. "|r")
      end
    end
    if shown == n0 then
      local _, h = Label(0, y, "|cff9d9d9d" .. L["No known recipe makes money at current prices."] .. "|r")
      y = y - h - 4
    end
  end
  return -y + 4
end
