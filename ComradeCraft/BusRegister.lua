-- BusRegister.lua (ComradeCraft - Native LibComradeBus-1.0 Registration, MIT License)
-- Registers craft.cost@1, craft.reserve@1, and craft.unlock@1 on LibComradeBus-1.0,
-- consumes price.* ports when available, and exposes /comrade health & /comrade perf.

local _, ns = ...
if type(ns) ~= "table" then ns = {} end

local G = type(_G) == "table" and _G or {}
local function GetBus()
  if type(G.LibStub) == "table" and type(G.LibStub.GetLibrary) == "function" then
    local lib = G.LibStub:GetLibrary("LibComradeBus-1.0", true)
    if lib then return lib end
  end
  return type(G.LibComradeBus) == "table" and G.LibComradeBus or nil
end

local tonumber, type, pcall = tonumber, type, pcall

local function RecipeCost(spellID)
  local r = ns.Recipes and ns.Recipes[spellID]
  if not r then return nil end
  local mats = type(r[7]) == "table" and r[7] or r[6]
  if type(mats) ~= "table" then return nil end
  local total = 0
  for i = 1, #mats, 2 do
    local matID, qty = mats[i], mats[i + 1] or 1
    local c = ns.BuyCost and ns.BuyCost(matID, qty)
    if not c then
      local v = ns.ItemValue and ns.ItemValue(matID)
      if not v then return nil end
      c = v * qty
    end
    total = total + c
  end
  return total
end

local function ItemCraftCost(itemID)
  if not (itemID and ns.Recipes) then return nil end
  local best, bestSpell = nil, nil
  for spell, r in pairs(ns.Recipes) do
    if r[5] == itemID then
      local rc = RecipeCost(spell)
      local outQ = (type(r[7]) == "table" and tonumber(r[6])) or 1
      local c = rc and math.floor(rc / math.max(1, outQ) + 0.5) or nil
      if c and (not best or c < best) then
        best, bestSpell = c, spell
      end
    end
  end
  return best, bestSpell
end

local BUS_FLOOR_TTL = 5
local _busFloorMemo, _busFloorMemoT, _busDeMemo = {}, {}, {}
local function BusNow()
  return (type(G.GetTime) == "function" and G.GetTime()) or (type(time) == "function" and time()) or 0
end
if type(ns.On) == "function" then
  ns.On("AUCTION_HOUSE_CLOSED", function() _busFloorMemo, _busFloorMemoT, _busDeMemo = {}, {}, {} end)
  ns.On("COMMODITY_SEARCH_RESULTS_UPDATED", function(iid) if iid then _busFloorMemo[iid], _busFloorMemoT[iid] = nil, nil end end)
  ns.On("ITEM_SEARCH_RESULTS_UPDATED", function(ik) if type(ik) == "table" and ik.itemID then _busFloorMemo[ik.itemID], _busFloorMemoT[ik.itemID] = nil, nil end end)
end
local function WrapPriceDetection(bus)
  if ns._busPriceWrapped or type(ns.DetectPriceSource) ~= "function" then return end
  ns._busPriceWrapped = true
  local origDetect = ns.DetectPriceSource
  local origDE = ns.DisenchantPrice
  ns.DetectPriceSource = function(justRecordedLive)
    origDetect(justRecordedLive)
    if bus.HasProvider("price.floor@1") then
      local prevFn = (ns.PriceSource ~= ns._busPriceFn) and ns.PriceSource or nil
      ns._busPriceFn = function(item)
        if not item then return nil end
        local live = ns.LiveAHPrice and ns.LiveAHPrice(item, 6 * 3600)
        if live and live > 0 then return live end
        local now = BusNow()
        local m = _busFloorMemo[item]
        local mt = _busFloorMemoT[item]
        if m == nil or mt == nil or now < mt or (now - mt) >= BUS_FLOOR_TTL then
          local bp = bus.Query("price.floor@1", "get", item)
          if type(bp) == "number" and bp > 0 then m = bp
          elseif prevFn then m = prevFn(item) or false
          else m = false end
          _busFloorMemo[item] = m
          _busFloorMemoT[item] = now
        end
        return m or nil
      end
      ns.PriceSource = ns._busPriceFn
      if not ns.PriceSourceName then ns.PriceSourceName = "ComradeBus" end
    end
    if bus.HasProvider("price.de@1") then
      ns.DisenchantPrice = function(item)
        if not item then return nil end
        local m = _busDeMemo[item]
        if m == nil then
          local bde = bus.Query("price.de@1", "get", item)
          if type(bde) == "number" and bde > 0 then m = bde
          elseif origDE then m = origDE(item) or false
          else m = false end
          _busDeMemo[item] = m
        end
        return m or nil
      end
    end
  end
end

-- What one cast of a cooldown craft earns now, read again at most once a minute.
local _cdNet, _cdNetAt = {}, 0
local function CooldownNet(spell, now)
  if now - _cdNetAt >= 60 or now < _cdNetAt then _cdNet, _cdNetAt = {}, now end
  local v = _cdNet[spell]
  if v == nil then
    local ok, e = pcall(ns.Solver.EvaluateCooldownSpell, spell)
    v = ok and type(e) == "table" and e or false
    _cdNet[spell] = v
  end
  return v or nil
end

