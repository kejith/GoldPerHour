# Changelog

All notable changes to GoldPerHour will be documented in this file.

## [Unreleased]

## [0.33.0]

### Changed
- `/gph overrides clear` and `/gph resetglobal` now ask before they delete anything, like the buttons on the settings page.

## [0.32.0]

### Added
- One lucky drop no longer hides what a farm is worth: when a single item makes up a quarter or more of a session's gold, the HUD tooltip and the session summary in chat also show the gold/h without it, for example `without [Hypnotic Blade]: 12g/h`. It appears after 5 minutes; stacks of cheap items do not count.

### Changed
- The addon is split into more files. Restart the game after the update: `/reload` does not load new files.

## [0.31.0]

### Added
- Age of the auction prices: the HUD tooltip, the settings page and `/gph sources` show how old your newest auction data is, for example `5h old (Auctionator)`. When it is older than 24 hours, a chat line after login or at the start of a session recommends visiting an auction house and running a full scan (at most every 4 hours). The new setting "Warn about old auction prices" (on by default) turns the chat line off.

## [0.30.0]

### Added
- Sell gray items at merchants: with the new setting (off by default) opening a merchant sells all gray items and prints the result, for example `Sold 12 gray items for 1g 40s`. It uses the game's own "sell all junk", so bags that you excluded from it stay untouched. Hold Shift while opening the merchant to skip it once.

## [0.29.2]

### Added
- Separate session per character: with the new setting (off by default) every character keeps its own running session, so switching characters no longer needs a reset. The running session stays with the character you turn it on with. Restart the game after the update: `/reload` does not load new files.

## [0.29.1]

### Fixed
- Disenchanting no longer counts twice: the value of the disenchanted item is taken off again, so only its materials count. This applies to items of the running session; in today's history and the all-time totals to items booked there. Disenchanting older gear only adds the materials, as before.
- `/gph price` with a shift-clicked item link works for names of more than one word. It only printed the help line and saved nothing.

## [0.29.0]

### Added
- HUD opacity: the new setting "HUD opacity" (40% to 100%, default 100%) lets the game show through the HUD. It turns fully opaque while the mouse is over it or one of its menus is open.

## [0.28.0]

### Added
- The HUD tooltip shows your average gold/h in the current zone over the last 30 days (without today), so you can tell whether the zone goes better or worse than usual. It appears once you have spent at least 30 minutes there in that time.

## [0.27.0]

### Added
- Instance limit warning: entering an instance prints a chat line when at most one more entry is left (5 per hour, 30 in 24 hours), for example `Instance limit: 4 of 5 this hour. One more entry is free. The next one frees up in 12m`. Entries of all your characters count. The new setting "Warn before the instance limit" (on by default) turns it off.

## [0.26.0]

### Added
- Leaving a dungeon or raid prints a summary of the run in chat, for example `Deadmines: 3g 20s in 24m, 8g/h (+12% against your average of 5 runs)`. It compares with your earlier runs of the same instance and difficulty. The new setting "Chat summary after a dungeon or raid" (on by default) turns it off.

## [0.25.0]

### Added
- Ending a session prints a summary in chat, for example `Session: 42g in 1h 10m, 36g/h (+12% against your average)`, or says that it was your best session so far. It works for `/gph reset`, the HUD menu and the desktop app. The comparison needs a session of at least 5 minutes and 3 earlier ones.

## [0.24.2] - 2026-12-25

### Added
- Feedback button: "Feedback" in the dashboard title bar, "Feedback..." in the HUD menu and `/gph feedback` show links to copy, for a GitHub issue or a CurseForge comment. The GitHub link fills in the addon version, client language and game build, nothing about your character.


## [0.24.1] - 2026-12-25

### Added
- Spanish (Spain and Latin America), French, Russian and Brazilian Portuguese. The addon follows the client language; Settings > Language switches it by hand. The translations are new: corrections from native speakers are welcome on GitHub.

### Fixed
- Russian clients: looted coins, honor and exploration XP announced in chat are recognised, also when the line contains the game's plural forms.
- French clients: reputation lines with the faction name after "de" or "d'" are recognised.

## [0.24.0] - 2026-12-25

