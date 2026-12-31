-- CraftableNowHub: Multi-Alt "Craftable Now" (0c outlay) hub + Multi-Commodity Group Flow
-- solver across (Chars x Banks x 60m Mail x Crafters x AH), minimizing
--   copper + lambda * minutes + mailHopPenalty * mailHops
-- with 1-click Mailbox staging (1 human click = 1 mail, 0 auto-send).
-- Pure Lua 5.1, 100% enUS English, zero undeclared globals.
local _, ns = ...

local CraftableNowHub = {}
ns.CraftableNowHub = CraftableNowHub
ns.GroupFlow = CraftableNowHub

local POSTAGE_PER_STACK = 30
local DEFAULT_MAIL_DELAY_MIN = 60
local DEFAULT_BANK_TRIP_MIN = 2
local DEFAULT_AH_TRIP_MIN = 2
local DEFAULT_MAIL_HOP_PENALTY = 500       -- copper-equivalent friction per mail envelope
local DEFAULT_LAMBDA_COPPER_PER_MIN = 4000 -- 24g/h = 40s/min = 4000c/min
local MAX_MAIL_ATTACHMENTS = 12

local function GetBus()
  if type(LibStub) == "table" and type(LibStub.GetLibrary) == "function" then
    local lib = LibStub:GetLibrary("LibComradeBus-1.0", true)
    if lib then return lib end
  end
  return type(_G) == "table" and type(_G.LibComradeBus) == "table" and _G.LibComradeBus or nil
end

local function QueryLambdaCopperPerMin(opts)
  if opts and type(opts.lambdaCopperPerMin) == "number" and opts.lambdaCopperPerMin >= 0 then
    return opts.lambdaCopperPerMin
  end
  if opts and type(opts.lambdaGoldPerHr) == "number" and opts.lambdaGoldPerHr >= 0 then
    return (opts.lambdaGoldPerHr * 10000) / 60.0
  end
  local bus = GetBus()
  if bus and bus.HasProvider and bus.HasProvider("shadow.lambda@1") then
    local lam = bus.Query("shadow.lambda@1", "get")
    if type(lam) == "table" and type(lam.goldPerMin) == "number" and lam.goldPerMin >= 0 then
      return lam.goldPerMin * 10000
    elseif type(lam) == "number" and lam >= 0 then
      return lam
    end
  end
  return DEFAULT_LAMBDA_COPPER_PER_MIN
end

local function MaxStack(itemID)
  local meta = ns.ItemMeta and ns.ItemMeta[itemID]
  if meta and type(meta[5]) == "number" and meta[5] > 0 then return meta[5] end
  local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  if get then
    local st = select(8, get(itemID))
    if type(st) == "number" and st > 0 then return st end
  end
  return 20
end

local function IsTradeable(charRec, itemID, fromBank)
  if not (type(itemID) == "number" and itemID > 0) then return false end
  if ns.IsBoP and ns.IsBoP(itemID) == true then return false end
  if fromBank then
    if charRec and charRec.bankBound and charRec.bankBound[itemID] then return false end
  else
    if charRec and charRec.bound and charRec.bound[itemID] then return false end
  end
  return true
end

local function LookupUnitPrice(itemID, opts)
  if opts and type(opts.priceFn) == "function" then
    local p = opts.priceFn(itemID)
    if type(p) == "number" and p > 0 then return p end
  end
  if opts and type(opts.prices) == "table" and type(opts.prices[itemID]) == "number" and opts.prices[itemID] > 0 then
    return opts.prices[itemID]
  end
  local bus = GetBus()
  if bus and bus.HasProvider and bus.HasProvider("price.floor@1") then
    local p = bus.Query("price.floor@1", "get", itemID)
    if type(p) == "number" and p > 0 then return p end
  end
  if ns.PriceSource then
    local p = ns.PriceSource(itemID)
    if type(p) == "number" and p > 0 then return p end
  end
  local ip = ns.ItemPrices and ns.ItemPrices[itemID]
  if ip and type(ip[2]) == "number" and ip[2] > 0 then return ip[2] end
  if ip and type(ip[1]) == "number" and ip[1] > 0 then return ip[1] end
  return nil
end

