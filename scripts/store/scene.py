"""Three made-up weeks of three made-up characters, played through the addon's own events.

Nothing here comes from a real account: the names are invented, the prices are round guesses. A fixed seed keeps the
pictures the same from one run to the next.
"""
import calendar
import random

SEED = 7
DAYS = 21
TODAY = calendar.timegm((2026, 12, 20, 0, 0, 0))  # midnight of the scene's last day

# id: name, quality, vendor price, auction price (copper), item class, subclass, icon, color
ITEMS = {
    2447: ("Peacebloom", 1, 10, 1100, 7, 9, "inv_misc_flower_02"),
    765: ("Silverleaf", 1, 12, 900, 7, 9, "inv_misc_herb_10"),
    2449: ("Earthroot", 1, 20, 1500, 7, 9, "inv_misc_herb_07"),
    785: ("Mageroyal", 1, 25, 3200, 7, 9, "inv_jewelry_talisman_03"),
    2450: ("Briarthorn", 1, 25, 2600, 7, 9, "inv_misc_root_01"),
    2770: ("Copper Ore", 1, 5, 1400, 7, 7, "inv_ore_copper_01"),
    2771: ("Tin Ore", 1, 25, 3100, 7, 7, "inv_ore_tin_01"),
    2835: ("Rough Stone", 1, 2, 300, 7, 7, "inv_stone_06"),
    2318: ("Light Leather", 1, 15, 1200, 7, 6, "inv_misc_leatherscrap_03"),
    2319: ("Medium Leather", 1, 50, 3400, 7, 6, "inv_misc_leatherscrap_05"),
    2589: ("Linen Cloth", 1, 13, 800, 7, 5, "inv_fabric_linen_01"),
    2592: ("Wool Cloth", 1, 33, 2100, 7, 5, "inv_fabric_wool_01"),
    10940: ("Strange Dust", 1, 40, 2500, 7, 12, "inv_enchant_duststrange"),
    6291: ("Raw Brilliant Smallfish", 1, 4, 600, 7, 8, "inv_misc_fish_02"),
    7073: ("Broken Fang", 0, 450, 450, 15, 0, "inv_misc_bone_01"),
    9811: ("Glinting Scale Gauntlets", 2, 900, 42000, 4, 3, "inv_gauntlets_10"),
}
BUYERS = ["Oswin", "Thera", "Garrik", "Lunet", "Brom", "Sahra", "Edvik", "Nimue"]
COLORS = {0: "ff9d9d9d", 1: "ffffffff", 2: "ff1eff00", 3: "ff0070dd"}

# zone: (mob id, mob name, what it drops, coins up to)
ZONES = {
    "The Barrens": [
        (3415, "Savannah Huntress", [2318, 2318, 7073], 140),
        (3275, "Kolkar Marauder", [2589, 2592, 2589], 320),
        (3248, "Barrens Giraffe", [2318, 7073], 90),
    ],
    "Stonetalon Mountains": [
        (4006, "Deepmoss Webwood", [2592, 2589], 260),
        (3823, "Twilight Runner", [2319, 2318, 7073], 180),
    ],
    "Ashenvale": [
        (3809, "Ashenvale Bear", [2319, 7073], 200),
        (3916, "Shadethicket Raincaller", [2592, 10940], 380),
    ],
}
NODES = {
    "The Barrens": {"herb": [2447, 765, 2449], "mine": [2770, 2770, 2835]},
    "Stonetalon Mountains": {"herb": [2449, 785, 2450], "mine": [2770, 2771, 2835]},
    "Ashenvale": {"herb": [785, 2450], "mine": [2771, 2771, 2835]},
}

