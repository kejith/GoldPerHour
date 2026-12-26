![GoldPerHour](https://raw.githubusercontent.com/kejith/GoldPerHour/main/docs/store/banner.jpg)

**GoldPerHour shows what your farming is worth per hour, split by where it came from**, and keeps track of your gold across all characters. A small meter beside the game, a dashboard when you want the details.

![The meter with its tooltip](https://raw.githubusercontent.com/kejith/GoldPerHour/main/docs/store/1-hud.jpg)

## The meter

- Gold per hour, session total and time, with start, pause and reset
- 13 sources: herbs, ore, skins, fish, disenchanting, engineering, pickpocketing, lockpicking, treasure, containers, dungeons, raids and the open world. A bar appears once something dropped
- XP, honor, reputation and cash per hour as optional bars
- Optional goals for gold per hour and gold per day, with the time left at your current rate
- A summary in chat when you end a session or leave a dungeon: gold, time and gold per hour, compared with your average
- The average of the zone you are in, and the rate without a lucky drop when one item carries the session
- A compact one-line mode, lockable, scalable and with adjustable opacity

## What loot is worth

Prices come from your auction addon (Auctionator, TradeSkillMaster and others), the freshest scan first, with the vendor value as fallback. The 5% auction cut can be deducted, single items can get a price of your own or be ignored, and gear only counts at auction prices above a minimum you choose. It shows how old the auction data is and warns after a day.

## The dashboard

`/gph stats` opens it: today, 7 days, 30 days or all time.

![Loot and cashflow by source](https://raw.githubusercontent.com/kejith/GoldPerHour/main/docs/store/2-overview.jpg)

![Gold per hour as a curve](https://raw.githubusercontent.com/kejith/GoldPerHour/main/docs/store/3-per-hour.jpg)

![Gold of all characters over weeks](https://raw.githubusercontent.com/kejith/GoldPerHour/main/docs/store/4-wealth.jpg)

## Loot and spots

Top items, farm zones with their gold per hour, dungeon runs with the instance lockout counter, notable drops with a sound and a popup, archived sessions and the best time of day to farm. The loot tracker lists kills and drops per mob.

![Top items and the loot tracker](https://raw.githubusercontent.com/kejith/GoldPerHour/main/docs/store/5-loot.jpg)

## Auction house and cashflow

Sales, purchases, deposits and repairs are booked as they happen, so you see the net result and not only the loot. Tables can be exported as CSV.

![The sales log](https://raw.githubusercontent.com/kejith/GoldPerHour/main/docs/store/6-auctions.jpg)

## Good to know

- `/gph` shows the meter, `/gph help` lists the commands
- Loot and gold are also recorded while no session is running (can be turned off)
- Warnings before your bags are full (optional) and before the instance limit
- Sells gray items at merchants if you switch it on
- Keeps a separate running session for every character if you switch it on
- English, German, Spanish, French, Portuguese (Brazil) and Russian
- Found a bug or missing something? Use **Feedback** in the addon, report it on [GitHub](https://github.com/kejith/GoldPerHour/issues) or leave a comment here

*The pictures are rendered from the addon's own interface code, with made-up characters and prices.*