local function LookupNetExitPrice(itemID, opts)
  if not (type(itemID) == "number" and itemID > 0) then return 0 end
  local bus = GetBus()
  if bus and bus.HasProvider and bus.HasProvider("price.netExit@1") then
    local p = bus.Query("price.netExit@1", "get", itemID)
    if type(p) == "number" and p > 0 then return p end
  end
  if ns.Solver and ns.Solver.LiquidationProfile then
    local liq = ns.Solver.LiquidationProfile(itemID, opts)
    if liq then
      return math.max(liq.ahNet or 0, liq.deNet or 0, liq.vendorSell or 0)
    end
  end
  local p = LookupUnitPrice(itemID, opts)
  local keep = (ns.AHCutMultiplier and ns.AHCutMultiplier()) or ((ns.IsNeutralAH and ns.IsNeutralAH()) and 0.85 or 0.95)
  local ahNet = (p and p > 0) and math.floor(p * keep) or 0
  local extSell = (ns.GetExternalVendorSell and ns.GetExternalVendorSell(itemID)) or 0
  return math.max(ahNet, extSell)
end

local function GetCharsMap(opts)
  if opts and type(opts.chars) == "table" then return opts.chars end
  if ns.AllChars then return ns.AllChars() end
  return (ComradeCraftDB and ComradeCraftDB.chars) or {}
end