SETUP = """
local T0 = %d
function time(t) if t then return os.time(t) end return T0 + now end
now, money, accountBankMoney = 100, 1184300, 2350000
realmName = "Ravenhold"
C_AddOns = { GetAddOnMetadata = function() return "" end }
RAID_CLASS_COLORS = {
  WARRIOR = { r = 0.78, g = 0.61, b = 0.43, colorStr = "ffc79c6e" },
  MAGE = { r = 0.25, g = 0.78, b = 0.92, colorStr = "ff3fc7eb" },
  ROGUE = { r = 1.0, g = 0.96, b = 0.41, colorStr = "fffff569" },
}
ITEMS = {}
%s
C_Item.GetItemIconByID = function(id) return ITEMS[id] and ("Interface\\\\Icons\\\\" .. ITEMS[id].icon) or 134400 end
local function coin(n, name) return n .. "|TInterface\\\\MoneyFrame\\\\UI-" .. name .. "Icon:0:0:2:0|t" end
local function grouped(n)
  local s = tostring(n)
  while true do
    local t, hits = s:gsub("^(%%d+)(%%d%%d%%d)", "%%1,%%2")
    s = t
    if hits == 0 then return s end
  end
end
function GetMoneyString(c, separate)
  local g, s, k = math.floor(c / 10000), math.floor(c / 100) %% 100, c %% 100
  local out = {}
  if g > 0 then out[#out + 1] = coin(separate and grouped(g) or g, "Gold") end
  if s > 0 then out[#out + 1] = coin(s, "Silver") end
  if k > 0 or #out == 0 then out[#out + 1] = coin(k, "Copper") end
  return table.concat(out, " ")
end
""" % (
    TODAY - (DAYS - 1) * 86400,
    "\n".join(
        f'ITEMS[{i}] = {{ name = "{n}", q = {q}, sell = {sell}, cls = {c}, sub = {s}, bind = {2 if q >= 2 else 0}, ah = {ah}, icon = "{icon}" }}'
        for i, (n, q, sell, ah, c, s, icon) in ITEMS.items()
    ),
)


def link(item):
    name, quality = ITEMS[item][0], ITEMS[item][1]
    return f"|c{COLORS[quality]}|Hitem:{item}::::::::20:::::|h[{name}]|h|r"


