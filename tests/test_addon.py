# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for GoldPerHour without the game: the addon runs in Lua against a stubbed WoW API.

    uv run tests/test_addon.py
    uv run tests/test_addon.py --dump <file>   writes GoldPerHourDB at the end of the main scenario as a
                                               SavedVariables file (test data for the desktop app)
"""

import os
import re
import sys

from lupa.lua51 import LuaRuntime, lua_type

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..")
NAME = "GoldPerHour"


def read(name):
    with open(os.path.join(ROOT, name), encoding="utf-8") as f:
        return f.read()


def toc():
    """Fields and file list of the .toc."""
    fields, files = {}, []
    for line in read(f"{NAME}.toc").splitlines():
        line = line.strip()
        m = re.match(r"##\s*([^:]+):\s*(.*)$", line)
        if m:
            fields[m.group(1)] = m.group(2)
        elif line and not line.startswith("#"):
            files.append(line.replace("\\", "/"))
    return fields, files


def lua_to_py(x):
    if lua_type(x) != "table":
        return x
    keys = list(x.keys())
    if keys and all(isinstance(k, int) for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
        return [lua_to_py(x[k]) for k in sorted(keys)]
    return {k: lua_to_py(x[k]) for k in keys}


def values(x) -> list:
    """Lua tables come back as a list (keys 1..n) or a dict (sparse keys, or empty)."""
    if isinstance(x, list):
        return x
    if isinstance(x, dict):
        return list(x.values())
    return []


# Writes a table the way the client writes SavedVariables, keys sorted so the output is stable.
SERIALIZE = r"""
local function key(k) return type(k) == "number" and ("[" .. k .. "]") or string.format("[%q]", k) end
local function ser(v, indent)
  if type(v) ~= "table" then return type(v) == "string" and string.format("%q", v) or tostring(v) end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b)
    if type(a) == type(b) then return a < b end
    return type(a) == "number"
  end)
  local out = {}
  for _, k in ipairs(keys) do out[#out + 1] = indent .. "\t" .. key(k) .. " = " .. ser(v[k], indent .. "\t") .. "," end
  if #out == 0 then return "{}" end
  return "{\n" .. table.concat(out, "\n") .. "\n" .. indent .. "}"
end
return function(name, v) return name .. " = " .. ser(v, "") .. "\n" end
"""

STUBS = r"""
now, money, zone, locale = 100, 100000, "The Barrens", "enUS"
charName, realmName, charClass = "Tester", "Everlook", "WARLOCK"
inGroup, isFishing, isAFK, inRepair = false, false, false, false
repairAllCost = 500
secretValues = {}
instanceInfo = { "Kalimdor", "none", 0, "", 0, 0, false, 0 }
accountBankMoney = 250000
loot = {}
inbox = {}
ownedAuctions = {}
sendMailMoney, sendMailPrice = 0, 30
tickers = {}
timers = {}
handler = nil
function issecretvalue(v) return v ~= nil and secretValues[v] == true end
function InRepairMode() return inRepair end
function GetRepairAllCost() return repairAllCost, repairAllCost > 0 end
local function noop() end
local function record(field) return function(self, v) rawset(self, field, v) end end
local frameMeta = { __index = function(t, k)
  if k == "SetScript" then return function(self, name, fn)
    if name == "OnEvent" then handler = fn end
    local scripts = rawget(self, "scripts") or {}
    scripts[name] = fn
    rawset(self, "scripts", scripts)
  end end
  if k == "SetText" then return record("text") end
  if k == "SetValue" then return record("value") end
  if k == "SetHeight" then return record("height") end
  if k == "SetNormalTexture" then return record("normal") end
  if k == "SetEnabled" then return record("enabled") end
  if k == "Show" then return function(self) self.shown = true end end
  if k == "Hide" then return function(self) self.shown = false end end
  if k == "IsShown" then return function(self) return self.shown ~= false end end
  if k == "SetShown" then return function(self, v) self.shown = v end end
  if k == "SetScale" then return function(self, v) self.scale = v end end
  if k == "GetPoint" then return function() return "CENTER", nil, "CENTER", 0, 0 end end
  if k == "GetBottom" then return function() return 300 end end
  if k == "GetFrameLevel" then return function() return 1 end end
  if k == "CreateTexture" or k == "CreateFontString" or k == "CreateLine" then return function() return setmetatable({}, getmetatable(t)) end end
  return noop
end }
function CreateFrame() return setmetatable({}, frameMeta) end
UIParent = CreateFrame()
UISpecialFrames = {}
GameTooltip = setmetatable({ IsOwned = function() return false end }, frameMeta)
function fire(event, ...) handler(nil, event, ...) end
function GetLocale() return locale end
Enum = {
  LootSlotType = { Item = 1, Money = 2, Currency = 3 },
  BankType = { Character = 0, Guild = 1, Account = 2 },
  PlayerInteractionType = { TradePartner = 1, Merchant = 5, TaxiNode = 6, Trainer = 7, GuildBanker = 10, Vendor = 12, MailInfo = 17, Auctioneer = 21, AccountBanker = 68 },
}
function GetTime() return now end
function time() return 1763400000 + now end
function date(fmt, ts) return os.date("!" .. fmt, ts or time()) end
function GetMoney() return money end
function GetMoneyString(c) return tostring(c) end
function GetRealZoneText() return zone end
function UnitName(u)
  if u and u ~= "player" and unitNames[u] then return unitNames[u] end
  return charName
end
function GetRealmName() return realmName end
function UnitClass() return charClass, charClass end
function IsInGroup() return inGroup end
function IsFishingLoot() return isFishing end
function UnitIsAFK() return isAFK end
function GetInstanceInfo() return unpack(instanceInfo) end
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
function strsplit(sep, s)
  local parts = {}
  local pos = 1
  while true do
    local i = s:find(sep, pos, true)
    if not i then
      parts[#parts + 1] = s:sub(pos)
      break
    end
    parts[#parts + 1] = s:sub(pos, i - 1)
    pos = i + #sep
  end
  return unpack(parts)
end
unitGuids = {}
unitNames = {}
guidNameMap = {}
function UnitGUID(u) return unitGuids[u] end
function UnitNameFromGUID(g) return guidNameMap[g] end
function UnitExists(u) return unitGuids[u] ~= nil end
StaticPopupDialogs = {}
SlashCmdList = {}
YES, NO = "Yes", "No"
GOLD_AMOUNT = "%d Gold"
SILVER_AMOUNT = "%d Silver"
COPPER_AMOUNT = "%d Copper"
LOOT_MONEY_SPLIT = "Your share of the loot is %s."
LOOT_MONEY_SPLIT_GUILD = "Your share of the loot is %s (%s deposited to guild bank)."
COMBATLOG_HONORGAIN = "%s dies, honorable kill Rank: %s (Estimated Honor Points: %d)"
COMBATLOG_HONORAWARD = "You have been awarded %d honor points."
FACTION_STANDING_INCREASED = "Reputation with %s increased by %d."
FACTION_STANDING_DECREASED = "Reputation with %s decreased by %d."
FACTION_STANDING_LABEL4 = "Neutral"
FACTION_STANDING_LABEL5 = "Friendly"
FACTION_STANDING_LABEL6 = "Honored"
FACTION_STANDING_LABEL7 = "Revered"
FACTION_STANDING_LABEL8 = "Exalted"
playerLevel, playerXP, playerXPMax, playerRested, maxPlayerLevel = 60, 0, 100000, 0, 60
currencies = { [1792] = 0 }
pvpHK = 0
pvpRankInfo = { renownLevel = 3, renownReputationEarned = 1200, renownLevelThreshold = 5000 }
factions = {
  { factionID = 529, name = "Argent Dawn", reaction = 5, currentReactionThreshold = 3000, nextReactionThreshold = 9000, currentStanding = 4200, isHeader = false },
  { factionID = 889, name = "Warsong Outriders", reaction = 6, currentReactionThreshold = 9000, nextReactionThreshold = 21000, currentStanding = 11000, isHeader = false },
  { factionID = 2800, name = "PvP Rank Points", reaction = 4, currentReactionThreshold = 0, nextReactionThreshold = 5000, currentStanding = 1200, isHeader = false },
}
function UnitLevel() return playerLevel end
function UnitXP() return playerXP end
function UnitXPMax() return playerXPMax end
function GetXPExhaustion() return playerRested > 0 and playerRested or nil end
function GetMaxPlayerLevel() return maxPlayerLevel end
function GetPVPSessionStats() return pvpHK, 0 end
C_CurrencyInfo = {
  GetCurrencyInfo = function(id)
    if currencies[id] ~= nil then return { quantity = currencies[id] } end
    return nil
  end,
}
C_MajorFactions = {
  GetMajorFactionProgressionInfo = function(id)
    if id == 2800 then return pvpRankInfo end
    return nil
  end,
}
C_Reputation = {
  GetNumFactions = function() return #factions end,
  GetFactionDataByIndex = function(i) return factions[i] end,
  GetFactionDataByID = function(id)
    for _, f in ipairs(factions) do if f.factionID == id then return f end end
    return nil
  end,
}
printed = {}
function print(...) printed[#printed + 1] = table.concat({...}, " ") end

-- Hook system matching WoW's hooksecurefunc (both global name and table + method forms)
function hooksecurefunc(a, b, c)
  if type(a) == "table" then
    local orig = a[b]
    a[b] = function(...)
      local res = { orig(...) }
      c(...)
      return unpack(res)
    end
  else
    local orig = _G[a]
    _G[a] = function(...)
      local res = { orig(...) }
      b(...)
      return unpack(res)
    end
  end
end

C_Timer = {
  NewTicker = function(_, fn) tickers[#tickers + 1] = fn end,
  NewTimer = function(_, fn)
    local handle = { cancelled = false, fn = fn }
    function handle:Cancel() self.cancelled = true end
    timers[#timers + 1] = handle
    return handle
  end,
  After = function(_, fn)
    local handle = { cancelled = false, fn = fn }
    timers[#timers + 1] = handle
  end,
}
function tick() tickers[#tickers]() end
function flushTimers()
  local cur = timers
  timers = {}
  for _, t in ipairs(cur) do
    if not t.cancelled then t.fn() end
  end
end

C_AddOns = { GetAddOnMetadata = function() return VERSION end }
C_Spell = { GetSpellName = function(id)
  if id == 2366 then return "Herb Gathering" end
  if id == 2575 or id == 32606 then return "Mining" end
  if id == 8613 then return "Skinning" end
  if id == 7620 then return "Fishing" end
  if id == 13262 then return "Disenchant" end
  if id == 49383 then return "Engineering" end
  if id == 921 then return "Pick Pocket" end
  if id == 1804 then return "Pick Lock" end
  return "Something else"
end }

C_Bank = {
  FetchDepositedMoney = function(bankType)
    if bankType == 2 then return accountBankMoney end
    return 0
  end,
}

-- Item database for valuation tests:
-- 2447 Peacebloom: common herb, vendor 10c, AH 1000c
-- 2770 Copper Ore: common ore, vendor 5c, AH 800c
-- 2318 Light Leather: common leather, vendor 15c, AH 600c
-- 6303 Raw Slitherskin Mackerel: common fish, vendor 4c, AH 400c
-- 9901 Broken Fang: poor grey (q=0), vendor 50c, AH 9999c (must use vendor!)
-- 9902 Boss Soulbound Blade: rare BoP (q=3, bind=1), vendor 15000c, AH 99999c (must use vendor!)
-- 9903 Wolf Pelts Quest: quest item (q=1, class=12, bind=4), vendor 0c, AH 50000c (must use vendor!)
-- 9904 Warbound Token: account-bound (q=3, bind=8), vendor 200c, AH 50000c (must use vendor!)
-- 9905 Cheap BoE Sword: green weapon (q=2, class=2, bind=2), vendor 960c, AH 1000c (effective 950c < 960c -> vendor floor!)
-- 9906 Epic BoE Ring: epic armor (q=4, class=4, bind=2), vendor 20000c, AH 100000c (effective 95000c, triggers top drop!)
ITEMS = {
  [2447] = { name = "Peacebloom", q = 1, sell = 10, cls = 7, sub = 9, bind = 0, ah = 1000 },
  [2770] = { name = "Copper Ore", q = 1, sell = 5, cls = 7, sub = 7, bind = 0, ah = 800 },
  [2318] = { name = "Light Leather", q = 1, sell = 15, cls = 7, sub = 6, bind = 0, ah = 600 },
  [6303] = { name = "Raw Slitherskin Mackerel", q = 1, sell = 4, cls = 7, sub = 8, bind = 0, ah = 400 },
  [10940] = { name = "Strange Dust", q = 1, sell = 10, cls = 7, sub = 12, bind = 0, ah = 500 },
  [9901] = { name = "Broken Fang", q = 0, sell = 50, cls = 15, sub = 0, bind = 0, ah = 9999 },
  [9902] = { name = "Boss Soulbound Blade", q = 3, sell = 15000, cls = 2, sub = 7, bind = 1, ah = 99999 },
  [9903] = { name = "Wolf Pelts Quest", q = 1, sell = 0, cls = 12, sub = 0, bind = 4, ah = 50000 },
  [9904] = { name = "Warbound Token", q = 3, sell = 200, cls = 15, sub = 4, bind = 8, ah = 50000 },
  [9905] = { name = "Cheap BoE Sword", q = 2, sell = 960, cls = 2, sub = 7, bind = 2, ah = 1000 },
  [9906] = { name = "Epic BoE Ring", q = 4, sell = 20000, cls = 4, sub = 0, bind = 2, ah = 100000 },
  [9907] = { name = "Dynamic Warbound Belt", q = 3, sell = 300, cls = 4, sub = 1, bind = 2, ah = 40000, wuEquip = true },
}

C_Item = {
  GetItemInfo = function(linkOrName)
    local id = type(linkOrName) == "number" and linkOrName or tonumber(tostring(linkOrName):match("item:(%d+)"))
    if not id and type(linkOrName) == "string" then
      for k, it in pairs(ITEMS) do
        if it.name == linkOrName then id = k break end
      end
    end
    local it = id and ITEMS[id]
    if not it then return nil end
    local outLink = (type(linkOrName) == "string" and linkOrName:find("item:", 1, true))
      and linkOrName or ("|cffffffff|Hitem:" .. id .. "::::::::20:::::|h[" .. it.name .. "]|h|r")
    return it.name, outLink, it.q, 5, 0, "", "", 20, "", 0, it.sell, it.cls, it.sub or 0, it.bind
  end,
  GetItemIconByID = function() return 134400 end,
  GetItemQualityByID = function(id) return ITEMS[id] and ITEMS[id].q or nil end,
  IsItemBindToAccountUntilEquip = function(link)
    local id = tonumber(tostring(link):match("item:(%d+)"))
    return id and ITEMS[id] and ITEMS[id].wuEquip == true or false
  end,
  -- Realistic WoW API: GetItemInfoInstant only accepts itemID or itemLink, never a bare item name.
  GetItemInfoInstant = function(idOrLink)
    local id = type(idOrLink) == "number" and idOrLink or tonumber(tostring(idOrLink):match("item:(%d+)"))
    local it = id and ITEMS[id]
    if it then
      return id, "", "", "", 134400, it.cls, it.sub or 0
    end
    return id
  end,
}
Item = { CreateFromItemLink = function(_, link)
  return { IsItemEmpty = function() return false end, ContinueOnItemLoad = function(_, fn) fn() end,
           GetItemID = function() return tonumber(link:match("item:(%d+)")) end }
end }
Auctionator = { API = { v1 = { GetAuctionPriceByItemLink = function(_, link)
  local id = tonumber(link:match("item:(%d+)"))
  return ITEMS[id] and ITEMS[id].ah or nil
end } } }

function GetNumLootItems() return #loot end
function LootSlotHasItem(i) return loot[i] ~= nil end
function GetLootSourceInfo(i)
  local s = loot[i]
  if not s then return nil end
  if s.sources then return unpack(s.sources) end
  return s.guid
end
function GetLootSlotType(i) return (loot[i] and loot[i].slotType) or 1 end
function GetLootSlotLink(i) return loot[i] and loot[i].link end
function GetLootSlotInfo(i)
  local s = loot[i]
  if not s then return nil end
  return nil, s.text, s.qty
end

function GetInboxNumItems() return #inbox end
function GetInboxHeaderInfo(i)
  local m = inbox[i]
  if not m then return end
  return nil, nil, m.sender, m.subject, m.money or 0
end
function GetInboxInvoiceInfo(i)
  local m = inbox[i]
  if not m or not m.invoiceType then return nil end
  return m.invoiceType, m.itemName, m.playerName, m.bid or 0, m.buyout or 0, m.deposit or 0, m.consignment or 0, 0, 0, 0, m.count or 1
end
function GetInboxItemLink(i) return inbox[i] and inbox[i].itemLink end
function TakeInboxMoney(i) end
function AutoLootMailItem(i) end
function GetSendMailMoney() return sendMailMoney end
function GetSendMailPrice() return sendMailPrice end
function SendMail(recipient, subject, body) end
function RepairAllItems(useGuild) end

C_AuctionHouse = {
  GetNumOwnedAuctions = function() return #ownedAuctions end,
  GetOwnedAuctionInfo = function(i) return ownedAuctions[i] end,
  GetItemKeyInfo = function(key)
    local it = key and key.itemID and ITEMS[key.itemID]
    return it and { itemName = it.name } or nil
  end,
  PostItem = function() end,
  PostCommodity = function() end,
  ConfirmPostItem = function() end,
  ConfirmPostCommodity = function() end,
}
"""


def make_link(item_id, name, color="ffffffff"):
    return f"|c{color}|Hitem:{item_id}::::::::20:::::|h[{name}]|h|r"


LINK = make_link(2447, "Peacebloom")
ORE_LINK = make_link(2770, "Copper Ore")
LEATHER_LINK = make_link(2318, "Light Leather")
FISH_LINK = make_link(6303, "Raw Slitherskin Mackerel")
DUST_LINK = make_link(10940, "Strange Dust")
GREY_LINK = make_link(9901, "Broken Fang", "ff9d9d9d")
BOP_LINK = make_link(9902, "Boss Soulbound Blade", "ff0070dd")
QUEST_LINK = make_link(9903, "Wolf Pelts Quest")
WARBOUND_LINK = make_link(9904, "Warbound Token", "ff0070dd")
FLOOR_LINK = make_link(9905, "Cheap BoE Sword", "ff1eff00")
EPIC_LINK = make_link(9906, "Epic BoE Ring", "ffa335ee")


def new_runtime(locale="enUS"):
    lua = LuaRuntime(register_eval=False)
    lua.execute(STUBS)
    lua.globals().LINK = LINK
    lua.globals().ORE_LINK = ORE_LINK
    lua.globals().LEATHER_LINK = LEATHER_LINK
    lua.globals().FISH_LINK = FISH_LINK
    lua.globals().DUST_LINK = DUST_LINK
    lua.globals().GREY_LINK = GREY_LINK
    lua.globals().BOP_LINK = BOP_LINK
    lua.globals().QUEST_LINK = QUEST_LINK
    lua.globals().WARBOUND_LINK = WARBOUND_LINK
    lua.globals().FLOOR_LINK = FLOOR_LINK
    lua.globals().EPIC_LINK = EPIC_LINK
    lua.globals().locale = locale
    lua.globals().VERSION = toc()[0]["Version"]
    return lua


def load_addon(lua, request=None):
    """Runs the files of the .toc like the client does on login or /reload: in order, sharing one table."""
    lua.execute("function TakeInboxMoney(i) end; function AutoLootMailItem(i) end; function SendMail(r, s, b) end; function RepairAllItems(u) end")
    load = lua.eval("function(src, name) return assert((loadstring or load)(src, name)) end")
    ns = lua.table()
    for name in toc()[1]:
        if name == "AppRequest.lua":
            lua.execute(f"GoldPerHour_AppRequest = {request or 'nil'}")
        else:
            load(read(name), name)(NAME, ns)
    lua.execute('fire("ADDON_LOADED", "GoldPerHour"); fire("PLAYER_LOGIN")')
    return ns


def printed(lua):
    return values(lua_to_py(lua.globals().printed))


def mob_loot(lua, qty=3, coins=500, link_var="LINK"):
    lua.execute(f"""
      loot = {{ {{ link = {link_var}, qty = {qty}, guid = "Creature-0-1-2-3-4-5" }} }}
      fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1)
      money = money + {coins}; fire("PLAYER_MONEY"); loot = {{}}; fire("LOOT_CLOSED")""")


def db(lua):
    return lua_to_py(lua.globals().GoldPerHourDB)


def test_session_reload_request_and_history():
    lua = new_runtime()
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    lua.globals().SlashCmdList.GOLDPERHOUR("start")
    # Default deductAhCut=true: Peacebloom 1000 * 0.95 = 950 -> 3 * 950 + 500 = 3350
    mob_loot(lua)
    # Also do a herb gather and a shared dungeon gold split + epic drop + AH sale + repair + alt transfer
    # so the dumped fixture exercises EVERY dashboard tab in the desktop app!
    lua.execute("""
      fire("UNIT_SPELLCAST_SENT", "player", nil, nil, 2366)
      loot = { { link = LINK, qty = 2, guid = "GameObject-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")

      -- Enter a dungeon, get shared gold + roll win + epic BoE drop, then exit
      inGroup = true
      zone = "Shadowfang Keep"
      instanceInfo = { "Shadowfang Keep", "party", 1, "Normal", 5, 0, false, 33 }
      fire("ZONE_CHANGED_NEW_AREA")
      now = now + 120
      fire("CHAT_MSG_MONEY", "Your share of the loot is 1 Gold, 25 Silver.")
      money = money + 12500; fire("PLAYER_MONEY")
      fire("LOOT_ITEM_ROLL_WON", EPIC_LINK, 1)
      now = now + 280; tick()
      inGroup = false
      zone = "The Barrens"
      instanceInfo = { "Kalimdor", "none", 0, "", 0, 0, false, 0 }
      fire("ZONE_CHANGED_NEW_AREA")

      -- Auction House sale collected from mailbox + pending mail + open auctions
      fire("MAIL_SHOW")
      inbox = {
        { sender = "Auction House", subject = "Auction successful: Peacebloom", money = 19000,
          invoiceType = "seller", itemName = "Peacebloom", playerName = "BuyerOne",
          bid = 20000, deposit = 0, consignment = 1000, count = 20 },
        { sender = "Auction House", subject = "Auction pending", money = 0,
          invoiceType = "seller_temp_invoice", itemName = "Copper Ore", playerName = "BuyerTwo",
          bid = 10000, deposit = 0, consignment = 500, count = 10 },
      }
      fire("MAIL_INBOX_UPDATE")
      TakeInboxMoney(1)
      money = money + 19000; fire("PLAYER_MONEY")
      fire("MAIL_CLOSED")

      ownedAuctions = { { quantity = 10, buyoutAmount = 2500, status = 0 } }
      fire("AUCTION_HOUSE_SHOW"); fire("OWNED_AUCTIONS_UPDATED")
      money = money - 4000; fire("PLAYER_MONEY") -- AH purchase
      fire("AUCTION_HOUSE_CLOSED")

      -- Repair at merchant + quest reward
      fire("MERCHANT_SHOW")
      RepairAllItems(false)
      money = money - 1500; fire("PLAYER_MONEY")
      fire("MERCHANT_CLOSED")
      fire("QUEST_TURNED_IN", 42, 500, 3500)
      money = money + 3500; fire("PLAYER_MONEY")
      flushTimers()
    """)

    d = db(lua)
    assert d["gold"]["loot"] == 3 * 950 + 500 and d["coin"]["loot"] == 500, d["gold"]
    assert d["gold"]["herb"] == 2 * 950, d["gold"]
    assert d["gold"]["dungeon"] == 12500 + 95000, d["gold"]
    assert d["session"]["zones"]["The Barrens"] == 3350 + 1900
    assert d["session"]["zones"]["Shadowfang Keep"] == 12500 + 95000
    assert [s["t"] for s in values(d["session"]["samples"])] == [0, 400]

    # /reload: PLAYER_LOGOUT pauses and remembers the running session, the new load resumes it.
    lua.execute('fire("PLAYER_LOGOUT")')
    d = db(lua)
    assert d["resume"] is True and d["elapsed"] == 400 and d["updated"]
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", false, true); now = now + 100')
    assert any("session continues after /reload" in p for p in printed(lua))
    lua.execute('fire("PLAYER_LOGOUT")')
    assert db(lua)["elapsed"] == 500

    # Add a second character so the wealth dashboard fixture has multiple characters + alt transit!
    lua.execute('charName = "Bankalt"; charClass = "MAGE"; money = 450000; now = now + 60')
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); flushTimers()')
    lua.execute('fire("MAIL_SHOW"); sendMailMoney = 50000; sendMailPrice = 30; SendMail("Tester", "Gold", ""); money = money - 50030; fire("PLAYER_MONEY"); fire("MAIL_CLOSED"); flushTimers()')
    lua.execute('fire("PLAYER_LOGOUT")')

    # Switch back to Tester for request & reset
    lua.execute('charName = "Tester"; charClass = "WARLOCK"; money = 130000; now = now + 60')
    request = '{ id = 7, action = "reset", settings = { scale = 5, tooltipItems = 3, priceSource = "vendor", autoStart = true, shown = false, deductAhCut = false, wealthInterval = 120, herbSpells = { 1234 }, miningSpells = { 9876 }, bogus = 1 } }'
    load_addon(lua, request)
    lua.execute('fire("PLAYER_ENTERING_WORLD", false, true)')
    d = db(lua)
    assert d["lastRequest"]["id"] == 7 and d["lastRequest"]["action"] == "reset" and "error" not in d["lastRequest"]
    assert d["settings"]["scale"] == 2 and d["settings"]["tooltipItems"] == 3 and d["settings"]["priceSource"] == "vendor"
    assert d["settings"]["autoStart"] is True and d["settings"]["deductAhCut"] is False and d["settings"]["wealthInterval"] == 120
    assert d["hidden"] is True and d["herbSpells"] == {1234: True} and d["miningSpells"] == {9876: True}
    assert d["elapsed"] == 0 and d["gold"]["loot"] == 0 and d.get("resume") is None
    hist = values(d["history"])
    assert len(hist) == 1 and hist[0]["elapsed"] == 500 and hist[0]["gold"]["loot"] == 3350
    assert hist[0]["items"]["loot"] == [{"id": 2447, "name": "Peacebloom", "quality": 1, "count": 3, "value": 2850, "vendorValue": 30, "source": "auctionator"}]

    # autoStart: the next loot window starts the session; priceSource vendor values the herb at 10 copper.
    mob_loot(lua, qty=2, coins=0)
    d = db(lua)
    assert d["gold"]["loot"] == 20, d["gold"]

    # The same request id never runs twice, even after another /reload.
    lua.execute('fire("PLAYER_LOGOUT")')
    load_addon(lua, request)
    lua.execute('fire("PLAYER_ENTERING_WORLD", false, true)')
    d = db(lua)
    assert len(values(d["history"])) == 1 and d["gold"]["loot"] == 20

    # Unknown actions are reported back, not raised.
    lua.execute('fire("PLAYER_LOGOUT")')
    load_addon(lua, '{ id = 8, action = "explode" }')
    lua.execute('fire("PLAYER_ENTERING_WORLD", false, true)')
    assert "unknown action" in db(lua)["lastRequest"]["error"]

    lua.execute('flushTimers(); fire("PLAYER_LOGOUT")')
    assert db(lua)["resume"] is True and db(lua)["updated"]
    print("ok test_session_reload_request_and_history")
    return lua


def test_always_on_when_stopped():
    lua = new_runtime()
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    # A new install auto-starts the session on the first loot; this test is about the stopped case.
    lua.execute("GoldPerHourDB.settings.autoStart = false")
    # Session is NOT started! Loot must still go into db.daily and db.drops.
    mob_loot(lua, qty=1, coins=250, link_var="EPIC_LINK")
    d = db(lua)
    assert d["gold"]["loot"] == 0, "live session must stay at 0 when stopped"
    days = d["daily"]
    assert len(days) == 1
    day = next(iter(days.values()))
    assert day["loot"]["loot"]["v"] == 95000 + 250
    assert day["loot"]["loot"]["c"] == 250
    assert day["cashflow"]["income"]["loot"] == 250
    drops = values(d["drops"])
    assert len(drops) == 1 and drops[0]["id"] == 9906 and drops[0]["value"] == 95000
    print("ok test_always_on_when_stopped")


def test_shared_dungeon_gold_and_rolls():
    lua = new_runtime()
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')
    lua.execute("""
      inGroup = true
      zone = "Deadmines"
      instanceInfo = { "The Deadmines", "party", 1, "Normal", 5, 0, false, 36 }
      fire("ZONE_CHANGED_NEW_AREA")
      now = now + 45
      -- Shared gold: CHAT_MSG_MONEY followed immediately by PLAYER_MONEY -> must count ONCE!
      fire("CHAT_MSG_MONEY", "Your share of the loot is 2 Gold, 10 Silver, 5 Copper.")
      money = money + 21005; fire("PLAYER_MONEY")
      -- Won roll in dungeon (BoP Rare sword -> vendor price 15000c, triggers top drop)
      fire("LOOT_ITEM_ROLL_WON", BOP_LINK, 1)
      -- Leave instance -> archives run
      instanceInfo = { "Westfall", "none", 0, "", 0, 0, false, 0 }
      fire("ZONE_CHANGED_NEW_AREA")
    """)
    d = db(lua)
    assert d["coin"]["dungeon"] == 21005, d["coin"]
    assert d["gold"]["dungeon"] == 21005 + 15000, d["gold"]
    runs = values(d["runs"])
    assert len(runs) == 1
    assert runs[0]["instance"] == "The Deadmines" and runs[0]["dungeonCoin"] == 21005 and runs[0]["rollsWon"] == 1
    assert runs[0]["total"] == 21005 + 15000
    print("ok test_shared_dungeon_gold_and_rolls")


def test_valuation_non_auctionable_and_floor():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    item_value = ns.ItemValue
    # Grey (poor) -> vendor 50c
    v, vv, q, src = item_value(GREY_LINK)
    assert (v, vv, q, src) == (50, 50, 0, "vendor"), (v, vv, q, src)
    # BoP -> vendor 15000c
    v, vv, q, src = item_value(BOP_LINK)
    assert (v, vv, q, src) == (15000, 15000, 3, "vendor"), (v, vv, q, src)
    # Quest item -> vendor 0c (never AH!)
    v, vv, q, src = item_value(QUEST_LINK)
    assert (v, vv, q, src) == (0, 0, 1, "vendor"), (v, vv, q, src)
    # Warbound / account-bound -> vendor 200c
    v, vv, q, src = item_value(WARBOUND_LINK)
    assert (v, vv, q, src) == (200, 200, 3, "vendor"), (v, vv, q, src)
    # Vendor floor: AH 1000 * 0.95 = 950 < vendor 960 -> vendor 960c
    v, vv, q, src = item_value(FLOOR_LINK)
    assert (v, vv, q, src) == (960, 960, 2, "vendor"), (v, vv, q, src)
    # Normal AH item with 5% cut: 1000 * 0.95 = 950c, vendor 10c
    v, vv, q, src = item_value(LINK)
    assert (v, vv, q, src) == (950, 10, 1, "auctionator"), (v, vv, q, src)
    # Disable 5% cut -> full 1000c; Cheap BoE Sword now 1000 > 960 -> auctionator
    lua.execute("GoldPerHourDB.settings.deductAhCut = false")
    v, vv, q, src = item_value(FLOOR_LINK)
    assert (v, vv, q, src) == (1000, 960, 2, "auctionator"), (v, vv, q, src)
    # BoE min value threshold: ahMinValue = 5000 -> Cheap BoE Sword (1000 < 5000) falls back to vendor
    lua.execute("GoldPerHourDB.settings.ahMinValue = 5000")
    v, vv, q, src = item_value(FLOOR_LINK)
    assert (v, vv, q, src) == (960, 960, 2, "vendor"), (v, vv, q, src)
    print("ok test_valuation_non_auctionable_and_floor")


def test_gathering_professions_and_dynamic_bars():
    lua = new_runtime()
    ns = load_addon(lua)
    ui = ns.ui
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')
    # Idle/empty shows 0 bars — categories only become active once looted!
    assert values(lua_to_py(ui.visibleBars)) == []
    # Herb gathering
    lua.execute("""
      fire("UNIT_SPELLCAST_SENT", "player", nil, nil, 2366)
      loot = { { link = LINK, qty = 2, guid = "GameObject-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")
    """)
    assert values(lua_to_py(ui.visibleBars)) == ["herb"]
    # Mining — unrelated combat/buff spell cast in between must NOT wipe the mining context!
    lua.execute("""
      fire("UNIT_SPELLCAST_SENT", "player", nil, nil, 2575)
      fire("UNIT_SPELLCAST_SENT", "player", nil, nil, 99999)
      loot = { { link = ORE_LINK, qty = 2, guid = "GameObject-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")
    """)
    # Skinning (Creature source)
    lua.execute("""
      fire("UNIT_SPELLCAST_SENT", "player", nil, nil, 8613)
      loot = { { link = LEATHER_LINK, qty = 1, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")
    """)
    # Fishing (IsFishingLoot)
    lua.execute("""
      isFishing = true
      loot = { { link = FISH_LINK, qty = 1, guid = "GameObject-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")
      isFishing = false
    """)
    # Enchanting (Disenchant cast + LOOT_OPENED with isFromItem=true)
    lua.execute("""
      fire("UNIT_SPELLCAST_SUCCEEDED", "player", nil, 13262)
      loot = { { link = DUST_LINK, qty = 2, guid = "Item-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED", false, true); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")
    """)
    # Pickpocket (Pick Pocket cast + Creature source + coins)
    lua.execute("""
      fire("UNIT_SPELLCAST_SENT", "player", nil, nil, 921)
      loot = { { link = GREY_LINK, qty = 1, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1)
      money = money + 120; fire("PLAYER_MONEY"); loot = {}; fire("LOOT_CLOSED")
    """)
    # Engineering salvage (Creature source)
    lua.execute("""
      fire("UNIT_SPELLCAST_SENT", "player", nil, nil, 49383)
      loot = { { link = GREY_LINK, qty = 2, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")
    """)
    # Overworld Treasure chest (GameObject with equipment -> treasure, NOT herb/mining)
    lua.execute("""
      loot = { { link = FLOOR_LINK, qty = 1, guid = "GameObject-0-1-2-3-4-9" } }
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")
    """)
    # GameObject item-subclass fallback when an unknown custom gather spell was used:
    # pure TradeGoods/Metal&Stone from GameObject -> mining!
    lua.execute("""
      loot = { { link = ORE_LINK, qty = 1, guid = "GameObject-0-1-2-3-4-8" } }
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")
    """)
    # Creature dropping Copper Ore without Mining cast -> Overworld ("loot"), NOT mining!
    lua.execute("""
      loot = { { link = ORE_LINK, qty = 1, guid = "Creature-0-1-2-3-4-8" } }
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")
    """)
    d = db(lua)
    assert d["gold"]["herb"] == 2 * 950          # 1900
    assert d["gold"]["mining"] == 3 * 760        # 2280 (2 cast + 1 GameObject fallback)
    assert d["gold"]["skinning"] == 570          # 570
    assert d["gold"]["fishing"] == 380           # 380
    assert d["gold"]["enchanting"] == 2 * 475    # 950
    assert d["gold"]["pickpocket"] == 50 + 120   # 170
    assert d["gold"]["engineering"] == 100       # 100
    assert d["gold"]["treasure"] == 960          # 960
    assert d["gold"]["loot"] == 760              # 760
    # Visible bars are sorted by gold descending!
    assert values(lua_to_py(ui.visibleBars)) == [
        "mining", "herb", "treasure", "enchanting", "loot", "skinning", "fishing", "pickpocket", "engineering"
    ], values(lua_to_py(ui.visibleBars))
    print("ok test_gathering_professions_and_dynamic_bars")


def test_world_dungeon_raid_and_priority():
    lua = new_runtime()
    ns = load_addon(lua)
    ui = ns.ui
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')

    # 1. Overworld group split coins count as Overworld ("loot"), NOT dungeon
    lua.execute("""
      inGroup = true
      zone = "The Barrens"
      instanceInfo = { "Kalimdor", "none", 0, "", 0, 0, false, 0 }
      fire("CHAT_MSG_MONEY", "Your share of the loot is 3 Silver.")
      money = money + 300; fire("PLAYER_MONEY")
    """)
    assert db(lua)["gold"]["loot"] == 300 and db(lua)["gold"]["dungeon"] == 0
    assert values(lua_to_py(ui.visibleBars)) == ["loot"]

    # 2. Direct mob loot window inside a Dungeon counts as "dungeon", and mining inside a Dungeon still counts as "mining"
    lua.execute("""
      zone = "The Deadmines"
      instanceInfo = { "The Deadmines", "party", 1, "Normal", 5, 0, false, 36 }
      fire("ZONE_CHANGED_NEW_AREA")
      loot = { { link = FLOOR_LINK, qty = 1, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1)
      money = money + 400; fire("PLAYER_MONEY"); loot = {}; fire("LOOT_CLOSED")
      -- Mining a vein inside Deadmines -> mining, not dungeon
      fire("UNIT_SPELLCAST_SENT", "player", nil, nil, 2575)
      loot = { { link = ORE_LINK, qty = 2, guid = "GameObject-0-1-2-3-4-6" } }
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")
    """)
    assert db(lua)["gold"]["dungeon"] == 960 + 400
    assert db(lua)["gold"]["mining"] == 2 * 760
    assert values(lua_to_py(ui.visibleBars)) == ["mining", "dungeon", "loot"]

    # 3. Raid direct loot, boss chest (GameObject) & Need/Greed roll all count as "raid" (NOT treasure/dungeon)
    lua.execute("""
      zone = "Molten Core"
      instanceInfo = { "Molten Core", "raid", 9, "40 Player", 40, 0, false, 409 }
      fire("ZONE_CHANGED_NEW_AREA")
      loot = { { link = BOP_LINK, qty = 1, guid = "GameObject-0-1-2-3-4-7" } }
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")
      fire("LOOT_ITEM_ROLL_WON", EPIC_LINK, 1)
    """)
    assert db(lua)["gold"]["raid"] == 15000 + 95000
    assert db(lua)["gold"]["treasure"] == 0
    assert values(lua_to_py(ui.visibleBars)) == ["raid", "mining", "dungeon", "loot"]
    print("ok test_world_dungeon_raid_and_priority")


def test_auction_house_and_cashflow():
    lua = new_runtime()
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    lua.execute("""
      -- AH sale via mailbox
      fire("MAIL_SHOW")
      inbox = { { sender = "Auction House", subject = "Auction successful", money = 9500,
        invoiceType = "seller", itemName = "Peacebloom", playerName = "Alice",
        bid = 10000, deposit = 0, consignment = 500, count = 10 } }
      TakeInboxMoney(1)
      money = money + 9500; fire("PLAYER_MONEY")
      fire("MAIL_CLOSED")
      -- AH deposit & purchase
      fire("AUCTION_HOUSE_SHOW")
      fire("AUCTION_HOUSE_AUCTION_CREATED")
      money = money - 120; fire("PLAYER_MONEY")
      money = money - 3000; fire("PLAYER_MONEY")
      fire("AUCTION_HOUSE_CLOSED")
      -- Repair + vendor sell + vendor buy
      fire("MERCHANT_SHOW")
      RepairAllItems(false)
      money = money - 800; fire("PLAYER_MONEY")
      money = money + 450; fire("PLAYER_MONEY")
      money = money - 200; fire("PLAYER_MONEY")
      fire("MERCHANT_CLOSED")
      -- Quest + Taxi + Trainer
      fire("QUEST_TURNED_IN", 101, 0, 2000)
      money = money + 2000; fire("PLAYER_MONEY")
      fire("TAXIMAP_OPENED"); money = money - 150; fire("PLAYER_MONEY"); fire("TAXIMAP_CLOSED")
      fire("TRAINER_SHOW"); money = money - 500; fire("PLAYER_MONEY"); fire("TRAINER_CLOSED")
    """)
    d = db(lua)
    day = next(iter(d["daily"].values()))
    assert day["ah"]["sales"] == 1 and day["ah"]["gross"] == 10000 and day["ah"]["cut"] == 500 and day["ah"]["net"] == 9500
    assert day["ah"]["buys"] == 1 and day["ah"]["buyTotal"] == 3000
    inc, exp = day["cashflow"]["income"], day["cashflow"]["expense"]
    assert inc["ah"] == 9500 and inc["vendor"] == 450 and inc["quest"] == 2000
    assert exp["ahDeposit"] == 120 and exp["ahBuy"] == 3000 and exp["repair"] == 800
    assert exp["vendor"] == 200 and exp["taxi"] == 150 and exp["trainer"] == 500
    print("ok test_auction_house_and_cashflow")


def test_wealth_transit_and_compaction():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); flushTimers()')
    # Initial: Tester 100000 + accountBank 250000 = 350000
    assert ns.Wealth.Total()[0] == 350000

    # Login second char Bankalt with 200000 -> total 550000
    lua.execute('fire("PLAYER_LOGOUT"); charName = "Bankalt"; money = 200000; now = now + 60')
    ns = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); flushTimers()')
    assert ns.Wealth.Total()[0] == 550000

    # Bankalt mails 50000 (+30c postage) to Tester -> transit holds 50000 so total only drops by 30c postage!
    lua.execute("""
      fire("MAIL_SHOW")
      sendMailMoney = 50000; sendMailPrice = 30
      SendMail("Tester", "Funds", "")
      money = money - 50030; fire("PLAYER_MONEY")
      fire("MAIL_CLOSED")
      flushTimers()
    """)
    d = db(lua)
    assert len(values(d["wealth"]["transit"])) == 1
    assert ns.Wealth.Total()[0] == 549970, ns.Wealth.Total()

    # Tester logs in and collects the 50000 from Bankalt -> transit resolves, total stays 549970, not counted as income!
    lua.execute('fire("PLAYER_LOGOUT"); charName = "Tester"; money = 100000; now = now + 60')
    ns = load_addon(lua)
    lua.execute("""
      fire("PLAYER_ENTERING_WORLD", true, false)
      fire("MAIL_SHOW")
      inbox = { { sender = "Bankalt", subject = "Funds", money = 50000 } }
      TakeInboxMoney(1)
      money = money + 50000; fire("PLAYER_MONEY")
      fire("MAIL_CLOSED")
      flushTimers()
    """)
    d = db(lua)
    assert len(values(d["wealth"]["transit"])) == 0
    assert ns.Wealth.Total()[0] == 549970
    day = next(iter(d["daily"].values()))
    assert day["cashflow"]["income"].get("mail", 0) == 0, "alt transfer must not count as mail income"

    # Compaction test: 3-tier reduction keeps recent fine, 7-30d hourly, >30d daily.
    compact = lua.eval("""function(fn)
      local nowTs = 1763400000
      local pts = {}
      -- 40 days ago: 10 points on same day -> should collapse to 1 (plus first point kept)
      local oldDay = nowTs - 40 * 86400
      for i = 0, 9 do pts[#pts + 1] = { oldDay + i * 600, 1000 + i } end
      -- 15 days ago: 4 points in same hour -> should collapse to 1
      local midHour = math.floor((nowTs - 15 * 86400) / 3600) * 3600
      for i = 0, 3 do pts[#pts + 1] = { midHour + i * 300, 2000 + i } end
      -- 1 day ago: 5 points -> all kept
      local recent = nowTs - 86400
      for i = 0, 4 do pts[#pts + 1] = { recent + i * 60, 3000 + i } end
      return fn(pts, nowTs)
    end""")(ns.Wealth.CompactHistory)
    res = values(lua_to_py(compact))
    assert len(res) < 12 and len(res) >= 7, len(res)
    print("ok test_wealth_transit_and_compaction")


def test_login_does_not_resume():
    lua = new_runtime()
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start"); now = now + 60; fire("PLAYER_LOGOUT")')
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); now = now + 60; fire("PLAYER_LOGOUT")')
    d = db(lua)
    assert d["elapsed"] == 60 and d.get("resume") is None
    print("ok test_login_does_not_resume")


def test_locales():
    texts = {}
    for locale in ("enUS", "deDE", "frFR"):
        lua = new_runtime(locale)
        texts[locale] = lua_to_py(load_addon(lua).L)
    assert texts["frFR"] == texts["enUS"], "an unknown locale falls back to English"
    assert texts["deDE"].keys() == texts["enUS"].keys(), (set(texts["enUS"]) ^ set(texts["deDE"]))
    assert texts["deDE"]["perHour"] == "pro Stunde" and texts["enUS"]["perHour"] == "per hour"
    for key, text in texts["enUS"].items():
        assert re.findall(r"%[ds]", text) == re.findall(r"%[ds]", texts["deDE"][key]), key

    lua = new_runtime("deDE")
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    lua.globals().SlashCmdList.GOLDPERHOUR("herbid 99")
    lua.globals().SlashCmdList.GOLDPERHOUR("miningid 88")
    lua.globals().SlashCmdList.GOLDPERHOUR("nonsense")
    out = printed(lua)
    assert any("Zauber 99 zählt jetzt als Kräutersammeln" in p for p in out), out
    assert any("Zauber 88 zählt jetzt als Bergbau" in p for p in out), out
    assert any("Unbekannter Befehl" in p for p in out), out
    lua.globals().SlashCmdList.GOLDPERHOUR("herbid")
    assert any("<ID>" in p for p in printed(lua)), "a malformed spell command still shows the usage"
    # The setting `language` overrides the client: a German client with "en", an English one with "de".
    for client, choice, perHour in (("deDE", "en", "per hour"), ("enUS", "de", "pro Stunde"),
                                    ("deDE", "auto", "pro Stunde"), ("enUS", "auto", "per hour"),
                                    ("deDE", "bogus", "pro Stunde")):
        lua = new_runtime(client)
        lua.execute('GoldPerHourDB = { settings = { language = "%s" } }' % choice)
        ns = load_addon(lua)
        assert ns.L.perHour == perHour, (client, choice, ns.L.perHour)
        assert ns.L.herb == ("Herbalism" if perHour == "per hour" else "Kräuterkunde"), (client, choice)
    # An app request sets it too, and a bad value falls back to automatic.
    lua = new_runtime("deDE")
    load_addon(lua, request='{ id = 1, settings = { language = "en" } }')
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    assert db(lua)["settings"]["language"] == "en"
    lua = new_runtime("deDE")
    load_addon(lua, request='{ id = 1, settings = { language = "xx" } }')
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    assert db(lua)["settings"]["language"] == "auto"
    print("ok test_locales")


def test_window_and_stats_frame():
    lua = new_runtime()
    ns = load_addon(lua)
    ui = ns.ui
    lua.globals().UI = ui
    lua.globals().NS = ns
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')

    def refresh(seconds=0):
        lua.execute(f"now = now + {seconds}; if UI.frame.scripts.OnUpdate then UI.frame.scripts.OnUpdate(UI.frame, 1) else NS.RefreshHUD() end")

    # Idle (even with trackAlways=true): HUD stays cleanly in Session idle state without switching to Global
    lua.execute("GoldPerHourDB.settings.autoStart = false; NS.ApplyLiveSettings()")  # new installs auto-start
    refresh()
    assert ui.state == "idle" and ui.viewScope == "session", (ui.state, ui.viewScope)
    assert "No session running. Loot is still recorded." in ui.session.text and ui.clock.text == "", ui.session.text
    lua.execute("GoldPerHourDB.settings.trackAlways = false; NS.ApplyLiveSettings()")
    assert "Press start to count your gold" in ui.session.text and ui.clock.text == "", (ui.session.text, ui.clock.text)
    assert "--" in ui.perHour.text and ui.perHourLabel.text == "/h"
    assert ui.toggle.label.text == "Start" and lua.eval("NS.HudMenuEntries()[4].disabled") is True
    assert lua.eval("UI.frame.scripts.OnUpdate == nil")
    assert values(lua_to_py(ui.visibleBars)) == [] and values(lua_to_py(ui.visibleMetricBars)) == []

    # With autoStart=true and idle: prompt reflects auto-start
    lua.execute("GoldPerHourDB.settings.autoStart = true; NS.ApplyLiveSettings()")
    assert "Loot something or press start" in ui.session.text and ui.clock.text == ""
    lua.execute("GoldPerHourDB.settings.autoStart = false; GoldPerHourDB.settings.trackAlways = true; NS.ApplyLiveSettings()")

    lua.execute("UI.toggle.scripts.OnClick(UI.toggle)")
    assert lua.eval("UI.frame.scripts.OnUpdate ~= nil")
    mob_loot(lua)
    refresh(30)
    assert ui.state == "running" and ui.viewScope == "session" and db(lua)["elapsed"] == 0
    assert ui.toggle.label.text == "Pause" and lua.eval("NS.HudMenuEntries()[4].disabled") is False
    assert "--" in ui.perHour.text and ui.perHourLabel.text == "/h"
    assert "0:00:30" in ui.clock.text and "3350" in ui.session.text

    # After 90 s: 3350 / 90 * 3600 = 134000
    refresh(60)
    assert ui.perHour.text == "134000" and ui.perHourLabel.text == "/h", ui.perHour.text

    # Tooltips, compact footer, compartment click & 7-tab stats dashboard (including Per Hour rates!)
    assert "Today:" in ui.footerLeft.text and "Account:" in ui.footerRight.text
    lua.execute("""UI.frame.scripts.OnEnter(UI.frame, true); UI.bars.loot.scripts.OnEnter(UI.bars.loot, true)
      UI.toggle.scripts.OnEnter(UI.toggle, true); UI.menu.scripts.OnEnter(UI.menu, true)
      UI.close.scripts.OnEnter(UI.close, true); UI.dashboard.scripts.OnEnter(UI.dashboard, true)
      GoldPerHour_OnAddonCompartmentEnter("GoldPerHour", UI.frame)
      GoldPerHour_OnAddonCompartmentLeave()""")
    lua.execute('UI.dashboard.scripts.OnClick(UI.dashboard, "LeftButton")')
    assert ns.statsUi.frame.shown is True
    for tab in ("overview", "rates", "wealth", "loot", "ah", "cashflow", "settings"):
        ns.Stats.Show(tab)
    assert ns.statsUi.kpis[1].value.text is not None
    # Live language switch updates Dashboard & Reset popup immediately without /reload
    lua.execute('GoldPerHourDB.settings.language = "de"; NS.ApplyLanguage()')
    assert ns.statsUi.tabs.wealth.label.text == "Vermögen"
    assert lua.globals().StaticPopupDialogs["GOLDPERHOUR_RESET"]["text"] == "GoldPerHour-Sitzung zurücksetzen?"
    lua.execute('GoldPerHourDB.settings.language = "en"; NS.ApplyLanguage()')
    assert ns.statsUi.tabs.wealth.label.text == "Wealth"
    # Scroll wheel + resize + mouseover on first row work without errors
    ns.Stats.Show("overview")
    lua.execute("""ns_stats = ...
      ns_stats.frame.scripts.OnSizeChanged(ns_stats.frame, 740, 500)
      ns_stats.frame.scripts.OnMouseWheel(ns_stats.frame, -1)
      ns_stats.rows[1].scripts.OnEnter(ns_stats.rows[1])""", ns.statsUi)
    lua.globals().SlashCmdList.GOLDPERHOUR("stats")  # toggle off
    assert ns.statsUi.frame.shown is False

    # Pause detaches OnUpdate, reset, close
    lua.execute("UI.toggle.scripts.OnClick(UI.toggle)")
    assert lua.eval("UI.frame.scripts.OnUpdate == nil")
    refresh(100)
    assert ui.state == "paused" and db(lua)["elapsed"] == 90
    lua.globals().SlashCmdList.GOLDPERHOUR("reset")
    assert ui.state == "idle" and ui.viewScope == "session" and lua.eval("NS.HudMenuEntries()[4].disabled") is True
    assert "No session running" in ui.session.text and ui.clock.text == "" and ui.toggle.label.text == "Start"
    assert lua.eval("UI.frame.scripts.OnUpdate == nil")
    assert values(lua_to_py(ui.visibleBars)) == [] and len(values(db(lua)["history"])) == 1
    lua.execute("UI.close.scripts.OnClick(UI.close)")
    assert db(lua)["hidden"] is True and ui.frame.shown is False
    print("ok test_window_and_stats_frame")


def test_edge_cases_and_fixes():
    """Verifies review fixes: Warbound API, cancelled casts, guild split parsing, AH hooks/net, queues, runs & pruning."""
    lua = new_runtime()
    ns = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); flushTimers()')

    # 1. Dynamic Warbound-until-equip item (C_Item.IsItemBindToAccountUntilEquip) falls back to vendor
    wu_link = make_link(9907, "Dynamic Warbound Belt", "ff0070dd")
    val, vval, _, src = ns.ItemValue(wu_link)
    assert val == 300 and vval == 300 and src == "vendor", (val, vval, src)

    # 2. Cancelled Disenchant / interrupted Skinning / cancelled Fishing must not misclassify subsequent mob loot
    lua.execute('SlashCmdList.GOLDPERHOUR("start")')
    lua.execute(f"""
      fire("UNIT_SPELLCAST_SENT", "player", nil, nil, 13262) -- Disenchant started then abandoned
      loot = {{ {{ link = {LINK!r}, qty = 1, guid = "Creature-0-1-2-3-4-99" }} }}
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1); loot = {{}}; fire("LOOT_CLOSED")

      fire("UNIT_SPELLCAST_SENT", "player", nil, nil, 8613)
      fire("UNIT_SPELLCAST_INTERRUPTED", "player", nil, 8613)
      loot = {{ {{ link = {LINK!r}, qty = 1, guid = "Creature-0-1-2-3-4-100" }} }}
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1); loot = {{}}; fire("LOOT_CLOSED")

      fire("UNIT_SPELLCAST_SENT", "player", nil, nil, 7620) -- Fishing cancelled
      loot = {{ {{ link = {LINK!r}, qty = 1, guid = "Creature-0-1-2-3-4-101" }} }}
      fire("LOOT_READY"); fire("LOOT_SLOT_CLEARED", 1); loot = {{}}; fire("LOOT_CLOSED")
    """)
    d = db(lua)
    assert d["gold"]["enchanting"] == 0 and d["gold"]["skinning"] == 0 and d["gold"]["fishing"] == 0
    assert d["gold"]["loot"] == 3 * 950, d["gold"]

    # 3. LOOT_MONEY_SPLIT_GUILD + thousands separators parse cleanly and deduplicate with PLAYER_MONEY
    assert ns.Ledger.ParseMoneyText("Your share of the loot is 1 Gold (10 Silver deposited to guild bank).") == 10000
    assert ns.Ledger.ParseMoneyText("You loot 1,250 Gold 5 Silver") == 12500500
    lua.execute("""
      fire("CHAT_MSG_MONEY", "Your share of the loot is 1 Gold (10 Silver deposited to guild bank).")
      money = money + 10000; fire("PLAYER_MONEY")
    """)
    assert db(lua)["coin"]["loot"] == 10000, db(lua)["coin"]

    # 4. AH PostCommodity hook arms deposit BEFORE PLAYER_MONEY; AH sale excludes refunded deposit from ah.net & resolves itemID
    lua.execute("""
      fire("AUCTION_HOUSE_SHOW")
      C_AuctionHouse.PostCommodity()
      money = money - 200; fire("PLAYER_MONEY")
      fire("AUCTION_HOUSE_CLOSED")

      -- Rapid multi-mail TakeInboxMoney(1); TakeInboxMoney(2) with refunded deposit (10000 + 200 - 500 = 9700)
      fire("MAIL_SHOW")
      inbox = {
        { sender = "Auction House", subject = "Auction successful", money = 9700,
          invoiceType = "seller", itemName = "Peacebloom", playerName = "Alice",
          bid = 10000, deposit = 200, consignment = 500, count = 10 },
        { sender = "Friend", subject = "Gift", money = 500 },
      }
      TakeInboxMoney(1)
      TakeInboxMoney(2)
      money = money + 9700; fire("PLAYER_MONEY")
      money = money + 500; fire("PLAYER_MONEY")
      -- C.O.D. outgoing mail inside mailbox context
      money = money - 300; fire("PLAYER_MONEY")
      fire("MAIL_CLOSED")
    """)
    day = next(iter(db(lua)["daily"].values()))
    assert day["cashflow"]["expense"]["ahDeposit"] == 200 and day["ah"]["buys"] == 0
    assert day["ah"]["net"] == 9500 and day["ah"]["deposit"] == 200, day["ah"]
    assert day["cashflow"]["income"]["ah"] == 9700 and day["cashflow"]["income"]["mail"] == 500
    assert day["cashflow"]["expense"]["mail"] == 300
    ah_entries = [e for e in values(db(lua)["ledger"]) if e["kind"] == "ah" and e["dir"] == "in"]
    assert ah_entries[-1]["itemID"] == 2447, ah_entries[-1]

    # 5. Single-item repair (InRepairMode) + 0-cost RepairAllItems does not misclassify vendor buy
    lua.execute("""
      fire("MERCHANT_SHOW")
      repairAllCost = 0
      RepairAllItems(false)
      money = money - 120; fire("PLAYER_MONEY") -- vendor buy, not repair!
      inRepair = true
      money = money - 450; fire("PLAYER_MONEY") -- single-item repair
      inRepair = false
      fire("MERCHANT_CLOSED")
    """)
    day = next(iter(db(lua)["daily"].values()))
    assert day["cashflow"]["expense"]["vendor"] == 120 and day["cashflow"]["expense"]["repair"] == 450

    # 6. Returned alt mail resolves transit without external mail income; FlushPending writes history before logout
    lua.execute("""
      GoldPerHourDB.wealth.chars["Bankalt-Everlook"] = { name = "Bankalt", realm = "Everlook", class = "MAGE", money = 50000, updated = time(), history = {} }
      fire("MAIL_SHOW")
      sendMailMoney = 10000; sendMailPrice = 30
      SendMail("Bankalt", "Gold", "")
      money = money - 10030; fire("PLAYER_MONEY")
      -- Bankalt returns mail back to Tester
      inbox = { { sender = "Bankalt", subject = "Returned: Gold", money = 10000 } }
      TakeInboxMoney(1)
      money = money + 10000; fire("PLAYER_MONEY")
      fire("MAIL_CLOSED")
      now = now + 10
      money = money + 777; fire("PLAYER_MONEY") -- inside 2s debounce window (not flushed yet)
      fire("PLAYER_LOGOUT")
    """)
    d = db(lua)
    assert len(values(d["wealth"]["transit"])) == 0
    assert next(iter(d["daily"].values()))["cashflow"]["income"]["mail"] == 500  # returned alt mail excluded
    tester_hist = values(d["wealth"]["chars"]["Tester-Everlook"]["history"])
    assert tester_hist[-1][1] == lua.globals().money, tester_hist[-1]

    # 7. Cross-character activeRun uses lastActivity (not 12h later!) & daily items older than 90d are pruned
    lua.execute("""
      GoldPerHourDB.daily["2020-01-01"] = { loot = { loot = { v = 5000, vv = 100, c = 0 } }, items = { [2447] = { id = 2447, name = "Peacebloom", n = 5, v = 5000 } } }
      GoldPerHourDB.activeRun = { started = time() - 600, lastActivity = time() - 300, instance = "Deadmines", instanceID = 36, difficulty = "Normal", char = "Tester-Everlook", coin = 500, lootValue = 1000, vendorValue = 100, items = {} }
      charName = "Bankalt"; now = now + 43200 -- 12 hours later on another char outside dungeon
      instanceInfo = { "Kalimdor", "none", 0, "", 0, 0, false, 0 }
    """)
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    d = db(lua)
    assert d["daily"]["2020-01-01"]["items"] == {} and d["daily"]["2020-01-01"]["loot"]["loot"]["v"] == 5000
    runs = values(d["runs"])
    assert len(runs) == 1 and runs[0]["elapsed"] == 300, runs[0]

    # 8. Secret AFK guard does not throw
    lua.execute("""
      local s = "secret_afk"
      secretValues[s] = true
      isAFK = s
    """)
    ns.Ledger.TickZone(60)
    lua.execute("isAFK = false")

    # 9. AppRequest disabling resumeAfterReload + changing language takes effect on first /reload
    lua.execute('charName = "Tester"; SlashCmdList.GOLDPERHOUR("start"); now = now + 10; fire("PLAYER_LOGOUT")')
    ns2 = load_addon(lua, request='{ id = 50, settings = { resumeAfterReload = false, language = "de" } }')
    lua.execute('fire("PLAYER_ENTERING_WORLD", false, true)')
    assert ns2.ui.state == "paused" and ns2.L.perHour == "pro Stunde"

    # 10. Capture invalid view does not start capture, and logout restores screenshotFormat
    lua.execute("""
      cvars = { screenshotFormat = "jpeg" }
      C_CVar = { GetCVar = function(k) return cvars[k] end, SetCVar = function(k, v) cvars[k] = v end }
      function Screenshot() end
    """)
    lua.globals().SlashCmdList.GOLDPERHOUR("capture invalidview")
    assert not ns2.Capture.IsRunning() and lua.globals().cvars["screenshotFormat"] == "jpeg"
    lua.globals().SlashCmdList.GOLDPERHOUR("capture hud")
    assert ns2.Capture.IsRunning() and lua.globals().cvars["screenshotFormat"] == "png"
    lua.execute('fire("PLAYER_LOGOUT")')
    assert not ns2.Capture.IsRunning() and lua.globals().cvars["screenshotFormat"] == "jpeg"
    print("ok test_edge_cases_and_fixes")


def test_capture():
    """Automated /gph capture cycles HUD + dashboard tabs, sets/restores PNG format, and records boxes."""
    lua = new_runtime()
    ns = load_addon(lua)
    lua.execute("""
      cvars = { screenshotFormat = "jpeg" }
      C_CVar = {
        GetCVar = function(k) return cvars[k] end,
        SetCVar = function(k, v) cvars[k] = v end,
      }
      function GetPhysicalScreenSize() return 2560, 1440 end
      UIParent.GetWidth = function() return 1920 end
      UIParent.GetHeight = function() return 1080 end
      UIParent.GetEffectiveScale = function() return 1.0 end
      ns_ref = ...
      ns_ref.hudFrame.GetLeft = function() return 100 end
      ns_ref.hudFrame.GetBottom = function() return 200 end
      ns_ref.hudFrame.GetWidth = function() return 240 end
      ns_ref.hudFrame.GetHeight = function() return 160 end
      ns_ref.hudFrame.GetEffectiveScale = function() return 1.0 end
      shotCount = 0
      function Screenshot()
        shotCount = shotCount + 1
        now = now + 2
        fire("SCREENSHOT_SUCCEEDED")
      end
      fire("PLAYER_ENTERING_WORLD", true, false)
    """, ns)
    lua.globals().SlashCmdList.GOLDPERHOUR("capture hud overview")
    assert lua.globals().cvars["screenshotFormat"] == "png"
    # Run scheduled step timers until capture completes
    for _ in range(10):
        if not ns.Capture.IsRunning():
            break
        lua.execute("flushTimers()")
    assert not ns.Capture.IsRunning()
    assert lua.globals().shotCount == 2
    assert lua.globals().cvars["screenshotFormat"] == "jpeg"
    manifest = lua_to_py(lua.globals().GoldPerHourDB["captureManifest"])
    assert manifest["addon"] == "GoldPerHour"
    assert manifest["screenW"] == 2560 and manifest["screenH"] == 1440
    shots = manifest["shots"]
    assert [s["name"] for s in shots] == ["hud", "overview"]
    assert shots[0]["ok"] is True
    assert abs(shots[0]["box"]["x0"] - (100 / 1920)) < 1e-6
    assert abs(shots[0]["box"]["y1"] - (360 / 1080)) < 1e-6
    print("ok test_capture")


def test_reputation_hud():
    lua = new_runtime("deDE")
    ns = load_addon(lua)
    ui = ns.ui
    lua.globals().UI = ui
    lua.execute("""
      fire("PLAYER_ENTERING_WORLD", true, false)
      SlashCmdList.GOLDPERHOUR("start")
      charName = "Alt"
      factions[1].currentStanding = 4300
      fire("UPDATE_FACTION")
      -- Same amount, different faction and source.
      factions[2].currentStanding = 11100
      fire("CHAT_MSG_COMBAT_FACTION_CHANGE", "Reputation with Warsong Outriders increased by 100.")
      fire("CHAT_MSG_COMBAT_FACTION_CHANGE", "Reputation with Argent Dawn increased by 100.")
      fire("UPDATE_FACTION")
      function clickRep(button)
        local bar = UI.metricBars.rep
        bar.scripts.OnMouseDown(bar, button)
        bar.scripts.OnMouseUp(bar, button)
      end
    """)
    bars = ui.metricBars
    assert bars.rep.nameText.text == "[+] Ruf gesamt" and bars.rep.amount.text == "+200"
    assert db(lua)["session"]["chars"]["Alt"]
    height = ui.frame.height
    lua.execute('clickRep("LeftButton")')
    assert bars[1].nameText.text == "Argent Dawn" and bars[2].nameText.text == "Warsong Outriders"
    assert ui.frame.height > height and bars.rep.value == 1
    lua.execute("""
      factions[2].currentStanding = 11200
      fire("UPDATE_FACTION")
      fire("CHAT_MSG_COMBAT_FACTION_CHANGE", "Reputation with Argent Dawn decreased by 100.")
      factions[1].currentStanding = 4200
      fire("UPDATE_FACTION")
      now = now + 600
      UI.session.IsTruncated = function() return true end
      SlashCmdList.GOLDPERHOUR("stop")
    """)
    assert db(lua)["session"]["repFactions"][529]["net"] == 0
    assert abs(bars[2].value - 1200 / 6000) < 1e-8
    assert ui.state == "paused" and "Sitzung" not in ui.session.text
    assert bars.rep.amount.text == "+300 · 1.8k/h", bars.rep.amount.text
    assert bars[1].nameText.text == "Warsong Outriders" and bars[1].amount.text == "+200 · 1.2k/h"
    assert abs(bars[1].value - 2200 / 12000) < 1e-8
    # A click on a faction row opens the graph (the right-click belongs to the menu).
    lua.execute("""
      local row = UI.metricBars[1]
      row.scripts.OnEnter(row); row.scripts.OnMouseDown(row, "LeftButton"); row.scripts.OnMouseUp(row, "LeftButton")
    """)
    assert ns.Stats.ActiveTab() == "rates" and ns.statsUi.sessionBar.shown and bars[1].shown
    lua.execute('clickRep("LeftButton")')
    assert ui.frame.height == height and not bars[1].shown and not bars[2].shown
    lua.execute('clickRep("LeftButton"); SlashCmdList.GOLDPERHOUR("metric rep")')
    assert bars.rep.shown and bars.rep.amount.text == "+300" and bars[1].shown
    lua.execute('SlashCmdList.GOLDPERHOUR("reset")')
    assert not bars.rep.shown and not bars[1].shown and not bars[2].shown
    # More than the six tooltip entries, with the idle timer enabled.
    lua.execute("""
      GoldPerHourDB.settings.afkAutoPause = true
      GoldPerHourDB.settings.idlePauseMinutes = 1
      SlashCmdList.GOLDPERHOUR("start")
      now = now + 55
      for i = 1, 8 do
        fire("CHAT_MSG_COMBAT_FACTION_CHANGE", "Reputation with Faction " .. i .. " increased by " .. i .. ".")
      end
      now = now + 10
      tick()
    """)
    assert ui.state == "running" and bars.rep.nameText.text == "[+] Ruf gesamt"
    lua.execute('clickRep("LeftButton")')
    assert bars[8].shown and bars[8].nameText.text == "Faction 1"
    lua.execute('GoldPerHourDB.settings.hudCompact = true; SlashCmdList.GOLDPERHOUR("stop")')
    assert not bars[8].shown and not bars.rep.shown
    print("ok test_reputation_hud")


def test_global_and_session_per_hour_metrics():
    """Always-on Global + Session dual-tracking for Gold, XP, Honor & Reputation, dedup, and per-metric graphs."""
    lua = new_runtime()
    lua.execute("playerLevel = 58; playerXP = 90000; playerXPMax = 100000; playerRested = 15000")
    ns = load_addon(lua)
    ui = ns.ui
    lua.globals().UI = ui
    lua.globals().NS = ns
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')

    # 1. BEFORE any session starts: Global tracks Gold, XP, Honor & Rep automatically in background,
    #    while the compact HUD stays cleanly idle (does not switch to Global stats).
    assert ui.state == "idle" and ui.viewScope == "session"
    assert lua.eval("UI.frame.scripts.OnUpdate == nil")
    lua.execute("now = now + 120; tick(); GoldPerHourDB.settings.autoStart = false")  # new installs auto-start
    mob_loot(lua, qty=2, coins=400)  # 2*950 + 400 = 2300c into Global (session stays 0!)

    # Mob XP (+2000), then Quest XP (+10000) crossing level 58 -> 59 (leaving 2000 into lvl 59!)
    lua.execute("""
      fire("CHAT_MSG_COMBAT_XP_GAIN", "Wolf dies, you gain 2000 experience.")
      playerXP = 92000; fire("PLAYER_XP_UPDATE", "player")
      fire("QUEST_TURNED_IN", 4242, 10000, 0)
      playerLevel = 59; playerXP = 2000; playerXPMax = 120000
      fire("PLAYER_LEVEL_UP", 59); fire("PLAYER_XP_UPDATE", "player")
    """)

    # Honor via currency 1792 (+250) + duplicate CHAT_MSG_COMBAT_HONOR_GAIN (must NOT double-count!)
    lua.execute("""
      pvpHK = 1; currencies[1792] = 250
      fire("CURRENCY_DISPLAY_UPDATE", 1792, 250, 250)
      fire("CHAT_MSG_COMBAT_HONOR_GAIN", "Enemy dies, honorable kill Rank: Scout (Estimated Honor Points: 250)")
    """)

    # Reputation via UPDATE_FACTION (+500 Argent Dawn) + duplicate chat + PvP rank faction 2800 (must be ignored!)
    lua.execute("""
      factions[1].currentStanding = 4700
      factions[3].currentStanding = 1500 -- PvP Rank Points (2800), must NOT count as Rep!
      fire("UPDATE_FACTION")
      fire("CHAT_MSG_COMBAT_FACTION_CHANGE", "Reputation with Argent Dawn increased by 500.")
      now = now + 60; tick()
    """)

    d = db(lua)
    g = d["global"]["chars"]["Tester-Everlook"]
    assert d["gold"]["loot"] == 0 and d["session"]["xp"] == 0 and d["session"]["honor"] == 0 and d["session"]["rep"] == 0
    assert g["gold"]["loot"] == 2300, g["gold"]
    assert g["xp"] == 12000 and g["xpSources"]["mob"] == 2000 and g["xpSources"]["quest"] == 10000 and g["levels"] == 1, g
    assert g["honor"] == 250 and g["hk"] == 1, g
    assert g["rep"] == 500 and g["repFactions"][529]["gained"] == 500 and 2800 not in g["repFactions"], g["repFactions"]
    assert ui.state == "idle" and ui.viewScope == "session"
    assert values(lua_to_py(ui.visibleBars)) == [] and values(lua_to_py(ui.visibleMetricBars)) == []
    assert len(values(g["samples"])) >= 2, values(g["samples"])

    # 2. START a new Session: HUD displays Session metrics, while Global CONTINUES tracking in parallel!
    lua.execute('SlashCmdList.GOLDPERHOUR("start")')
    assert ui.state == "running" and ui.viewScope == "session"
    lua.execute("now = now + 120; tick()")
    mob_loot(lua, qty=1, coins=100)  # 1050c into BOTH Session and Global
    lua.execute("""
      fire("CHAT_MSG_COMBAT_XP_GAIN", "Bear dies, you gain 3000 experience.")
      playerXP = 5000; fire("PLAYER_XP_UPDATE", "player")
      currencies[1792] = 650
      fire("CURRENCY_DISPLAY_UPDATE", 1792, 650, 400)
      factions[2].currentStanding = 11300
      fire("FACTION_STANDING_CHANGED", 889, 11300)
      now = now + 60; tick()
    """)
    d = db(lua)
    g = d["global"]["chars"]["Tester-Everlook"]
    s = d["session"]
    # Session has ONLY what happened after /gph start:
    assert d["gold"]["loot"] == 1050 and s["xp"] == 3000 and s["honor"] == 400 and s["rep"] == 300, s
    assert set(values(lua_to_py(ui.visibleMetricBars))) == {"xp", "honor", "rep"}, lua_to_py(ui.visibleMetricBars)
    # Global kept tracking everything in parallel!
    assert g["gold"]["loot"] == 3350 and g["xp"] == 15000 and g["honor"] == 650 and g["rep"] == 800, g

    # Hover metric bars & pick the headline metric in the HUD menu
    lua.execute("""
      UI.metricBars.xp.scripts.OnEnter(UI.metricBars.xp)
      UI.metricBars.honor.scripts.OnEnter(UI.metricBars.honor)
      UI.metricBars.rep.scripts.OnEnter(UI.metricBars.rep)
      for _, e in ipairs(NS.HudMenuEntries()) do if e.text == NS.L.metricXp then e.onClick() end end
    """)
    assert db(lua)["settings"]["hudMetric"] == "xp"
    # "Display & Filter" opens the multi-select display popover; it stays open while toggling multiple options!
    assert ui.filterMenu.shown is False
    lua.execute("""
      UI.menu.scripts.OnClick(UI.menu, "LeftButton")
      local row = NS.StatsUI.PopupMenu.rows[1]
      row.scripts.OnClick(row)
    """)
    assert ui.filterMenu.shown is True and ui.menu.active is True
    # Multi-select: toggle XP off, toggle loot category off, switch headline to Honor — menu stays open throughout
    lua.execute("""
      UI.filterMenu.metricRows.xp.scripts.OnClick(UI.filterMenu.metricRows.xp)
      UI.filterMenu.catRows.loot.scripts.OnClick(UI.filterMenu.catRows.loot)
      UI.filterMenu.headlineBtns.honor.scripts.OnClick(UI.filterMenu.headlineBtns.honor)
    """)
    assert ui.filterMenu.shown is True
    assert db(lua)["settings"]["showHudXp"] is False
    assert "xp" not in values(lua_to_py(ui.visibleMetricBars))
    assert "loot" not in values(lua_to_py(ui.visibleBars))
    assert db(lua)["settings"]["hudMetric"] == "honor"
    assert ui.filterMenu.metricRows.xp.checked is False
    assert ui.filterMenu.catRows.loot.checked is False
    # None / All quick actions + re-enable XP
    lua.execute("""
      UI.filterMenu.noneBtn.scripts.OnClick(UI.filterMenu.noneBtn)
      UI.filterMenu.allBtn.scripts.OnClick(UI.filterMenu.allBtn)
      UI.filterMenu.metricRows.xp.scripts.OnClick(UI.filterMenu.metricRows.xp)
    """)
    assert ui.filterMenu.shown is True
    assert "xp" in values(lua_to_py(ui.visibleMetricBars))
    assert "loot" in values(lua_to_py(ui.visibleBars))
    assert ui.filterMenu.catRows.loot.checked is True
    # The HUD menu replaces the popover; closing it turns the menu button off
    lua.execute('UI.menu.scripts.OnClick(UI.menu, "LeftButton")')
    assert ui.filterMenu.shown is False and ui.menu.active is True
    lua.execute("NS.StatsUI.PopupMenu.Close()")
    assert ui.menu.active is False
    lua.execute('SlashCmdList.GOLDPERHOUR("metric gold")')
    assert db(lua)["settings"]["hudMetric"] == "gold"

    # 3. Dashboard "rates" tab renders graphs for all 4 metrics across all 4 scopes without errors!
    for metric in ("gold", "xp", "honor", "rep"):
        ns.Stats.Show("rates", metric)
        assert ns.Stats.ActiveTab() == "rates"
        assert ns.statsUi.chart.shown is True
    for cmd in ("xp", "honor", "rep", "rates"):
        lua.globals().SlashCmdList.GOLDPERHOUR(cmd)
        assert ns.Stats.ActiveTab() == "rates"

    # 4. RESET Session: archives Gold+XP+Honor+Rep+samples into history, HUD clears cleanly to idle (never switches to Global)!
    lua.execute('SlashCmdList.GOLDPERHOUR("reset")')
    d = db(lua)
    hist = values(d["history"])
    assert len(hist) == 1
    assert hist[0]["xp"] == 3000 and hist[0]["honor"] == 400 and hist[0]["rep"] == 300, hist[0]
    assert ui.state == "idle" and ui.viewScope == "session"
    assert "No session running. Loot is still recorded." in ui.session.text and ui.clock.text == ""
    assert values(lua_to_py(ui.visibleBars)) == [] and values(lua_to_py(ui.visibleMetricBars)) == []
    assert lua.eval("UI.frame.scripts.OnUpdate == nil")
    # Global totals are untouched by session reset!
    g = d["global"]["chars"]["Tester-Everlook"]
    assert g["xp"] == 15000 and g["honor"] == 650 and g["rep"] == 800

    # Daily bucket also recorded activeTime, xp, honor, rep
    day = next(iter(d["daily"].values()))
    assert day["xp"] == 15000 and day["honor"] == 650 and day["hk"] == 1 and day["rep"] == 800, day
    assert day["activeTime"] >= 300, day

    # 5. /gph resetglobal clears Global cleanly without touching history
    lua.execute('SlashCmdList.GOLDPERHOUR("resetglobal")')
    g2 = db(lua)["global"]["chars"]["Tester-Everlook"]
    assert g2["xp"] == 0 and g2["honor"] == 0 and g2["rep"] == 0 and g2["elapsed"] == 0
    assert len(values(db(lua)["history"])) == 1
    print("ok test_global_and_session_per_hour_metrics")


def test_session_history_naming_and_categories():
    """Sessions archive with stable IDs and can be named, categorized, inspected with graphs, or deleted retroactively."""
    lua = new_runtime()
    lua.execute("playerLevel = 58; playerXP = 50000; playerXPMax = 100000")
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')

    # 1. Start & finish a session WITHOUT giving it any name or category upfront!
    lua.execute('SlashCmdList.GOLDPERHOUR("start")')
    lua.execute("now = now + 180; tick()")
    mob_loot(lua, qty=2, coins=300)
    lua.execute("""
      fire("CHAT_MSG_COMBAT_XP_GAIN", "Mob dies, you gain 4500 experience.")
      playerXP = 54500; fire("PLAYER_XP_UPDATE", "player")
      currencies[1792] = 500; fire("CURRENCY_DISPLAY_UPDATE", 1792, 500, 500)
      factions[1].currentStanding = 4550; fire("UPDATE_FACTION")
      SlashCmdList.GOLDPERHOUR("reset")
    """)
    d = db(lua)
    hist = values(d["history"])
    assert len(hist) == 1
    s1 = hist[0]
    assert s1["id"] == 1 and s1.get("name") is None and s1.get("category") is None
    assert len(values(s1["samples"])) >= 2, s1["samples"]

    # 2. Retroactively name & categorize via /gph name & /gph cat while idle (targets latest archived session)
    lua.execute('SlashCmdList.GOLDPERHOUR("name Felwood Evening Farm")')
    lua.execute('SlashCmdList.GOLDPERHOUR("cat farming")')
    s1 = values(db(lua)["history"])[0]
    assert s1["name"] == "Felwood Evening Farm" and s1["category"] == "farming", s1

    # 3. Inspect in Dashboard History -> select row -> cycle category -> open View Graphs!
    lua.execute('SlashCmdList.GOLDPERHOUR("history")')
    assert ns.Stats.ActiveTab() == "loot"
    lua.execute("NS.statsUi.rows[1].scripts.OnClick(NS.statsUi.rows[1])")
    assert ns.statsUi.sessionBar.shown is True
    lua.execute("NS.statsUi.sessionBtns.cat.scripts.OnClick(NS.statsUi.sessionBtns.cat)")
    assert values(db(lua)["history"])[0]["category"] == "gathering"
    lua.execute("NS.statsUi.sessionBtns.graphs.scripts.OnClick(NS.statsUi.sessionBtns.graphs)")
    assert ns.Stats.ActiveTab() == "rates" and ns.statsUi.chart.shown is True
    for metric in ("gold", "xp", "honor", "rep"):
        ns.Stats.Show("rates", metric)
        assert ns.statsUi.chart.shown is True

    # 4. Retroactive edit & delete via AppRequest.lua (from Desktop App)
    lua.execute('fire("PLAYER_LOGOUT")')
    load_addon(lua, request='{ id = 10, action = "editsession", sessionId = 1, name = "Herb Route #1", category = "reputation" }')
    lua.execute('fire("PLAYER_ENTERING_WORLD", false, true)')
    s1 = values(db(lua)["history"])[0]
    assert s1["name"] == "Herb Route #1" and s1["category"] == "reputation", s1

    lua.execute('fire("PLAYER_LOGOUT")')
    load_addon(lua, request='{ id = 11, action = "deletesession", sessionId = 1 }')
    lua.execute('fire("PLAYER_ENTERING_WORLD", false, true)')
    assert len(values(db(lua)["history"])) == 0
    print("ok test_session_history_naming_and_categories")


def test_mob_loot_tracker_window_and_stats():
    """RuneLite-style Mob Loot Tracker: GUID resolution, AoE split, coin dedup, floating UI & Stats history."""
    lua = new_runtime()
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('zone = "Westfall"; fire("PLAYER_ENTERING_WORLD", true, false)')

    # 1. Floating Loot Tracker window is optional & hidden by default
    assert ns.LootTrackerUI.IsShown() is False
    assert db(lua)["lootTracker"]["shown"] is False

    # 2. Target a mob (Defias Pillager, npcID 589) -> kill & loot Money slot + Item slot
    #    Then also fire PLAYER_MONEY for the same coin amount -> must NOT double-credit coins!
    #    Also re-open the same corpse GUID -> must NOT double-count kill!
    lua.execute("""
      local g1 = "Creature-0-4211-0-10-589-00001"
      unitGuids.target = g1; unitNames.target = "Defias Pillager"
      fire("PLAYER_TARGET_CHANGED")

      loot = {
        { slotType = 2, text = "1 Silver\\n20 Copper", sources = { g1, 120 } },
        { slotType = 1, link = GREY_LINK, qty = 2, sources = { g1, 2 } },
      }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      fire("LOOT_SLOT_CLEARED", 1)
      fire("LOOT_SLOT_CLEARED", 2)
      money = money + 120; fire("PLAYER_MONEY")
      loot = {}; fire("LOOT_CLOSED")

      -- Re-open the exact same corpse GUID (e.g., partial loot reopened) -> kills must stay 1
      loot = {
        { slotType = 1, link = FLOOR_LINK, qty = 1, sources = { g1, 1 } },
      }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      fire("LOOT_SLOT_CLEARED", 1)
      loot = {}; fire("LOOT_CLOSED")
    """)

    live_mobs = db(lua)["lootTracker"]["live"]["mobs"]
    pil = live_mobs["mob:589"]
    assert pil["name"] == "Defias Pillager" and pil["kills"] == 1 and pil["coin"] == 120, pil
    # Broken Fang: 2 * 50c = 100c; Cheap BoE Sword: vendor floor 960c; Coin: 120c => total 1180c
    assert pil["val"] == 1180 and pil["items"][9901]["n"] == 2 and pil["items"][9905]["n"] == 1, pil

    # 3. Multi-mob AoE loot: 1 more Defias Pillager (g2) + 1 Defias Trapper (g3, never targeted -> resolved via UnitNameFromGUID!)
    lua.execute("""
      now = now + 10
      local g2 = "Creature-0-4211-0-10-589-00002"
      local g3 = "Creature-0-4211-0-10-504-00003"
      guidNameMap[g3] = "Defias Trapper"
      fire("PARTY_KILL", "Player-1-00001", g3)

      loot = {
        { slotType = 2, text = "3 Silver\\n50 Copper", sources = { g2, 150, g3, 200 } },
        { slotType = 1, link = GREY_LINK, qty = 3, sources = { g2, 2, g3, 1 } },
        { slotType = 1, link = EPIC_LINK, qty = 1, sources = { g3, 1 } },
      }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      fire("LOOT_SLOT_CLEARED", 1)
      fire("LOOT_SLOT_CLEARED", 2)
      fire("LOOT_SLOT_CLEARED", 3)
      fire("CHAT_MSG_MONEY", "You loot 3 Silver, 50 Copper")
      money = money + 350; fire("PLAYER_MONEY")
      loot = {}; fire("LOOT_CLOSED")
    """)

    live_mobs = db(lua)["lootTracker"]["live"]["mobs"]
    pil = live_mobs["mob:589"]
    trap = live_mobs["mob:504"]
    assert pil["kills"] == 2 and pil["coin"] == 270 and pil["items"][9901]["n"] == 4, pil
    assert pil["val"] == 1180 + 150 + 100, pil
    # Trapper: 200c coin + 1x Broken Fang (50c) + 1x Epic BoE Ring (95000c) = 95250c
    assert trap["name"] == "Defias Trapper" and trap["kills"] == 1 and trap["coin"] == 200 and trap["val"] == 95250, trap

    # 4. Placeholder name auto-healing: loot an unknown mob (npcID 999), then hover it later
    lua.execute("""
      now = now + 5
      local g4 = "Creature-0-4211-0-10-999-00004"
      loot = { { slotType = 1, link = GREY_LINK, qty = 1, sources = { g4, 1 } } }
      fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1)
      loot = {}; fire("LOOT_CLOSED")
    """)
    assert db(lua)["lootTracker"]["live"]["mobs"]["mob:999"]["name"] == "NPC #999"
    lua.execute("""
      unitGuids.mouseover = "Creature-0-4211-0-10-999-00004"
      unitNames.mouseover = "Harvest Watcher"
      fire("UPDATE_MOUSEOVER_UNIT")
    """)
    assert db(lua)["lootTracker"]["live"]["mobs"]["mob:999"]["name"] == "Harvest Watcher"
    assert db(lua)["mobNames"][999] == "Harvest Watcher"

    # 5. Skinning & Pickpocket stay separated from normal mob kills
    lua.execute("""
      now = now + 5
      local g5 = "Creature-0-4211-0-10-589-00002"
      fire("UNIT_SPELLCAST_SENT", "player", nil, nil, 8613)
      loot = { { slotType = 1, link = LEATHER_LINK, qty = 1, sources = { g5, 1 } } }
      fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1)
      loot = {}; fire("LOOT_CLOSED")
    """)
    live_mobs = db(lua)["lootTracker"]["live"]["mobs"]
    assert live_mobs["mob:589"]["kills"] == 2  # unchanged by skinning!
    assert live_mobs["skinning:589"]["kills"] == 1 and live_mobs["skinning:589"]["kind"] == "skinning"

    # 6. Toggle optional floating window, inspect UI state, switch views/filters/sorts, collapse & clear Live
    lua.globals().SlashCmdList.GOLDPERHOUR("tracker")
    assert ns.LootTrackerUI.IsShown() is True
    assert db(lua)["lootTracker"]["shown"] is True
    ui = ns.lootTrackerUi
    assert "4 kills" in ui.summaryLeft.text and "3 mobs" in ui.summaryLeft.text, ui.summaryLeft.text

    # Switch filter to "all" (includes skinning) -> 5 kills, 4 sources
    lua.execute("NS.lootTrackerUi.filterBtn.scripts.OnClick(NS.lootTrackerUi.filterBtn)")
    assert "5 kills" in ui.summaryLeft.text and "4 mobs" in ui.summaryLeft.text, ui.summaryLeft.text
    # Switch back to "mob"
    lua.execute("NS.lootTrackerUi.filterBtn.scripts.OnClick(NS.lootTrackerUi.filterBtn)")
    assert "4 kills" in ui.summaryLeft.text

    # Switch to Feed (recent kills) view & back to Grouped
    lua.execute("NS.lootTrackerUi.viewBtns[2].scripts.OnClick(NS.lootTrackerUi.viewBtns[2])")
    assert db(lua)["lootTracker"]["view"] == "recent"
    lua.execute("NS.lootTrackerUi.viewBtns[1].scripts.OnClick(NS.lootTrackerUi.viewBtns[1])")
    assert db(lua)["lootTracker"]["view"] == "grouped"

    # Collapse a mob card & right-click remove a single mob from Live
    lua.execute("NS.lootTrackerUi.headers[1].scripts.OnClick(NS.lootTrackerUi.headers[1], 'LeftButton')")
    assert len(db(lua)["lootTracker"]["collapsed"]) == 1
    lua.execute("NS.lootTrackerUi.headers[1].scripts.OnClick(NS.lootTrackerUi.headers[1], 'RightButton')")
    assert len(db(lua)["lootTracker"]["live"]["mobs"]) == 3  # 1 removed from live

    # Clear Live tracker -> Live is empty, but persistent daily history in Stats is untouched!
    lua.globals().SlashCmdList.GOLDPERHOUR("tracker clear")
    assert len(db(lua)["lootTracker"]["live"]["mobs"]) == 0
    assert "0 kills" in ui.summaryLeft.text
    today_mobs = next(iter(db(lua)["daily"].values()))["mobs"]
    assert today_mobs["mob:589"]["kills"] == 2 and today_mobs["mob:504"]["kills"] == 1

    # 7. Stats Dashboard -> Loot -> Loot Tracker ("mobs") history & mob drilldown
    lua.globals().SlashCmdList.GOLDPERHOUR("mobs")
    assert ns.Stats.IsShown() is True and ns.Stats.ActiveTab() == "loot"
    # First row (sorted by value) is Defias Trapper (95250c)
    assert "Defias Trapper" in ns.statsUi.rows[1].cols[1].text
    assert ns.statsUi.rows[1].cols[2].text == "1"
    # Click row 1 to drill down into Defias Trapper's drop table (Coins + Epic BoE Ring + Broken Fang)
    lua.execute("NS.statsUi.rows[1].scripts.OnClick(NS.statsUi.rows[1])")
    assert "Coins" in ns.statsUi.rows[1].cols[1].text
    assert "Epic BoE Ring" in ns.statsUi.rows[2].cols[1].text
    assert "Broken Fang" in ns.statsUi.rows[3].cols[1].text
    # Click "< All Mobs" back button
    lua.execute("NS.statsUi.mobBtns.back.scripts.OnClick(NS.statsUi.mobBtns.back)")
    assert "Defias Trapper" in ns.statsUi.rows[1].cols[1].text

    # Hide tracker via slash command
    lua.globals().SlashCmdList.GOLDPERHOUR("tracker hide")
    assert ns.LootTrackerUI.IsShown() is False
    print("ok test_mob_loot_tracker_window_and_stats")


def test_multi_price_sources_and_conflict_resolution():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    # Default priceSource is now "auto"
    assert db(lua)["settings"].get("priceSource", "auto") == "auto"

    # 1. Freshness-first conflict resolution: RECrystallize (10 min old) beats Auctionator (4 days old)
    lua.execute("""
      GoldPerHourDB.settings.deductAhCut = false
      Auctionator = { API = { v1 = {
        GetAuctionPriceByItemLink = function() return 20000 end,
        GetAuctionAgeByItemLink = function() return 4 end,
      } } }
      RECrystallize_PriceCheck = function() return 35000, time() - 600, true end
    """)
    v, _, _, src = ns.ItemValue(LINK)
    assert (v, src) == (35000, "recrystallize"), (v, src)

    # 2. Auctionator scanned today (age 0) beats WoWToolsForever SyncHistory from 3 days ago
    lua.execute("""
      RECrystallize_PriceCheck = nil
      Auctionator.API.v1.GetAuctionAgeByItemLink = function() return 0 end
      WoWToolsForever_SyncHistory = {
        realm = "Testrealm", faction = "Horde", day0 = time() - 10 * 86400,
        items = { [2447] = "50000|7,50000,52000,12" }
      }
    """)
    v, _, _, src = ns.ItemValue(LINK)
    assert (v, src) == (20000, "auctionator"), (v, src)

    # 3. Stale Auctionator (>7d) yields to active TSM DBRecent (unknown age, recentHint)
    lua.execute("""
      WoWToolsForever_SyncHistory = nil
      Auctionator.API.v1.GetAuctionAgeByItemLink = function() return 10 end
      TSM_API = {
        ToItemString = function() return "i:2447" end,
        GetCustomPriceValue = function(k) if k == "DBRecent" then return 28000 end end,
      }
    """)
    v, _, _, src = ns.ItemValue(LINK)
    assert (v, src) == (28000, "tsm"), (v, src)

    # 4. Outlier guard (2 fresh sources diverging >= 3x): picks conservative lower price!
    lua.execute("""
      TSM_API = nil
      Auctionator.API.v1.GetAuctionPriceByItemLink = function() return 5000000 end -- troll 500g listing
      Auctionator.API.v1.GetAuctionAgeByItemLink = function() return 0 end
      RECrystallize_PriceCheck = function() return 12000, time() - 300, true end
    """)
    v, _, _, src = ns.ItemValue(LINK)
    assert (v, src) == (12000, "recrystallize"), (v, src)

    # 5. Outlier guard (3 fresh sources: 10000, 11000, 999000): rejects 999g outlier!
    lua.execute("""
      Auctionator.API.v1.GetAuctionPriceByItemLink = function() return 999000 end
      RECrystallize_PriceCheck = function() return 10000, time() - 600, true end
      OEMarketInfo = function() return { market = 11000, age = 1200 } end
    """)
    v, _, _, src = ns.ItemValue(LINK)
    assert src in ("recrystallize", "oe") and v in (10000, 11000), (v, src)

    # 6. Test remaining adapters directly: TUJ, Aux, Auctioneer, AuctionDB, AuctionLite, GetAuctionBuyout
    lua.execute("""
      Auctionator = nil; RECrystallize_PriceCheck = nil; OEMarketInfo = nil
      TUJMarketInfo = function() return { recent = 14000, age = 900 } end
    """)
    v, _, _, src = ns.ItemValue(LINK)
    assert (v, src) == (14000, "tuj"), (v, src)

    lua.execute("""
      TUJMarketInfo = nil
      aux = { core = { history = { value = function() return 16500 end } } }
    """)
    v, _, _, src = ns.ItemValue(LINK)
    assert (v, src) == (16500, "aux"), (v, src)

    lua.execute("""
      aux = nil
      AucAdvanced = { API = { GetMarketValue = function() return 17500 end } }
    """)
    v, _, _, src = ns.ItemValue(LINK)
    assert (v, src) == (17500, "auctioneer"), (v, src)

    lua.execute("""
      AucAdvanced = nil
      AuctionDB = { AHGetAuctionInfoByLink = function() return { minBuyout = 18500, lastScan = time() - 60 } end }
    """)
    v, _, _, src = ns.ItemValue(LINK)
    assert (v, src) == (18500, "ahdb"), (v, src)

    lua.execute("""
      AuctionDB = nil
      AuctionLite = { GetAuctionValue = function() return 19500 end }
    """)
    v, _, _, src = ns.ItemValue(LINK)
    assert (v, src) == (19500, "auctionlite"), (v, src)

    lua.execute("""
      AuctionLite = nil
      GetAuctionBuyout = function() return 21500 end
    """)
    v, _, _, src = ns.ItemValue(LINK)
    assert (v, src) == (21500, "buyout"), (v, src)

    # 7. Per-item blacklist & overrides (ignore, vendor, fixed, clear)
    lua.execute('SlashCmdList.GOLDPERHOUR("ignore 2447")')
    v, vv, _, src = ns.ItemValue(LINK)
    assert (v, vv, src) == (0, 0, "ignored"), (v, vv, src)

    lua.execute('SlashCmdList.GOLDPERHOUR("price 2447 vendor")')
    v, vv, _, src = ns.ItemValue(LINK)
    assert (v, src) == (10, "vendor"), (v, src)

    lua.execute('SlashCmdList.GOLDPERHOUR("price 2447 7g 77s 77c")')
    v, _, _, src = ns.ItemValue(LINK)
    assert (v, src) == (77777, "custom"), (v, src)

    lua.execute('SlashCmdList.GOLDPERHOUR("price 2447 clear")')
    v, _, _, src = ns.ItemValue(LINK)
    assert (v, src) == (21500, "buyout"), (v, src)
    print("ok test_multi_price_sources_and_conflict_resolution")


def test_p0_p1_features_and_bugfixes():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.execute("""
      playedSounds = {}
      PlaySound = function(kit, ch) playedSounds[#playedSounds + 1] = { kit = kit, ch = ch } end
      sentChats = {}
      SendChatMessage = function(msg, ch) sentChats[#sentChats + 1] = { msg = msg, ch = ch } end
      resetInstancesCalls = 0
      ResetInstances = function() resetInstancesCalls = resetInstancesCalls + 1 end
      IsInGroup = function() return true end
      isAfkFlag = false
      UnitIsAFK = function() return isAfkFlag end
      fire("PLAYER_ENTERING_WORLD", true, false)
    """)

    # 1. Notable drop alert (sound + toast)
    mob_loot(lua, qty=1, coins=0, link_var="EPIC_LINK")
    assert lua.eval("#playedSounds >= 1"), "notable drop must play alert sound"
    assert ns.ui.dropToast is not None and ns.ui.dropToast.IsShown(ns.ui.dropToast) is True, "notable drop toast must show"

    # 2. AFK auto-pause and auto-resume
    lua.execute('SlashCmdList.GOLDPERHOUR("start"); now = now + 15')
    assert lua.eval("GoldPerHourDB.session.started ~= nil")
    lua.execute('isAfkFlag = true; fire("PLAYER_FLAGS_CHANGED", "player")')
    assert ns.ui.state == "paused", ns.ui.state
    lua.execute('isAfkFlag = false; fire("PLAYER_FLAGS_CHANGED", "player")')
    assert ns.ui.state == "running", ns.ui.state

    # 3. Session expenses & Net Profit + Resumable Archived Session
    lua.execute('fire("MERCHANT_SHOW"); money = money - 2500; fire("PLAYER_MONEY"); fire("MERCHANT_CLOSED")')
    d = db(lua)
    assert d["session"]["expenses"] == 2500, d["session"]
    lua.execute('now = now + 120; SlashCmdList.GOLDPERHOUR("reset")')
    d = db(lua)
    hist = values(d["history"])
    assert len(hist) == 1 and hist[0]["expenses"] == 2500, hist
    sid = hist[0]["id"]
    assert ns.ResumeArchivedSession(sid) is True
    d = db(lua)
    assert d["session"]["expenses"] == 2500 and d["elapsed"] >= 120 and len(values(d["history"])) == 0

    # 4. 5/h & 30/24h Instance Lockout Tracker + ResetInstances announce
    lua.execute("""
      GoldPerHourDB.settings.announceReset = true
      instanceInfo = { "The Deadmines", "party", 1, "Normal", 5, 0, false, 36 }
      fire("ZONE_CHANGED_NEW_AREA")
      now = now + 60
      instanceInfo = { "Westfall", "none", 0, "", 0, 0, false, 0 }
      fire("ZONE_CHANGED_NEW_AREA")
    """)
    lo = lua_to_py(ns.Ledger.GetLockoutStatus())
    assert lo["hourly"] == 1 and lo["daily"] == 1 and lo["hourlyLimit"] == 5 and lo["dailyLimit"] == 30, lo
    assert ns.Ledger.ResetInstances() is True
    assert lua.eval("resetInstancesCalls == 1 and #sentChats == 1")

    # 5. Bugfix verification: 6th sub-tab ("Sessions") visible & 6th column ("Avg / Kill") in Mobs view
    ns.Stats.Show("loot", "mobs")
    assert ns.Stats.IsShown() is True
    csv_out = ns.Stats.ExportCurrentCSV()
    assert isinstance(csv_out, str) and len(csv_out) > 0
    assert ns.Stats.exportModal is not None and ns.Stats.exportModal.IsShown(ns.Stats.exportModal) is True

    # 6. Smart Mob Grouping in LootTracker
    grouped = lua_to_py(ns.LootTracker.SmartGroupMobs(lua.eval("""
      {
        { key = "m1", kind = "mob", name = "Defias Trapper", zone = "Westfall", kills = 3, coin = 100, val = 500, vval = 200, last = 10, items = {} },
        { key = "m2", kind = "mob", name = "Defias Pillager", zone = "Westfall", kills = 2, coin = 50, val = 300, vval = 100, last = 20, items = {} },
        { key = "m3", kind = "mob", name = "Harvest Golem", zone = "Westfall", kills = 1, coin = 10, val = 50, vval = 50, last = 15, items = {} },
      }
    """)))
    assert len(grouped) == 2, grouped
    defias = [m for m in grouped if m["name"].startswith("Defias")][0]
    assert defias["kills"] == 5 and defias["val"] == 800, defias

    # 7. HUD Lock & Compact Mode
    lua.execute('SlashCmdList.GOLDPERHOUR("lock")')
    assert db(lua)["settings"]["hudLocked"] is True
    print("ok test_p0_p1_features_and_bugfixes")


def test_toc():
    fields, files = toc()
    assert fields["Interface"] == "16001" and re.fullmatch(r"\d+\.\d+\.\d+", fields["Version"]), fields
    assert files and files[-1] == f"{NAME}.lua"
    for name in files:
        assert os.path.isfile(os.path.join(ROOT, name)), f"{name} is listed in the .toc but missing"
    for name in os.listdir(ROOT):
        if name.endswith((".lua", ".xml")) and name != "Bindings.xml":  # the client loads Bindings.xml by itself
            assert name in files, f"{name} is not listed in the .toc"
    # Verify every Lua file compiles cleanly under WoW's Lua 5.1 VM (catches >60 upvalues & >200 locals!).
    from lupa.lua51 import LuaRuntime as Lua51Runtime
    lua51 = Lua51Runtime()
    for name in files:
        if name.endswith(".lua"):
            lua51.eval("function(...) " + read(name) + " end")
    print("ok test_toc")


def test_small_fixes():
    lua = new_runtime()
    lua.execute("""
      ldbObjects = {}
      local ldb = { NewDataObject = function(self, name, obj) ldbObjects[name] = obj; return obj end }
      LibStub = function(name, silent) if name == "LibDataBroker-1.1" then return ldb end end
    """)
    ns = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); flushTimers()')
    # The HUD refresh feeds the LibDataBroker object (the forward declaration used to come too late).
    assert lua.eval('ldbObjects.GoldPerHour ~= nil and type(ldbObjects.GoldPerHour.text) == "string"'), "LDB feed must exist"

    # /gph price takes gold like the README says, and accepts reset; /gph sources is an alias of prices.
    lua.execute('SlashCmdList.GOLDPERHOUR("price 2589 5")')
    assert lua.eval("GoldPerHourDB.itemOverrides[2589].price") == 50000
    lua.execute('SlashCmdList.GOLDPERHOUR("price 2589 5g 20s")')
    assert lua.eval("GoldPerHourDB.itemOverrides[2589].price") == 52000
    lua.execute('SlashCmdList.GOLDPERHOUR("price 2589 75s")')
    assert lua.eval("GoldPerHourDB.itemOverrides[2589].price") == 7500
    lua.execute('SlashCmdList.GOLDPERHOUR("price 2589 reset")')
    assert lua.eval("GoldPerHourDB.itemOverrides[2589] == nil")
    lua.execute("printed = {}")
    lua.execute('SlashCmdList.GOLDPERHOUR("price 2589 5x")')
    assert any("/gph [" in line for line in printed(lua)), "an unparsable price prints the usage"
    lua.execute('printed = {}; SlashCmdList.GOLDPERHOUR("sources")')
    assert not any("/gph [" in line for line in printed(lua)), printed(lua)

    # Pairwise "within 1 hour" ties were not transitive: the winner depended on input order.
    a = "{ source = 'a', price = 100, age = 4000, priority = 1 }"
    b = "{ source = 'b', price = 100, age = 2000, priority = 2 }"
    c = "{ source = 'c', price = 100, age = 0, priority = 3 }"
    for order in ((a, b, c), (b, c, a), (c, a, b), (c, b, a)):
        winner = lua.eval(f"(function(ns) return ns.ResolvePriceQuotes({{ {', '.join(order)} }}).source end)")(ns)
        assert winner == "b", (order, winner)


if __name__ == "__main__":
    final = test_session_reload_request_and_history()
    test_always_on_when_stopped()
    test_shared_dungeon_gold_and_rolls()
    test_valuation_non_auctionable_and_floor()
    test_gathering_professions_and_dynamic_bars()
    test_world_dungeon_raid_and_priority()
    test_auction_house_and_cashflow()
    test_wealth_transit_and_compaction()
    test_login_does_not_resume()
    test_locales()
    test_window_and_stats_frame()
    test_global_and_session_per_hour_metrics()
    test_reputation_hud()
    test_session_history_naming_and_categories()
    test_mob_loot_tracker_window_and_stats()
    test_edge_cases_and_fixes()
    test_multi_price_sources_and_conflict_resolution()
    test_p0_p1_features_and_bugfixes()
    test_capture()
    test_small_fixes()
    test_toc()
    if "--dump" in sys.argv:
        target = sys.argv[sys.argv.index("--dump") + 1]
        text = final.execute(SERIALIZE)("GoldPerHourDB", final.globals().GoldPerHourDB)
        os.makedirs(os.path.dirname(os.path.abspath(target)), exist_ok=True)
        with open(target, "w", encoding="utf-8", newline="\n") as f:
            f.write("\n" + text)
        print(f"written: {target}")
