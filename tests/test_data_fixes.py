# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Regression tests for the data layer (Ledger, Metrics, Valuation, Wealth, Categories), group/dungeon focus.

    uv run tests/test_data_fixes.py
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_addon import BOP_LINK, LINK, db, lua_to_py, load_addon, new_runtime, values  # noqa: E402,F401

ENTER_DUNGEON = """
  inGroup = true
  zone = "Deadmines"
  instanceInfo = { "The Deadmines", "party", 1, "Normal", 5, 0, false, 36 }
  fire("ZONE_CHANGED_NEW_AREA")
"""
LEAVE_DUNGEON = """
  instanceInfo = { "Westfall", "none", 0, "", 0, 0, false, 0 }
  fire("ZONE_CHANGED_NEW_AREA")
"""


def started(lua):
    load = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')
    return load


def test_split_gold_money_event_first():
    """PLAYER_MONEY can arrive before the "Your share" chat line: the coin must be booked once, as loot."""
    lua = new_runtime()
    started(lua)
    lua.execute(ENTER_DUNGEON)
    lua.execute("""
      now = now + 45
      money = money + 21005; fire("PLAYER_MONEY")
      fire("CHAT_MSG_MONEY", "Your share of the loot is 2 Gold, 10 Silver, 5 Copper.")
    """)
    d = db(lua)
    assert d["coin"]["dungeon"] == 21005, d["coin"]
    day = next(iter(d["daily"].values()))
    assert day["cashflow"]["income"].get("other", 0) == 0, day["cashflow"]
    assert not [e for e in values(d["ledger"]) if e["kind"] == "other"], d["ledger"]
    # Another player's share never shows up as ours: no chat line and no PLAYER_MONEY means nothing is credited.
    lua.execute('fire("CHAT_MSG_LOOT", "Someone receives loot: " .. LINK)')
    assert db(lua)["coin"]["dungeon"] == 21005
    print("ok test_split_gold_money_event_first")


def test_honor_sources_counted_once():
    lua = new_runtime()
    started(lua)
    lua.execute("""
      pvpHK = 1; currencies[1792] = 250
      fire("CURRENCY_DISPLAY_UPDATE", 1792, 250, 250)
      fire("CHAT_MSG_COMBAT_HONOR_GAIN", "Enemy dies, honorable kill Rank: Scout (Estimated Honor Points: 250)")
    """)
    g = db(lua)["global"]["chars"]["Tester-Everlook"]
    assert g["honor"] == 250 and g["hk"] == 1, g
    # A second identical award right after the first is a new kill, not a duplicate.
    lua.execute("""
      pvpHK = 2; currencies[1792] = 500
      fire("CURRENCY_DISPLAY_UPDATE", 1792, 500, 250)
      fire("CHAT_MSG_COMBAT_HONOR_GAIN", "Enemy dies, honorable kill Rank: Scout (Estimated Honor Points: 250)")
    """)
    g = db(lua)["global"]["chars"]["Tester-Everlook"]
    assert g["honor"] == 500 and g["hk"] == 2, g
    # An unknown message must not be guessed into honor.
    lua.execute('fire("CHAT_MSG_COMBAT_HONOR_GAIN", "Your rank is now 7 of 14")')
    assert db(lua)["global"]["chars"]["Tester-Everlook"]["honor"] == 500
    print("ok test_honor_sources_counted_once")


def test_reputation_two_chat_one_api():
    lua = new_runtime()
    started(lua)
    lua.execute("""
      local base = factions[1].currentStanding
      fire("CHAT_MSG_COMBAT_FACTION_CHANGE", "Reputation with Argent Dawn increased by 5.")
      fire("CHAT_MSG_COMBAT_FACTION_CHANGE", "Reputation with Argent Dawn increased by 5.")
      factions[1].currentStanding = base + 10
      fire("UPDATE_FACTION")
    """)
    g = db(lua)["global"]["chars"]["Tester-Everlook"]
    assert g["rep"] == 10 and g["repFactions"][529]["gained"] == 10, g["repFactions"]
    # API first, chat second.
    lua.execute("""
      factions[1].currentStanding = factions[1].currentStanding + 7
      fire("UPDATE_FACTION")
      fire("CHAT_MSG_COMBAT_FACTION_CHANGE", "Reputation with Argent Dawn increased by 7.")
    """)
    assert db(lua)["global"]["chars"]["Tester-Everlook"]["rep"] == 17
    print("ok test_reputation_two_chat_one_api")