class Play:
    def __init__(self, client):
        self.c, self.run, self.r = client, client.run, random.Random(SEED)
        self.clock = 100  # seconds since the scene's first midnight
        self.spawn = 0

    def at(self, day, hour):
        self.clock = max(self.clock + 60, day * 86400 + round(hour * 3600))
        self.run(f"now = {self.clock}")

    def wait(self, seconds):
        # In steps of the addon's own ticker: it books 5 seconds of zone time per call.
        self.run(f"for t = {self.clock + 5}, {self.clock + seconds}, 5 do now = t; tick() end")
        self.clock += seconds

    def fire(self, event, *args):
        self.run(f"fire({', '.join([repr(event), *args])})")

    def command(self, text):
        self.run(f'SlashCmdList.GOLDPERHOUR("{text}")')

    def zone(self, name, kind="none", instance=""):
        info = f'{{ "{instance}", "{kind}", 1, "Normal", 5, 0, false, 36 }}' if instance else '{ "Kalimdor", "none", 0, "", 0, 0, false, 0 }'
        self.run(f'zone = "{name}"; instanceInfo = {info}; fire("ZONE_CHANGED_NEW_AREA")')

    def loot(self, items, guid, coins=0):
        slots = ", ".join(f'{{ link = "{link(i)}", qty = {q}, guid = "{guid}" }}' for i, q in items)
        self.run(f'loot = {{ {slots} }}; fire("LOOT_READY"); fire("LOOT_OPENED")')
        for n in range(1, len(items) + 1):
            self.run(f'fire("LOOT_SLOT_CLEARED", {n})')
        if coins:
            self.run(f'money = money + {coins}; fire("PLAYER_MONEY")')
        self.run('loot = {}; fire("LOOT_CLOSED"); flushTimers()')

    def kill(self, zone):
        r = self.r
        npc, name, drops, coins = r.choice(ZONES[zone])
        self.spawn += 1
        guid = f"Creature-0-1-1-13-{npc}-{self.spawn:010X}"
        self.run(f'guidNameMap["{guid}"] = "{name}"; unitGuids.target = "{guid}"; unitNames.target = "{name}"')
        items = [(r.choice(drops), r.choice([1, 1, 1, 2, 3]))]
        if r.random() < 0.006:
            items.append((9811, 1))
        self.loot(items, guid, r.randrange(20, coins))
        if 2318 in drops and r.random() < 0.5:
            self.fire("UNIT_SPELLCAST_SENT", "'player'", "nil", "nil", "8613")
            self.loot([(2319 if zone != "The Barrens" else 2318, r.choice([1, 1, 2]))], guid)

    def gather(self, zone, kind):
        self.spawn += 1
        guid = f"GameObject-0-1-1-13-{1000 + self.spawn}-{self.spawn:010X}"
        self.fire("UNIT_SPELLCAST_SENT", "'player'", "nil", "nil", "2366" if kind == "herb" else "2575")
        self.loot([(self.r.choice(NODES[zone][kind]), self.r.choice([1, 2, 2, 3]))], guid)

    def farm(self, zone, minutes):
        self.zone(zone)
        r = self.r
        end = self.clock + minutes * 60
        while self.clock < end:
            roll = r.random()
            if roll < 0.62:
                self.kill(zone)
            else:
                self.gather(zone, "herb" if roll < 0.83 else "mine")
            self.wait(r.choice([30, 30, 60, 90]))

    def dungeon(self):
        r = self.r
        self.run("inGroup = true")
        self.zone("Wailing Caverns", "party", "Wailing Caverns")
        for _ in range(14):
            share = r.randrange(900, 2600)
            self.run(f'fire("CHAT_MSG_MONEY", "Your share of the loot is {share // 100} Silver, {share % 100} Copper."); money = money + {share}; fire("PLAYER_MONEY"); flushTimers()')
            self.spawn += 1
            self.loot([(r.choice([2589, 2592, 10940, 7073]), r.choice([1, 2]))], f"Creature-0-1-43-13-5048-{self.spawn:010X}")
            self.wait(150)
        self.run("inGroup = false")
        self.zone("The Barrens")

    def mail(self, sales):
        """Collects auction sales: (item, count, price per item)."""
        rows = []
        for item, count, each in sales:
            total = count * each
            cut = total // 20
            rows.append(
                f'{{ sender = "Auction House", subject = "Auction successful: {ITEMS[item][0]}", money = {total - cut}, invoiceType = "seller", '
                f'itemName = "{ITEMS[item][0]}", playerName = "{self.r.choice(BUYERS)}", bid = {total}, deposit = 0, consignment = {cut}, count = {count}, itemLink = "{link(item)}" }}'
            )
        self.run(f'inbox = {{ {", ".join(rows)} }}; fire("MAIL_SHOW"); fire("MAIL_INBOX_UPDATE")')
        for n, (_, count, each) in enumerate(sales, 1):
            self.run(f'TakeInboxMoney({n}); money = money + {count * each - count * each // 20}; fire("PLAYER_MONEY"); flushTimers()')
            self.wait(30)
        self.run('inbox = {}; fire("MAIL_CLOSED"); flushTimers()')

    def auction(self, spend=0):
        self.run('fire("AUCTION_HOUSE_SHOW")')
        for _ in range(self.r.randrange(2, 5)):
            self.run('fire("AUCTION_HOUSE_AUCTION_CREATED"); money = money - 240; fire("PLAYER_MONEY"); flushTimers()')
        if spend:
            self.run(f'money = money - {spend}; fire("PLAYER_MONEY"); flushTimers()')
        self.run('fire("OWNED_AUCTIONS_UPDATED"); fire("AUCTION_HOUSE_CLOSED")')

    def merchant(self, repair, sold=0):
        self.run(f'repairAllCost = {repair}; fire("MERCHANT_SHOW"); RepairAllItems(false); money = money - {repair}; fire("PLAYER_MONEY"); flushTimers()')
        if sold:
            self.run(f'money = money + {sold}; fire("PLAYER_MONEY"); flushTimers()')
        self.run('fire("MERCHANT_CLOSED")')

    def quest(self, copper):
        self.run(f'fire("QUEST_TURNED_IN", 42, 500, {copper}); money = money + {copper}; fire("PLAYER_MONEY"); flushTimers()')

    def login(self):
        self.c.login()
        self.run('fire("PLAYER_ENTERING_WORLD", true, false); flushTimers()')

    def logout(self):
        self.run('fire("PLAYER_LOGOUT")')

    def day(self, day, evening, minutes, zone, extra=None):
        r = self.r
        self.at(day, evening)
        self.login()
        self.command("reset")
        self.command("start")
        if day % 2 == 0:
            self.mail([(r.choice([785, 2450, 2771, 2319]), r.choice([10, 20]), r.randrange(2400, 3800)), (r.choice([2447, 2770, 2592]), 20, r.randrange(900, 2000))])
        self.farm(zone, minutes)
        if extra:
            extra()
        self.merchant(r.randrange(900, 4200), r.randrange(1500, 9000))
        if day % 3 == 0:
            self.auction(spend=r.randrange(8000, 60000))
        if day % 4 == 1:
            self.quest(r.randrange(1800, 6500))
        self.command("stop")
        self.logout()