### Added
- The daily gold goal shows the time left at your current rate, for example `62g of 100g (62%) · ~35m`, in the HUD tooltip and in `/gph status`. It uses the rate of the last 10 active minutes and appears while a session runs, after 2 minutes of data. Goals more than a day away get no estimate.

## [0.23.0] - 2026-12-22

### Changed
- The HUD title bar has words instead of six unlabelled icons: a "Start" / "Pause" / "Resume" button, one "⋮" menu button and close. The menu holds Display & Filter, Loot Tracker, Dashboard, End & reset session (still with the confirmation), the headline metric as a radio list, and Settings.
- A right-click anywhere on the HUD, including its bars and buttons, opens that menu. It used to open the dashboard, the Per Hour tab or a graph depending on where you clicked.
- A click on the rate opens its graph instead of silently switching the metric; the metric is chosen in the menu (or with `/gph metric`). A click on an expanded faction row opens the reputation graph.
- The rate is larger, with session total and time on their own line below it, and a full-width "Open dashboard" button sits at the bottom. The compact HUD keeps its single line and leaves the button out.
- Without a session the HUD and `/gph status` say "No session running. Loot is still recorded." while background recording is on; the old text only appears when it is off.
- The HUD tooltip is shorter: it no longer repeats the session's only zone, the cash that the Cash bar shows, or the price source while one is found.
- Overview and Cashflow list income and expenses with the largest amount first. Expenses were listed the smallest first, on the Overview in no order.
- The auction house tab shows the AH cut with coin icons like every other amount.
- The settings page names the last command of the desktop app and its time instead of a request number.

### Fixed
- The HUD tooltip and the HUD menu are opaque: the quest tracker and the HUD no longer show through their text.
- The chosen metric in the HUD menu is a filled radio button; it was a dot without its ring.
- The "Farm Zones" button of the Loot & Spots tab was cut off in German.
- Mobs listed as "NPC #<id>" get their name when the client knows the creature.
- With "Auto-hide HUD title bar" on, the title bar buttons could stay visible after the display popover was closed with the mouse outside the HUD.

## [0.22.1] - 2026-12-19

### Fixed
- Confirming the session reset dialog (`GOLDPERHOUR_RESET`) sometimes left the popup open and required a second confirmation click: `Reset()` returns the archived session ID (for `/gph reset`), which Blizzard's `StaticPopup` treats as a truthy "keep dialog open" signal.
- Looted coins were booked twice (once from the money change, once from its chat line) and counted twice in Gold/h, the session cash and the mob tracker. The client delivers the chat line up to about 1 s after the money change, but the books only matched the two within 0.6 s; the window is now 1.5 s. The same gap booked a coin collected late (after the loot window grace) as other cash income and as loot coin at once.

### Changed
- Debug log (only while it is on): it keeps 8000 entries and about 1.1 MB instead of 1500 entries and 250 KB, messages may be 400 characters long, and it has two new parts that survive the ring: marks (suspicious findings, at most 200) and totals (copper really gained and spent against copper booked as loot coin, per login).
- Debug log: every chat money line is traced with its delay after the last money change and the state of the claim queues; entries leaving a queue unmatched are logged with their age, and a chat line booked as loot coin again right after the same amount was booked from its money change is marked as a suspected double booking. The mob tracker logs how it credited each coin.

## [0.22.0] - 2026-12-16

### Added
- Session cash: the session now records its cash income (vendor and auction house sales, quest gold, mail and trades) next to its expenses. The new optional **Cash** HUD bar (setting "Show Cash bar on HUD", on by default; it appears once the session has income) shows the net cash of the session (looted coins plus income minus expenses) and its rate; its tooltip lists the sources and a click opens the Cashflow tab for today. Cash can also be the headline metric (`/gph metric cash` or a click on the headline) and appears in the HUD tooltip, `/gph status`, the session archive tooltip, the session comparison and the chat report. Gold/h is unchanged: it values loot at pickup, so selling that loot is not added to it.

