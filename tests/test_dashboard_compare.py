# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for the dashboard comparisons: period change in the Overview strip, gold per hour by farm zone, AH net
profit and the cashflow reconciliation line.

    uv run tests/test_dashboard_compare.py

Reuses the stubbed WoW API of test_addon.py. ns.Ledger.AhNetProfit and ns.Ledger.Reconcile are stubbed here
because they are provided by the Ledger separately.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from test_addon import load_addon, new_runtime  # noqa: E402

DAY_OF = "GoldPerHourDB.daily[NS.Ledger.DayKey(time() - %d * 86400)]"


def start():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua, ns


def seed_day(lua, back, body):
    """Writes GoldPerHourDB.daily for the day `back` days ago."""
    lua.execute(f"GoldPerHourDB.daily[NS.Ledger.DayKey(time() - {back} * 86400)] = {body}")


def texts(ns, count=12):
    out = []
    for i in range(1, count + 1):
        row = ns.statsUi.rows[i]
        if row is None or not row.shown:
            break
        out.append(" | ".join(str(row.cols[c].text) for c in (1, 2, 3, 4, 5) if row.cols[c] is not None))
    return out


def test_delta_text():
    lua, ns = start()
    delta = lambda cur, prev: lua.eval("function(c, p) return NS.StatsUI.DeltaText(c, p) end")(cur, prev)  # noqa: E731
    assert "+50%" in delta(150, 100)
    assert "-50%" in delta(50, 100)
    assert "4ce64c" in delta(150, 100) and "f05454" in delta(50, 100)
    assert delta(10, 0) is None and delta(0, 0) is None and delta(None, 5) is None
    assert "±0%" in delta(1000, 1001)
    assert "+200%" in delta(100, -100)  # a loss turning into a profit is an increase
    assert ">+999%" in delta(100000, 100) and ">-999%" in delta(-100000, 100)
    print("ok test_delta_text")


def test_overview_change_against_previous_period():
    lua, ns = start()
    import re

    # Default period is 7d: the last 7 days against the 7 days before, the earlier one scaled to the part of the
    # current period that has passed (scale 0.875..1). Loot of 1000 now, 500 before: about +100..+129 %.
    seed_day(lua, 14, "{}")  # the history reaches back far enough to cover the previous window
    seed_day(lua, 1, "{ loot = { herbalism = { v = 1000, vv = 10 } }, cashflow = { income = { loot = 3000 }, expense = { repair = 1000 } } }")
    seed_day(lua, 8, "{ loot = { herbalism = { v = 500, vv = 5 } }, cashflow = { income = { loot = 1000 }, expense = { repair = 500 } } }")
    lua.execute("NS.Stats.Show('overview')")
    k = ns.statsUi.kpis
    assert re.search(r"\+1[0-2]\d%", str(k[2].delta.text)), k[2].delta.text
    assert "the 7 days before" in str(k[2].subText), k[2].subText
    # net: 2000 against 500 (scaled) -> about +300..+357 %
    assert re.search(r"\+3[0-5]\d%", str(k[3].delta.text)), k[3].delta.text
    # no AH data on either side: nothing to compare, no change text
    assert "%" not in str(k[4].delta.text), k[4].delta.text
    # the previous period is [14d, 7d): data from today and from 20 days ago do not leak into it
    seed_day(lua, 0, "{ loot = { herbalism = { v = 9000 } } }")
    seed_day(lua, 20, "{ loot = { herbalism = { v = 9000 } } }")
    lua.execute("NS.Stats.Show('overview')")
    assert not re.search(r"\+1[0-2]\d%", str(k[2].delta.text)) and "%" in str(k[2].delta.text)
    # a previous window that starts before the first saved day is incomplete: no change text
    lua.execute("for k in pairs(GoldPerHourDB.daily) do GoldPerHourDB.daily[k] = nil end")
    seed_day(lua, 8, "{ loot = { herbalism = { v = 500 } } }")
    seed_day(lua, 1, "{ loot = { herbalism = { v = 1000 } } }")
    lua.execute("NS.Stats.Show('overview')")
    assert "%" not in str(k[2].delta.text), k[2].delta.text
    # a quiet previous period gives no change text either
    seed_day(lua, 14, "{}")
    lua.execute("GoldPerHourDB.daily[NS.Ledger.DayKey(time() - 8 * 86400)] = nil")
    lua.execute("NS.Stats.Show('overview')")
    assert "%" not in str(k[2].delta.text), k[2].delta.text
    print("ok test_overview_change_against_previous_period")


def test_farm_zones_sorted_by_gold_per_hour():
    lua, ns = start()
    seed_day(
        lua,
        1,
        "{ zones = { Slow = { v = 500000, c = 0, t = 36000 }, Fast = { v = 100000, c = 0, t = 3600 },"
        " Short = { v = 900000, c = 0, t = 30 } } }",
    )
    lua.execute("NS.Stats.Show('loot', 'zones')")
    rows = texts(ns)
    order = [r.split(" | ")[0] for r in rows]
    # Fast = 100000/h, Slow = 50000/h, Short has no rate (< 1 minute) and follows by gold.
    assert order[:3] == ["Fast", "Slow", "Short"], order
    print("ok test_farm_zones_sorted_by_gold_per_hour")


