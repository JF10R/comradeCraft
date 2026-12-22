# ComradeCraft

## Next version

Cheaper leveling routes, cooldowns that other addons can read, and honest gold-per-day figures for cooldown recipes.

### Cheaper Leveling Routes (`Cheapest` and `Simplest`)
- **What a merchant pays back now counts**: a recipe that costs a little more but whose product sells to a merchant can win, as it should. On the 12 leveling routes we compared with the cheapest possible one, the typical extra cost fell from about 30% to 4% (`Cheapest`) and from about 40% to 3% (`Simplest`).
- **Recipes to buy are weighed over the whole route**: a pattern's price is compared with everything it saves, not with its first few points. No more expensive pattern for the last skill point when a few extra crafts do the job.
- **No more routes built on a mat nobody sells**: when your prices cover at least 90% of the mats, a mat with no price is treated as not for sale, unless you already hold it.
- **Your current route switches when the new one really is cheaper**: the comparison now includes recipes left to learn and what the crafts sell back for. Small differences still never flip a route in progress.
- `Profitable` routes are unchanged.

### Fixes
- **Recommended Recipes to Learn**: gold per day for cooldown recipes (*Mooncloth*, transmutes) no longer exceeds what the cooldown allows.
- **`/cc rcsp`**: the P50 and P90 costs now show the simulated values instead of repeating the net cost.

### Quieter Cooldown Alerts
- **The early notice comes 30 minutes before a cooldown is ready** instead of 2 hours, and has its own checkbox in `Manage group > Options > Alerts`.
- **No more repeated notices for the same cooldown** when the game reports its end a few seconds or minutes apart.

### For Addon Authors
- The shared bus port `craft.unlock@1` now answers `get` (cooldown crafts your characters know, with the time each one is ready) and `getUpcoming` (next profession unlocks with their mats).

## v0.9.0

A major performance, usability, and accuracy release: cached plan updates with zero combat stutter, smarter Zone Radar with new Options toggles and low-level friend spam protection, clearer tab & tool names, safer group invites, and critical cooldown, BoP, and recipe-source fixes.

### Performance & Smooth Gameplay
- **Plan Caching**: Plan results are cached and reused when their inputs did not change, so unrelated looting or bag changes no longer trigger full leveling-route recalculations. Changing your Wishlist or skipping a recipe always recalculates the plan.
- **Zero Combat & Open-World Stutter**: Heavy plan updates defer automatically while no crafting, AH, bank, mailbox, merchant, or trade window is open, and bag overlays / guild sync stagger smoothly after leaving combat.

### Smarter Zone Radar & Clearer Options
- **New Zone Radar Toggles in Options** (`Esc -> Options -> AddOns -> ComradeCraft`):
  - **Show Zone Radar**: Turn both zone-entry popup alerts and the `Zone Radar` section in `Group` on or off in one click.
  - **Include friends' vendor buys & drops**: Toggle friend recipe/drop alerts separately while keeping your own.
- **No More Low-Level Cooking / First Aid Friend Spam**: Zone Radar now automatically skips friends' unlevelled secondary professions (*Cooking*, *First Aid*, *Fishing*) and vendor/drop recipes far outside their current skill range, and clearly labels every alert (`For you (Tailoring)` vs `Buy for Friend (Blacksmithing)`).
- **Clearer Module & Tab Names**: Renamed `Planners & Hub` -> `Craft Hub & Tools`, `Raid MRP` -> `Raid Prep`, `Worth-Getting` -> `Recommended Recipes to Learn`, and `LoginCanary` -> `Recipe Auto-Check`.

### Safer Group Invites & Sync
- **Only the player you invited can accept**: an invite completes only when the answer comes from that character, within 7 days of the invite or of your last retry. A character list declared by the other player no longer counts.
- **A first name no longer lets a namesake in**: if you invite *Alice* and *Alice Smith* answers, she now appears as `wants to join` under `Requests and suggestions` (one click to accept) instead of being added automatically; accepting her closes that first-name invite. When exactly one guild-mate, group member, friend, or player already in your group has that first name, the invite goes to their full name. Adding your target, a quick-list entry, or a player from the right-click menu always means that exact player.
- **Bounded sync replies**: a repeated or oversized record request is answered once per character and capped, and an unused data field sent by other players is no longer stored.
- **Guild Crafting Orders**: incoming orders with malformed fields are ignored, and the board keeps at most 200 orders (least recently updated dropped first).