def test_lockouts_dedupe_reentry():
    lua = new_runtime()
    ns = started(lua)
    status_of = lua.eval("function(ns) return ns.Ledger.GetLockoutStatus() end")
    lua.execute(ENTER_DUNGEON)
    lua.execute("now = now + 60")
    lua.execute(LEAVE_DUNGEON)
    lua.execute("now = now + 60")
    lua.execute(ENTER_DUNGEON)  # wipe run: back into the same instance
    assert lua_to_py(status_of(ns))["hourly"] == 1
    # After a reset the same dungeon counts again.
    lua.execute(LEAVE_DUNGEON)
    lua.execute("now = now + 30; ResetInstances = function() end")
    lua.eval("function(ns) ns.Ledger.ResetInstances() end")(ns)
    lua.execute("now = now + 30")
    lua.execute(ENTER_DUNGEON)
    assert lua_to_py(status_of(ns))["hourly"] == 2
    print("ok test_lockouts_dedupe_reentry")


def test_run_after_offline_gap_is_split():
    lua = new_runtime()
    started(lua)
    lua.execute(ENTER_DUNGEON)
    lua.execute("""
      now = now + 120
      fire("CHAT_MSG_MONEY", "Your share of the loot is 1 Gold.")
      money = money + 10000; fire("PLAYER_MONEY")
      -- Logged out inside the dungeon and logged back in hours later.
      now = now + 5 * 3600
      fire("PLAYER_ENTERING_WORLD", false, false)
    """)
    d = db(lua)
    runs = values(d["runs"])
    assert len(runs) == 1 and runs[0]["elapsed"] <= 125, runs
    assert d["activeRun"]["coin"] == 0, d["activeRun"]
    print("ok test_run_after_offline_gap_is_split")


def test_run_continues_after_short_reload():
    lua = new_runtime()
    started(lua)
    lua.execute(ENTER_DUNGEON)
    lua.execute("""
      now = now + 120
      fire("CHAT_MSG_MONEY", "Your share of the loot is 1 Gold.")
      money = money + 10000; fire("PLAYER_MONEY")
      now = now + 40
      fire("PLAYER_ENTERING_WORLD", false, true)
    """)
    d = db(lua)
    assert len(values(d["runs"])) == 0 and d["activeRun"]["coin"] == 10000, d
    print("ok test_run_continues_after_short_reload")


def test_mail_mismatch_is_not_a_sale():
    lua = new_runtime()
    started(lua)
    lua.execute("""
      fire("MAIL_SHOW")
      inbox = { { sender = "Auction House", subject = "Auction successful: Peacebloom", money = 9500,
        invoiceType = "seller", itemName = "Peacebloom", playerName = "Alice",
        bid = 10000, deposit = 0, consignment = 500, count = 10 } }
      TakeInboxMoney(1)
      money = money + 777; fire("PLAYER_MONEY")
    """)
    day = next(iter(db(lua)["daily"].values()))
    assert day["ah"].get("sales", 0) == 0, day["ah"]
    assert day["cashflow"]["income"].get("mail") == 777, day["cashflow"]
    print("ok test_mail_mismatch_is_not_a_sale")


def test_mail_batched_payouts():
    lua = new_runtime()
    started(lua)
    lua.execute("""
      fire("MAIL_SHOW")
      inbox = {
        { sender = "Auction House", subject = "Auction successful: Peacebloom", money = 950,
          invoiceType = "seller", itemName = "Peacebloom", playerName = "Alice", bid = 1000, deposit = 0, consignment = 50 },
        { sender = "Auction House", subject = "Auction successful: Peacebloom", money = 1900,
          invoiceType = "seller", itemName = "Peacebloom", playerName = "Bob", bid = 2000, deposit = 0, consignment = 100 },
      }
      TakeInboxMoney(1); TakeInboxMoney(2)
      money = money + 2850; fire("PLAYER_MONEY")
    """)
    day = next(iter(db(lua)["daily"].values()))
    assert day["ah"]["sales"] == 2 and day["ah"]["gross"] == 3000 and day["ah"]["net"] == 2850, day["ah"]
    assert day["cashflow"]["income"]["ah"] == 2850, day["cashflow"]
    print("ok test_mail_batched_payouts")