### Fixed
- Session expenses (repairs, AH purchases and the rest) were only recorded while `trackAlways` was on.
- Guild bank deposits no longer count as session expenses, and withdrawals are not counted as income.
- Collecting mail and trading now count as activity, so a long round at the mailbox no longer triggers the idle auto-pause.
- Lua error "attempt to compare local 'v' (a secret boolean value)" in `Metrics.lua` every few seconds: the AFK state is now checked for a secret value before it is compared. The same check now comes first everywhere else as well (zone names, chat and tooltip texts, unit names and GUIDs, quest rewards, roll quantities, spell IDs, debug log values).
- Gold moved to or from the Warband bank at an ordinary banker was booked as an expense or as income; it is now a transfer. Buying a bank slot is still an expense.
- One money change carrying several group loot shares, whose chat lines arrived after it, was counted twice, and the next money change of the same size could then be lost.
- Quest gold, vendor sales and trade money received within 1.5 seconds after closing a loot window were counted as looted coins (and quest gold twice).
- Quest gold that arrived just before the quest turn-in event was counted twice, once as "other" income.
- Coins picked up in an area loot window could be split over every corpse in it instead of the one that dropped them, when the money arrived before the loot slot cleared.
- With `trackAlways` off, the auction house sales were still written to the day's books without their cashflow, which overstated the AH net profit.
- The cashflow check on the Cashflow tab disappeared while the debug log was on.
- The reputation bar could not be expanded while the new Cash bar was shown.
- The graphs of an archived session without expenses showed the running session's expenses.
- Money columns sorted wrongly on German clients for amounts of 1,000 gold and more ("1.234g").
- Smart grouping in the loot tracker merged different German mobs whose names start with the same adjective (German has its own forms of "young", "old", "mangy" and the like).
- Herb, ore and chest cards could get the name of the next node when the item was credited after the soft target had moved on.
- The loot tracker feed saved item icons in the SavedVariables, and an icon that was not loaded yet stayed a question mark across reloads.
- An open dropdown menu blocked movement keys in combat; it now closes on the first key press in combat.

## [0.21.0] - 2026-12-15

