# GoldPerHour

[![CI](https://github.com/kejith/GoldPerHour/actions/workflows/ci.yml/badge.svg)](https://github.com/kejith/GoldPerHour/actions/workflows/ci.yml)

Addon for World of Warcraft: Forever (interface `16001`). Tracks **Gold, XP, Honor, and Reputation per hour** in a compact Details!-style HUD, continuously records loot, XP, honor, reputation, dungeon/raid runs, auction house activity, cashflow, and multi-character/Warband account wealth, and includes a full 7-tab in-game dashboard with interactive per-metric graphs.

- **Gold, XP, Honor & Reputation per hour:** Tracks gold/h, XP/h (with mob vs. quest breakdown, rested XP & Time to Level), Honor/h (with Honorable Kills, BG/bonus breakdown & Forever PvP Rank progress), and Reputation/h (all factions automatically, with standing progress & ETA).
- **Current rate, forecast & goals:** The HUD tooltip shows the rate of the last 10 active minutes next to the session average (`Now 12.3g/h · Avg 10.1g/h`, with a green or red marker for above or below average) and what the next hour adds at that rate; it appears after 2 minutes of data and reuses the saved curve points, so nothing extra is stored. Optional goals (`goalGoldPerHour`, `goalDailyGold`, set on the settings page) add a progress row to the tooltip, a percentage to the HUD footer, and one chat notice per day (daily goal) or per session (gold/h target, after the first minute). While a session runs, the daily goal also shows the time left at the current rate (`62g of 100g (62%) · ~35m`).
- **Always-on Global + Session dual-tracking:** Global background tracking runs automatically even when no session is started, so rates and graphs are always available in the dashboard (`Per Hour` tab). The compact HUD always tracks your timed session and resets cleanly back to idle.
- **13 dynamic loot & gathering categories:** Herbalism, Mining, Skinning, Fishing, Enchanting (Disenchant), Engineering, Pickpocket, Lockpicking (Pick Lock outside instances), Treasure, Opening (lockboxes, clams and other containers), Dungeon, Raid, and Overworld — categories appear automatically once loot is recorded in them.
- **Smart multi-source valuation (`Auto (Freshest)`):** Integrates up to **11 auction house price sources** — Auctionator, TradeSkillMaster (v4 & v3), RECrystallize, Aux, AuctionDB, Auctioneer, WoWToolsForever SyncHistory, Oribos Exchange, The Undermine Journal, AuctionLite, and `GetAuctionBuyout` — with vendor fallback, per-item manual price overrides/blacklisting (`/gph price`, `/gph ignore`), optional -5% AH cut, vendor floor, and minimum BoE gear threshold. In `Auto` mode, conflicts are resolved freshness-first (preferring the most recent scan timestamps and filtering >3× price outliers via median). Poor-quality, quest, soulbound, and account-bound/Warbound items always count at vendor price. Values are locked at pickup time.
- **Session cash (wallet view):** Gold/h values loot when you pick it up, so selling that loot later never adds to it (it would count twice). For gold you make in other ways (flipping on the auction house, crafting sales, quest gold, trades), the optional **Cash** metric shows what the session earned in cash: looted coins plus vendor and auction house sales, quest gold, mail and trades, minus expenses. Transfers between your own characters, the guild bank and the Warband bank are left out. It appears as an HUD bar once the session has income (toggle `showHudCash`), can be the headline metric (`/gph metric cash`), and is also shown in the tooltips, the session archive, the session comparison, `/gph status` and the chat report. Auction house payouts count when you take them from the mailbox while the session runs.
- **Always-on history, expenses & lockouts:** Records daily loot, per-mob drops & kill counts (with smart prefix/suffix mob grouping), XP, honor, reputation, farm zones, dungeon/raid runs, **5/hour & 30/24h instance lockout tracking** (with optional `/resetinstances` party/raid announce and a chat warning on entering when at most one entry is left, `lockoutWarn`), **session expenses & Net Profit/h**, notable drops (with sound + visual toast alerts), AFK/idle auto-pause, auction house sales/purchases/pending payouts, cashflow, and account-wide wealth snapshots even when the live session timer is stopped.
- **RuneLite-style Mob Loot Tracker:** Optional floating window (`/gph tracker`) with collapsible per-mob cards, item icon grid, coin tile, recent kills feed, name/item search and a cog menu (lock, opacity, item order, zone filter including a "No zone" entry), plus multi-corpse AoE loot attribution, backed by persistent history in the dashboard (`/gph mobs`).
- **HUD & Integrations:** Supports HUD lock, hover auto-hide buttons, compact 1-line mode, optional Dark Stone HUD theme, Addon Compartment, optional draggable minimap button, LibDataBroker (`LDB`) feed, and Blizzard Settings integration. Key bindings (Options > Key Bindings > GoldPerHour) toggle the HUD, start/pause the session, and toggle the dashboard and loot tracker.
- **Six languages:** English, German, Spanish (Spain and Latin America), French, Russian and Brazilian Portuguese. Follows the game client locale automatically, or can be switched live in Settings without `/reload`. Corrections from native speakers are welcome as [issues](https://github.com/kejith/GoldPerHour/issues).

## Installation

Pick one of these ways, so two updaters do not overwrite each other:

- **CurseForge app:** install [the addon's CurseForge project](https://www.curseforge.com/wow/addons/goldperhour-forever) into World of Warcraft: Forever.
- **WowUp**, if your version of it knows World of Warcraft: Forever: the CurseForge edition finds the addon in its search; otherwise use "Get Addons" > "Install from URL" with `https://github.com/kejith/GoldPerHour`, which takes the GitHub releases.
- **Desktop app:** [WoW Tools Forever](https://github.com/kejith/wow-tools-forever) installs and updates the addon with one click (page "Setup"). It also provides extended charts, session history, wealth analysis and remote settings.
- **By hand:** unpack the zip of the [latest release](https://github.com/kejith/GoldPerHour/releases/latest) into `World of Warcraft\_forever_\Interface\AddOns`, so that the folder `GoldPerHour` sits there.

Then type `/reload` in the game.

## Compact HUD

A compact movable meter in the style of Details!:

- **Title bar:** "Gold per hour", a text button that starts, pauses or resumes the session, the "⋮" menu button, and Close.
- **Menu ("⋮" or a right-click anywhere on the HUD):** Display & Filter (popover for the headline metric, the bars and the loot categories), Loot Tracker, Dashboard, End & reset session (with confirmation), the headline metric as a radio list (Gold/XP/Honor/Rep/Cash), and Settings. It closes on Escape, a click outside, or when the HUD is hidden.
- **Header:** Primary per-hour rate (Gold/XP/Honor/Rep/Cash) in large type, Session total and running/paused clock below it. Shows `--` during the first minute so early drops do not spike the rate (its tooltip says so). A click on the rate opens its graph; the metric is chosen in the menu. Without a session it says whether loot is still recorded in the background (`trackAlways`). The compact HUD puts everything on one line.
- **Dynamic metric & category bars:** Optional XP/h, Honor/h, Reputation/h and Cash bars (Cash: net session cash and its rate, click for the Cashflow tab) plus active loot categories sorted by gold value with icon, localized name, amount, and percentage share.
- **Total rep:** Left-click to expand or collapse all factions with reputation gains this session, sorted by gain. Each row shows standing progress, gain and (after one minute) rate. Click a faction row (or any other metric bar) to open the session graph.
- **Footer strip:** Today's loot total on the left and Account wealth on the right.
- **Open dashboard:** Full-width button at the bottom that opens or closes the dashboard (left out in the compact HUD, where the menu has it).
- **Tooltips & shortcuts:** Hover the window for top items across all categories, zones, today's net cash flow, 7-day AH sales, a bag row and wealth delta; hover a bar to filter to that category. Drag anywhere to move, right-click to open the menu, or use the Addon Compartment icon (left-click HUD, right-click Dashboard).

## In-Game Dashboard (`/gph stats`)

Movable, resizable (`740×500` to `1280×920`, never larger than 95% of the screen; scalable with the `statsScale` setting (the scale is capped so the minimum size fits 95% of the screen, and a scale change re-clamps and saves the size, so going back from 140% keeps the smaller size); Escape to close, right-click resize grip to reset size) with 7 tabs and consistent period filters (`Today`, `7 days`, `30 days`, `All time` / `24h` for Wealth / `Global`, `Session`, `7d`, `30d` for Per Hour):

1. **Overview:** Account wealth, loot & vendor value, net cashflow, AH sales, and combined source breakdown, followed by a small "Bags" section with the current free bag slots and the vendor value of the gray items in your bags. The button at the bottom switches the table to a **Characters** comparison (see [Character comparison](#character-comparison)).
2. **Per Hour:** Dedicated interactive graphs and breakdowns for **Gold**, **XP**, **Honor**, and **Reputation** across Global (always-on), Session, 7 days, and 30 days.
3. **Wealth:** Interactive line chart with hover tooltips, Warband/Account Bank & in-transit alt mail tracking, 24h/7d/30d deltas, and clickable per-character curves.
4. **Loot & Spots:** Sub-views for Top Items, Loot Tracker (per-mob kill & drop history with click drilldown and drop rates per kill), Farm Zones (with time, gold/h and a rate bar), Dungeon Runs (including active runs, 5/h & 30/24h lockout status & drop tooltips), Top Drops, and archived Sessions (with retroactive naming, categories, **Resume archived session**, Net Profit/h, deletion, CSV export, chat summary report, and per-session 4-metric graphs). All tables support inline search and clickable column sorting, and every table can be exported as CSV (see [Bag summary and CSV export](#bag-summary-and-csv-export)).
   The **Daytime** sub-view (`/gph tod`) answers when you earn best: see [Time of day and weekday](#time-of-day-and-weekday).
5. **Auction House:** Sales log, a Net Profit view (per day and per item, sales minus purchases and lost deposits), and Top Sold items (with average unit price, 5% AH cut, net revenue, and pending mail / active listings).
6. **Cashflow:** Breakdown by category, full transaction ledger, and daily balance table.
7. **Settings:** Scrollable settings panel (with a scrollbar) with live toggles, cyclers (right-click steps back) and dropdowns (price source, language) for HUD visibility, Gold/XP/Honor/Rep HUD bars, HUD headline metric, HUD lock/compact/auto-hide/Dark Stone theme, optional minimap button, separate session per character, `/reload` resume, auto-start, AFK & idle auto-pause, notable drop sound/toast alerts, ResetInstances announce, always-on tracking, Reset Global, -5% AH cut, vendor floor, multi-source price selector, active item overrides summary, browser ("Manage Overrides") & reset, language (live switch), debug log, HUD scale, HUD opacity (fully opaque under the mouse), dashboard scale, tooltip count, wealth interval, top-drop thresholds, and BoE AH floor.

Shift-clicking any item row in the dashboard or tracker inserts its item link into chat. Alt+right-click on an item row or tracker tile cycles its price override (none, ignore, vendor, none) and prints the old and new state in chat; a plain right-click changes nothing.

## Commands

| Command | Effect |
| --- | --- |
| `/gph` (or `/goldperhour`) | Show or hide the compact HUD |
| `/gph start`, `/gph stop` | Start or pause the live session |
| `/gph reset` | Archive the session to history, print its summary and start over |
| `/gph name <text>`, `/gph cat <category>` | Name or categorize the active (or latest archived) session |
| `/gph resetglobal` | Reset the always-on Global tracker for the current character (asks first) |
| `/gph show`, `/gph hide`, `/gph lock` | Show, hide, or lock/unlock the compact HUD |
| `/gph stats` | Open or close the in-game dashboard |
| `/gph feedback` | Show the links for feedback (GitHub issue or CurseForge comment) to copy, also in the HUD menu and the dashboard title bar |
| `/gph tod` | Open the dashboard on the Loot tab's Daytime view (gold/h per time of day and weekday) |
| `/gph tracker [show\|hide\|clear]` | Toggle, open, hide, or clear the optional RuneLite-style Mob Loot Tracker window |
| `/gph mobs` | Open the dashboard directly on the Loot Tracker mob history sub-tab |
| `/gph rates`, `/gph xp`, `/gph honor`, `/gph rep` | Open the Per Hour tab (or a specific metric graph directly) |
| `/gph metric <gold\|xp\|honor\|rep\|cash>` | Switch the primary headline metric in the HUD |
| `/gph wealth`, `/gph loot`, `/gph history`, `/gph ah`, `/gph cashflow`, `/gph settings` | Open the dashboard directly on that tab |
| `/gph price <itemLink\|ID> [<gold>\|vendor\|ignore\|reset]` | Show all price quotes for an item, or override/reset its valuation (`5`, `1.5` or `5g 20s`) |
| `/gph ignore <itemLink\|ID>` / `/gph overrides [show\|clear]` | Toggle an item blacklist (0c); list all active item price overrides in chat, open the price override browser (`show`) or clear them all (asks first) |
| `/gph sources` | Show detected AH price addons and the age of the newest auction data |
| `/gph lockouts` | Print current 5/hour and 30/24h instance lockout counters |
| `/gph export` | Open the CSV export popup for the table currently shown in the dashboard (the dashboard session bar also has a Chat Report button) |
| `/gph herbid <spellID>`, `/gph miningid <spellID>` | Count an additional spell as herbalism or mining (`-<id>` or `remove <id>` drops it again, `list` shows them) |
| `/gph report [day\|week\|month]` | Chat summary of the always-on daily data for today, the last 7 days (default) or the last 30 days next to the period before it (see [Chat report](#chat-report)) |
| `/gph status`, `/gph help [all]` | One-line chat readout of the current session, followed by its current rates (last 10 minutes, with the average) and goal progress; grouped command overview (`help all` adds the developer commands) |
| `/gph toast reset` | Reset the drop-alert toast to its default position |
| `/gph list`, `/gph resume [id]` | List the latest archived sessions with ids; resume one (no id: the newest) |
| `/gph cat [list\|<category>]` | Categorize the session; unknown categories are rejected and `list` shows the valid ones |
| `/gph testalert` | Fire a test notable-drop alert (sound and toast) |
| `/gph debug` | Toggle diagnostic chat output |
| `/gph debug on\|off\|status\|clear\|flush\|report` | Control the debug log (see [Debug log](#debug-log)): switch it, show its size, clear it, write it to disk now (reloads the UI), print the counters per category |
| `/gph capture [views... \| stop]` | Automated PNG screenshot capture for documentation |

Running sessions pause on logout, resume automatically after `/reload` (when `resumeAfterReload` is enabled), and stay paused after a full login. The running session is shared by all characters; with `sessionPerChar` (settings page: "Separate session per character", off by default) every character keeps its own. The live `session`, `elapsed`, `gold`, `coin` and `items` then belong to `sessionChar`, the others wait in `charSessions`.

## Bag summary and CSV export

- **Bag summary:** `Bags.lua` counts the free slots of your general bags (an ammo pouch or quiver does not count) and adds up the vendor value of poor-quality (gray) items. The HUD tooltip shows one row, `Bags: 5 of 10 free · gray 2s 50c (5)`, only when there is something to sell or fewer than 5 slots are free (the free count turns red then); the dashboard Overview shows the same numbers in its "Bags" section. The scan is cached for 10 seconds (3 seconds while the item data of a gray item is still loading) and dropped on every `BAG_UPDATE_DELAYED`, so nothing is scanned per frame. Items whose data is not loaded yet are left out until the next scan. It only reads the bags: loot crediting is unchanged.
- **Price override browser:** the "Manage Overrides (N)" button on the settings page (or `/gph overrides show`) opens a compact popup with every item price override: the item (icon and name in quality colour, or `item:<id>` while the client has not cached it; a name stored with the override stands in for an uncached item), the override (`Ignored (0g)`, `Vendor: <price>` or `Custom: <price>`) and the current quote of your price source for comparison. Rows are sorted by name, 12 per page (`<` / `>` or the mouse wheel turn the page). The `x` button (or Alt+right-click on a row; a plain right-click changes nothing) removes that one override at once (the settings count and the dashboard refresh); Shift-click inserts the item link in chat; the row tooltip shows the item and how far the override lies above or below the quote. A removed override applies to loot from now on, values already recorded stay. Names that the client delivers late (`GET_ITEM_INFO_RECEIVED`) redraw the open popup. A fixed entry without a valid price shows as "default" (the item keeps its normal value). The popup closes with Escape and with the dashboard. The row building, paging, comparison and removal are pure functions of `ns.OverrideBrowser` (`BuildRows`, `Slice`, `VsQuote`, `Remove`); the popup lives in `OverrideBrowser.lua`.
- **CSV export:** the `Export CSV` button of the dashboard (or `/gph export`) opens a popup with the table currently shown as CSV, selected for Ctrl+C (the text is read-only: edits are undone). The header row comes from the column labels; the rows follow the current sort order and search filter, section headers are skipped. Fields follow RFC 4180 (comma, quote and line break fields are quoted, quotes doubled; lines end with LF). Where the table knows the exact figure, numbers are raw: money in copper, durations in seconds, counts as plain integers, rates as plain numbers. Dates and times stay as shown (`MM-DD HH:MM`), and a cell without a value (`--`) stays as text. The CSV is built by the pure function `ns.Csv.Build(cols, rows, opts)` (`opts.eol` sets the line separator, e.g. `"\r\n"`).

## Bag warning

The setting `bagWarnSlots` (settings page: "Bag space warning"; choices off, 2, 3, 5 and 10 free slots; off for existing saves, 3 for a brand-new install) prints one chat line when the free slots of your general bags fall to that number, for example `Bags almost full: 2 free slots, gray items worth 3g 20s` (the gray part appears only when you carry sellable gray items), and plays the drop alert sound when `dropAlertSound` is on.

- **Edge-triggered:** it warns when the bags cross the threshold downwards, not on every bag event. It is armed again once the free slots rise above the threshold plus one, or when a merchant window closes with the bags above the threshold. The first check after login or after switching the setting on only records the state, so a login with full bags is quiet.
- **Rate limit:** at most one line per 60 seconds; a warning suppressed by that limit is reported by the next bag event after the cooldown while the bags are still low.
- **Cheap:** every bag event counts only the free slots (a few container calls); the item scan for the gray value runs once, when the warning fires. With the setting off nothing happens. It is independent of the session (also while it is paused) and never touches the loot crediting. The logic is `ns.Bags.CheckWarn` in `Bags.lua`.

## Age of the auction prices

The HUD tooltip, the settings page and `/gph sources` show how old the newest auction data of your price source is, for example `Auction prices: 5h old (Auctionator)`. With the setting `priceAgeWarn` (settings page: "Warn about old auction prices", on by default) a chat line recommends a full scan at an auction house once the data is older than 24 hours.

- **When:** a few seconds after login and when a session starts, at most every 4 hours. A new scan ends the warnings.
- **Which data:** the last scan as a whole, not a single item, because an item that nobody lists keeps its old date. A day counts as scanned when at least 10% of a sample of the items were seen on it, so searching a few items does not hide old data. With `Auto (Freshest)` the freshest source counts, otherwise the chosen one.
- **Sources:** Auctionator (exact scan time; checked against the prices of the current realm, because Auctionator stores one time per account), Auctioneer (its scan statistics) and the prices synced by the WoW Tools Forever app (only the day is known, counted from its noon). When those synced prices are all you use, the hint names the app instead of the auction house. Other price addons do not say when they last scanned, so there is neither an age nor a warning.

The logic is `ns.PriceAge` in `PriceAge.lua`.

## Selling gray items

The setting `autoSellJunk` (settings page: "Sell gray items at merchants", off by default) sells all gray items when you open a merchant and prints the result, for example `Sold 12 gray items for 1g 40s`.

- It calls the client's own "sell all junk" (the button in the merchant window), so bags that you excluded from it stay untouched and the addon never picks an item itself. The items can be bought back as usual.
- Hold Shift while opening the merchant to skip it once.
- The line counts what really left the bags. The money is booked as vendor income like any other sale. If the client sells nothing, one hint per login says so.

## Character comparison

The Overview tab's bottom button `Characters` (and back with `Sources`) shows one row per known character, for the selected period filter: wallet gold, the loot of the period, and the time and gold/h of the always-on tracker. Click a column header to sort; the table exports as CSV (money in copper, time in seconds). The star marks the best gold/h among characters with at least 10 minutes of tracked time. With only one known character the view shows an empty-state hint.

- **What is real per period:** the loot per character and day (`daily[day].chars`) is stored, so `Loot` follows `Today`, `7 days`, `30 days` and `All time`. The played time is stored only as a total per character (`global.chars[key].elapsed`), not per day, so `Total time` and `Total gold/h` cover the whole tracked time of the character and do not change with the period filter. A gold/h of the selected period per character is therefore not available. The first card's "?" tooltip says this.
- **Code:** the pure function `ns.CharCompare.Build(input, opts)` in `CharCompare.lua` merges `wealth.chars`, `global.chars` and `daily` into the rows; the dashboard only draws them.

## Chat report

`/gph report [day|week|month]` (default `week`; also `today`) prints three chat lines built from the daily data (`db.daily`): the gold looted in the period, the active time and gold/h; the best day (date and gold) and how many days were active (not for `day`); and the same figures for the period before (`yesterday`, the 7 days before, the 30 days before) with the change of gold and of gold/h in percent, for example `gold +23%, gold/h +12%`. `week` and `month` are the last 7 and 30 days including today, like the dashboard filters. The current period is not over yet, so its gold total is usually lower than the full previous period; gold/h (gold divided by active time) is the fair comparison. A period without data prints one line, and an unknown argument prints the usage. The computation is `ns.Report.Build(days, period, { now, date })` in `Report.lua`; the date function is injectable, so tests run in any time zone.

## Chat summaries

- **Session:** ending a session (`/gph reset`, the HUD menu or the desktop app) prints its gold, time and gold/h, and how the gold/h compares with your earlier sessions: `Session: 42g in 1h 10m, 36g/h (+12% against your average)`, or "your best session so far". Only sessions of at least 5 minutes are compared, with at least 3 earlier ones; the average is weighted by time. Sessions under a minute or without gold print nothing.
- **Without the lucky drop:** when one single item (not a stack) carries at least a quarter of a session's gold, the session line ends with the gold/h without it (`· without [Hypnotic Blade]: 12g/h`), and the HUD tooltip shows the same row for the running session, both from 5 minutes on (`ns.Summary.WithoutDrop`). The comparison with earlier sessions still uses the full gold.
- **Dungeon or raid run:** leaving an instance prints the same line for the run, compared with your earlier runs of the same instance and difficulty (at least 2): `Deadmines: 3g 20s in 24m, 8g/h (+12% against your average of 5 runs)`. Switch it with "Chat summary after a dungeon or raid" (`runSummary`, on by default). Leaving as a ghost, and runs that ended with a logout, print nothing.
- **Code:** `Summary.lua`; the figures are pure functions (`ns.Summary.Session(entry, history)`, `ns.Summary.Run(run, runs)`).

## Average of the current zone

The HUD tooltip shows what the zone you are in usually brings: `This zone, last 30 days: 21g/h`, next to the current rate and the session average. It divides the recorded loot by the recorded time of the zone over the last 30 days, without today, and needs at least 30 minutes of time there. The figures are those of the Farm Zones view.

## Time of day and weekday

The `Daytime` sub-view of the Loot tab (`/gph tod`) analyses the archived sessions of the selected period (`Today`, `7 days`, `30 days`, `All time`):

- **Table:** one row per 3-hour block of the day (`00:00-03:00` ... `21:00-24:00`) or, with the button at the bottom, per weekday (Monday first). Columns: sessions, time, gold, gold/h and the best single-session gold/h of the row. The best row by gold/h (at least 2 sessions in the row, so one lucky session cannot win) carries the star of the Sessions view. Rows without a session show `--`. All columns sort, and the table exports as CSV (money in copper, time in seconds).
- **Gold/h is weighted:** the gross gold of all sessions of a row divided by their total hours, so a long session counts more than a short one (it is not the mean of the session rates).
- **Rules:** only sessions of at least 5 minutes count, and sessions with long pauses (the time between start and end exceeds the played time by more than one block, e.g. resumed days later) are skipped; a session is attributed completely to the block and weekday of its start, even if it runs into the next block or past midnight; times are local to the computer (the game's `date`), so they follow its time zone. With fewer than 3 qualifying sessions the view shows an empty-state hint instead of rows. The first card reads `N of M sessions counted`; its "?" tooltip repeats these rules.
- **Code:** the analysis is the pure function `ns.TimeOfDay.Build(sessions, opts)` in `TimeOfDay.lua` (`opts.localtime` replaces the clock, `minElapsed`, `minSessions` and `blockHours` the defaults); the dashboard only draws it.

## Data for the Desktop App

The addon writes to `GoldPerHourDB` (account SavedVariables `GoldPerHour.lua`) on `/reload` or logout:

- `gold`, `coin`, `items`, `elapsed`, `session`: Running session (`started`, `lastActive`, `zones`, `chars`, `samples` with per-category gold curves, `expenses`/`expenseByKind`, and `income`/`incomeByKind`: session cash income in copper by cashflow kind `vendor`, `ah`, `quest`, `mail`, `trade`, `other`; archived sessions keep both)
- `history`: Archived sessions (up to 200; samples are thinned to 96 points and items to the 50 most valuable per category; `itemsTrimmed[category]` holds how many items were cut)
- `daily`: Per-day loot, zones, chars, cashflow, and AH buckets (item detail lists pruned after 90 days and zero-value items after 30 days; mob cards older than 7 days keep their top 10 items per mob and are flagged `itemsTrimmed`; aggregates preserved)
- `ledger`, `runs`, `drops`, `ahPending`, `activeRun`: Transaction log (about 1,000), dungeon/raid runs (about 200), notable drops (about 200); the rings may overshoot by up to 10% until the next load trims them, and pending AH mail/listings
- `wealth`: Per-character gold & compacted history (last day full, 1–7d every 10 minutes, 7–30d hourly, older daily), Warband account bank, alt mail in transit, and account history
- `settings`: every key of the `DEFAULTS` table in `GoldPerHour.lua` (HUD: `scale`, `hudAlpha` (0.4 to 1), `statsScale`, `showHud*`, `hudMetric`, `hudLocked`, `hudAutoHideBar`, `hudCompact`, `hudDarkTheme`, `minimapButton`; tracking: `sessionPerChar` (a running session per character), `resumeAfterReload`, `autoStart`, `trackAlways`, `afkAutoPause`, `idlePauseMinutes`, `announceReset`, `lockoutWarn`, `runSummary`; valuation: `priceSource`, `deductAhCut`, `vendorFloor`, `ahMinValue`; alerts: `minDropQuality`, `minDropValue`, `dropAlertSound`, `dropAlertToast`, `bagWarnSlots` (free bag slots that trigger the bag warning, 0 = off, up to 30); `priceAgeWarn`; bags: `autoSellJunk`; goals: `goalGoldPerHour` (gold per hour target in gold, 0 = off, up to 100000), `goalDailyGold` (gold per day, 0 = off, up to 10000000); other: `tooltipItems`, `wealthInterval`, `language`, `debugLog`). Unknown keys are pruned on load. A brand-new install (empty save) starts with `autoStart` on, a 25g drop-alert minimum and the bag warning at 3 free slots; existing saves keep their values (`welcomed` marks that the first-run line was shown).
- `wealth.dedupeVersion` (flat wealth runs are collapsed once), `global` (always-on per-character tracker), `lockouts`, `mobNames`, `lootTracker` (live card state, at most 300 cards, and view preferences: `alpha`, `itemSort`, `locked`, zone filter), `itemOverrides`, `welcomed`, `goalDay` (the day the daily goal was last announced), `priceAgeWarned` (when the warning about old auction prices was last shown), `herbSpells`, `miningSpells`, `nextSessionId`, `schemaVersion`, `version`, `updated`, `resume`, `lastRequestId`, and UI state (`hidden`, `pos`, `toastPos`, `minimapAngle`)
- `lastRequest`: Execution status of the latest desktop app request

Requests arrive through `AppRequest.lua` in the addon folder and execute once per monotonic `id` on the next `/reload`:

```lua
GoldPerHour_AppRequest = { id = 1, action = "reset", settings = { scale = 1.2, autoStart = true, language = "en" } }
```

## Development

`tests/test_*.py` (including `test_release18.py` for the bag summary and the CSV export) run the addon in Lua 5.1 (the client's Lua; `lupa.lua51`, including the 60-upvalue limit) against a stubbed WoW API (sessions, dynamic categories, valuation, always-on ledger, AH/cashflow, wealth/transit/compaction, locales, HUD & 7-tab dashboard, capture, and `.toc` validation):

```bash
just check-fast   # all tests/test_*.py
just check        # plus stylua --check and the changelog check (what CI runs)
just install      # copy the addon into the game folder, then /reload
```

The game's Lua allows 200 local variables per file and 60 upvalues per function; a file above that does not load. `tests/test_lua_limits.py` shows what is left and fails before it gets tight. That is why the HUD and the dashboard are spread over several files that share the namespace table: `GoldPerHour.lua` with `HudShared.lua`, `HudTooltip.lua`, `DropToast.lua` and `MinimapButton.lua`, and `StatsFrame.lua` with `StatsWidgets.lua`, `StatsData.lua`, `StatsTable.lua` and `StatsSettings.lua`.

`--dump <file>` writes the state at the end of the main scenario as a SavedVariables file used as test fixture data by `wow-tools-forever` (`scripts/fixtures/goldperhour`).

Texts live in `Locales.lua` (English, the default, and German) and in one `Locale_<locale>.lua` per other language. A new text needs a translation in all of them (`tests/test_languages.py`), and a text that no code reads any more has to go (`tests/test_locale_keys.py`).

## Debug log

Off by default (setting `debugLog`, "Debug log" on the settings page, or `/gph debug on`). While it is off nothing is recorded and a log left over from an earlier run is cleared at the next login. When it is on, the addon records what it decides (loot windows, bag-watch and chat settling, roll wins, item credit, session start/pause/resume with the reason, price fallbacks, ledger bookings, wealth points, mob tracker attribution, setting changes, instance changes, event handler errors and handlers slower than 5 ms) in the global `GoldPerHourDebugDB`:

- The game stores all SavedVariables of an addon in one file, so the log lands in `WTF/Account/<Account>/SavedVariables/GoldPerHour.lua` next to `GoldPerHourDB` (account-wide) and adds up to about 1.1 MB to it while the log is on. The game writes it only on `/reload` or logout; `/gph debug flush` (or the "Write log now" button) reloads the UI to write it immediately.
- Capped at 8000 entries and about 1.1 MB including at most 20 error tracebacks (1000 characters each) and at most 200 marks; repeated errors collapse into one entry and error/perf lines are rate-limited; the oldest entries are dropped first. `/gph debug clear` empties it.
- Marks (`marks`) are suspicious findings the addon spotted itself (category `suspect`, for example a chat money line booked as loot coin again right after its money change booked the same amount). They are kept apart from the ring, so they outlive it. Totals (`session.tally`, also written as a `totals:` line at logout and flush) add up copper really gained and spent and copper booked as loot coin, to check the books against each other.
- One entry per line of the `entries` list: `<seq> <epoch> +<ms since login> <category> <message>`. Categories: `loot`, `slot`, `bag`, `chat`, `roll`, `credit`, `session`, `pause`, `price`, `ledger`, `wealth`, `tracker`, `goal`, `rate`, `setting`, `err`, `perf`. Items appear as ids only; other players' names, item names and chat text are never logged. `err` entries also keep a traceback (`errors` list), and the error is still passed on to the game's error handler.

Read it with the helper script (finds the file through `WOW_FOREVER_DIR`, default `/mnt/c/Program Files (x86)/World of Warcraft/_forever_`):

```bash
just debug-report                         # header, counters, errors and the last 60 entries
just debug-report --errors                # errors with tracebacks
just debug-report --cat loot,bag --since 30m --grep 2770
just debug-report --json --last 500       # machine-readable
```

## Releases

Finished work waits on the branch `beta` and one release leaves per day. A release is closed by the commit that raises `## Version:` in `GoldPerHour.toc` and adds a matching `## [<version>]` section to `CHANGELOG.md`; commits after the last such commit stay on `beta`. `.github/workflows/release-train.yml` tests the oldest waiting release, fast-forwards `main` to it, tags it and starts `release.yml`. `just stack` lists what is waiting.

Urgent fixes and changes to `.github/workflows` go to `main` directly. The release train puts `beta` back on top of `main` before each release; `just stack-rebase` does it at once. For a new version pushed to `main`:

1. CI runs the `tests/test_*.py` suites, `stylua --check` and the changelog check, builds the zip with the [BigWigs packager](https://github.com/BigWigsMods/packager), and checks it via `tests/check_package.py`.
2. If the version has no tag yet, CI creates `v<version>` and triggers `release.yml`.
3. `release.yml` extracts that version's section from `CHANGELOG.md` (or uses the optional `workflow_dispatch` `changelog` input, falling back to git commits if omitted) and publishes `GoldPerHour-v<version>.zip` with Markdown release notes to GitHub Releases and CurseForge (and Wago when configured). `.pkgmeta` defines excluded development files.

## License

Licensed under the [GNU General Public License v3.0](LICENSE).