def test_sold_mail_without_invoice_uses_subject():
    lua = new_runtime()
    started(lua)
    lua.execute("""
      AUCTION_SOLD_MAIL_SUBJECT = "Auction successful: %s"
      fire("MAIL_SHOW")
      inbox = { { sender = "Auction House", subject = "Auction successful: Peacebloom", money = 4750 } }
      TakeInboxMoney(1)
      money = money + 4750; fire("PLAYER_MONEY")
    """)
    day = next(iter(db(lua)["daily"].values()))
    assert day["ah"]["sales"] == 1 and day["cashflow"]["income"]["ah"] == 4750, day
    print("ok test_sold_mail_without_invoice_uses_subject")


def test_ah_purchase_after_post_is_a_purchase():
    lua = new_runtime()
    lua.execute("C_AuctionHouse.PlaceBid = function() end")  # defined before the addon installs its hooks
    started(lua)
    lua.execute("""
      fire("AUCTION_HOUSE_SHOW")
      fire("AUCTION_HOUSE_AUCTION_CREATED")
      C_AuctionHouse.PlaceBid()
      money = money - 5000; fire("PLAYER_MONEY")
    """)
    day = next(iter(db(lua)["daily"].values()))
    assert day["cashflow"]["expense"].get("ahBuy") == 5000, day["cashflow"]
    print("ok test_ah_purchase_after_post_is_a_purchase")


def test_owned_auction_price_for_non_commodities():
    lua = new_runtime()
    ns = started(lua)
    lua.execute("""
      C_AuctionHouse.GetItemKeyInfo = function(key) return { itemName = "Sword", isCommodity = false } end
      ownedAuctions = { { itemKey = { itemID = 9905 }, quantity = 3, buyoutAmount = 9000, status = 0 } }
    """)
    lua.eval("function(ns) ns.Ledger.ScanOwnedAuctions() end")(ns)
    pending = next(iter(db(lua)["ahPending"].values()))
    assert pending["listedCopper"] == 9000, pending
    print("ok test_owned_auction_price_for_non_commodities")


def test_ring_caps():
    lua = new_runtime()
    ns = started(lua)
    lua.execute("""
      for i = 1, 1500 do
        GoldPerHourDB.ledger[#GoldPerHourDB.ledger + 1] = { t = i, kind = "other", dir = "in", amount = 1 }
      end
    """)
    lua.eval("function(ns) ns.Ledger.Init(GoldPerHourDB) end")(ns)
    assert len(values(db(lua)["ledger"])) == 1000
    # Live inserts overshoot by a bounded slack only.
    lua.execute("""
      for i = 1, 400 do money = money + 1; fire("PLAYER_MONEY") end
    """)
    assert len(values(db(lua)["ledger"])) <= 1000 + 100
    print("ok test_ring_caps")


def test_run_items_capped():
    lua = new_runtime()
    started(lua)
    lua.execute(ENTER_DUNGEON)
    lua.execute("""
      now = now + 600
      for i = 1, 40 do
        GoldPerHourDB.activeRun.items[i] = { id = i, name = "Item" .. i, count = 1, value = i * 10, vendorValue = 1 }
      end
      GoldPerHourDB.activeRun.lootValue = 1000
    """ + LEAVE_DUNGEON)
    runs = values(db(lua)["runs"])
    assert len(runs) == 1 and len(values(runs[0]["items"])) == 25 and runs[0]["itemsTrimmed"] == 15, runs[0]
    assert values(runs[0]["items"])[0]["id"] == 40
    print("ok test_run_items_capped")


def test_wealth_forget_character():
    lua = new_runtime()
    ns = started(lua)
    lua.execute("""
      local w = GoldPerHourDB.wealth
      w.chars["Gone-Everlook"] = { name = "Gone", realm = "Everlook", money = 5000, history = {} }
      w.transit[#w.transit + 1] = { id = 99, from = "Gone-Everlook", to = "Tester-Everlook", amount = 100, sentAt = time() }
    """)
    forget = lua.eval("function(ns, k) return ns.Wealth.ForgetCharacter(k) end")
    assert forget(ns, "Tester-Everlook") is False, "the current character cannot be forgotten"
    assert forget(ns, "Gone-Everlook") is True
    w = db(lua)["wealth"]
    assert "Gone-Everlook" not in w["chars"] and not values(w["transit"]), w
    print("ok test_wealth_forget_character")