### Added
- Bag space warning: the new setting "Bag space warning" (off, 2, 3, 5 or 10 free slots; off for existing saves, 3 for a new install) prints one chat line such as "Bags almost full: 2 free slots, gray items worth 3g 20s" when your free bag slots fall to that number, and plays the drop alert sound if it is enabled. It warns once per drop below the threshold, at most once a minute, and is armed again when the free slots rise above the threshold plus one or when you close a merchant window. It works while the session is paused and only counts free slots on bag events.
- Character comparison: the button at the bottom of the Overview tab switches the table to a Characters view with one row per known character: wallet gold, the loot of the selected period, and the total time and total gold/h of its always-on tracker. All columns sort and export as CSV; the star marks the best gold/h. The time played is saved only as a total per character, so time and gold/h do not follow the period filter (the first card's "?" tooltip says so). With a single known character the view shows a hint instead.
- `/gph report [day|week|month]` (default week): a chat summary of the daily data with the gold, active time and gold/h of the period, the best day, the number of active days, and the change against the period before (for example "gold +23%, gold/h +12%").

## [0.20.1] - 2026-12-15

### Changed
- Faster login with a long history: old daily mob cards that already hold no more than the stored item limit are no longer sorted and rebuilt on every login.
- The tracker window redraws at most about once a second while kills arrive and it shows many items (over 500 tiles) or the scope "All"; the dashboard does the same while its period is "All". Clicks, scrolling and scope changes still redraw at once, and the normal views keep their quick refresh.
- The loot tracker's mob aggregate cache now drops stale entries when the data or the day changes, so memory no longer grows over long sessions.

### Fixed
- The item valuation and the HUD tooltip no longer raise an error when the client does not provide `C_Item` (the valuation falls back to the legacy `GetItemInfo`).

## [0.20.0] - 2026-12-15

### Added
- Time of day and weekday analysis: the new "Daytime" view on the Loot tab of the dashboard (also `/gph tod`) shows when your gold comes in fastest, from the archived sessions of the selected period. One table row per 3-hour block of the day or per weekday (the Weekday / Time of day button at the bottom switches) with the number of sessions, time, gold, gold/h and the best single-session gold/h; the best row is marked with the same star as in the Sessions view. Gold/h is all gold divided by all hours, not an average of rates. Only sessions of at least 5 minutes count, a session belongs to the block and weekday it started in, times follow the computer's time zone, and the view asks for at least 3 qualifying sessions before it shows rows. The table sorts by every column and exports as CSV like the other tables; the "?" tooltip on the first card explains the rules. The best row (star, best time, best weekday) needs at least 2 sessions, and sessions with long pauses (for example resumed days later, so their start no longer matches the played time) are not counted.

## [0.19.1] - 2026-12-15

### Changed
- Shorter settings and dashboard labels so they no longer run into the value buttons: "Deduct 5% AH cut", "Vendor price as floor", "Tooltip items per category", the Loot tab buttons "Tracker" and "Runs", the tracker footer "Live kills only"; in German also "AH-Gebühr", "Graphen" and "GoldPerHour-Einstellungen". The long explanations stay in the "?" tooltips.
- The HUD tooltip lists fewer items per category when many categories are active (about 34 lines for all categories together), so it no longer grows past the screen height with a high "Tooltip items" setting; up to 3 categories keep the full setting.

### Fixed
- Long hint lines of the HUD tooltip, the drop toast and the sessions table now wrap instead of being cut off.
- The dashboard scale button steps to the next neighbour when the saved scale is not one of its choices (for example 137% from a screen capture), as the goal buttons already do.

## [0.19.0] - 2026-12-15

### Added
- Price override browser: a compact popup that lists every item price override (ignore, vendor price, custom price) sorted by name, with the item in quality colour (or `item:<id>` while it is not cached), the override and the current quote of your price source. Remove a single override with the `x` button or Alt+right-click on its row; Shift-click inserts the item link. 12 rows per page with prev/next buttons and mouse wheel paging. Opened by the new "Manage Overrides (N)" button on the settings page or by `/gph overrides show`; it closes with Escape and with the dashboard.

### Changed
- `/gph overrides` still lists the overrides in chat; the usage and help texts now show `overrides [show|clear]`.

## [0.18.1] - 2026-12-15

### Fixed
- Mob tracker in a group: a coin slot shows the whole corpse coin while the chat line and the money event carry only your share; the card no longer adds the share on top of the slot (it showed 60 instead of 50), in either event order. A share that arrives before its slot is cleared no longer doubles either (solo too).
- Loot coin of several chat lines that arrive with one batched money change, or of several money changes followed by their lines, is booked once (it was booked up to twice).
- A chat line of another player's coin loot ("Name loots 5 Silver.") is no longer booked as your income.
- A loot window of an item you already hold a pending chat line for no longer replaces the bag watch that vouches for that line.
- An item booked only from your own chat line (master loot, personal loot, bonus roll) no longer absorbs a later real loot slot of the same item and size.
- A level-up read before its XP can no longer credit more than the XP of the level that was left.
- The idle auto-pause no longer stops a session during a long flight, ride or fight without key presses.

### Changed
- The live tracker keeps at most 300 mob cards (the most valuable stay, then the most recent; the card just credited is never dropped); an oversized save is trimmed at login. Cards that are dropped no longer count in the live-scope totals.

## [0.18.0] - 2026-12-15

### Added
- Bag summary: free slots of your general bags and the vendor value of the gray items in them. The HUD tooltip shows one row when there is something to sell or fewer than 5 slots are free; the dashboard Overview has a small "Bags" section. The scan is cached and refreshed on bag updates; loot crediting is not affected.
- CSV export of the shown dashboard table now writes raw numbers where the table knows them (money in copper, durations in seconds, plain counts and rates), follows the current sort order and search filter, quotes fields as RFC 4180 requires, and opens in a read-only, pre-selected popup. The CSV is built by the pure function `ns.Csv.Build`.

## [0.17.0] - 2026-12-15

### Added
- Current rate: the HUD tooltip shows the rate of the last 10 active minutes next to the session average (with a marker for above or below average) and a next-hour forecast for gold, XP, honor and reputation; `/gph status` prints both.
- Goals: optional gold/h target and daily gold goal (settings page), with progress in the HUD tooltip and footer and a one-time chat notice when reached (the gold/h target once per session, also across a /reload; the daily goal once per day).
- Sessions view: average and best gold/h, a star on the best session (sessions of at least 5 minutes), average of the same category in the tooltip, and a side-by-side compare of two sessions (Ctrl-click the second one).
- Runs view: "Per instance" table with runs, average duration, average gold, average and best gold/h (per instance and difficulty).
- Expenses of a session are broken down by kind in the session tooltip and the compare window.
- The chat report now includes XP, honor and reputation per hour when they are non-zero.

### Changed
- Drop rates based on fewer than 10 kills are dimmed with a "~" prefix and explain the small sample in the tooltip; the numbers are unchanged.

## [0.16.0] - 2026-12-15

### Added
- Optional debug log (settings page checkbox, `/gph debug on|off|status|clear|flush|report`): records loot, bag, credit, session, price, ledger, wealth and tracker decisions plus handler errors and slow handlers in a ring buffer (1500 entries, about 250 KB) stored as the global `GoldPerHourDebugDB` in the addon's SavedVariables file `GoldPerHour.lua` (the game keeps all SavedVariables of an addon in one file). It is off by default, costs next to nothing when off, and a log left over from an earlier run is cleared at login while it is off. Repeated errors collapse and error/perf lines are rate-limited. The file is written on `/reload` or logout; `/gph debug flush` and a settings button reload the UI to write it at once. No other players' names or chat text are logged.
- `scripts/debug_report.py` (`just debug-report`) reads and filters the log for bug reports.

## [0.15.1] - 2026-12-15

### Fixed
- Damaged or hand-edited SavedVariables (wrong value types, negative or non-numeric numbers, broken sub-tables, a non-table save) no longer raise errors at login or when opening the windows: misfitting values are repaired or dropped when the data is loaded, and valid saves are left untouched.
- Numeric settings are limited to their valid ranges when loaded.

### Added
- Login tests with real saves of versions 0.5.0, 0.8.0, 0.9.0, 0.10.2 and 0.15.0 and with injected junk values.

## [0.15.0] - 2026-12-15

### Added
- Dashboard scale setting (`statsScale`, 80% to 140%) in the settings page; the window keeps its place and stays within the screen.

### Changed
- Less work per chat line: localized loot, reputation, honor and exploration patterns are built once and cached, and lines that cannot match skip the pattern engine.
- README brought in line with the code (categories, bindings, tracker options menu, settings keys, SavedVariables fields); a test now fails when a setting is missing from the README.

### Fixed
- Saved ledger entries without a valid timestamp are dropped on load instead of breaking the cashflow reconciliation and AH profit reports.

## [0.14.0] - 2026-12-15

### Added
- Key bindings (Options > Key Bindings > GoldPerHour): toggle HUD, start/pause session, toggle dashboard, toggle loot tracker.
- Tracker options menu (cog): lock, opacity, item order and zone filter in one place; a "No zone" filter for cards without a zone.
- Price source and language are now dropdown menus.

### Changed
- Group loot: a bag increase only confirms waiting loot slots when its size matches them exactly; loot you received by chat line alone (master loot, personal loot) reserves its share so it can no longer confirm another player's slot.
- The HUD tooltip no longer repeats the session and loot totals shown on the HUD itself; the dashboard button has its own icon.
- The tracker's zone filter no longer looks active when the zone name is unknown.
- Mob name lookups are cached per GUID, so nameplate and target changes cost less.

## [0.13.0] - 2026-12-15

### Added
- Group loot: your own "You receive loot" chat lines now confirm loot in dungeon groups as a third source next to loot-slot clears and roll wins (need/greed, master loot handed to you, personal loot and bonus rolls). All sources are deduplicated per item and quantity, other players' loot is never credited.
- `/gph help all` lists the developer commands; `/gph toast reset` resets the toast position; the settings page has a scrollbar.
- New installs: a one-time welcome line, sessions start automatically on the first loot and the drop alert starts at 25g. Existing saves keep their settings.

### Changed
- Price overrides (ignore/vendor) on item rows and tracker tiles now need Alt+right-click and print the old and new state.
- Drop-alert sound plays once per toast (at most every 2 s without toasts); the alert rule is explained as "quality OR value".
- Auto-pause and auto-resume chat lines print once per session; the trade skill window and the bank count as activity for idle pause.
- Clearer HUD tooltip wording, headline click skips metrics without data, the first-minute `--` explains itself, outlined bar labels for readability.
- Tracker: tooltips on every filter button, footer hints behind a "?" icon, distinct history/clear icons, buttons fit in German; Overview shows an empty state instead of four zero cards; the dashboard size is limited to the screen; shorter settings labels; Chat Report button explains where it posts.

### Fixed
- Review fixes for the new loot path: no double credit when the bag count and the chat line both confirm the same slot, bag growth is consumed after a chat confirmation, and late chat lines keep the loot window's category.

## [0.12.1] - 2026-12-15

### Changed
- Smaller SavedVariables: mob cards of days older than a week keep their top 10 items (totals stay exact and the tooltip says so), the tracker feed keeps 50 events, flat runs in wealth history and an empty Warband bank series are collapsed, global item rows no longer store item links, zero-value items of days older than 30 days are dropped.
- A login read of 0 gold is not charted when the previous wealth point was higher; sessions shorter than 10 seconds without any value are no longer archived.

### Development
- The simulation tests now run under real Lua 5.1 like the game (`lupa.lua51`), with a lint for Lua 5.4-only syntax and new tests for retention caps, history id migration, `/gph resume`, `/gph testalert` and the storage reductions.

## [0.12.0] - 2026-12-15

### Added
- Mob Loot Tracker: search box (mob and item names, umlaut-folded), zone filter (all, current zone, any zone seen), item order (value, quantity, value per piece), window opacity (100/85/70/50%) and a lock button for position and size; kill and summary numbers follow the filters, gold/h in the Live scope.
- New loot categories: Lockpicking (Pick Lock, outside instances) and Opening (clams, lockboxes and bags opened outside instances; previously booked as Treasure).
- Exploration XP is its own XP source instead of "mob" XP.
- Dashboard: change versus the previous equivalent period next to the Loot, Net and AH values (prorated for running periods), Farm Zones sorted by gold/h with a rate bar, an AH "Net Profit" view (per day and per item), and an "Unexplained" cashflow figure comparing booked income and expense with the real wallet change.
- Cashflow "other" entries carry a cause for guild bank, barber, stable master, respec and spirit healer.

### Fixed
- Honest limits: Prospecting and Milling do not exist in this client, so there is no category for them.
- Cashflow reconciliation and AH net profit work for the "All" period, do not flag history before the first wealth snapshot as unexplained and count deposits across days correctly.
- Exploration XP lines that arrive twice or in localized word orders are booked once and move only the buckets they were credited to.
- Respec fees are recognized through the talent wipe confirmation; fee contexts are reset on loading screens; a Pick Lock cast no longer relabels boss chests in dungeons.

## [0.11.1] - 2026-12-15

Second audit pass over the 0.11.0 changes (independent review, then fixes).

### Groups and loot
- Group loot confirmation is now per slot: a slot another player takes no longer blocks the confirmation of later slots of the same item (stacks of 3 and 4 of the same item), confirmation waits for `BAG_UPDATE_DELAYED` up to about 5 seconds, drifting bag counts (potions, selling) no longer block a slot, and discarded slots are reported in debug mode.
- A roll won and its loot slot are deduplicated for the session and ledger only; the mob tracker attribution and the "rolls won" counter of the run are kept from whichever path arrives second.
- Resuming an archived session no longer merges categories left over from the current session.
- Items booked after the 5-second fallback keep their quality; archived item lists carry an `itemsTrimmed` marker.
- Passive gold no longer ends an AFK or idle pause; `PARTY_KILL` and `UNIT_DIED` are ignored while tracking is off.
- Mob Loot Tracker: kill-only cards are no longer the first to be pruned (oldest first, the 50 most valuable are protected) and the seen-kill ring is four times larger.
- Settings with unknown keys are only pruned when the saved schema is older, so a newer desktop app's keys survive.

### Gold, lockouts and reputation
- Wealth history: rapid money changes no longer collapse into a straight line (the collapsed point kept sliding forward); forced points are never overwritten.
- Split gold: several split payouts in a row no longer double count when the chat lines arrive after the money events, also while a vendor, mail, AH or trade window is open.
- Instance lockouts: resets via the game's own menu, a group leader or other addons are detected (`ResetInstances` hook and the reset system message), so re-entering after an external reset counts as a new instance.
- Reputation: a chat gain after an API gain no longer leaves a stale pending amount that swallowed the next genuine gain.
- Alt matching of bare names only trusts connected realms or open transfers; deleted day rows keep the faction standing fields the desktop app reads.
- Base-spell name lookup retries by time, not by cast count.

### Dashboard
- "Today", 7d and 30d periods are correct on daylight-saving change days.
- Sorting: When, ISO day, compact (`1.2k`, `2.50M`) and decimal money columns sort numerically; sort and filter state no longer leaks between tabs; header clicks on the Overview do nothing.
- Filter folds upper-case umlauts; an empty filter result shows only "no matches" and hides Export.
- Forget character names everything it deletes; long button labels are clipped; the footer version hides when the window is too narrow; clipped KPI values get a tooltip; help icons clean up their tooltip.
- Export box follows the caret and has no letter limit; the tracker no longer gets stuck in resize mode and right-click on non-live cards toggles collapse again.

## [0.11.0] - 2026-12-15

Full code audit: reliability fixes (especially for dungeon groups), double-counting fixes, performance work and a more compact dashboard.

### Groups and dungeons
- In a group a cleared loot slot only counts once the item shows up in your bags, so items another player took from the shared window are no longer credited; a roll won while the corpse is still open is no longer booked twice.
- Group members' kills (`PARTY_KILL`) count toward mob kills even when nothing is looted, so drop rates per kill are no longer inflated by empty corpses; respawning chests and nodes count again after 10 minutes and seen kills survive `/reload`.
- Party gold splits are no longer booked twice when the money event arrives before the "Your share" chat line.
- Instance runs: offline time between sessions no longer inflates run duration, re-entering the same instance within the hour is not a new lockout, and lockouts are timed from entry.

### Fixes
- LibDataBroker feed now really initialises (LibStub is a callable table, not a function).
- Settings sent by the desktop app (theme, minimap button, auto-hide, lock) apply immediately; request errors are printed.
- Honor and reputation gains are no longer counted twice when chat, currency and API events all report the same gain; reputation gains under collapsed headers are matched through a name cache.
- A session auto-paused by AFK or idle resumes after `/reload`; movement, combat, quests, vendors, mail and the auction house count as activity.
- Resuming an archived session keeps categories that only exist in the archive.
- Items whose info never loads are booked from their link after 5 seconds instead of vanishing.
- Mob Loot Tracker: a newly credited mob is never evicted by the daily cap, container and treasure cards no longer split after a language switch, Esc no longer closes the tracker, controls no longer overlap at minimum width, right-click removal asks first.
- Dashboard: the search box no longer covers the last column header, sort and filter reset per table, negative values draw correctly in charts, periods are DST-safe.
- Auction house: deposits, purchases and sales are classified more reliably (including legacy post functions), non-commodity listings use the stack price, unmatched mail payouts no longer borrow another mail's sale; bound items are valued at vendor price; a forced price source whose addon is missing warns and falls back to Auto.
- Wealth history compacts per list; `ns.Wealth.ForgetCharacter` and a Settings button remove deleted characters.
- Session names can no longer inject colour or texture escapes.

### Added
- `/gph status`, `/gph help`, `/gph list`, `/gph resume` (no id resumes the newest), `/gph cat list` with validation, `/gph herbid|miningid list|remove`.
- Notable-drop toasts queue, fade, show the item tooltip on hover and link on Shift-click.
- Dashboard: compact one-line stat strip with "?" explanations, "?" help on every setting, CSV export on every table tab with a scrollable export box, confirm before clearing price overrides.
- Mob Loot Tracker: live gold/h, "?" help for kills and drop rates, smart groups with a count badge.
- `justfile` (`check-fast`, `check`), stylua and changelog checks in CI, German `Title-deDE`, `schemaVersion` with pruning of unknown settings.

### Performance and storage
- HUD redraws are skipped while hidden and coalesced; player-only spell events; tracker and dashboard refreshes are coalesced and skipped during resize drag; aggregates are cached.
- Archived sessions and runs store thinned samples and only the most valuable items; wealth history is thinned; the global tracker caps item rows per category.

## [0.10.3] - 2026-12-14

- Fix the LibDataBroker feed: the data object was never created, so Titan Panel, ChocolateBar and other LDB displays showed no GoldPerHour entry.
- Fix the dashboard Chat Report for a running session reporting "0m" and no rate, and keep the gold/silver/copper denominations in chat reports and CSV exports instead of bare numbers.
- Fix dashboard column sorting for money (1g 50s no longer sorts below 99s) and duration cells.
- Fix "Collapse all" and right-click remove in the Mob Loot Tracker for smart-grouped cards, and stop a removed mob card from swallowing loot of a corpse that is still open.
- Stop creature names from renaming gathering-node and chest cards that share the same ID.
- Make the price source tie-break deterministic when several AH addons have scans less than an hour apart.
- Fix chat-based reputation and honor parsing for client strings with positional placeholders.
- `/gph price <item> <amount>` now takes gold as documented (`5`, `1.5`, `5g 20s`, `75s`, `30c`; a bare number used to be copper) and accepts `reset`; `/gph sources` works as an alias of `/gph prices`.
- `/gph capture` warns about misspelled view names, the in-game usage text lists all commands, shift-click item links use the current chat API, and the remaining hardcoded Settings strings are localized.

## [0.10.2] - 2026-12-12

- Show an expandable Total Reputation bar in the HUD (left-click to expand or collapse all factions with session gains, sorted by gain with standing progress and rate; right-click to open the current session's rates graph).
- Match reputation chat and `UPDATE_FACTION` events by faction name and signed delta so simultaneous or back-to-back reputation gains are not dropped, and count XP, Honor, and Reputation gains toward session activity for idle auto-pause.

## [0.10.1] - 2026-12-12

- Stop switching the compact HUD to Global stats when resetting or idle; resetting the session now cleanly returns the HUD to its idle state while Global tracking continues in the background for the dashboard (`Per Hour` tab).

## [0.10.0] - 2026-12-12

- Add multi-source auction house valuation engine (`Auto (Freshest)` default) integrating 11 AH price sources — Auctionator, TradeSkillMaster (v4 & v3), RECrystallize, Aux, AuctionDB, Auctioneer, WoWToolsForever SyncHistory, Oribos Exchange, The Undermine Journal, AuctionLite, and `GetAuctionBuyout` — with freshness-first & outlier-safe (>3x median) conflict resolution, vendor fallback, and per-item manual price overrides & blacklisting (`/gph price`, `/gph ignore`, `/gph overrides`, `/gph sources`).
- Add notable drop alerts (configurable sound + visual toast banner), AFK & optional idle auto-pause, 5/hour & 30/24h instance lockout tracker (`/gph lockouts`) with optional `/resetinstances` party/raid announce, session expenses & Net Profit/h, resumable archived sessions, CSV export modal (`/gph export`), chat summary reports (Chat Report button in the dashboard), and smart mob grouping.
- Add HUD lock (`/gph lock`), hover auto-hide title buttons, compact 1-line HUD, optional Dark Stone HUD theme, optional draggable minimap button, LibDataBroker (`LDB`) feed, and Blizzard Settings panel integration.
- Improve `/gph stats` dashboard UX: scrollable Settings tab, inline table search and clickable column sorting, Eye-popover link to Settings, and active overrides counter with one-click reset.
- Fix dashboard `MAX_SUBS`/`MAX_COLS` limits restoring the archived Sessions sub-tab and Avg/Kill column, fix LootTracker footer overlap, and restrict Feed tab summary updates to Live view.

## [0.9.0] - 2026-12-11

- Add optional RuneLite-style floating Mob Loot Tracker window (`/gph tracker` or HUD button) with collapsible per-mob cards, item icon grid, coin tile, quality borders, recent kill feed, live clear, and source/sort filters.
- Add accurate per-mob kill, coin, and item attribution (including multi-corpse AoE loot splitting and GUID-based kill deduplication).
- Add persistent Loot Tracker mob history sub-tab in `/gph stats` (`Loot & Spots -> Loot Tracker`, `/gph mobs`) with period filtering (`Today`, `7d`, `30d`, `All time`) and per-mob drop table drilldown.
- Add automated Markdown changelog extraction from `CHANGELOG.md` for GitHub Releases and CurseForge.

## [0.8.0] - 2026-12-11

- Add XP, Honor, and Reputation per hour tracking.
- Add Global tracking, session history, and HUD display menu.

## [0.7.0] - 2026-12-10

- Improve tracking accuracy, dashboard UX/performance, and live localization switching.

## [0.6.1] - 2026-12-07

- Add a language setting: automatic, English, or German.

## [0.6.0] - 2026-11-30

- Add dynamic loot & profession categories and automatic instance detection.