def play(client):
    """Three weeks up to an evening that is still running."""
    p = Play(client)
    run = client.run
    wallets = {"Brannic": ("WARRIOR", 1184300), "Mirelle": ("MAGE", 3920000), "Tovik": ("ROGUE", 286000)}

    def play_as(name):
        cls, money = wallets[name]
        run(f'charName, charClass, money = "{name}", "{cls}", {money}')

    def leave(name):
        wallets[name] = (wallets[name][0], client.lua.globals().money)

    # Everyone logs in once on the first morning, so the account is complete from the start.
    for n, name in enumerate(["Mirelle", "Tovik", "Brannic"]):
        p.at(0, 9 + n / 10)
        play_as(name)
        p.login()
        p.logout()
        leave(name)
    for day in range(DAYS - 1):
        if day in (6, 11, 15, 18):  # the bank alt empties the mailbox
            p.at(day, 12)
            play_as("Mirelle")
            p.login()
            p.mail([(p.r.choice([785, 2771, 2319, 10940]), 20, p.r.randrange(2600, 3900)) for _ in range(4)])
            p.logout()
            leave("Mirelle")
        if day == 9:
            p.at(day, 12)
            play_as("Tovik")
            p.login()
            p.command("start")
            p.farm("The Barrens", 20)
            p.command("stop")
            p.logout()
            leave("Tovik")
        if day in (2, 8, 13):
            continue  # not every day is a farming day
        play_as("Brannic")
        zone = ["The Barrens", "Stonetalon Mountains", "Ashenvale"][(day // 2) % 3]
        p.day(day, p.r.choice([13.5, 17, 19, 20.5]), p.r.choice([35, 50, 65, 80]), zone, p.dungeon if day in (6, 12, 17) else None)
        leave("Brannic")
    # Tonight: a session that is still running.
    p.at(DAYS - 1, 18.6)
    play_as("Brannic")
    p.login()
    p.command("reset")
    p.command("start")
    p.mail([(785, 20, 3300), (2771, 20, 3050), (2319, 10, 3500)])
    p.farm("Stonetalon Mountains", 40)
    p.farm("Ashenvale", 35)
    p.merchant(2150, 6400)
    p.farm("Ashenvale", 12)
    run("tick(); flushTimers()")
    return p
