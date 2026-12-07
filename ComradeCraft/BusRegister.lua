-- BusRegister.lua (ComradeCraft — Native LibComradeBus-1.0 Registration, MIT License)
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
  local mats = r[6]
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
      local c = RecipeCost(spell)
      if c and (not best or c < best) then
        best, bestSpell = c, spell
      end
    end
  end
  return best, bestSpell
end

local function WrapPriceDetection(bus)
  if ns._busPriceWrapped or type(ns.DetectPriceSource) ~= "function" then return end
  ns._busPriceWrapped = true
  local origDetect = ns.DetectPriceSource
  ns.DetectPriceSource = function(justRecordedLive)
    origDetect(justRecordedLive)
    if bus.HasProvider("price.floor@1") then
      local prevFn = ns.PriceSource
      ns.PriceSource = function(item)
        local live = ns.LiveAHPrice and ns.LiveAHPrice(item, 6 * 3600)
        if live and live > 0 then return live end
        local bp = bus.Query("price.floor@1", "get", item)
        if type(bp) == "number" and bp > 0 then return bp end
        if prevFn then return prevFn(item) end
        return nil
      end
      if not ns.PriceSourceName then
        ns.PriceSourceName = "ComradeBus"
      end
    end
    if bus.HasProvider("price.de@1") then
      local prevDE = ns.DisenchantPrice
      ns.DisenchantPrice = function(item)
        local bde = bus.Query("price.de@1", "get", item)
        if type(bde) == "number" and bde > 0 then return bde end
        if prevDE then return prevDE(item) end
        return nil
      end
    end
  end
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