-- Long-cooldown crafts of your own characters (Mooncloth, transmutes, a Salt Shaker held), the ready
-- ones first: { charKey, spellID, name, profID, outputItem, known, ready, remainingSec, readyAt,
-- netProfitC, net_copper }. A character without the recipe has no row.
local function CooldownCrafts()
  local db = G.ComradeCraftDB
  local now = (G.GetServerTime and G.GetServerTime()) or time()
  local rows = {}
  if not (db and type(db.chars) == "table" and ns.IsCooldownRecipe and ns.Solver) then return rows end
  for key, c in pairs(db.chars) do
    if type(c) == "table" then
      local cds = type(c.cooldowns) == "table" and c.cooldowns
        or type(db.cooldowns) == "table" and type(db.cooldowns[key]) == "table" and db.cooldowns[key] or {}
      local function Add(spell, line)
        local e = CooldownNet(spell, now)
        local r = ns.Recipes and ns.Recipes[spell]
        local readyAt = tonumber(cds[spell]) or 0
        local left = math.max(0, readyAt - now)
        local net = e and math.floor(e.netPerCast + 0.5) or nil
        rows[#rows + 1] = {
          charKey = key, spellID = spell, name = ns.SpellName and ns.SpellName(spell) or (e and e.name),
          profID = line, outputItem = r and r[5] or (e and e.outputItem), known = true,
          ready = left <= 0, remainingSec = left, readyAt = readyAt,
          netProfitC = net, net_copper = left <= 0 and net or 0,
        }
      end
      for line, set in pairs(type(c.known) == "table" and c.known or {}) do
        for spell in pairs(type(set) == "table" and set or {}) do
          if type(spell) == "number" and ns.Recipes[spell] and ns.IsCooldownRecipe(spell) then Add(spell, line) end
        end
      end
      for item, icd in pairs(ns.ITEM_COOLDOWNS or {}) do
        if (c.bags and c.bags[item] or 0) + (c.bank and c.bank[item] or 0) > 0 then Add(icd.spell, icd.line) end
      end
    end
  end
  table.sort(rows, function(a, b)
    if a.ready ~= b.ready then return a.ready end
    if a.ready and (a.netProfitC or 0) ~= (b.netProfitC or 0) then return (a.netProfitC or 0) > (b.netProfitC or 0) end
    if a.remainingSec ~= b.remainingSec then return a.remainingSec < b.remainingSec end
    if a.charKey ~= b.charKey then return a.charKey < b.charKey end
    return a.spellID < b.spellID
  end)
  return rows
end

local function RegisterWithBus()
  local bus = GetBus()
  if not bus then return false end
  bus.RegisterAddon("ComradeCraft")

  bus.Provide("craft.cost@1", "ComradeCraft", {
    recipeCost = RecipeCost,
    itemCost = ItemCraftCost,
    buyCost = function(itemID, n)
      return ns.BuyCost and ns.BuyCost(itemID, n or 1) or nil
    end,
    resale = function(itemID)
      return ns.ResaleOptions and ns.ResaleOptions(itemID) or nil
    end,
  }, { priority = 80 })

  bus.Provide("craft.reserve@1", "ComradeCraft", {
    get = function(itemID)
      return ns.Reserve and ns.Reserve.Get and ns.Reserve.Get(itemID) or nil
    end,
    isReserved = function(itemID)
      return (ns.Reserve and ns.Reserve.Get and ns.Reserve.Get(itemID) ~= nil) and true or false
    end,
    incomingFor = function(targetKey, itemID)
      return ns.Reserve and ns.Reserve.IncomingFor and ns.Reserve.IncomingFor(targetKey, itemID) or {}
    end,
    forTarget = function(toKey)
      return ns.Reserve and ns.Reserve.ForTarget and ns.Reserve.ForTarget(toKey) or {}
    end,
  }, { priority = 80 })

  bus.Provide("craft.unlock@1", "ComradeCraft", {
    get = CooldownCrafts,
    reqSkill = function(spellID)
      return ns.Solver and ns.Solver.RecipeReqSkill and ns.Solver.RecipeReqSkill(spellID) or nil
    end,
    recipeStatus = function(itemID)
      return ns.Loot and ns.Loot.RecipeStatus and ns.Loot.RecipeStatus(itemID) or nil
    end,
    trainerHighlights = function()
      return ns.Trainer and ns.Trainer.Highlights and ns.Trainer.Highlights() or {}
    end,
  }, { priority = 80 })

  if type(ns.RegisterExternalProvider) == "function" then
    ns.RegisterExternalProvider("LibComradeBus", {
      getVendorSell = function(itemID)
        if not bus.HasProvider("price.vendor@1") then return nil end
        return bus.Query("price.vendor@1", "get", itemID)
      end,
      getBook = function(itemID, house)
        if not bus.HasProvider("price.floor@1") then return nil end
        local p, _, book = bus.Query("price.floor@1", "get", itemID, 0, house)
        if type(book) == "table" and type(book.p1) == "number" and book.p1 > 0 then
          return book
        end
        if type(p) == "number" and p > 0 then
          return { p1 = p }
        end
        return nil
      end,
      getSaleRate = function(itemID)
        if not bus.HasProvider("price.netExit@1") then return nil end
        local _, rate = bus.Query("price.netExit@1", "get", itemID)
        if type(rate) == "number" and rate >= 0 then return rate end
        return nil
      end,
    })
  end

  WrapPriceDetection(bus)

  if type(ns.commands) == "table" then
    ns.commands.health = function()
      bus.PrintHealth(ns.Print)
    end
    ns.commands.perf = function()
      bus.PrintPerf(ns.Print)
    end
  end

  return true
end

ns.BusRegister = {
  Register = RegisterWithBus,
  RecipeCost = RecipeCost,
  ItemCraftCost = ItemCraftCost,
}

RegisterWithBus()
if type(ns.On) == "function" then
  ns.On("PLAYER_LOGIN", function()
    local bus = GetBus()
    if bus then WrapPriceDetection(bus) end
    if type(ns.DetectPriceSource) == "function" then pcall(ns.DetectPriceSource) end
  end)
end

return ns.BusRegister