### Smarter Pricing, Cooldowns, BoP & Recipe Sources
- **Sticky Leveling Plans**: Buying materials along your active route no longer unexpectedly flips your recommended recipe chain mid-shopping unless a strictly cheaper route saves at least `5%` of remaining spend.
- **Accurate Multi-Day Cooldowns (`Mooncloth`, `Salt Shaker`, Transmutes)**: Fixed false "Ready" alerts on multi-day cooldowns across sessions and reloads.
- **Strict BoP & Cold-Cache Protection for Friends**: Zone Radar, Merchant, Mail, and Loot tooltips never recommend buying or mailing Bind-on-Pickup (or uncached) patterns for friends.
- **Audited Holiday & Container Recipe Sources**: Fixed misattributed seasonal and container patterns (e.g., *Elixir of Frost Power* -> *Winter Veil (Smokywood Pastures Gift)*, *Knot Thimblejack's Cache*, Silithus clippings, Lunar Festival) and filtered invalid drop NPCs.
- **Clear Multi-Yield Craft Steps**: Multi-yield steps now show both craft count and total output (`Nx (->M)`), and shared bus costs divide cleanly by actual yield.
- **Reliable WoW Forever Reagent Bag Support**: Inventory, bank, mail, and trade scans now always detect Reagent Bag slots (`Bag 5`) via `Constants.InventoryConstants.NumReagentBagSlots` and `NUM_TOTAL_EQUIPPED_BAG_SLOTS`.

## v0.8.1

Urgent bugfix release resolving Auction House soft-throttling (`"No items found"` / stalled AH searches) introduced by aggressive default background auto-pricing. No new features were added in this release.

### Bug Fixes (Auction House Soft-Throttle P0)
- **Fixed Auction House `"No items found"` / stalled searches**: Previously, the background AH Auto-pricer was enabled by default and fired `SendSearchQuery` every `0.45s` (`2.22 queries/sec`) without waiting for previous server responses — which could exhaust Blizzard's server-side AH rate limit and cause native Auction House searches to temporarily return `"No items found"` (note: this is a temporary 2–10 minute server soft-throttle, never an account penalty).
- **Background Auto-price is now OFF by default (opt-in)**: Opening the Auction House sends **0** background queries unless you explicitly opt in via the **Auto-price** button, Options, or `/comrade autoprice on` (manual 1-click **Price mats** and clicking any item to search still work normally).
- **Strict Single-In-Flight Lock & Safe Pacing (`<= 0.5 queries/sec`)**: When opted in, background auto-pricing now waits `2.0s` after opening the AH, allows only **1 in-flight query at a time** (waiting for Blizzard's `COMMODITY_SEARCH_RESULTS_UPDATED` / `ITEM_SEARCH_RESULTS_UPDATED` response before advancing), and enforces at least **`2.0s`** between queries.
- **Automatic Throttle Circuit Breaker**: Immediately pauses background queries for `60s` (displaying `Paused (AH throttled)`) if Blizzard drops a throttled message (`AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED`) or if `2` consecutive queries time out (`6s`), and backs off `10s` on queued throttle warnings.
- **Better Coexistence with Blizzard UI & Other AH Addons**: Yields immediately for `8s` on any player click, search, buy, post, or external AH search (`12s` on full-AH replicate/owned scans), coordinates queries cleanly with other Auction House addons, and automatically defers when another addon registers as an external auto-pricer.
- **Updated Translations**: Added `"Paused (AH throttled)"` across English, French, German, Spanish, Italian, Portuguese, and Russian.

## v0.8.0

A major standalone feature release: multi-alt "Craftable Now" hub, a "What's Worth Getting Right Now?" recipe advisor, a full 75/150/225/300 profession unlock & specialization guide, opt-in guild crafting orders, time-phased raid prep planning, and conflict-free peer/guild sync. Everything works 100% standalone with zero required dependencies.

### Multi-Alt Craftable-Now Hub & Shopping Simulator
- **"Craftable Now" Multi-Alt Hub**: Instantly view everything you can craft right now at `0c` outlay across all your characters, banks, and alts — with cross-alt material routing that weighs gold, travel time, and mail hops, plus 1-click mailbox staging (1 click = 1 mail, 100% ToS-compliant).
- **Shopping Plan Simulator**: Preview exact missing reagent lists and total costs before buying for any character, profession, and leveling route (`Simplest`, `Cheapest`, or `Profitable`).
- **Camping & Quest-Craft Zone Radar**: Highlights rare/limited-stock vendor camping recipes and quest-required crafts in your current zone.

### Recipe Advisor & Full Profession Unlock Guide
- **"What's Worth Getting Right Now?" Recipe Advisor**: Scans learned and unlearned recipes near your skill (`reqSkill <= rank + 15`) across five filters (`All`, `Unlearned`, `Class`, `Goldmaking`, `Can Acquire`), displaying net profit per craft, pattern payback count, and 1-click trainer/vendor/drop waypoints.
- **Complete 75 / 150 / 225 / 300 Unlock & Specialization Map**: Covers all primary and secondary trainers, specializations, and Artisan quests (*Clamlette Surprise*, *Triage*, *Nat Pagle*, etc.) with exact mats, solo-danger warnings (e.g., *Annora* in Uldaman), and a cap-15 warning banner before hitting a skill wall.

### Opt-In Guild Crafting Orders & Raid Prep (`RaidMRP`)
- **Guild Crafting Orders Board** (opt-in, OFF by default): Post crafting orders to guild chat with optional tips or mat reimbursement and claim orders with a 30-minute lock so rival crafters never double-craft the same request.
- **Guild Raid Prep Planner (`RaidMRP`)**: Time-phased (`T-7d` to `T-1d`) cooldown and reagent planner for guild raid kits, with a compact shareable `!CC1:` string for chat and Discord.

### Conflict-Free Sync, Reliability & Performance
- **Conflict-Free Replicated Sync (`CRDT`)**: Upgraded group/guild wishlists, reservations, order locks, and partial shipment counters to conflict-free replicated data types (`ORSet`, `LWWMap`, `PNCounter`) so simultaneous updates merge cleanly without overwriting peers.
- **Smarter Crowdsourced Forever Data**: Improved outlier filtering for WoW Forever custom drop and vendor observations so bad or low-level reports never pollute shared hints.
- **Realized Multi-Yield & Skill-Up Auto-Calibration**: Tracks actual multi-yield crafts from loot and auto-calibrates live recipe skill-up colors cooperatively in the background (`<= 1 ms/frame`).
- **Faster Startup & Conditional Locales**: Added `LoadSavedVariablesFirst: 1` and conditional locale loading (`[AllowLoadTextLocale]`) so non-active language files stay unloaded, plus updated `deDE`, `esES`/`esMX`, `itIT`, `ptBR`, and `ruRU` translations.

## v0.7.0

A major standalone economy, group-trading and polish release: automatic background AH pricing, built-in sales velocity, 0%-tax group barter cycles, smarter goldmaking batches, a refreshed Obsidian & Gold theme, and smoother looting and bag performance.

### Automatic AH Pricing & Built-In Market Data (100% Standalone)
- **Background AH Pricer (zero clicks)**: while the Auction House is open, ComradeCraft quietly prices unpriced or stale (>30 min) materials, crafted outputs, and unlearned BoE patterns in the background — strictly respecting Blizzard's throttle and pausing immediately whenever you click, type, search, buy, or post. Toggle anytime in Options or with `/comrade autoprice [on|off]`.
- **Built-in Sales Velocity & Orderbook Depth**: ComradeCraft now tracks the top 5 AH price levels and measures how fast items actually sell on your realm directly from your AH visits — no TSM or external tool needed. Estimated daily sales appear right in item tooltips and share compactly with your accepted group peers.
- **Smarter Batch Sizing**: the **Queue** and **Restock** buttons in `Goldmaking` now check real AH depth so you stop crafting before buying out cheap reagents pushes your batch into a loss.

### Group Barter & Optional C.O.D. Offers (0% AH Tax)
- **Group Barter Cycles**: `Group -> Overview` now spots balanced 2-to-4 player material swaps (+/-15% value, 0g needed, 0% AH cut) across everyone's spare mats, plans, Wishlists, and Requests — with 1-click mail preparation for your leg of the swap.
- **Opt-In 97% AH C.O.D. Standing Bids** (OFF by default): turn on `Offer 97% AH C.O.D. on missing mats` in Options (or per Wishlist item) so accepted group peers can see what you're willing to buy at 97% AH price. Strictly private to your accepted group (never public chat), with 1-click C.O.D. mail fill — you always verify and click Send yourself.

### Smarter Goldmaking, Cooldowns & Upgrades
- **Cooldown Portfolio & 2-Hour Heads-Up**: tracks `Mooncloth`, `Salt Shaker` (`Cured Rugged Hide`), `Arcanite`, elemental transmutes, and `Legionite` across your characters, showing ready cooldowns, timers coming up within 2 hours, and estimated daily profit in `Plan`, with a 2-hour pre-ready alert.
- **Make-vs-Buy & Cheaper Alternatives**: flags when buying an intermediate on the AH saves at least 8% over crafting it, when buying a finished item beats crafting it (>= 10% and >= 5s cheaper), or when a cheaper equal-or-larger bag is available (e.g., *Red Mageweave Bag* vs *Runecloth Bag*). Also checks `3x Lesser <-> 1x Greater` enchanting essence conversions automatically.
- **Shield-Tank Gear Scoring**: Paladins and Warriors wearing a shield are no longer suggested two-handed weapons unless you explicitly choose a 2H spec.

### Visual Refresh, Wider Community Data & Fixes
- **Obsidian & Gold Theme**: refreshed interior panels, headers, skill progress bars, reagent cards, AH strip, and tracker while preserving Blizzard's outer frame chrome.
- **Optional Party & Guild Knowledge Sharing**: enable `Share anonymous recipe & price sketches in party/guild` in Options to share verified WoW Forever custom recipes, skill thresholds, and tamper-resistant median reagent prices across your guild and party runs.
- **Fixed Multi-Day Cooldown Timers After PC Reboot**: `Mooncloth`, `Salt Shaker`, and other multi-day cooldowns no longer jump to ~50 days after restarting your computer, and any already-skewed saved timers repair themselves automatically.
- **Fixed Vendor Stack Prices**: reagents sold in stacks of 5 by NPCs (such as vials, *Refreshing Spring Water*, *Ice Cold Milk*, and *Moonberry Juice*) now use their true per-unit price, and rare/limited scrolls or mob-dropped Forever reagents are never misread as unlimited vendor stock.
- **Smoother Looting, Bags & Login**:
  - Looting grey trash, quest items, or conjured water no longer triggers plan recalculations, bag badge redraws, or guild sync broadcasts.
  - Bag overlays skip work while your bags are closed, deduplicate Bagnon hooks, and batch login item loads into a single smooth refresh.
- **Auction House, Zone Radar & Alts**:
  - Clicking an item in the AH panel no longer causes an Auctionator freeze when you aren't already on Auctionator's Shopping tab.
  - Zone Radar enforces real L10/L20/L35 profession trainer level gates, stops toasting offline alts, and remembers snoozed alerts across sessions.
  - Improved disambiguation of two-word alt names across Mail, Shopping, and Sync.
- **Updated Translations**: all new UI strings translated across English, French, German, Spanish, Italian, Portuguese, and Russian.

## v0.6.0

A major reliability, data-integrity and performance release: a full codebase audit with an automatic graceful upgrade for existing users.

### Automatic Upgrade & Safer Sharing
- **Smooth upgrade from older versions**: on first login, ComradeCraft automatically cleans up old polluted name lookups, clears stale caches from excluded players, resets skewed skill-up calibration stats from capped crafts, and repairs offline character plans.
- **WoW Forever full names & rolling upgrades**: friends upgrading at different times stay in sync. Accepting a renamed or newly surnamed character immediately reconnects sync, preserves reservations, in-transit items, targets, cooldowns and reputations when merging an older single-word entry, never confuses two characters who share a first name, and supports whispering two-word names from the Guild Directory.
- **Shared WoW Forever knowledge stays open to everyone, but can't be faked**: a new custom recipe or skill threshold from other players now changes your plans only once **2 different players** report the same thing (your own discoveries count right away). What you already received before this version stays valid, and each threshold (yellow/grey) tracks its own provenance so forgetting a player removes only what they contributed. One player can no longer skew a drop rate on their own.
- **Only players you added can send character data**: bags, recipes and needs from a player you haven't added are ignored. They still appear in `Requests and suggestions` so you can add them.
- **Soulbound & BoP protection**: soulbound items in your bags or bank (and uncached BoP items) are never broadcast as tradable group stock, and BoP items are kept out of shared group inventory and other players' loot-roll hints.
- **Mesh sync keeps your guild up to date** (A meets B, later B meets C: C gets A's update), with integrity checks: a character can't be taken over by another account, dates in the future are refused, and unshared or renamed characters are never resurrected by another peer.
- **Excluding a player now also removes your characters on their side**, and **Forget** also clears their shared WoW Forever data.
- Lightweight updates now also sync level, spec, reputation and target changes over guild/group pulses without waiting for a bag change, and after a dungeon or raid only the latest update is sent instead of a burst of outdated messages.

### Leveling Plan & Goldmaking
- **New route: Simplest**, next to Cheapest and Profitable. It costs a little more gold, and in exchange:
  - it doesn't switch recipes to save a few coppers;
  - it prefers recipes whose mats you already have or already buy;
  - it avoids recipes you would have to go and fetch from a far merchant or the auction house;
  - it drops steps of only a few points when the route reaches as far for at most 12% more.

  The route comparison now shows all three, with the number of steps and of different mats to buy in each row's tooltip.
- **Honest resale in the Profitable route** (a 26 Star Belt step went from `+61g` on paper to a realistic loss):
  - Crafts are valued at what they **really sell for** (the lowest of the live price, TSM market value, the region's average sale and Auctionator), not at today's single overpriced listing. Buying still uses the live price.
  - The auction house absorbs only **your realm's share** of the region's sales over two days (three for stackables), fewer when many copies are already listed, and **at most 5 of the same gear piece**. The rest counts at the disenchant or merchant value.
  - Prices seen at a **neutral auction house** (Booty Bay, Gadgetzan, Everlook) no longer count as your market.
  - Disenchanting for **your own enchanter**: the dust it still needs counts at what you would pay for it, extra dust at what it sells for (and a maxed enchanter values dust at resale).
  - The **enchanter's shopping list** no longer includes the dust your other characters' plans will disenchant for it, and its plan says where it comes from (`Coming from disenchanting, not to buy: 15 Strange Dust (Vezandor)`).
  - With a known sales rate, a slow seller counts the deposits lost while you repost it (up to 5), a fast seller almost none.
  - Group synergies suggest disenchanting only the crafts the plan doesn't sell at the auction house, across the whole plan (not just its first step), and skip BoP and cooldown recipes.
  - Each craft line now says exactly what its resale counts, e.g. `1 at the AH, Disenchant for your enchanting plan (25)`.
- **Recipe not at the auction house?** Each "Buy recipe" step from the auction house now shows what the plan would use instead, and what it costs more (`Not listed? X instead (+12s)`). Click the step while the auction house is open to search for it: if nobody sells it, the plan drops it for a day and switches to the alternative by itself. Searches with a filter that could hide the pattern (usable only, a quality unticked...) never count as "not listed".
- **More accurate costs, stocks & conversions**:
  - Merchant-sold reagents always use their vendor price (never skewed by inflated AH listings).
  - Recipe prices are no longer inflated on yellow recipes, the budget counts recipes needed for intermediates, "Gold needed at the worst moment" is exact, and the cheapest recipe is used when several make the same item.
  - Reserved items are subtracted from available stock; bound items in your bank and items still in mail are excluded from bank transfer lists; leftover Lesser Essences and convertible essence surpluses in `Group plan` / `Farm` are never double-counted.
  - Trainers are only marked as missing a recipe within the skill range you actually inspected, and vendor/trainer suggestions strictly respect your faction.
  - Quest alternatives now account for resale in the Profitable route.
  - In the **group** objective, two characters no longer count on the same spare stock of a third.
  - Items whose binding isn't known yet are no longer counted as sellable or tradable until the game loads them.
  - Crafts performed while already at your current profession cap no longer skew skill-up probability calibration.
- **Goldmaking**: fixed the **Restock** button with Auctionator installed, restock now counts owned intermediates and essences, profitable recipes include sub-recipes cleanly, and deep craft-cost lookups never poison the price cache.

### Panels, Queue & Gear Upgrades
- **Full names everywhere**: friends still on an older ComradeCraft show up as *Vezandor Ironbrook* instead of just *Vezandor* in lists, tooltips, requests, search and panels, and the mailbox fills in their full name. Names are learned from your group, guild, friends list or added peers — never polluted by typing or sending mail.
- **Bank**: closing the bank window no longer wipes your saved bank inventory. Clicking a row or **Move/Withdraw all** smoothly paces multi-stack moves across frames and stops cleanly when your bags or bank are full. Soulbound bank stacks are tracked separately from unbound bag stacks.
- **Mailbox & Trade**: a stranger with the same first name as a friend (e.g. *Alice Smith* vs *Alice Jenkins*) is no longer mistaken for them; sending with an empty recipient is safely ignored; Trade paces multi-stack placement cleanly and credits delivered items reliably when the trade completes.
- **Merchant**: buy rows now say `Click: buy 5x (price)`, a quick double click can no longer buy twice, recipes already in your bags/bank/mailbox are skipped, gold and special currency costs are verified, and bulk buys are paced safely.
- **Auction House & Trainer**: panels attach reliably even when Blizzard's UI loads on demand; the bargain reference price is no longer skewed by duplicate listings; Neutral AH and bid-only listings are handled cleanly; Auctionator shopping lists automatically disambiguate colliding alt names without changing single-character list names.
- **Profession Step Panel & Craft Queue**: fixed a crash at skill rank caps when your target is higher; multi-yield sub-crafts now queue the right number of crafts (instead of item count); and the **Orders** queue subtracts bag stock across multiple pending requests.
- **Gear Upgrades**: built-in gear scoring now properly counts Melee Attack Power and never recommends a statless higher-item-level piece over a statted piece (including 2H weapons vs main-hand + off-hand).
- **Bag Badges & Disenchant**: bag badges skip combat updates until combat ends, avoid duplicate hooks with Bagnon/BagBrother/Baganator, and never flag bound items for others; chain-cast disenchants are captured accurately and a cancelled disenchant no longer records a wrong result.
- Panel rows no longer flicker, and the tooltip always matches the row under your mouse.

### Requests, Wishlist & Alerts
- A craft request you removed no longer comes back from your mailbox. Open requests expire after 60 days, same-second status updates apply cleanly, and a cancel wins over an accept sent at the same time.
- **Wishlist** entries now share your stock with both each other and your leveling plans (two entries no longer both say "ready" with mats for one), work even before a profession window is scanned, and stay protected from `Surplus` when ready to craft.
- An alt that never opened its profession window is no longer shown as not knowing a recipe.
- One "Cooldown ready" alert per shared cooldown (e.g. Transmutes) instead of one per recipe, deduplicated upgrade alerts, consistent server-time cooldown display, and buyback alerts now account for stack size.
- Expired mail is no longer counted as items you own.

### Performance & Bug Fixes
- **Faster & smoother**: other routes are only calculated when you open the route comparison; prices, cooldowns, Zone Radar scans, Farm spots and Audit pattern lookups are memoized/cached; Wishlist ready counts run in linear time; bank, trainer, AH and bag scans are debounced/incremental.
- **UI Fixes**: fixed the **Budget (g)** box losing its value on Enter, fixed **What if I learned** so it can be toggled back off, fixed overlapping Request/Pin buttons and peer labels, fixed the Zone Radar alert toggle, and restored class colors in Quick add.
- **Crash & Edge-Case Fixes**:
  - Fixed Lua errors when opening Shopping with TSM on a Wishlist, clicking a TomTom waypoint for a zone-only vendor, hovering a missing recipe in tooltips, or reading malformed friend data.
  - Stopped saving or syncing temporary Basic Campfires as permanent cooking stations, limited common stations (Cooking Fire, Anvil, Forge) to nearby/same-zone spots (never another continent or distant zone), and suggested Basic Campfire when no cooking fire is nearby.
  - An error in one part of the addon no longer stops the others from updating.

## v0.5.0

### Highlights
- **Target Skill & True Cost of Leveling**: Type the skill you want to reach in the `Plan` tab (or scroll the mouse wheel: +/-5, Shift: +/-25). The plan stops there and shows the full bill: **gross**, **to buy** (missing mats from the AH and merchants), **resale**, **trainer & recipes**, and the **net** cost or profit. Every step now shows its own `cost · resale · net` line, in green for profit and red for loss. You can also set a target on a friend's or an alt's plan; that target stays on your side only.
- **Leveling Budget**: Enter the gold you want to spend in **Budget (g)**. The plan reinvests the sales of your earlier crafts, tells you how far your budget gets you (`With your budget you can reach 215`), greys out the steps you can't afford yet, and shows the most gold you'll need at any one moment.
- **Smarter, Cheaper Leveling Routes**:
  - Routes now include **recipes sold by merchants** (with faction and location) and **world-drop patterns listed at the Auction House**, and only pick a bought recipe when it actually pays for itself. A recipe bought for just a few points is dropped if leveling without it is cheaper.
  - When a quest gives a cheaper recipe, the plan tells you (`Alternative: X from the quest Y would save about 3g`).
  - Recipes that need a higher character level, a reputation you don't have, or materials you can't get on WoW Forever are no longer suggested.
  - Recipes with a cooldown (Transmutes, Mooncloth…) stay out of leveling routes, and their real WoW Forever cooldowns are now used everywhere.
- **Realistic Resale**: For each step, the plan suggests what to do with your crafts: `12 at the AH`, `disenchant 8 with Enchanting`, `5 to a merchant`. It accounts for how many actually sell per day (when your price addon provides that data), the AH cut, and the real deposit (5% of the merchant price per 2h; the neutral AH deposit is handled too).
- **Tools & Crafting Stations**: Steps now tell you which tool you need (`Get a Blacksmith Hammer`, `Sold by trade supplies vendors`) and where to craft (`Craft at: Anvil`, `Nearest: …`), with a 1-click TomTom waypoint to the nearest Anvil, Forge, Cooking Fire, Alchemy Lab, Black Anvil and more. New station locations are saved the first time someone in your group crafts there.
- **New `Goldmaking` View** (in the `Plan` tab):
  - **Repeat goldmakers**: The crafts you know that earn the most at the AH, at the pace the AH actually buys them, after the cut and deposit. Sub-components are bought or crafted, whichever is cheaper (`craft the Bronze Bar yourself`). **Queue** sends a batch to your profession's craft queue in 1 click, and **Restock** tops up what's missing.
  - **No risk: sell to a merchant**: Crafts that turn a profit straight at a vendor.
  - **Cooldown goldmakers**: Your best daily cooldowns, with `ready in 3h` timers.
  - **Recipes worth buying**: Unlearned recipes that pay for themselves (`recipe 4g, paid back in 6 crafts`), with waypoints. **What if I learned** shows how a recipe would change your list before you buy it.
- **Auction House Helpers**:
  - Without TSM or Auctionator, the new **Price mats** button searches the next unpriced material from your plan in 1 click (`Price mats (3/12)`), and your plans update as prices come in.
  - Shopping lists for Auctionator are ready in 1 click.
- **Bank: Deposit Later Mats**: 1 click stores the materials you only need for later steps (`Needed at skill 175`). Mats for your current step, your Wishlist, friends' requests and reserved items stay in your bags.

### Quality of Life & Bug Fixes
- **More Accurate WoW Forever Data**: Recipes now include the latest WoW Forever server hotfixes. 4 recipes that listed outdated reagents are fixed. Merchant prices and NPC locations come from what you and your friends actually see in game.
- **Faster Tooltips After Login**: Item details (bound or not, stackable, bag size, disenchant results) are now built into the addon, so plans and tooltips are right even before the game has loaded the item.
- **Friends' New Alts Need Your OK**: When a friend says a new character is theirs, you get a message to **Accept** or **Refuse** it in `Manage group`. A new **Forget** button removes a player you no longer play with.
- **Character Renames & Surnames**: Your data, requests and reservations now follow a renamed character, and nothing is lost when a friend's character gets its WoW Forever surname. New alts are saved correctly even when WoW Forever doesn't give a realm.
- **Fixed Tooltip Flickering at the Auction House**: Shift-comparing an item, or hovering the ComradeCraft AH panel, no longer makes the tooltip flash.
- **Fixed Repeated Tooltip Lines**: The ComradeCraft block no longer disappears or doubles when you move between two stacks of the same item.
- **Fixed Merchant Error**: Opening certain WoW Forever vendors (e.g. *Gearcutter Cogspinner*) no longer throws a Lua error.
- **Bags, Bank & Mail**: The bank is rescanned while open, Cash-on-Delivery mail is no longer counted as yours, special profession bags are no longer counted as free space, and the mail queue no longer skips items.
- **Sharper Planning**: Unknown prices no longer turn a loss into a profit (a `<` means "at most"). Materials you already own are used first, and trainer choices are correct when two trainers share a name.
- **Safer Sharing**: The shared WoW Forever database now only shares what you saw yourself, rejects bad values, and calculates drop rates and disenchant results more accurately.

## v0.4.0

### Highlights
- **1-Hour Mail In-Transit Tracking & 1-Click Mailbox Tour**: When you mail materials to a friend on another account, ComradeCraft now tracks the 1-hour mail delivery window across your group — showing an **In transit** banner in `Group -> Overview`, live countdowns in tooltips and `Group plan`, and subtracting mailed items right away so nobody double-farms or sends duplicates. A new **Next recipient** button in the Mailbox panel lets you step through every friend you have items for in 1 click per mail.
- **Unified Profession Craft Queue (`Plan` | `Orders`)**: Your docked profession step panel now has an **Orders** view showing accepted group craft requests and pinned Wishlist crafts for that profession, automatically queuing missing intermediates first and letting you click **Craft next** (with a clear `in bank` hint if mats are stored in your bank).
- **Reusable Craft Kits & Auto-Completing Wishlist**: Save your current Wishlist as a reusable kit (e.g., *Raid Kit*, *Dungeon Kit*, *Reroll Kit*) and apply it **x1** or **x5** in 1 click from the Wishlist tab. Crafting a wishlisted item now automatically counts down and completes it for you.
- **Smarter Multi-Profession Craft Chains & Trade Enchants**: Craft chains now link steps together (`Step 1/3`, `Waiting previous step`), prioritize crafters whose cooldown is ready, route intermediates directly to the next crafter in the chain (`Deliver to X`), and track partial shipments accurately (`Sent 4/10`). When trading a friend who requested an **Enchant**, the Trade panel lets you open the enchant in 1 click and automatically marks the request done once traded.
- **Unified Group Search**: The search bar in `Group` now searches **everything at once** — items in bags/bank/mail/Shared Bank Alts/in-transit (with 1-click **Request**), who can craft it in your group (1-click **Request** or **Pin**), and matches from the **Guild directory** (1-click **Whisper**).
- **Zone Radar, AH Bargain Radar & Shared WoW Forever Knowledge**:
  - **Zone Radar**: See local Expert/Artisan trainers, recipe vendors, rare drops, and farmable mats useful to your group right in your current zone, with 1-click TomTom waypoints.
  - **AH Bargain Radar**: Automatically spots group-needed materials and BoE patterns listed at 20%+ below market while browsing the Auction House, with improved Blizzard & Auctionator search support.
  - **Shared WoW Forever P2P Database**: Automatically shares newly discovered custom WoW Forever recipes, real orange/yellow/green/grey skill thresholds, measured disenchant yields, vendor locations, and mob drop rates with your friends and guild (with a live status counter in `Manage group`).
- **Faster Sync & Complete Shared Bank Alts**: Bag, bank, mail, reservation, and in-transit updates now sync as lightweight updates every **15 seconds** instead of resending full recipe lists, and **Shared Bank Alts** now share all tradable items (including custom Forever items, recipes, bags, and consumables).

### Quality of Life & Bug Fixes
- **No More Duplicate Character Entries**: Fixed an issue where your active character could appear twice (for example, an older 1-level-behind copy on WoW Forever two-part names or when multiple alts share the same first name). Existing duplicates are cleaned up automatically on login.
- **No More `item:XXXX` Placeholders**: Uncached reagent and item names now load automatically and refresh open windows/panels within a fraction of a second, with a per-language name cache so they appear instantly on future logins.
- **Clearer Enchanting Essence Alerts**: Wishlist and profession "ready" notifications now clearly tell you when you need to right-click convert essences first (e.g. `Right-click: 3x Lesser Astral Essence -> 1x Greater Astral Essence`), and duplicate Wishlist notifications no longer spam chat.
- **Fixed Dungeon/Combat Loot Error**: Guarded loot and NPC checks against WoW Forever's protected combat/instance values so looting in dungeons never throws Lua errors.
- **More Accurate Bags, Bank & Multi-Profession Planning**:
  - **Reagent Bags** are now included when attaching items in Mail and Trade.
  - The **Bank panel** now withdraws missing crafting reagents for accepted incoming craft requests (not just finished items).
  - Items being crafted (`crafting` status) keep their bag highlights and tooltips until shipped.
  - Characters with two professions sharing the same material (e.g., Tailoring + First Aid cloth) no longer double-count the same stack.
  - Group Cooldowns now show who claimed a cooldown (`Reserved by X`) and offer a 1-click **Craft** button on your own ready cooldowns.
  - `Patterns` tab now lets you group by **Character** or **Slot** and shows world-drop zone hints.

## v0.3.0

### Highlights
- **Built-In Craftable BiS Engine & `Patterns` Tab (All 9 Classes, 29 Specs)**: Auto-detects your spec and shows the best craftable gear, enchants, wands, consumables, and upcoming `+1-4 lvl` upgrades across yourself, your alts, your friends, and your guild. A new **`Patterns`** tab on every character sheet lists valuable unlearned gear, enchant formulas, bags, and consumables to buy or farm (with drop rates for 358 Classic recipes, BoE AH prices, and 1-click TomTom waypoints).
- **Shared Bank Alts & Item Requests**: Flag any alt as a **Shared bank alt** so its entire stock (bags, bank, mail) shows as available to your group, and friends can request items directly through the addon.
- **Reserve Items for Friends (`Alt+Right-Click`)**: Lock any item in your bags for a specific friend. Shows a violet lock badge, warns before vendoring/AHing, queues automatically in Bank/Mail/Trade, and shows up in their **Reserved for you** banner before you even send it.
- **Sync Across Timezones (100% In-Game)**: Friends automatically relay updates for offline group members (Mesh Sync) and guild alt-switches sync right away, with zero external apps or servers.
- **Smart Craft Requests**: Glowing sidebar indicator for incoming requests, live material/stock progress visible to both players (`Missing X`, `Ready to craft`, `Ready to ship`), and automatic tracking (`Crafting` when you cast it, `Shipped` when you mail or trade it).
- **Bank, Merchant & Trainer Companion Panels**: 1-click **Withdraw needed** beside your Bank, native vendor slot highlights + 1-click buying (even for Page 3 books like *Expert Cookbook* for a friend), and a Trainer panel highlighting leveling-plan and group-BiS recipes ready to learn.
- **All 12 Expert & Artisan Trainers (Alliance & Horde)**: Built-in trainer, book (Cooking, First Aid, Fishing), and quest guide with Questie locations and 1-click TomTom waypoints (with built-in fallback coordinates for all 34 NPCs).

### Quality of Life & UI Polish
- **Automatic Enchanting Essence Conversions**: Seamlessly handles `3x Lesser <-> 1x Greater` essences across plans, bags, mail, trade, and tooltips, with right-click conversion hints.
- **Native Bag Sorter Categories**: Adds a built-in `ComradeCraft` category for **Baganator** and **BetterBags** so group and reserved items stay grouped together.
- **Built for Large Guilds (100+ Characters)**: Star favorite players/crafters, collapse Sidebar sections (`Favorites`, `My characters`, `Group members`), quick-filter large rosters, and see a live **Farming for you** banner.
- **Cleaner Tables & Visual Polish**: Alternating row shading and green self-craft highlights in `Upgrades` (with 1-click `Request`), item rarity borders on icons, clickable Bank Alt stock cards in `Materials`, 1-click **BoE pattern AH search**, 1-click `/g` or `/p` chat sharing, subtle sound alerts, and consistent `X` close buttons on all side panels.
- **Native Blizzard Options & System Integration**: New `Esc -> Options -> AddOns -> ComradeCraft` settings page (UI scale `75%-125%`, per-panel toggles, minimap/sound toggles, 1-click reset positions), resizable window height, native Keybinding support, Addon Compartment, and TitanPanel/Bazooka/ElvUI DataText badges.

### Key Bug Fixes
- Fixed tooltips and bags sometimes suggesting to mail materials to yourself on WoW Forever two-part names (`First Last`).
- Fixed the Mail helper panel staying open after closing **Postbox**.
- Fixed Expert book vendor faction matching for Horde First Aid (`Balai Lok'Wein`) and Alliance Cooking (`Shandrina`).
- Fixed 2H weapon and Shield enchant recommendations matching the wrong weapon slots.
- Fixed **Bagnon** cached-alt bag windows showing highlights for your active character.

### Details & Technical Notes
- **Performance**: Instant window opens using C-API `C_Item.GetItemStats` before Pawn tooltip scraping, 60-100x faster Bagnon/BagBrother slot highlights via per-frame caching, diffed event scans, debounced search, and combat-deferred refreshes (`PLAYER_REGEN_ENABLED`).
- **WoW Forever 1.60.1**: Full `"First Last"` name safety across mail/trade/sync, automatic migration of legacy 1-word alt keys via Guild Roster and Friends List, and active live calibration of Forever recipe difficulty bounds.
- **Addons & Compatibility**: Tested with Postbox, Postal, TSM Mailing, TradeSkillMaster, Auctionator, Bagnon, BagBrother, Combuctor, Baganator, BetterBags, ElvUI, EllesmereUI, ArkInventory, Questie, TomTom, and Pawn. Mail and Trade panels clearly separate bag-ready items from bank-only items (`in bank`).
- **Architecture**: Split monolithic `UI.lua` into `UI/{Widgets,Plan,Group,Social,Window}.lua` and `Needs.lua` into `Pricing.lua`, `Needs.lua`, and `GroupNeeds.lua`, plus new `Bank.lua`, `Reserve.lua`, `Options.lua`, and `Bindings.xml` (67 Lua files, 7 languages, 19 automated test suites).

## v0.2.0

- Guild directory (opt-in, per character): list a character in Manage group or with
  `/comrade list`; guildmates with the addon search who can craft an item
  (`/comrade directory`), whisper them, and see up to 3 guild crafters in item tooltips.
- Group plan: plans count stock already in the group as free (or market value, in Options),
  a view of what the group still needs and its cost, and opt-in farming assignments with a tracker.
- Keep for the group: at a merchant or the AH, the bag items your group needs; Buy back
  after selling one.
- Auction values count the 5% cut and the deposit risk (refunded on sale on Forever).
- Shared craft wishlist: pin any recipe for yourself or a friend, track materials in a movable
  on-screen tracker, get an alert when ready to craft, and sync pinned items with your group.
- Bag highlights: badges and glows on items your group needs in Blizzard bags, Baganator,
  Bagnon, Combuctor and ElvUI, dynamically focused on the active mailbox or trade recipient.
- Side panels at the Mailbox, Trade window, Merchant (1-click reagent auto-buy), and Auction
  House (1-click search for missing materials with gold balance summary).
- Cross-profession synergies (Craft -> Disenchant and Raw -> Intermediate), Group Upgrades
  audit (small bags, missing enchants, craftable upgrades), and gold-aware Buy vs Farm advice
  with QuestieDB farm spots and TomTom waypoints.
- Recipe-item tooltips and group loot roll hints showing who still needs a recipe or urgent mat.
- UI rework with authentic dark-stone Blizzard styling, organized Group sub-tabs
  (Overview, Materials, Upgrades, Disenchant), Share all / auto-share new characters, and
  right-click player menu integration to add friends to your group.
- Route accuracy and bug fixes: automatic recalculation on learning new recipes (world drops,
  vendors, Forever custom recipes), trainer refusal detection with right-click skip on Learn
  steps, strict BoP/soulbound handling in Disenchant/Keep advice, and duplicate character
  cleanup on multi-word realms.

## v0.1.0

First version for WoW Forever (Interface 16001):

- Group needs window: per character plan (what to craft, what to learn at the trainer, costs
  with TSM or Auctionator), "can craft" list, group overview, profession filters.
- Item tooltip: who in the group needs this material, and how soon.
- Opt-in sharing with friends and guildmates you add (addon messages, no server).
- Step panel next to the profession window: current step, skill-up chance, crafts your bags
  allow, next step (`/comrade tracker`).
- Shopping list: export a plan's missing mats to Auctionator, or copy a TSM search text and
  group import (`/comrade shop`); finished or replaced TSM groups are reported.
- Disenchant advice uses the TSM or Auctionator disenchant value when available.
- Mail helper, disenchant-or-keep advice, gear upgrades (Pawn when installed).
- Route types: Cheapest (default) or Profitable (products sold back), with the cost of both
  per 75-point milestone.
- Help page (? button) and a short first-open tour.
- Where to get a recipe: hover a "Learn" step for its trainers, vendors and drops (with
  Questie positions); click it for a TomTom waypoint to the nearest one.
- Craft queue in the step panel: this step or up to the milestone, what your bags allow now,
  and a Craft next button (one batch per click, as the game requires).
- Collapse professions in Plan and Can craft; Can craft in columns; plan steps and a
  milestone table with net cost (mats minus the best resale).
- Craft requests between group members, kept until the other player's addon confirms it
  received them (both online once is enough).
- Alerts (Manage group > Options): mats ready, cooldowns ready on any character, craft
  requests, and opt-in upgrades a group member can craft (with Pawn score or stats).
- Next rank at the skill cap: Expert book (vendor or AH), Artisan quest from Questie with a
  TomTom waypoint to its giver, or the trainer.
- German, Spanish, Italian, Brazilian Portuguese and Russian translations.
- Addon logo as the minimap button, window portrait and addon list icon.
- Trainers you visit are remembered and come first in waypoints; distances work across
  zones (HereBeDragons, shipped with TomTom).
