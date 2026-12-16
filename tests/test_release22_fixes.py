# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Regression tests for the fixes of the 0.22.0 review pass: the HUD bar order with Cash and Rep, archived session
rates, German money sorting, the Cash click target, German smart grouping, the tracker feed icons, object card
names, the popup menu in combat, and secret values checked before every comparison.

    uv run tests/test_release22_fixes.py

Reuses the stubbed WoW API of test_addon.py. All data is synthetic.
"""

import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import db, load_addon, lua_to_py, mob_loot, new_runtime, values  # noqa: E402


def fresh(locale="enUS"):
    lua = new_runtime(locale)
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.globals().UI = ns.ui
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua, ns


def test_rep_expands_while_the_cash_bar_shows():
    lua, ns = fresh()
    lua.execute("""
      SlashCmdList.GOLDPERHOUR("start")
      factions[1].currentStanding = 4300
      fire("UPDATE_FACTION")
      now = now + 5; fire("MERCHANT_SHOW"); money = money + 2500; fire("PLAYER_MONEY"); fire("MERCHANT_CLOSED")
      now = now + 5; flushTimers(); NS.RefreshHUD()
    """)
    active = values(lua_to_py(ns.ui.visibleMetricBars))
    assert "cash" in active and active[-1] == "rep", active
    lua.execute("""
      local bar = UI.metricBars.rep
      bar.scripts.OnMouseDown(bar, "LeftButton")
      bar.scripts.OnMouseUp(bar, "LeftButton")
    """)
    row = ns.ui.metricBars[1]
    assert row is not None and row.shown, "faction rows must be drawn below the rep bar"
    print("ok test_rep_expands_while_the_cash_bar_shows")


def test_archived_session_rates_do_not_show_live_expenses():
    lua, ns = fresh()
    lua.execute("""
      GoldPerHourDB.session.expenses = 777700
      GoldPerHourDB.history = { { id = 5, started = time() - 7200, archived = time() - 3600, elapsed = 3600,
        gold = { herbalism = 500000 }, coin = {}, items = {} } }
      NS.Stats.ShowSessionRates("gold")
      NS.Stats.Show("loot", "sessions")
      NS.statsUi.rows[1].scripts.OnClick(NS.statsUi.rows[1], "LeftButton")
      NS.statsUi.sessionBtns.graphs.scripts.OnClick(NS.statsUi.sessionBtns.graphs)
    """)
    sub = str(ns.statsUi.kpis[2].subText)
    assert "77" not in sub and ns.L.sessionExpenses not in sub, sub
    print("ok test_archived_session_rates_do_not_show_live_expenses")


def test_german_thousands_separator_sorts_as_money():
    lua, ns = fresh()
    key = lua.eval("function(s) local _, v = NS.Stats.SortKeyOfCell(s); return v end")
    gold = "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t"
    silver = "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t"
    de = key("1.234" + gold + " 56" + silver)
    en = key("1,234" + gold + " 56" + silver)
    assert de == en == 12345600, (de, en)
    assert key("1.234.567" + gold) == 12345670000
    assert key("500" + gold) < de
    # Decimal dots of the compact formats stay decimals.
    assert key("12.3g") == 123000 and key("2.50M") == 2500000
    print("ok test_german_thousands_separator_sorts_as_money")


def test_cash_click_opens_todays_cashflow():
    lua, ns = fresh()
    lua.execute('NS.Stats.Show("overview")')
    lua.execute('NS.Stats.ShowSessionRates("cash")')
    assert lua.eval("NS.Stats.ActiveTab()") == "cashflow"
    assert lua.eval("NS.Stats.ActivePeriod()") == "today"
    print("ok test_cash_click_opens_todays_cashflow")


def test_german_adjectives_do_not_merge_mobs():
    lua, ns = fresh("deDE")
    names = lua.eval("""function(LT)
      local list = {
        { key = "mob:1", kind = "mob", name = "Junger Präriewolf", zone = "Mulgore", kills = 1, val = 1, items = {} },
        { key = "mob:2", kind = "mob", name = "Junger Ebenenschreiter", zone = "Mulgore", kills = 1, val = 1, items = {} },
        { key = "mob:3", kind = "mob", name = "Räudiger Wolf", zone = "Mulgore", kills = 1, val = 1, items = {} },
        { key = "mob:4", kind = "mob", name = "Räudiger Eber", zone = "Mulgore", kills = 1, val = 1, items = {} },
        { key = "mob:5", kind = "mob", name = "Defias Schläger", zone = "Westfall", kills = 1, val = 1, items = {} },
        { key = "mob:6", kind = "mob", name = "Defias Räuber", zone = "Westfall", kills = 1, val = 1, items = {} },
      }
      local r = {}
      for _, m in ipairs(LT.SmartGroupMobs(list)) do r[#r + 1] = m.name .. (m.isSmartGroup and " [group]" or "") end
      return table.concat(r, "|")
    end""")(ns.LootTracker)
    parts = names.split("|")
    assert "Junger Präriewolf" in parts and "Junger Ebenenschreiter" in parts, parts
    assert "Räudiger Wolf" in parts and "Räudiger Eber" in parts, parts
    assert any(p.startswith("Defias") and p.endswith("[group]") for p in parts), parts
    print("ok test_german_adjectives_do_not_merge_mobs")


def test_feed_icons_stay_out_of_saved_variables():
    lua, ns = fresh()
    mob_loot(lua)
    ns.LootTrackerUI.Show()
    ns.LootTracker.GetState().view = "recent"
    ns.LootTrackerUI.Refresh()
    recent = values(lua_to_py(lua.globals().GoldPerHourDB.lootTracker.live.recent))
    assert recent and values(recent[0].get("items")), recent
    for ev in recent:
        for it in values(ev.get("items")):
            assert "icon" not in it, it
    print("ok test_feed_icons_stay_out_of_saved_variables")


def test_object_card_keeps_the_name_seen_at_window_open():
    lua, ns = fresh()
    lua.execute("""
      unitNames.softinteract = "Peacebloom"
      fire("UNIT_SPELLCAST_SENT", "player", nil, nil, 2366)
      loot = { { link = LINK, qty = 2, guid = "GameObject-0-1-2-3-1617-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      unitNames.softinteract = "Silverleaf" -- the next node is targeted before the item is credited
      fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")
      flushTimers()
      unitNames.softinteract = nil
    """)
    mobs = db(lua)["lootTracker"]["live"]["mobs"]
    card = mobs.get("object:1617")
    assert card and card["name"] == "Peacebloom", mobs
    print("ok test_object_card_keeps_the_name_seen_at_window_open")


def test_popup_menu_closes_on_a_key_in_combat():
    lua, ns = fresh()
    lua.execute("""
      NS.StatsUI.PopupMenu.Open(UIParent, { { text = "A", func = function() end } })
      combat = true
      function InCombatLockdown() return combat end
      propagated = nil
      local f = NS.StatsUI.PopupMenu.frame
      f.SetPropagateKeyboardInput = function(_, v) propagated = v end
      f.scripts.OnKeyDown(f, "W")
    """)
    assert lua.eval("NS.StatsUI.PopupMenu.frame.shown") is not True
    assert lua.eval("propagated") is None
    lua.execute("InCombatLockdown = nil")
    print("ok test_popup_menu_closes_on_a_key_in_combat")


def test_split_line_during_a_vendor_sale_keeps_the_sale():
    # A group split line whose money comes after it must not take a part of a vendor sale booked a moment ago.
    lua, ns = fresh()
    lua.execute("""
      SlashCmdList.GOLDPERHOUR("start")
      inGroup = true; now = now + 10
      fire("MERCHANT_SHOW"); money = money + 50000; fire("PLAYER_MONEY"); fire("MERCHANT_CLOSED")
      now = now + 0.2; fire("CHAT_MSG_MONEY", "Your share of the loot is 3 Silver.")
      now = now + 0.1; money = money + 300; fire("PLAYER_MONEY")
      flushTimers()
    """)
    s = lua_to_py(lua.globals().GoldPerHourDB.session)
    assert s["incomeByKind"] == {"vendor": 50000}, s.get("incomeByKind")
    assert sum(lua_to_py(lua.globals().GoldPerHourDB.coin).values()) == 300
    print("ok test_split_line_during_a_vendor_sale_keeps_the_sale")


def test_secret_checked_before_compare():
    # A secret value errors on comparison in tainted code, so IsSecret(v) must come before any compare of v on the
    # same line (Metrics.OnTicker compared UnitIsAFK's secret result first). type(v) == ... is safe.
    root = os.path.join(HERE, "..")
    bad = []
    for name in sorted(os.listdir(root)):
        if not name.endswith(".lua"):
            continue
        with open(os.path.join(root, name), encoding="utf-8") as f:
            for no, line in enumerate(f, 1):
                for m in re.finditer(r"IsSecret\((\w+)\)", line):
                    var = re.escape(m.group(1))
                    before = line[: m.start()]
                    if re.search(rf"(?<!type\()\b{var}\s*(==|~=|<=|>=|<|>)", before):
                        bad.append(f"{name}:{no}: {line.strip()}")
    assert not bad, "\n".join(bad)
    print("ok test_secret_checked_before_compare")


if __name__ == "__main__":
    fails = 0
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            try:
                fn()
            except Exception:  # noqa: BLE001
                fails += 1
                import traceback

                print("FAIL", name)
                traceback.print_exc()
    print("all ok" if not fails else f"failures: {fails}")
    sys.exit(1 if fails else 0)
