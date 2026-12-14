# Changelog

All notable changes to GoldPerHour will be documented in this file.

## [Unreleased]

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
- Add notable drop alerts (configurable sound + visual toast banner), AFK & optional idle auto-pause, 5/hour & 30/24h instance lockout tracker (`/gph lockouts`) with optional `/resetinstances` party/raid announce, session expenses & Net Profit/h, resumable archived sessions, CSV export modal (`/gph export`), chat summary reports (`/gph report`), and smart mob grouping.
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
