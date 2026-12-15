# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for the lockpicking/opening categories, exploration XP, Ledger.Reconcile and Ledger.AhNetProfit.

    uv run tests/test_categories_ledger.py
"""

import os
import sys
import time as pytime

os.environ["TZ"] = "UTC"
pytime.tzset()

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_addon import db, load_addon, lua_to_py, new_runtime, values  # noqa: E402,F401
from test_data_fixes import started  # noqa: E402

# The shared stub's time() ignores its table argument; the reports need real day arithmetic.
REAL_TIME = "function time(t) if t then return os.time(t) end return 1763400000 + now end"


def runtime(locale="enUS"):
    lua = new_runtime(locale)
    lua.execute(REAL_TIME)
    return lua


def test_categories_are_registered_with_labels():
    ns = load_addon(runtime())
    cats = list(values(lua_to_py(ns.CATEGORIES)))
    assert "lockpicking" in cats and "opening" in cats, cats
    for cat in ("lockpicking", "opening"):
        meta = ns.CategoryMeta(cat)
        assert meta.icon and meta.color, cat
    for locale in ("enUS", "deDE"):
        n = load_addon(runtime(locale))
        assert n.L.lockpicking and n.L.opening and n.L.srcExplore, locale
    print("ok test_categories_are_registered_with_labels")


def loot_flow(lua, spell, source, from_item, link="ORE_LINK"):
    """Cast `spell` (or nothing) and loot one item whose source GUID starts with `source`."""
    lua.execute(f"""
      if {spell or 'nil'} then fire("UNIT_SPELLCAST_SENT", "player", nil, nil, {spell or 0}) end
      loot = {{ {{ link = {link}, qty = 1, guid = "{source}-0-1-2-3-4-8" }} }}
      fire("LOOT_READY"); fire("LOOT_OPENED", false, {str(from_item).lower()}); fire("LOOT_SLOT_CLEARED", 1)
      loot = {{}}; fire("LOOT_CLOSED")
    """)


def gold_of(spell, source, from_item, link="ORE_LINK"):
    lua = runtime()
    started(lua)
    loot_flow(lua, spell, source, from_item, link)
    return dict(db(lua)["gold"])


def test_pick_lock_and_clam_loot_categories():
    g = gold_of(1804, "Item", True)  # Pick Lock on a lockbox in the bags
    assert g.get("lockpicking", 0) > 0, g
    g = gold_of(None, "Item", True)  # a clam opened without any profession cast
    assert g.get("opening", 0) > 0 and g.get("treasure", 0) == 0, g
    g = gold_of(1804, "GameObject", False)  # picking a locked world chest
    assert g.get("lockpicking", 0) > 0, g
    g = gold_of(None, "GameObject", False, "EPIC_LINK")  # an unpicked chest stays treasure
    assert g.get("treasure", 0) > 0 and g.get("lockpicking", 0) == 0, g
    print("ok test_pick_lock_and_clam_loot_categories")


def test_exploration_xp_is_its_own_source():
    lua = runtime()
    started(lua)
    lua.execute("""
      if not _G.__xpDriven then
        _G.__xpDriven = true
        function UnitLevel() return 20 end
        function UnitXP() return xp end
        function UnitXPMax() return 5000 end
      end
      xp = 100
      fire("PLAYER_XP_UPDATE")
      fire("CHAT_MSG_SYSTEM", "Discovered Elwynn Forest: 300 experience gained")
      xp = xp + 300; fire("PLAYER_XP_UPDATE")
      xp = xp + 250; fire("PLAYER_XP_UPDATE")
      fire("UI_INFO_MESSAGE", 1, "Discovered Westfall: 250 experience gained")
      fire("CHAT_MSG_COMBAT_XP_GAIN", "Wolf dies, you gain 50 experience.")
      xp = xp + 50; fire("PLAYER_XP_UPDATE")
    """)
    src = dict(db(lua)["global"]["chars"]["Tester-Everlook"]["xpSources"])
    assert src.get("explore") == 550, src
    assert src.get("mob") == 50, src
    assert src.get("other", 0) == 0, src
    print("ok test_exploration_xp_is_its_own_source")


def test_reconcile_explains_the_wallet():
    lua = runtime()
    ns = started(lua)
    lua.execute("""
      now = now + 600
      money = money + 5000; fire("PLAYER_MONEY")   -- unclassified: booked as other
      now = now + 600
      money = money - 700; fire("PLAYER_MONEY")    -- unclassified expense
      now = now + 600
      fire("PLAYER_LOGOUT")
    """)
    t = lua.eval("time()")
    r = ns.Ledger.Reconcile(t - 3600, t)
    assert r["income"] == 5000 and r["expense"] == 700, dict(r)
    assert r["walletDelta"] == 4300, dict(r)
    assert r["unexplained"] == 0, dict(r)
    assert r["bySource"]["income"]["other"] == 5000
    # money the addon never saw (e.g. changed while the addon was off) shows up as unexplained
    lua.execute("now = now + 60; money = money + 1234")
    ns.Wealth.Record("login")  # a snapshot sees the wallet, but no PLAYER_MONEY event booked the change
    r = ns.Ledger.Reconcile(t - 3600, lua.eval("time()"))
    assert r["unexplained"] == 1234, dict(r)
    print("ok test_reconcile_explains_the_wallet")


def test_other_is_split_by_cause():
    lua = runtime()
    ns = started(lua)
    lua.execute("""
      Enum.PlayerInteractionType.BarbersChoice = 90
      Enum.PlayerInteractionType.StableMaster = 91
    """)
    ledger = ns.Ledger
    ledger.OnPlayerInteraction(90, True)
    lua.execute("now = now + 60; money = money - 300; fire('PLAYER_MONEY')")
    ledger.OnPlayerInteraction(90, False)
    ledger.OnPlayerInteraction(91, True)
    lua.execute("now = now + 60; money = money - 200; fire('PLAYER_MONEY')")
    ledger.OnPlayerInteraction(91, False)
    lua.execute("now = now + 60; money = money - 50; fire('PLAYER_MONEY')")
    t = lua.eval("time()")
    r = ledger.Reconcile(t - 3600, t)
    notes = dict(r["otherNotes"]["expense"])
    assert notes == {"barber": 300, "stable": 200, "unknown": 50}, notes
    print("ok test_other_is_split_by_cause")


def test_ah_net_profit():
    lua = runtime()
    ns = started(lua)
    # Seed one day the way the bookings leave it: two listings posted (deposits), one purchase, one sale mail.
    lua.execute(
        """
      local db = GoldPerHourDB
      local key = date("%Y-%m-%d", time())
      local d = db.daily[key] or {}
      d.cashflow = d.cashflow or { income = {}, expense = {} }
      d.cashflow.expense.ahDeposit = 1000
      d.cashflow.expense.ahBuy = 4000
      d.cashflow.income.ah = 9500 + 600
      d.ah = { sales = 1, gross = 10000, cut = 500, deposit = 600, net = 9500, buys = 1, buyTotal = 4000 }
      db.daily[key] = d
      db.ledger[#db.ledger + 1] = { t = time(), kind = "ah", dir = "in", amount = 10100, item = "Peacebloom",
        itemID = 2447, count = 20, gross = 10000, cut = 500, deposit = 600 }
      db.ledger[#db.ledger + 1] = { t = time(), kind = "ah", dir = "in", amount = 100, item = "Silverleaf",
        itemID = 765, count = 1, gross = 150, cut = 8, deposit = 0 }
    """
    )
    t = lua.eval("time()")
    r = ns.Ledger.AhNetProfit(t - 86400, t)
    total = dict(r["total"])
    # deposits paid 1000, returned 600 -> 400 lost; net = 9500 - 4000 - 400
    assert total["depositsLost"] == 400, total
    assert total["net"] == 9500 - 4000 - 400, total
    assert len(list(values(lua_to_py(r["days"])))) == 1
    items = [dict(i) for i in values(lua_to_py(r["items"]))]
    assert [i["name"] for i in items] == ["Peacebloom", "Silverleaf"], items
    assert items[0]["net"] == 9500 and items[0]["qty"] == 20, items[0]
    print("ok test_ah_net_profit")


def test_all_period_and_partial_history():
    lua = runtime()
    ns = started(lua)
    lua.execute("""
      now = now + 600
      money = money + 5000; fire("PLAYER_MONEY")
      local db = GoldPerHourDB
      local key = date("%Y-%m-%d", time())
      db.daily[key].ah = { sales = 1, gross = 100, cut = 5, deposit = 0, net = 95, buys = 0, buyTotal = 0 }
      db.daily[key].cashflow.income.ah = 95
    """)
    t = lua.eval("time()")
    # fromTs = 0 ("all") must clamp to the first saved day instead of walking days from 1970
    r = ns.Ledger.Reconcile(0, t)
    assert r["days"] == 1 and r["income"] >= 5000 and r["from"] > 86400 * 365, dict(r)
    a = ns.Ledger.AhNetProfit(0, t)
    assert len(list(values(lua_to_py(a["days"])))) == 1, dict(a)
    # a wealth history that starts days after the first booked day cannot explain it: partial, nothing unexplained
    lua.execute("""
      local h = GoldPerHourDB.wealth.accountHistory
      for i = #h, 1, -1 do h[i] = nil end
      h[1] = { time() + 3 * 86400, 123456 }
    """)
    r = ns.Ledger.Reconcile(0, t + 3 * 86400)
    assert r["partial"] is True and r["unexplained"] is None and r["walletDelta"] is None, dict(r)
    print("ok test_all_period_and_partial_history")


def test_ah_deposit_refund_across_days():
    lua = runtime()
    ns = started(lua)
    lua.execute("""
      local db = GoldPerHourDB
      local day = 86400
      local t = time()
      local k1, k2 = date("%Y-%m-%d", t - day), date("%Y-%m-%d", t)
      db.daily[k1] = { cashflow = { income = {}, expense = { ahDeposit = 1000 } }, ah = { sales = 0, buys = 0 } }
      -- the sale (and its deposit refund) lands on the next day
      db.daily[k2] = { cashflow = { income = { ah = 5600 }, expense = {} },
        ah = { sales = 1, gross = 6000, cut = 300, deposit = 1000, net = 5700, buys = 0, buyTotal = 0 } }
      db.ahPending = { ["A-R"] = { listedCount = 3, listedCopper = 4000 }, ["B-R"] = { listedCount = 1, listedCopper = 500 } }
    """)
    t = lua.eval("time()")
    r = ns.Ledger.AhNetProfit(t - 2 * 86400, t)
    days = [dict(d) for d in values(lua_to_py(r["days"]))]
    assert len(days) == 2, days
    assert sum(d["depositsLost"] for d in days) == 0, days
    assert any(d["depositsLost"] < 0 for d in days), days  # the refund shows signed on the later day
    total = dict(r["total"])
    assert total["depositsLost"] == 0 and total["net"] == total["salesNet"] - total["purchases"], total
    al = dict(r["activeListings"])
    assert al["count"] == 4 and al["copper"] == 4500, al
    print("ok test_ah_deposit_refund_across_days")


def test_explore_dedupe_and_late_message_buckets():
    lua = runtime()
    started(lua)
    lua.execute("""
      function UnitLevel() return 20 end
      function UnitXP() return xp end
      function UnitXPMax() return 5000 end
      xp = 100
      fire("PLAYER_XP_UPDATE")
      xp = xp + 300; fire("PLAYER_XP_UPDATE")           -- booked as other first ...
      fire("CHAT_MSG_SYSTEM", "Discovered Elwynn Forest: 300 experience gained")  -- ... then the message arrives
      fire("UI_INFO_MESSAGE", 1, "Discovered Elwynn Forest: 300 experience gained") -- double delivery
      xp = xp + 70; fire("PLAYER_XP_UPDATE")            -- unrelated "other" gain of a different size
    """)
    src = dict(db(lua)["global"]["chars"]["Tester-Everlook"]["xpSources"])
    assert src.get("explore") == 300 and src.get("other") == 70, src
    # the amount is the capture of the %d, even when another number precedes it
    ns = load_addon(runtime())
    assert ns.Metrics.ExploreAmount("Discovered Zone 5: 42 experience gained") == 42
    print("ok test_explore_dedupe_and_late_message_buckets")


def test_respec_fee_and_context_reset():
    lua = runtime()
    ns = started(lua)
    ledger = ns.Ledger
    ledger.OnPlayerInteraction(None, True)  # a nil interaction type must not error
    lua.execute("fire('CONFIRM_TALENT_WIPE', 4000, 1)")
    lua.execute("now = now + 5; money = money - 4000; fire('PLAYER_MONEY')")
    t = lua.eval("time()")
    r = ledger.Reconcile(t - 3600, t)
    notes = dict(r["otherNotes"]["expense"])
    assert notes == {"respec": 4000}, notes
    # contexts opened by events are forgotten on a loading screen
    lua.execute("fire('BARBER_SHOP_OPEN')")
    lua.execute("fire('PLAYER_ENTERING_WORLD', false, false)")
    lua.execute("now = now + 60; money = money - 10; fire('PLAYER_MONEY')")
    r = ledger.Reconcile(t - 3600, lua.eval("time()"))
    notes = dict(r["otherNotes"]["expense"])
    assert notes.get("barber") is None and notes.get("unknown") == 10, notes
    print("ok test_respec_fee_and_context_reset")


def test_lockpick_defers_to_instance():
    lua = runtime()
    started(lua)
    lua.execute('instanceInfo = { "The Deadmines", "party", 1, "Normal", 5, 0, false, 36 }')
    loot_flow(lua, 1804, "GameObject", False, "EPIC_LINK")
    g = dict(db(lua)["gold"])
    assert g.get("lockpicking", 0) == 0 and g.get("dungeon", 0) > 0, g
    print("ok test_lockpick_defers_to_instance")


if __name__ == "__main__":
    test_categories_are_registered_with_labels()
    test_pick_lock_and_clam_loot_categories()
    test_exploration_xp_is_its_own_source()
    test_reconcile_explains_the_wallet()
    test_other_is_split_by_cause()
    test_ah_net_profit()
    test_all_period_and_partial_history()
    test_ah_deposit_refund_across_days()
    test_explore_dedupe_and_late_message_buckets()
    test_respec_fee_and_context_reset()
    test_lockpick_defers_to_instance()
    print("all ok")