def test_wealth_find_own_char_other_realm_and_apostrophe():
    lua = new_runtime()
    ns = started(lua)
    lua.execute("""
      GoldPerHourDB.wealth.chars["Zed-Pozzo dell'Eternita"] = { name = "Zed", realm = "Pozzo dell'Eternita", money = 1, history = {} }
    """)
    find = lua.eval("function(ns, r) return ns.Wealth.FindOwnChar(r) end")
    # A bare name on another realm is NOT an alt unless the realm is connected or a transfer is open.
    assert find(ns, "Zed") is None
    assert find(ns, "Zed-PozzodellEternita") == "Zed-Pozzo dell'Eternita"
    lua.execute("C_AutoComplete = { GetAutoCompleteRealms = function() return { \"Pozzo dell'Eternita\" } end }")
    assert find(ns, "Zed") == "Zed-Pozzo dell'Eternita"
    lua.execute("C_AutoComplete = nil")
    assert find(ns, "Zed") is None
    lua.execute("GoldPerHourDB.wealth.transit[1] = { id = 5, from = \"Tester-Everlook\", to = \"Zed-Pozzo dell'Eternita\", amount = 1, sentAt = time() }")
    assert find(ns, "Zed") == "Zed-Pozzo dell'Eternita"
    print("ok test_wealth_find_own_char_other_realm_and_apostrophe")


def test_wealth_fine_tier_thinning():
    lua = new_runtime()
    ns = started(lua)
    thin = lua.eval("""function(ns)
      local nowTs = time()
      local pts = {}
      for i = 0, 719 do pts[#pts + 1] = { nowTs - 3 * 86400 + i * 60, 1000 + i } end  -- 3 days, one point a minute
      return #ns.Wealth.CompactHistory(pts, nowTs)
    end""")(ns)
    assert thin < 720 / 5, thin
    print("ok test_wealth_fine_tier_thinning")


def test_format_to_pattern_and_shared_helpers():
    lua = new_runtime()
    ns = started(lua)
    fn = lua.eval("function(ns, f, loose) return ns.FormatToPattern(f, loose) end")
    assert fn(ns, "%s has %d points", False) == "^(.+) has (%d+) points$"
    assert fn(ns, "%2$s of %1$s", False) == "^(.+) of (.+)$"
    assert fn(ns, "%d Gold", True) == "(%d+) Gold"
    assert fn(ns, "", False) is None
    assert lua.eval("function(ns) return ns.Epoch() == time() end")(ns)
    print("ok test_format_to_pattern_and_shared_helpers")


def test_missing_price_source_warns_once():
    lua = new_runtime()
    ns = started(lua)
    lua.execute('printed = {}; Auctionator = nil; GoldPerHourDB.settings.priceSource = "tsm"')
    price = lua.eval("function(ns, l) local a = ns.AuctionPrice(l) local b = ns.AuctionPrice(l) return a end")
    price(ns, LINK)
    lines = [p for p in values(lua_to_py(lua.globals().printed)) if "not loaded" in p]
    assert len(lines) == 1, lines
    print("ok test_missing_price_source_warns_once")


def test_global_elapsed_excludes_afk():
    lua = new_runtime()
    ns = started(lua)
    lua.execute("now = now + 60; tick(); isAFK = true; now = now + 300; tick(); isAFK = false; now = now + 60; tick()")
    elapsed = lua.eval("function(ns) return ns.Metrics.GlobalElapsed() end")(ns)
    assert 100 <= elapsed <= 130, elapsed
    print("ok test_global_elapsed_excludes_afk")


def test_gather_spell_map_stops_retrying():
    lua = new_runtime()
    ns = started(lua)
    lua.execute("""
      calls = 0
      local real = C_Spell.GetSpellName
      C_Spell.GetSpellName = function(id) calls = calls + 1; return nil end
    """)
    for _ in range(30):
        lua.execute("fire('UNIT_SPELLCAST_SENT', 'player', nil, nil, 123456)")
    assert lua.globals().calls < 100, lua.globals().calls
    print("ok test_gather_spell_map_stops_retrying")


if __name__ == "__main__":
    test_split_gold_money_event_first()
    test_honor_sources_counted_once()
    test_reputation_two_chat_one_api()
    test_lockouts_dedupe_reentry()
    test_run_after_offline_gap_is_split()
    test_run_continues_after_short_reload()
    test_mail_mismatch_is_not_a_sale()
    test_mail_batched_payouts()
    test_sold_mail_without_invoice_uses_subject()
    test_ah_purchase_after_post_is_a_purchase()
    test_owned_auction_price_for_non_commodities()
    test_ring_caps()
    test_run_items_capped()
    test_wealth_forget_character()
    test_wealth_find_own_char_other_realm_and_apostrophe()
    test_wealth_fine_tier_thinning()
    test_format_to_pattern_and_shared_helpers()
    test_missing_price_source_warns_once()
    test_global_elapsed_excludes_afk()
    test_gather_spell_map_stops_retrying()