def test_ah_profit_view_fallback_and_ledger_override():
    lua, ns = start()
    lua.execute("NS.Ledger.AhNetProfit = nil")
    seed_day(lua, 1, "{ ah = { sales = 2, net = 50000, buys = 1, buyTotal = 20000 } }")
    day = str(lua.eval("NS.Ledger.DayKey(time() - 86400)"))
    lua.execute("NS.Stats.Show('ah', 'profit')")
    rows = texts(ns)
    assert any("Per day" in r for r in rows), rows
    assert any(day in r for r in rows), rows
    # Costs (buyTotal) come from the same day
    assert any("2" in r.split(" | ")[1] for r in rows if day in r), rows

    lua.execute(
        """NS.Ledger.AhNetProfit = function(from, to)
             return { days = { { day = '2099-01-01', sales = 7, salesNet = 70000, purchases = 100, depositsLost = 0,
                                 net = 69900 } }, items = {}, total = {} }
           end"""
    )
    lua.execute("NS.Stats.Show('ah', 'profit')")
    rows = texts(ns)
    assert any("2099-01-01" in r for r in rows), rows
    assert not any(day in r for r in rows), rows
    # a broken Ledger result never breaks the dashboard
    lua.execute("NS.Ledger.AhNetProfit = function() error('boom') end")
    lua.execute("NS.Stats.Show('ah', 'profit')")
    assert any(day in r for r in texts(ns))
    print("ok test_ah_profit_view_fallback_and_ledger_override")


def test_ah_profit_item_rows_and_partial_note():
    lua, ns = start()
    lua.execute(
        """NS.Ledger.AhNetProfit = function(from, to)
             return { days = {}, items = { { itemID = 1, name = 'Linen Cloth', sales = 3, qty = 30, gross = 9000, cut = 450, net = 8550 } },
                      total = {}, itemsPartial = true }
           end"""
    )
    lua.execute("NS.Stats.Show('ah', 'profit')")
    rows = texts(ns)
    assert any("Linen Cloth" in r for r in rows), rows
    assert any("Revenue per item" in r for r in rows), rows
    print("ok test_ah_profit_item_rows_and_partial_note")


def test_cashflow_reconciliation_kpi():
    lua, ns = start()
    seed_day(lua, 1, "{ cashflow = { income = { loot = 3000 }, expense = { repair = 1000 } } }")
    lua.execute("NS.Ledger.Reconcile = nil")
    lua.execute("NS.Stats.Show('cashflow')")
    assert ns.statsUi.kpis[4].shown is False
    lua.execute("NS.Ledger.Reconcile = function(from, to) return { income = 3000, expense = 1000, walletDelta = 2000, unexplained = 0 } end")
    lua.execute("NS.Stats.Show('cashflow')")
    k4 = ns.statsUi.kpis[4]
    assert k4.shown is True and str(k4.title.text) == "Unexplained", (k4.shown, k4.title.text)
    assert "Indicator-Green" in str(k4.value.text)  # within tolerance: green dot
    lua.execute("NS.Ledger.Reconcile = function() return { income = 3000, expense = 1000, walletDelta = 500000, unexplained = 498000 } end")
    lua.execute("NS.Stats.Show('cashflow')")
    assert "Indicator-Yellow" in str(ns.statsUi.kpis[4].value.text)  # a large remainder: amber dot
    # the window predates the first wealth point: no remainder, no KPI
    lua.execute("NS.Ledger.Reconcile = function() return { partial = true, income = 3000, expense = 1000 } end")
    lua.execute("NS.Stats.Show('cashflow')")
    assert ns.statsUi.kpis[4].shown is False
    lua.execute("NS.Ledger.Reconcile = function() error('boom') end")
    lua.execute("NS.Stats.Show('cashflow')")
    assert ns.statsUi.kpis[4].shown is False
    print("ok test_cashflow_reconciliation_kpi")


def test_new_keys_in_both_languages():
    lua, ns = start()
    keys = ["cmpYesterday", "cmpPrev7d", "cmpPrev30d", "cmpHelp", "subAhProfit", "statsRevenue", "statsCosts",
            "statsProfit", "secAhPerDay", "secAhPerItem", "cfUnexplained", "cfReconcileHelp", "emptyAhProfit"]
    for lang in ("en", "de"):
        lua.execute(f'GoldPerHourDB.settings.language = "{lang}"; NS.ApplyLanguage()')
        for key in keys:
            assert lua.eval(f"NS.L.{key}") not in (None, ""), (lang, key)
    assert lua.eval("NS.L.cmpYesterday") == "gestern"
    print("ok test_new_keys_in_both_languages")


if __name__ == "__main__":
    test_delta_text()
    test_overview_change_against_previous_period()
    test_farm_zones_sorted_by_gold_per_hour()
    test_ah_profit_view_fallback_and_ledger_override()
    test_ah_profit_item_rows_and_partial_note()
    test_cashflow_reconciliation_kpi()
    test_new_keys_in_both_languages()
    print("all ok")