-- Builds a mutable per-character inventory ledger { [charKey] = { bags = {}, bank = {}, mail = {} } }
-- plus pooled account totals { [itemID] = totalTradeableQty }.
function CraftableNowHub.PoolAccountStock(opts)
  local chars = GetCharsMap(opts)
  local ledger = {}
  local pooled = {}
  local charKeys = {}
  for key, c in pairs(chars) do
    if type(c) == "table" then
      charKeys[#charKeys + 1] = key
      local b, bk, ml = {}, {}, {}
      for id, n in pairs(c.bags or {}) do
        if type(id) == "number" and (n or 0) > 0 then
          local q = math.floor(n)
          b[id] = q
          if IsTradeable(c, id, false) then pooled[id] = (pooled[id] or 0) + q end
        end
      end
      for id, n in pairs(c.bank or {}) do
        if type(id) == "number" and (n or 0) > 0 then
          local q = math.floor(n)
          bk[id] = q
          if IsTradeable(c, id, true) then pooled[id] = (pooled[id] or 0) + q end
        end
      end
      for id, n in pairs(c.mail or {}) do
        if type(id) == "number" and (n or 0) > 0 then
          local q = math.floor(n)
          ml[id] = q
          if not (ns.IsBoP and ns.IsBoP(id) == true) then pooled[id] = (pooled[id] or 0) + q end
        end
      end
      ledger[key] = { bags = b, bank = bk, mail = ml, char = c }
    end
  end
  table.sort(charKeys)
  return ledger, pooled, charKeys
end

-- Scans all known recipes across all alts/chars to find every recipe craftable right now
-- with 0c AH material purchase outlay (using local bags/bank or cross-alt mail transfers).
function CraftableNowHub.ScanCraftableNow(opts)
  opts = opts or {}
  local chars = GetCharsMap(opts)
  local ledger, pooled, charKeys = CraftableNowHub.PoolAccountStock(opts)
  local mailDelayMin = tonumber(opts.mailDelayMin) or DEFAULT_MAIL_DELAY_MIN
  local bankTripMin = tonumber(opts.bankTripMin) or DEFAULT_BANK_TRIP_MIN
  local maxResults = math.max(1, math.floor(tonumber(opts.limit) or 60))
  local includeCooldowns = opts.includeCooldowns == true
  local spellFilter = opts.spells -- optional { [spellID] = true }

  local results = {}
  for ci = 1, #charKeys do
    local cKey = charKeys[ci]
    local c = chars[cKey]
    local cLed = ledger[cKey]
    local seenSpell = {}
    for _, knownSet in pairs(c.known or {}) do
      if type(knownSet) == "table" then
        for spellID in pairs(knownSet) do
          if not seenSpell[spellID] and (not spellFilter or spellFilter[spellID]) then
            seenSpell[spellID] = true
            local r = ns.Recipes and ns.Recipes[spellID]
            if r and type(r[7]) == "table" and #r[7] >= 2
              and (includeCooldowns or not (ns.IsCooldownRecipe and ns.IsCooldownRecipe(spellID))) then
              local reag = r[7]
              local maxCrafts = math.huge
              local localMaxCrafts = math.huge
              for j = 1, #reag, 2 do
                local matID, perCraft = reag[j], reag[j + 1] or 1
                local localHave = (cLed.bags[matID] or 0) + (cLed.bank[matID] or 0) + (cLed.mail[matID] or 0)
                local totalAvail
                if ns.IsBoP and ns.IsBoP(matID) == true then
                  totalAvail = localHave
                else
                  -- Account pooled tradeable stock + any soulbound mats held locally by this crafter.
                  local localNonTrade = 0
                  if not IsTradeable(c, matID, false) then localNonTrade = localNonTrade + (cLed.bags[matID] or 0) end
                  if not IsTradeable(c, matID, true) then localNonTrade = localNonTrade + (cLed.bank[matID] or 0) end
                  totalAvail = (pooled[matID] or 0) + localNonTrade
                end
                local cTot = math.floor(totalAvail / math.max(1, perCraft))
                local cLoc = math.floor(localHave / math.max(1, perCraft))
                if cTot < maxCrafts then maxCrafts = cTot end
                if cLoc < localMaxCrafts then localMaxCrafts = cLoc end
                if maxCrafts <= 0 then break end
              end

              if maxCrafts >= 1 and maxCrafts < math.huge then
                -- Build exact transfer plan for 1 craft (or opts.batchQty capped by maxCrafts) at 0c AH outlay.
                local craftQty = opts.craftMax and maxCrafts or math.min(maxCrafts, math.max(1, tonumber(opts.batchQty) or 1))
                local transfers = {}
                local senderSet = {}
                local needsLocalBank = false
                local postage = 0
                local etaMin = 0
                for j = 1, #reag, 2 do
                  local matID, need = reag[j], (reag[j + 1] or 1) * craftQty
                  local takeBags = math.min(need, cLed.bags[matID] or 0)
                  need = need - takeBags
                  if need > 0 then
                    local takeMail = math.min(need, cLed.mail[matID] or 0)
                    need = need - takeMail
                  end
                  if need > 0 then
                    local takeBank = math.min(need, cLed.bank[matID] or 0)
                    if takeBank > 0 then needsLocalBank = true end
                    need = need - takeBank
                  end
                  -- Pull any shortfall from other characters' bags first, then banks.
                  if need > 0 then
                    for _, srcKind in ipairs({ "bags", "bank" }) do
                      for oi = 1, #charKeys do
                        local oKey = charKeys[oi]
                        if oKey ~= cKey and need > 0 then
                          local oLed = ledger[oKey]
                          local avail = IsTradeable(oLed.char, matID, srcKind == "bank") and (oLed[srcKind][matID] or 0) or 0
                          if avail > 0 then
                            local take = math.min(need, avail)
                            local stacks = math.ceil(take / MaxStack(matID))
                            local post = stacks * POSTAGE_PER_STACK
                            local dMin = mailDelayMin + (srcKind == "bank" and bankTripMin or 0)
                            transfers[#transfers + 1] = {
                              from = oKey, to = cKey, item = matID, qty = take,
                              source = srcKind, stacks = stacks, postage = post, delayMin = dMin,
                            }
                            senderSet[oKey] = true
                            postage = postage + post
                            if dMin > etaMin then etaMin = dMin end
                            need = need - take
                          end
                        end
                      end
                    end
                  end
                end

                local mailHops = 0
                for _ in pairs(senderSet) do mailHops = mailHops + 1 end
                if mailHops == 0 and needsLocalBank then etaMin = bankTripMin end

                local outItem = r[5] or 0
                local yield = math.max(1, r[6] or 1)
                local unitExit = LookupNetExitPrice(outItem, opts)
                local estValue = unitExit * yield * craftQty
                local estProfit = estValue - postage
                results[#results + 1] = {
                  crafter = cKey,
                  skillLine = r[1],
                  spell = spellID,
                  outputItem = outItem,
                  yield = yield,
                  maxCrafts = maxCrafts,
                  localMaxCrafts = localMaxCrafts,
                  craftQty = craftQty,
                  readyLocal = (mailHops == 0),
                  readyViaMail = (mailHops > 0),
                  outlayCopper = 0, -- 0c AH outlay!
                  postageCopper = postage,
                  mailHops = mailHops,
                  etaMinutes = etaMin,
                  estValueCopper = estValue,
                  estProfitCopper = estProfit,
                  transfers = transfers,
                }
              end
            end
          end
        end
      end
    end
  end

  table.sort(results, function(a, b)
    if a.readyLocal ~= b.readyLocal then return a.readyLocal end
    if a.estProfitCopper ~= b.estProfitCopper then return a.estProfitCopper > b.estProfitCopper end
    if a.mailHops ~= b.mailHops then return a.mailHops < b.mailHops end
    if a.crafter ~= b.crafter then return a.crafter < b.crafter end
    return a.spell < b.spell
  end)
  if #results > maxResults then
    for i = #results, maxResults + 1, -1 do results[i] = nil end
  end
  return results
end

-- Component 2: Multi-Commodity Group Flow Solver (329 C3) ---------------------------------
-- Solves sourcing across (Chars x Banks x 60m Mail x Crafters x AH) minimizing:
--   J = copper + lambda * minutes + mailHopPenalty * mailHops
-- Supports demands of shape:
--   { to = charKey, item = itemID, qty = N }
--   OR { to = charKey, spell = spellID, qty = N } (auto-expands recipe reagents for `to`)
function CraftableNowHub.SolveGroupFlow(demands, opts)
  opts = opts or {}
  local chars = GetCharsMap(opts)
  local ledger, _, charKeys = CraftableNowHub.PoolAccountStock(opts)
  local lambdaPerMin = QueryLambdaCopperPerMin(opts)
  local mailDelayMin = tonumber(opts.mailDelayMin) or DEFAULT_MAIL_DELAY_MIN
  local bankTripMin = tonumber(opts.bankTripMin) or DEFAULT_BANK_TRIP_MIN
  local ahTripMin = tonumber(opts.ahTripMin) or DEFAULT_AH_TRIP_MIN
  local hopPenalty = tonumber(opts.mailHopPenaltyCopper) or DEFAULT_MAIL_HOP_PENALTY
  local allowAH = opts.allowAH ~= false

  -- Normalize demands: expand spell demands into reagent demands for the target crafter.
  local flatDemands = {}
  for i = 1, #(demands or {}) do
    local d = demands[i]
    if type(d) == "table" and (d.qty or 0) > 0 then
      local dest = d.to or (ns.CharKey and ns.CharKey()) or charKeys[1]
      if d.spell and ns.Recipes and ns.Recipes[d.spell] then
        local reag = ns.Recipes[d.spell][7] or {}
        for j = 1, #reag, 2 do
          flatDemands[#flatDemands + 1] = {
            to = dest, item = reag[j], qty = math.ceil((reag[j + 1] or 1) * d.qty),
            forSpell = d.spell,
          }
        end
      elseif d.item and d.item > 0 then
        flatDemands[#flatDemands + 1] = { to = dest, item = d.item, qty = math.ceil(d.qty) }
      end
    end
  end

  -- Track consolidated transfers by (from -> to) so multiple items share the same mail hop!
  local pairHasMail = {} -- [from .. "->" .. to] = { count = slotsUsed, items = {} }
  local transfers = {}
  local shoppingMap = {} -- [itemID] = { item, qty, costCopper, hub }
  local plan = {}
  local unmet = {}
  local totalBuyCopper = 0
  local totalPostage = 0
  local totalMinutes = 0
  local seenLocalBank = {}

  for i = 1, #flatDemands do
    local dm = flatDemands[i]
    local dest = dm.to
    local itemID = dm.item
    local need = dm.qty
    local stackSz = MaxStack(itemID)
    local destLed = ledger[dest]

    local function ConsumeLocal(srcKind)
      if not (destLed and need > 0) then return end
      local avail = destLed[srcKind][itemID] or 0
      if avail <= 0 then return end
      local take = math.min(need, avail)
      destLed[srcKind][itemID] = avail - take
      need = need - take
      local mins = 0
      if srcKind == "bank" and not seenLocalBank[dest] then
        seenLocalBank[dest] = true
        mins = bankTripMin
        totalMinutes = totalMinutes + mins
      end
      plan[#plan + 1] = {
        to = dest, from = dest, item = itemID, qty = take,
        mode = "local_" .. srcKind, copper = 0, postage = 0, minutes = mins, mailHops = 0,
      }
    end

    -- 1. Free local bags -> inbox mail -> local bank (0c, 0 hops).
    ConsumeLocal("bags")
    ConsumeLocal("mail")
    ConsumeLocal("bank")

    -- 2. Compare cross-alt mail transfers vs AH buy on unified generalized cost:
    --    cost_mail(q) = postage(q) + lambda * delayMin + hopPenalty * (newHop ? 1 : 0)
    --    cost_ah(q)   = buyCost(q) + lambda * ahTripMin
    if need > 0 then
      -- Collect all cross-character tradeable stock candidates.
      local altSources = {}
      for ci = 1, #charKeys do
        local srcKey = charKeys[ci]
        if srcKey ~= dest then
          local sLed = ledger[srcKey]
          for _, srcKind in ipairs({ "bags", "bank" }) do
            local avail = IsTradeable(sLed.char, itemID, srcKind == "bank") and (sLed[srcKind][itemID] or 0) or 0
            if avail > 0 then
              local pk = srcKey .. "->" .. dest
              local alreadyOpen = pairHasMail[pk] ~= nil
              local dMin = mailDelayMin + (srcKind == "bank" and bankTripMin or 0)
              -- Amortized marginal score per unit (existing mail envelope pays 0 marginal hop/delay!).
              local marginalTime = alreadyOpen and (srcKind == "bank" and bankTripMin or 0) or dMin
              local marginalHop = alreadyOpen and 0 or hopPenalty
              local estPostPerUnit = POSTAGE_PER_STACK / stackSz
              local unitScore = estPostPerUnit + (lambdaPerMin * marginalTime + marginalHop) / math.max(1, math.min(need, avail))
              altSources[#altSources + 1] = {
                from = srcKey, srcKind = srcKind, avail = avail,
                delayMin = dMin, marginalTime = marginalTime, marginalHop = marginalHop,
                unitScore = unitScore, pairKey = pk,
              }
            end
          end
        end
      end
      table.sort(altSources, function(a, b)
        if a.unitScore ~= b.unitScore then return a.unitScore < b.unitScore end
        if a.avail ~= b.avail then return a.avail > b.avail end
        return a.from < b.from
      end)

      local ahUnitPrice = allowAH and LookupUnitPrice(itemID, opts) or nil
      local ahCurveUnit = nil
      if allowAH and ns.Solver and ns.Solver.BestBuyCurve then
        local bc = ns.Solver.BestBuyCurve(itemID, need, opts)
        if bc and bc.avgUnitCost and bc.avgUnitCost > 0 then
          ahCurveUnit = bc.avgUnitCost
        end
      end
      local effAHUnit = ahCurveUnit or ahUnitPrice
      local ahUnitScore = effAHUnit and (effAHUnit + (lambdaPerMin * ahTripMin) / math.max(1, need)) or math.huge

      for si = 1, #altSources do
        if need <= 0 then break end
        local src = altSources[si]
        -- Use alt stock whenever AH is disallowed OR alt generalized score beats AH (or AH has no price).
        if (not allowAH) or (src.unitScore <= ahUnitScore) then
          local take = math.min(need, src.avail)
          ledger[src.from][src.srcKind][itemID] = ledger[src.from][src.srcKind][itemID] - take
          need = need - take
          local stacks = math.ceil(take / stackSz)
          local post = stacks * POSTAGE_PER_STACK
          totalPostage = totalPostage + post
          local isNewHop = (pairHasMail[src.pairKey] == nil)
          if isNewHop then
            pairHasMail[src.pairKey] = { from = src.from, to = dest, slots = stacks, delayMin = src.delayMin }
            totalMinutes = totalMinutes + src.delayMin
          else
            pairHasMail[src.pairKey].slots = pairHasMail[src.pairKey].slots + stacks
            if src.srcKind == "bank" then totalMinutes = totalMinutes + bankTripMin end
          end
          local tr = {
            from = src.from, to = dest, item = itemID, qty = take,
            source = src.srcKind, stacks = stacks, postage = post, delayMin = src.delayMin,
          }
          transfers[#transfers + 1] = tr
          plan[#plan + 1] = {
            to = dest, from = src.from, item = itemID, qty = take,
            mode = "mail_" .. src.srcKind, copper = 0, postage = post,
            minutes = isNewHop and src.delayMin or 0, mailHops = isNewHop and 1 or 0,
          }
        end
      end
    end

    -- 3. Remaining shortfall -> AH / Vendor purchase (if allowAH and priced).
    if need > 0 and allowAH then
      local curve = ns.Solver and ns.Solver.BestBuyCurve and ns.Solver.BestBuyCurve(itemID, need, opts)
      local buyCost = curve and curve.totalCost or nil
      local hub = curve and curve.hub or "ah"
      if not buyCost then
        local up = LookupUnitPrice(itemID, opts)
        if up and up > 0 then buyCost = up * need end
      end
      if buyCost and buyCost > 0 then
        totalBuyCopper = totalBuyCopper + buyCost
        totalMinutes = totalMinutes + ahTripMin
        local sh = shoppingMap[itemID]
        if not sh then
          sh = { item = itemID, qty = 0, totalCost = 0, hub = hub }
          shoppingMap[itemID] = sh
        end
        sh.qty = sh.qty + need
        sh.totalCost = sh.totalCost + buyCost
        plan[#plan + 1] = {
          to = dest, from = hub, item = itemID, qty = need,
          mode = hub == "vendor" and "vendor" or "ah_buy",
          copper = buyCost, postage = 0, minutes = ahTripMin, mailHops = 0,
        }
        need = 0
      end
    end

    if need > 0 then
      unmet[#unmet + 1] = { to = dest, item = itemID, qty = need }
    end
  end

  -- Count consolidated mail envelopes (<= 12 attachment slots per envelope!).
  local totalMailHops = 0
  for _, env in pairs(pairHasMail) do
    totalMailHops = totalMailHops + math.max(1, math.ceil(env.slots / MAX_MAIL_ATTACHMENTS))
  end

  local shopping = {}
  for _, sh in pairs(shoppingMap) do shopping[#shopping + 1] = sh end
  table.sort(shopping, function(a, b)
    if a.totalCost ~= b.totalCost then return a.totalCost > b.totalCost end
    return a.item < b.item
  end)

  local totalCopper = math.floor(totalBuyCopper + totalPostage + 0.5)
  local totalGenCost = totalCopper + lambdaPerMin * totalMinutes + hopPenalty * totalMailHops

  return {
    plan = plan,
    transfers = transfers,
    shopping = shopping,
    unmet = unmet,
    totalBuyCopper = math.floor(totalBuyCopper + 0.5),
    totalPostage = math.floor(totalPostage + 0.5),
    totalCopper = totalCopper,
    totalMinutes = totalMinutes,
    totalMailHops = totalMailHops,
    lambdaCopperPerMin = lambdaPerMin,
    totalGeneralizedCost = math.floor(totalGenCost + 0.5),
    zeroOutlay = (totalBuyCopper == 0 and #unmet == 0),
  }
end

-- 1-Click Mailbox Staging (1 human click = 1 mail, NEVER calls SendMail!).
-- Stages up to 12 attachments for the first recipient in `transfers` sent from `fromChar`.
function CraftableNowHub.StageMail(transfers, fromChar, opts)
  opts = opts or {}
  if type(transfers) ~= "table" or #transfers == 0 then
    return { staged = false, reason = "no_transfers" }
  end
  local me = fromChar or (ns.CharKey and ns.CharKey())
  local byTo, order = {}, {}
  for i = 1, #transfers do
    local tr = transfers[i]
    if tr and (not me or tr.from == me or (ns.IsSameChar and ns.IsSameChar(tr.from, me))) then
      local list = byTo[tr.to]
      if not list then
        list = {}
        byTo[tr.to] = list
        order[#order + 1] = tr.to
      end
      list[#list + 1] = tr
    end
  end
  if #order == 0 then
    return { staged = false, reason = "no_outgoing_for_char" }
  end
  table.sort(order)
  local targetTo = opts.recipient and byTo[opts.recipient] and opts.recipient or order[1]
  local items = byTo[targetTo]
  local mailOpen = (opts.mailboxOpen == true) or (ns.Mail and ns.Mail.IsOpen and ns.Mail.IsOpen())
  if not mailOpen then
    return { staged = false, reason = "mailbox_closed", to = targetTo, pendingCount = #items }
  end

  local stagedItems = {}
  local slots = 0
  for i = 1, #items do
    local tr = items[i]
    local stNeed = math.max(1, tr.stacks or math.ceil((tr.qty or 1) / MaxStack(tr.item)))
    if slots + stNeed <= MAX_MAIL_ATTACHMENTS then
      slots = slots + stNeed
      stagedItems[#stagedItems + 1] = { item = tr.item, qty = tr.qty, stacks = stNeed }
      if ns.Mail and ns.Mail.PrepareItem then
        ns.Mail.PrepareItem(targetTo, tr.item, tr.qty)
      end
    end
  end
  -- Ensure recipient/subject text is set even in minimal headless tests without full MailFrame.
  local shortName = targetTo:match("^[^-]+") or targetTo
  if SendMailNameEditBox and SendMailNameEditBox.SetText then
    SendMailNameEditBox:SetText(shortName)
  end
  if SendMailSubjectEditBox and SendMailSubjectEditBox.SetText then
    SendMailSubjectEditBox:SetText("ComradeCraft Hub Transfer")
  end
  return {
    staged = true,
    to = targetTo,
    items = stagedItems,
    slotsUsed = slots,
    remainingRecipients = math.max(0, #order - 1),
    awaitingHumanSendClick = true,
  }
end
