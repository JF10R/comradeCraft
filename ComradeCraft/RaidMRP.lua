-- RaidMRP: Time-phased T-7d -> T-1d Cooldown & Reagent Material Requirements Planner
-- for guild raid kits + compact `!CC1:` Discord/chat share string (330 4.1 #5 / 319 #6).
-- Pure Lua 5.1, 100% enUS English, zero undeclared globals.
local _, ns = ...

local RaidMRP = {}
ns.RaidMRP = RaidMRP

local SHARE_PREFIX = "!CC1:"
local DAY_SEC = 86400
local MAX_BOM_DEPTH = 4

-- Canonical WoW Forever 1.60.1 raid kit presets (per 40-player raid night baseline).
RaidMRP.PRESETS = {
  mc_bwl = {
    name = "MC/BWL 40-Man Kit",
    rosterSize = 40,
    items = {
      [13457] = 40, -- Greater Fire Protection Potion
      [13445] = 40, -- Elixir of Superior Defense
      [13452] = 40, -- Elixir of the Mongoose
      [13454] = 20, -- Greater Arcane Elixir
      [14342] = 4,  -- Mooncloth (cooldown-gated)
    },
  },
  aq40 = {
    name = "AQ40 40-Man Kit",
    rosterSize = 40,
    items = {
      [13458] = 80, -- Greater Nature Protection Potion
      [13452] = 40, -- Elixir of the Mongoose
      [13512] = 10, -- Flask of Supreme Power
      [12360] = 4,  -- Arcanite Bar (cooldown-gated)
    },
  },
  naxx = {
    name = "Naxxramas 40-Man Kit",
    rosterSize = 40,
    items = {
      [13459] = 80, -- Greater Shadow Protection Potion
      [13456] = 80, -- Greater Frost Protection Potion
      [13510] = 8,  -- Flask of the Titans
      [13512] = 12, -- Flask of Supreme Power
      [14342] = 6,  -- Mooncloth
    },
  },
  forever_raid1_dec9 = {
    name = "Onyxia 40p / Hyjal 20p / Barrow Deeps 10p Launch Kit",
    rosterSize = 40,
    items = {
      [13457] = 40, -- Greater Fire Protection Potion
      [13452] = 40, -- Elixir of the Mongoose
      [13454] = 20, -- Greater Arcane Elixir
      [13445] = 40, -- Elixir of Superior Defense
      [20007] = 20, -- Mageblood Potion
      [13931] = 40, -- Nightfin Soup
      [13928] = 40, -- Grilled Squid
      [12218] = 40, -- Monster Omelet
      [18045] = 40, -- Tender Wolf Steak
      [12217] = 20, -- Dragonbreath Chili
      [14530] = 80, -- Heavy Runecloth Bandage
      [14342] = 4,  -- Mooncloth
      [12360] = 4,  -- Arcanite Bar
      [16203] = 8,  -- Greater Eternal Essence
      [16204] = 20, -- Illusion Dust
    },
  },
}

-- Canonical cooldown durations (seconds) for MRP scheduling.
local COOLDOWN_HOURS = {
  [18560] = 95, -- Mooncloth
  [17187] = 47, -- Transmute: Arcanite
  [19566] = 71, -- Salt Shaker
  [17566] = 23, -- Transmute: Undeath to Water
  [17561] = 23, -- Transmute: Water to Air
  [17562] = 23, -- Transmute: Earth to Water
  [17559] = 23, -- Transmute: Air to Fire
  [17560] = 23, -- Transmute: Fire to Earth
  [17565] = 23, -- Transmute: Life to Earth
}

-- Elemental-to-elemental transmutes should not replace raw Elemental Fire/Water/Earth/Air
-- when expanding raid consumable BOMs (players buy/farm raw elementals, not chain transmutes).
local ELEMENTAL_TRANSMUTES = {
  [17559] = true, [17560] = true, [17561] = true, [17562] = true, [17565] = true, [17566] = true,
  [25146] = true, -- Transmute: Elemental Fire (Heart of Fire -> 3x Elemental Fire)
}

local function BuildProducerMap()
  local prod = {}
  for spell, r in pairs(ns.Recipes or {}) do
    local outItem = r[5]
    if outItem and outItem > 0 and not ELEMENTAL_TRANSMUTES[spell] then
      local cur = prod[outItem]
      local isCD = COOLDOWN_HOURS[spell] ~= nil or (ns.IsCooldownRecipe and ns.IsCooldownRecipe(spell) == true)
      local curCD = cur and (COOLDOWN_HOURS[cur] ~= nil or (ns.IsCooldownRecipe and ns.IsCooldownRecipe(cur) == true))
      -- Prefer non-cooldown producers over cooldown producers; break ties by lowest spellID.
      if not cur or (curCD and not isCD) or (curCD == isCD and spell < cur) then
        prod[outItem] = spell
      end
    end
  end
  return prod
end

local function LookupPrice(itemID, opts)
  if opts and type(opts.prices) == "table" and type(opts.prices[itemID]) == "number" then
    return opts.prices[itemID]
  end
  if opts and type(opts.priceFn) == "function" then
    local p = opts.priceFn(itemID)
    if type(p) == "number" and p > 0 then return p end
  end
  if ns.PriceSource then
    local p = ns.PriceSource(itemID)
    if type(p) == "number" and p > 0 then return p end
  end
  local ip = ns.ItemPrices and ns.ItemPrices[itemID]
  if ip and type(ip[2]) == "number" and ip[2] > 0 then return ip[2] end
  if ip and type(ip[1]) == "number" and ip[1] > 0 then return ip[1] end
  return 0
end

local function PoolGroupStock(opts)
  local chars = (opts and opts.chars) or (ns.AllChars and ns.AllChars()) or (ComradeCraftDB and ComradeCraftDB.chars) or {}
  local stock = {}
  local cdAlts = {} -- [spellID] = { { charKey, readyAt }, ... }
  for key, c in pairs(chars) do
    if type(c) == "table" then
      for _, src in ipairs({ c.bags or {}, c.bank or {}, c.mail or {} }) do
        for id, n in pairs(src) do
          if type(id) == "number" and (n or 0) > 0 then
            stock[id] = (stock[id] or 0) + math.floor(n)
          end
        end
      end
      for sp, readyAt in pairs(c.cooldowns or {}) do
        if type(sp) == "number" and type(readyAt) == "number" then
          cdAlts[sp] = cdAlts[sp] or {}
          cdAlts[sp][#cdAlts[sp] + 1] = { charKey = key, readyAt = readyAt }
        end
      end
      for _, knownSet in pairs(c.known or {}) do
        if type(knownSet) == "table" then
          for sp in pairs(knownSet) do
            if COOLDOWN_HOURS[sp] or (ns.IsCooldownRecipe and ns.IsCooldownRecipe(sp)) then
              cdAlts[sp] = cdAlts[sp] or {}
              local exists = false
              for i = 1, #cdAlts[sp] do
                if cdAlts[sp][i].charKey == key then exists = true break end
              end
              if not exists then
                cdAlts[sp][#cdAlts[sp] + 1] = { charKey = key, readyAt = 0 }
              end
            end
          end
        end
      end
    end
  end
  for _, list in pairs(cdAlts) do
    table.sort(list, function(a, b)
      if a.readyAt ~= b.readyAt then return a.readyAt < b.readyAt end
      return a.charKey < b.charKey
    end)
  end
  return stock, cdAlts
end

-- Time-phased T-7d -> T-1d Material Requirements Planner.
function RaidMRP.Plan(raidSpec, opts)
  opts = opts or {}
  if type(raidSpec) == "string" then
    raidSpec = RaidMRP.PRESETS[raidSpec] or RaidMRP.PRESETS.mc_bwl
  end
  raidSpec = type(raidSpec) == "table" and raidSpec or RaidMRP.PRESETS.mc_bwl

  local now = tonumber(opts.now) or (GetServerTime and GetServerTime()) or (time and time()) or 0
  local raidAt = tonumber(raidSpec.raidAt) or (now + 7 * DAY_SEC)
  local horizonDays = math.max(1, math.min(7, math.ceil((raidAt - now) / DAY_SEC)))
  local name = tostring(raidSpec.name or "Guild Raid Kit")
  local rosterSize = math.max(1, math.floor(tonumber(raidSpec.rosterSize) or 40))

  local stock, cdAlts = PoolGroupStock(opts)
  local prodMap = BuildProducerMap()

  -- Collect top-level targets: { [itemID] = qty } and explicit recipes { [spellID] = crafts }.
  local targetItems = {}
  local targetRecipes = {}
  for id, q in pairs(raidSpec.items or {}) do
    if type(id) == "number" and (q or 0) > 0 then
      targetItems[id] = (targetItems[id] or 0) + math.ceil(q)
    end
  end
  for sp, q in pairs(raidSpec.recipes or {}) do
    if type(sp) == "number" and (q or 0) > 0 then
      targetRecipes[sp] = (targetRecipes[sp] or 0) + math.ceil(q)
    end
  end

  -- Expand BOM into:
  --   rawNeeds[itemID]      = total raw reagent units required
  --   subCraftNeeds[spell]  = intermediate craft count (T-3d / T-2d)
  --   finalCraftNeeds[spell]= final raid consumable craft count (T-1d)
  --   cdNeeds[spell]        = cooldown-gated craft count (T-7d .. T-4d)
  local rawNeeds, subCraftNeeds, finalCraftNeeds, cdNeeds = {}, {}, {}, {}
  local remStock = {}
  for k, v in pairs(stock) do remStock[k] = v end

  local function TakeStock(itemID, need)
    local have = remStock[itemID] or 0
    local used = math.min(have, need)
    remStock[itemID] = have - used
    return need - used, used
  end

  local function IsCD(spell)
    return COOLDOWN_HOURS[spell] ~= nil or (ns.IsCooldownRecipe and ns.IsCooldownRecipe(spell) == true)
  end

  local function ExpandRecipe(spell, crafts, isTop, depth, visiting)
    if crafts <= 0 or depth > MAX_BOM_DEPTH or visiting[spell] then return end
    local r = ns.Recipes and ns.Recipes[spell]
    if not r then return end
    if IsCD(spell) then
      cdNeeds[spell] = (cdNeeds[spell] or 0) + crafts
    elseif isTop then
      finalCraftNeeds[spell] = (finalCraftNeeds[spell] or 0) + crafts
    else
      subCraftNeeds[spell] = (subCraftNeeds[spell] or 0) + crafts
    end
    visiting[spell] = true
    local reag = r[7] or {}
    for i = 1, #reag, 2 do
      local matID, need = reag[i], (reag[i + 1] or 1) * crafts
      local short = TakeStock(matID, need)
      if short > 0 then
        local subSpell = prodMap[matID]
        if subSpell and subSpell ~= spell and depth < MAX_BOM_DEPTH and not visiting[subSpell] then
          local sr = ns.Recipes[subSpell]
          local yld = math.max(1, (sr and sr[6]) or 1)
          ExpandRecipe(subSpell, math.ceil(short / yld), false, depth + 1, visiting)
        else
          rawNeeds[matID] = (rawNeeds[matID] or 0) + short
        end
      end
    end
    visiting[spell] = nil
  end

  local totalTargetUnits, coveredTargetUnits = 0, 0
  for itemID, qty in pairs(targetItems) do
    totalTargetUnits = totalTargetUnits + qty
    local short, used = TakeStock(itemID, qty)
    coveredTargetUnits = coveredTargetUnits + used
    if short > 0 then
      local sp = prodMap[itemID]
      if sp then
        local r = ns.Recipes[sp]
        local yld = math.max(1, (r and r[6]) or 1)
        ExpandRecipe(sp, math.ceil(short / yld), true, 0, {})
      else
        rawNeeds[itemID] = (rawNeeds[itemID] or 0) + short
      end
    end
  end
  for sp, crafts in pairs(targetRecipes) do
    local r = ns.Recipes and ns.Recipes[sp]
    local yld = math.max(1, (r and r[6]) or 1)
    totalTargetUnits = totalTargetUnits + crafts * yld
    ExpandRecipe(sp, crafts, true, 0, {})
  end

  -- Build 7 time-phased buckets: T-7d .. T-1d.
  local timeline = {}
  local byDay = {}
  for d = 7, 1, -1 do
    local bucket = { day = -d, label = "T-" .. tostring(d) .. "d", tasks = {} }
    timeline[#timeline + 1] = bucket
    byDay[d] = bucket
  end

  -- Schedule cooldown casts across T-7d .. T-2d & detect capacity bottlenecks.
  local cooldownBottlenecks = {}
  local cdSpells = {}
  for sp in pairs(cdNeeds) do cdSpells[#cdSpells + 1] = sp end
  table.sort(cdSpells)
  for i = 1, #cdSpells do
    local sp = cdSpells[i]
    local reqCasts = cdNeeds[sp]
    local cdHrs = COOLDOWN_HOURS[sp] or 48
    local cdSec = cdHrs * 3600
    local alts = cdAlts[sp] or {}
    local capacity = 0
    local scheduled = 0
    for ai = 1, #alts do
      local alt = alts[ai]
      local tCast = math.max(now, alt.readyAt or 0)
      while tCast < raidAt - 3600 do
        capacity = capacity + 1
        if scheduled < reqCasts then
          scheduled = scheduled + 1
          local daysBefore = math.max(1, math.min(7, math.ceil((raidAt - tCast) / DAY_SEC)))
          local b = byDay[daysBefore]
          b.tasks[#b.tasks + 1] = {
            kind = "cooldown",
            spell = sp,
            item = ns.Recipes and ns.Recipes[sp] and ns.Recipes[sp][5] or 0,
            qty = 1,
            owner = alt.charKey,
            cdHours = cdHrs,
          }
        end
        tCast = tCast + cdSec
      end
    end
    local shortfall = math.max(0, reqCasts - capacity)
    if shortfall > 0 then
      cooldownBottlenecks[#cooldownBottlenecks + 1] = {
        spell = sp,
        item = ns.Recipes and ns.Recipes[sp] and ns.Recipes[sp][5] or 0,
        requiredCasts = reqCasts,
        availableCapacity = capacity,
        shortfallCasts = shortfall,
      }
      -- Schedule an early T-7d AH/guild-help procurement task for the shortfall.
      byDay[7].tasks[#byDay[7].tasks + 1] = {
        kind = "cooldown_buy",
        spell = sp,
        item = ns.Recipes and ns.Recipes[sp] and ns.Recipes[sp][5] or 0,
        qty = shortfall,
        owner = "Guild/AH",
      }
    end
  end

  -- Schedule raw reagent procurement across T-6d .. T-4d (avoiding raid-night price spikes!).
  local shortages = {}
  local estShortageCopper = 0
  local rawItems = {}
  for id in pairs(rawNeeds) do rawItems[#rawItems + 1] = id end
  table.sort(rawItems)
  for i = 1, #rawItems do
    local id = rawItems[i]
    local q = rawNeeds[id]
    local up = LookupPrice(id, opts)
    local cost = math.floor(up * q + 0.5)
    estShortageCopper = estShortageCopper + cost
    shortages[#shortages + 1] = { item = id, qty = q, unitPrice = up, totalCost = cost }
    local targetDay = (cost >= 50000) and 6 or ((i % 2 == 0) and 5 or 4)
    byDay[targetDay].tasks[#byDay[targetDay].tasks + 1] = {
      kind = "procure",
      item = id,
      qty = q,
      costCopper = cost,
    }
  end
  table.sort(shortages, function(a, b)
    if a.totalCost ~= b.totalCost then return a.totalCost > b.totalCost end
    return a.item < b.item
  end)

  -- Schedule intermediate sub-crafts on T-3d / T-2d (allowing 60m mail consolidation).
  local subSpells = {}
  for sp in pairs(subCraftNeeds) do subSpells[#subSpells + 1] = sp end
  table.sort(subSpells)
  for i = 1, #subSpells do
    local sp = subSpells[i]
    local q = subCraftNeeds[sp]
    local d = (i % 2 == 1) and 3 or 2
    byDay[d].tasks[#byDay[d].tasks + 1] = {
      kind = "subcraft",
      spell = sp,
      item = ns.Recipes and ns.Recipes[sp] and ns.Recipes[sp][5] or 0,
      qty = q,
    }
  end

  -- Schedule final raid consumable crafts & mail staging on T-1d.
  local finSpells = {}
  for sp in pairs(finalCraftNeeds) do finSpells[#finSpells + 1] = sp end
  table.sort(finSpells)
  for i = 1, #finSpells do
    local sp = finSpells[i]
    local q = finalCraftNeeds[sp]
    byDay[1].tasks[#byDay[1].tasks + 1] = {
      kind = "craft",
      spell = sp,
      item = ns.Recipes and ns.Recipes[sp] and ns.Recipes[sp][5] or 0,
      qty = q,
    }
  end

  local coveragePct = totalTargetUnits > 0 and (coveredTargetUnits / totalTargetUnits * 100.0) or 100.0
  return {
    name = name,
    rosterSize = rosterSize,
    raidAt = raidAt,
    horizonDays = horizonDays,
    timeline = timeline,
    shortages = shortages,
    cooldownBottlenecks = cooldownBottlenecks,
    estShortageCopper = estShortageCopper,
    stockCoveragePct = math.floor(coveragePct * 10 + 0.5) / 10,
  }
end

-- Prices a weekly guild C.O.D. raid kit at `(1 - discountPct)` of #111 AH p1 floor
-- (default discountPct = 0.03 -> 97% of #111 floor: saves buyer 3% while netting seller
-- +2.0% over #111 AH after the 5% AH cut and eliminating LIFO cancel-war deposits).
function RaidMRP.PriceGuildKitCOD(kitKey, priceFn, discountPct)
  local kit = nil
  local resolvedKey = "custom"
  if type(kitKey) == "string" then
    kit = RaidMRP.PRESETS[kitKey]
    resolvedKey = kitKey
  elseif type(kitKey) == "table" then
    kit = kitKey
    resolvedKey = tostring(kitKey.key or "custom")
  end
  if type(kit) ~= "table" or type(kit.items) ~= "table" then
    return nil, "unknown_kit"
  end

  local disc = (type(discountPct) == "number" and discountPct == discountPct) and discountPct or 0.03
  if disc < 0 then disc = 0 elseif disc > 0.50 then disc = 0.50 end

  local priceOpts = nil
  if type(priceFn) == "function" then
    priceOpts = { priceFn = priceFn }
  elseif type(priceFn) == "table" then
    priceOpts = { prices = priceFn }
  end

  local itemIDs = {}
  for id, qty in pairs(kit.items) do
    if type(id) == "number" and type(qty) == "number" and qty > 0 then
      itemIDs[#itemIDs + 1] = id
    end
  end
  table.sort(itemIDs)

  local ahCutPct = 0.05
  local totalFloorC = 0
  local missingPriceCount = 0
  local breakdown = {}

  for i = 1, #itemIDs do
    local id = itemIDs[i]
    local qty = math.ceil(kit.items[id])
    local rawUnit = LookupPrice(id, priceOpts)
    local unitFloorC = (type(rawUnit) == "number" and rawUnit > 0) and math.floor(rawUnit + 0.5) or 0
    if unitFloorC <= 0 then
      missingPriceCount = missingPriceCount + 1
    end
    local lineFloorC = unitFloorC * qty
    local lineCodC = math.floor(lineFloorC * (1.0 - disc) + 0.5)
    totalFloorC = totalFloorC + lineFloorC
    breakdown[#breakdown + 1] = {
      itemID = id,
      qty = qty,
      unitFloorC = unitFloorC,
      lineFloorC = lineFloorC,
      lineCodC = lineCodC,
      buyerSavingsC = lineFloorC - lineCodC,
      missingPrice = (unitFloorC <= 0),
    }
  end

  local codPriceC = math.floor(totalFloorC * (1.0 - disc) + 0.5)
  local buyerSavingsC = totalFloorC - codPriceC
  local ahNetC = math.floor(totalFloorC * (1.0 - ahCutPct) + 0.5)
  local sellerNetGainC = codPriceC - ahNetC
  local sellerNetBoostFrac = ahCutPct - disc
  local sellerNetBoostPct = math.floor(sellerNetBoostFrac * 10000.0 + 0.5) / 100.0

  return {
    kitKey = resolvedKey,
    name = tostring(kit.name or "Guild Raid Kit"),
    rosterSize = math.max(1, math.floor(tonumber(kit.rosterSize) or 40)),
    discountPct = disc,
    ahCutPct = ahCutPct,
    totalFloorC = totalFloorC,
    codPriceC = codPriceC,
    buyerSavingsC = buyerSavingsC,
    ahNetC = ahNetC,
    sellerNetGainC = sellerNetGainC,
    sellerNetBoostPct = sellerNetBoostPct,
    sellerNetBoostFrac = sellerNetBoostFrac,
    codPostageC = 30,
    missingPriceCount = missingPriceCount,
    items = breakdown,
  }
end

-- Pure-Lua Base64 fallback (RFC 4648 URL-safe) so `!CC1:` works 100% identically headless or in-game.
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
local B64_INV = {}
for i = 1, #B64 do B64_INV[B64:sub(i, i)] = i - 1 end

local function Base64Encode(data)
  local out = {}
  local len = #data
  local i = 1
  while i <= len do
    local b1 = data:byte(i) or 0
    local b2 = data:byte(i + 1)
    local b3 = data:byte(i + 2)
    local n = b1 * 65536 + (b2 or 0) * 256 + (b3 or 0)
    local c1 = math.floor(n / 262144) % 64
    local c2 = math.floor(n / 4096) % 64
    local c3 = math.floor(n / 64) % 64
    local c4 = n % 64
    out[#out + 1] = B64:sub(c1 + 1, c1 + 1)
    out[#out + 1] = B64:sub(c2 + 1, c2 + 1)
    if b2 then out[#out + 1] = B64:sub(c3 + 1, c3 + 1) end
    if b3 then out[#out + 1] = B64:sub(c4 + 1, c4 + 1) end
    i = i + 3
  end
  return table.concat(out)
end

local function Base64Decode(str)
  if type(str) ~= "string" then return nil end
  str = str:gsub("[^A-Za-z0-9%-_]", "")
  local out = {}
  local len = #str
  local i = 1
  while i <= len do
    local c1 = B64_INV[str:sub(i, i)]
    local c2 = B64_INV[str:sub(i + 1, i + 1)]
    if not (c1 and c2) then break end
    local c3 = B64_INV[str:sub(i + 2, i + 2)]
    local c4 = B64_INV[str:sub(i + 3, i + 3)]
    local n = c1 * 262144 + c2 * 4096 + (c3 or 0) * 64 + (c4 or 0)
    out[#out + 1] = string.char(math.floor(n / 65536) % 256)
    if c3 then out[#out + 1] = string.char(math.floor(n / 256) % 256) end
    if c4 then out[#out + 1] = string.char(n % 256) end
    i = i + 4
  end
  return table.concat(out)
end

-- Compact `!CC1:` Discord / guild-chat export string.
function RaidMRP.ExportString(plan)
  if type(plan) ~= "table" then return nil end
  local safeName = tostring(plan.name or "Raid"):gsub("[|;,\r\n]", " ")
  local shParts = {}
  for i = 1, math.min(40, #(plan.shortages or {})) do
    local s = plan.shortages[i]
    shParts[#shParts + 1] = ("%d:%d"):format(s.item or 0, s.qty or 0)
  end
  local cdParts = {}
  for i = 1, #(plan.cooldownBottlenecks or {}) do
    local b = plan.cooldownBottlenecks[i]
    cdParts[#cdParts + 1] = ("%d:%d"):format(b.spell or 0, b.shortfallCasts or 0)
  end
  local dayParts = {}
  for i = 1, #(plan.timeline or {}) do
    local d = plan.timeline[i]
    dayParts[#dayParts + 1] = ("%d=%d"):format(d.day or 0, #(d.tasks or {}))
  end
  local payload = table.concat({
    "v1",
    safeName,
    tostring(plan.rosterSize or 40),
    tostring(plan.estShortageCopper or 0),
    table.concat(shParts, ","),
    table.concat(cdParts, ","),
    table.concat(dayParts, ","),
  }, "|")

  -- Prefer native 16001 C_EncodingUtil or LibDeflate if available, else raw compact Base64.
  local LD = LibStub and LibStub("LibDeflate", true)
  if type(C_EncodingUtil) == "table" and type(C_EncodingUtil.CompressString) == "function"
    and type(C_EncodingUtil.EncodeBase64) == "function" then
    local okC, comp = pcall(C_EncodingUtil.CompressString, payload)
    if okC and type(comp) == "string" then
      local okB, b64 = pcall(C_EncodingUtil.EncodeBase64, comp)
      if okB and type(b64) == "string" then
        return SHARE_PREFIX .. "Z:" .. b64
      end
    end
  end
  if LD and LD.CompressDeflate and LD.EncodeForPrint then
    local comp = LD:CompressDeflate(payload)
    if type(comp) == "string" then
      return SHARE_PREFIX .. "D:" .. LD:EncodeForPrint(comp)
    end
  end
  return SHARE_PREFIX .. "B:" .. Base64Encode(payload)
end

function RaidMRP.ImportString(str)
  if type(str) ~= "string" or str:sub(1, #SHARE_PREFIX) ~= SHARE_PREFIX then return nil end
  local body = str:sub(#SHARE_PREFIX + 1)
  local mode = body:sub(1, 2)
  local raw = nil
  if mode == "Z:" then
    if type(C_EncodingUtil) == "table" and type(C_EncodingUtil.DecodeBase64) == "function"
      and type(C_EncodingUtil.DecompressString) == "function" then
      local okB, comp = pcall(C_EncodingUtil.DecodeBase64, body:sub(3))
      if okB and type(comp) == "string" then
        local okD, dec = pcall(C_EncodingUtil.DecompressString, comp)
        if okD and type(dec) == "string" then raw = dec end
      end
    end
  elseif mode == "D:" then
    local LD = LibStub and LibStub("LibDeflate", true)
    if LD and LD.DecodeForPrint and LD.DecompressDeflate then
      local comp = LD:DecodeForPrint(body:sub(3))
      if type(comp) == "string" then raw = LD:DecompressDeflate(comp) end
    end
  elseif mode == "B:" then
    raw = Base64Decode(body:sub(3))
  end
  if type(raw) ~= "string" or raw == "" then return nil end

  local fields = {}
  local pos = 1
  while true do
    local sep = raw:find("|", pos, true)
    if sep then
      fields[#fields + 1] = raw:sub(pos, sep - 1)
      pos = sep + 1
    else
      fields[#fields + 1] = raw:sub(pos)
      break
    end
  end
  if fields[1] ~= "v1" or #fields < 7 then return nil end

  local shortages = {}
  for pairStr in (fields[5] or ""):gmatch("[^,]+") do
    local id, q = pairStr:match("^(%d+):(%d+)$")
    if id and q then shortages[#shortages + 1] = { item = tonumber(id), qty = tonumber(q) } end
  end
  local bottlenecks = {}
  for pairStr in (fields[6] or ""):gmatch("[^,]+") do
    local sp, q = pairStr:match("^(%d+):(%d+)$")
    if sp and q then bottlenecks[#bottlenecks + 1] = { spell = tonumber(sp), shortfallCasts = tonumber(q) } end
  end
  local dayCounts = {}
  for pairStr in (fields[7] or ""):gmatch("[^,]+") do
    local d, cnt = pairStr:match("^(%-?%d+)=(%d+)$")
    if d and cnt then dayCounts[tonumber(d)] = tonumber(cnt) end
  end

  return {
    version = "v1",
    name = fields[2],
    rosterSize = tonumber(fields[3]) or 40,
    estShortageCopper = tonumber(fields[4]) or 0,
    shortages = shortages,
    cooldownBottlenecks = bottlenecks,
    dayTaskCounts = dayCounts,
  }
end
