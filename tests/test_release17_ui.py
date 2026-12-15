# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for the release 0.17 dashboard work: sessions summary and best marker, Ctrl-click session comparison,
expense breakdown, per-instance run totals, low-sample drop rates, goal settings and the chat-report hook.

    uv run tests/test_release17_ui.py

Reuses the stubbed WoW API of test_addon.py.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from test_addon import load_addon, new_runtime  # noqa: E402

TIP = """
  tip = {}
  GameTooltip.SetText = function(_, t) tip[#tip + 1] = tostring(t) end
  GameTooltip.AddLine = function(_, t) tip[#tip + 1] = tostring(t) end
  GameTooltip.AddDoubleLine = function(_, a, b) tip[#tip + 1] = tostring(a) .. " | " .. tostring(b) end
  function TipText() return table.concat(tip, "\\n") end
"""

SESSIONS = """
  GoldPerHourDB.history = {
    { id = 1, name = "Slow run", category = "farming", started = time() - 3 * 86400, archived = time() - 3 * 86400,
      elapsed = 3600, gold = { loot = 100000 }, expenses = 20000,
      expenseByKind = { repair = 15000, vendor = 3000, mystery = 2000 },
      items = { loot = { { id = 1, name = "A", quality = 2, count = 3, value = 10 } } } },
    { id = 2, name = "Fast run", category = "farming", started = time() - 2 * 86400, archived = time() - 2 * 86400,
      elapsed = 3600, gold = { loot = 300000 }, expenses = 5000, xp = 7200,
      expenseByKind = { ahDeposit = 5000 },
      items = { loot = { { id = 2, name = "B", quality = 2, count = 1, value = 10 } } } },
    { id = 3, name = "Quick", started = time() - 86400, archived = time() - 86400,
      elapsed = 30, gold = { loot = 999999 } },
  }
"""


def start():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    lua.execute(TIP)
    return lua, ns


def cells(ns, i):
    row = ns.statsUi.rows[i]
    return " | ".join(str(row.cols[c].text) for c in range(1, 8) if row.cols[c] is not None and row.cols[c].text)


def test_sessions_summary_and_best_marker():
    lua, ns = start()
    lua.execute(SESSIONS)
    lua.execute("NS.Stats.Show('loot', 'sessions')")
    # The 30 second session is too short for a rate: only the two rated sessions count towards avg and best.
    assert str(ns.statsUi.kpis[3].value.text) == "3", ns.statsUi.kpis[3].value.text
    assert "20" in str(ns.statsUi.kpis[3].sub.text) or "/h" in str(ns.statsUi.kpis[3].sub.text), ns.statsUi.kpis[3].sub.text
    assert "Fast run" in str(ns.statsUi.kpis[4].sub.text), ns.statsUi.kpis[4].sub.text
    starred = [i for i in (1, 2, 3) if "UI-RaidTargetingIcon_1" in cells(ns, i)]
    assert len(starred) == 1 and "Fast run" in cells(ns, starred[0]), [cells(ns, i) for i in (1, 2, 3)]
    # Weighted average of the two rated sessions: (100000 + 300000) / 2 h = 200000 copper/h.
    avg = lua.eval("NS.Stats.Cmp.SessionSummary(GoldPerHourDB.history).avgGph")
    assert abs(avg - 200000) < 1, avg
    print("ok test_sessions_summary_and_best_marker")


def test_tooltip_has_expense_breakdown_and_category_average():
    lua, ns = start()
    lua.execute(SESSIONS)
    lua.execute("NS.Stats.Show('loot', 'sessions')")
    row = next(i for i in (1, 2, 3) if "Slow run" in cells(ns, i))
    lua.execute(f"local r = NS.statsUi.rows[{row}]; r.entry.onTooltip()")
    text = str(lua.eval("TipText()"))
    assert "Repairs" in text and "Vendor Purchases" in text, text
    # An unknown expense kind is folded into "other" instead of being dropped.
    assert "Other (Out)" in text, text
    assert "Avg. " in text and "2 sessions" in text, text
    print("ok test_tooltip_has_expense_breakdown_and_category_average")


def test_ctrl_click_compares_two_sessions():
    lua, ns = start()
    lua.execute(SESSIONS)
    lua.execute("NS.Stats.Show('loot', 'sessions')")
    slow = next(i for i in (1, 2, 3) if "Slow run" in cells(ns, i))
    fast = next(i for i in (1, 2, 3) if "Fast run" in cells(ns, i))
    lua.execute(f"NS.statsUi.rows[{slow}].scripts.OnClick(NS.statsUi.rows[{slow}])")
    assert not lua.eval("NS.Stats.Cmp.compare")
    # A plain click on another session just selects it.
    lua.execute("IsControlKeyDown = function() return false end")
    lua.execute(f"NS.statsUi.rows[{fast}].scripts.OnClick(NS.statsUi.rows[{fast}])")
    assert not lua.eval("NS.Stats.Cmp.compare")
    lua.execute(f"NS.statsUi.rows[{slow}].scripts.OnClick(NS.statsUi.rows[{slow}])")
    lua.execute("IsControlKeyDown = function() return true end")
    lua.execute(f"NS.statsUi.rows[{fast}].scripts.OnClick(NS.statsUi.rows[{fast}])")
    assert lua.eval("NS.Stats.Cmp.compare.shown") is True
    lua.execute("""
      cmpText = {}
      local m = NS.Stats.Cmp.compare
      for i, row in ipairs(m.rows) do
        if row.label.shown then cmpText[#cmpText + 1] = tostring(row.label.text) .. " = " .. tostring(row.v[1].text) .. " / " .. tostring(row.v[2].text) end
      end
    """)
    out = "\n".join(str(lua.eval(f"cmpText[{i}]")) for i in range(1, int(lua.eval("#cmpText")) + 1))
    assert "Gross Loot" in out and "Repairs" in out and "AH Deposits" in out and "Net Profit" in out, out
    gross = next(l for l in out.splitlines() if l.startswith("|cffd8cdb8Gross Loot"))
    # Slow run is column A, Fast run column B: the better (higher) gross loot is green on side B only.
    a_text, b_text = gross.split(" = ")[1].split(" / ")
    assert "4ce64c" not in a_text.split("|r")[0][:12] and b_text.startswith("|cff4ce64c"), gross
    expenses = next(l for l in out.splitlines() if "Expenses" in l)
    a_text, b_text = expenses.split(" = ")[1].split(" / ")
    assert a_text.startswith("|cfff1eadd") and b_text.startswith("|cff4ce64c"), expenses  # lower is better
    print("ok test_ctrl_click_compares_two_sessions")


def test_per_instance_runs():
    lua, ns = start()
    lua.execute("""
      GoldPerHourDB.runs = {
        { started = time() - 5000, elapsed = 1800, instance = "Testkeep", total = 60000 },
        { started = time() - 4000, elapsed = 3600, instance = "Testkeep", total = 60000 },
        { started = time() - 3000, elapsed = 600, instance = "Mockcrypt", total = 90000 },
        { started = time() - 2000, elapsed = 20, instance = "Mockcrypt", total = 1 },
      }
    """)
    agg = lua.eval("NS.Stats.Cmp.AggregateRuns(GoldPerHourDB.runs)")
    rows = [agg[i] for i in (1, 2)]
    by = {str(r.instance): r for r in rows}
    assert by["Testkeep"].runs == 2 and abs(by["Testkeep"].avgGold - 60000) < 1
    assert abs(by["Testkeep"].avgGph - 120000 / 5400 * 3600) < 1  # 80000/h
    assert abs(by["Testkeep"].best - 120000) < 1  # the 30 minute run: 60000 / 0.5 h
    # The 20 second run has no rate; it still counts as a run but does not drag the rate down.
    assert by["Mockcrypt"].runs == 2 and abs(by["Mockcrypt"].avgGph - 540000) < 1
    assert str(agg[1].instance) == "Mockcrypt"  # best average rate first
    lua.execute("NS.Stats.Show('loot', 'runs')")
    plain = cells(ns, 1)
    assert "Testkeep" in plain or "Mockcrypt" in plain
    lua.execute("NS.Stats.Cmp.runsByInstance = true; NS.Stats.Show('loot', 'runs')")
    first = cells(ns, 1)
    assert first.startswith("Mockcrypt"), first
    assert ns.statsUi.rows[3] is None or not ns.statsUi.rows[3].shown or "Testkeep" not in cells(ns, 3)
    print("ok test_per_instance_runs")


def test_low_sample_rates():
    lua, ns = start()
    low, is_low = lua.eval("(function() local t, l = NS.StatsUI.FormatRateN(0.5, 4) return t, l end)")()
    assert str(low).startswith("|cff8f8272~") and "0.50" in str(low) and is_low is True, low
    ok, is_low = lua.eval("(function() local t, l = NS.StatsUI.FormatRateN(0.5, 10) return t, l end)")()
    assert str(ok) == "0.50" and is_low is False, ok
    # The mob tooltip says how many kills the rates are based on.
    lua.execute("""
      NS.StatsUI.FillMobTooltip({ name = "Boar", kills = 4, val = 100, avgPerKill = 25,
        itemList = { { id = 5, name = "Tusk", q = 1, n = 2, v = 50 } } }, { items = 5 })
    """)
    text = str(lua.eval("TipText()"))
    assert "~0.50" in text and "Only 4 kills" in text, text
    lua.execute("tip = {}")
    lua.execute("""
      NS.StatsUI.FillMobTooltip({ name = "Boar", kills = 40, val = 100, avgPerKill = 2,
        itemList = { { id = 5, name = "Tusk", q = 1, n = 2, v = 50 } } }, { items = 5 })
    """)
    text = str(lua.eval("TipText()"))
    assert "~" not in text and "Only" not in text, text
    print("ok test_low_sample_rates")


def test_goal_settings_rows_and_missing_choices():
    lua, ns = start()
    # Without ns.GOAL_CHOICES the rows still build (single "off" choice).
    lua.execute("NS.GOAL_CHOICES = nil; NS.Stats.Show('settings')")
    lua.execute("NS.GOAL_CHOICES = { gph = { 0, 100000, 500000 }, daily = { 0, 1000000 } }; NS.Stats.Show('settings')")
    for lang in ("en", "de"):
        lua.execute(f'GoldPerHourDB.settings.language = "{lang}"; NS.ApplyLanguage()')
        for key in ("setGoalGph", "setGoalDaily", "tipGoalGph", "tipGoalDaily", "sessionsKpi", "sessionsAvg",
                    "sessionsBest", "sessionsCatAvg", "sessionCompareHint", "cmpTitle", "cmpItems", "runsPerInstance",
                    "runsAllRuns", "runsCount", "runsAvgDuration", "runsAvgGold", "runsAvgPerHour",
                    "runsBestPerHour", "trackerLowSample"):
            assert lua.eval(f"NS.L.{key}") not in (None, ""), (lang, key)
    assert lua.eval("NS.L.cmpTitle") == "Sitzungsvergleich"
    print("ok test_goal_settings_rows_and_missing_choices")


def cycler(lua, key):
    return int(
        lua.eval(
            "(function() for i, c in ipairs(NS.statsUi.settings.cyclerItems) do "
            f"if c.labelKey == '{key}' then return i end end end)()"
        )
    )


def click(lua, idx, button="LeftButton"):
    lua.execute(f"local b = NS.statsUi.settings.cyclerItems[{idx}].btn; b.scripts.OnClick(b, '{button}')")
    return str(lua.eval(f"NS.statsUi.settings.cyclerItems[{idx}].btn.label.text"))


def test_goal_cyclers_label_gold_choices_and_step_from_odd_values():
    lua, ns = start()
    lua.execute("NS.Stats.Show('settings')")  # the real ns.GOAL_CHOICES: whole gold, not copper
    gph, daily = cycler(lua, "setGoalGph"), cycler(lua, "setGoalDaily")
    lua.execute("GoldPerHourDB.settings.goalGoldPerHour = 0; GoldPerHourDB.settings.goalDailyGold = 0")
    labels = [click(lua, gph) for _ in range(7)]
    assert labels == ["5g/h", "10g/h", "25g/h", "50g/h", "100g/h", "250g/h", "500g/h"], labels
    assert click(lua, gph) == "Off"
    labels = [click(lua, daily) for _ in range(7)]
    assert labels == ["50g", "100g", "250g", "500g", "1000g", "2500g", "5000g"], labels
    assert not any(x.endswith("c") or x.endswith("s") for x in labels), labels
    # A value that is not a choice (the desktop app saves any number) steps to the next larger one.
    lua.execute("GoldPerHourDB.settings.goalGoldPerHour = 30")
    assert click(lua, gph) == "50g/h"
    assert lua.eval("GoldPerHourDB.settings.goalGoldPerHour") == 50
    lua.execute("GoldPerHourDB.settings.goalGoldPerHour = 30")
    assert click(lua, gph, "RightButton") == "25g/h"  # right click: the next smaller one
    lua.execute("GoldPerHourDB.settings.goalGoldPerHour = 9999")
    assert click(lua, gph) == "Off"  # past the largest choice it wraps
    lua.execute("GoldPerHourDB.settings.goalDailyGold = 700")
    click(lua, daily)
    assert lua.eval("GoldPerHourDB.settings.goalDailyGold") == 1000
    print("ok test_goal_cyclers_label_gold_choices_and_step_from_odd_values")


def test_compare_popup_keeps_column_a_when_a_has_no_rate():
    lua, ns = start()
    lua.execute(SESSIONS)
    lua.execute("""
      local h = GoldPerHourDB.history
      NS.Stats.Cmp.ShowSessionCompare(h[3], h[2])  -- 30 s session (no rates) vs. a rated one
      cmpA, cmpB = {}, {}
      for _, row in ipairs(NS.Stats.Cmp.compare.rows) do
        if row.label.shown then
          cmpA[#cmpA + 1] = tostring(row.v[1].text)
          cmpB[#cmpB + 1] = tostring(row.v[2].text)
        end
      end
    """)
    n = int(lua.eval("#cmpA"))
    pairs_ = [(str(lua.eval(f"cmpA[{i}]")), str(lua.eval(f"cmpB[{i}]"))) for i in range(1, n + 1)]
    # Gross loot is row 1, gold/h row 2 and XP/h row 5: A has no rate, B has: A must show "--", not B's value.
    assert "--" in pairs_[1][0] and "--" not in pairs_[1][1], pairs_[1]
    assert "--" in pairs_[4][0] and "--" not in pairs_[4][1], pairs_[4]
    print("ok test_compare_popup_keeps_column_a_when_a_has_no_rate")


def test_low_confidence_rate_cell_sorts_numerically():
    lua, ns = start()
    lua.execute("""
      local C = "Creature-0-4211-0-10-%d-%05d"
      guidNameMap[C:format(589, 1)] = "Mob 589"
      guidNameMap[C:format(589, 2)] = "Mob 589"
      guidNameMap[C:format(589, 3)] = "Mob 589"
      local function loot_one(guid, link, qty)
        now = now + 1
        loot = { { slotType = 1, link = link, qty = qty, sources = { guid, qty } } }
        fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")
      end
      loot_one(C:format(589, 1), GREY_LINK, 1)
      loot_one(C:format(589, 2), GREY_LINK, 1)
      loot_one(C:format(589, 3), EPIC_LINK, 1)
    """)
    lua.execute("NS.Stats.Show('loot', 'mobs')")
    lua.execute("local r = NS.statsUi.rows[1]; r.scripts.OnClick(r)")  # the mob's detail view (items per kill)
    n = int(lua.eval("(function() local c = 0 for _, r in ipairs(NS.statsUi.rows) do if type(r.entry) == 'table' and r.entry.itemID then c = c + 1 end end return c end)()"))
    assert n >= 2, n
    lua.execute("""
      itemRows = {}
      for _, r in ipairs(NS.statsUi.rows) do
        if type(r.entry) == 'table' and r.entry.itemID then itemRows[#itemRows + 1] = r.entry end
      end
    """)
    for i in range(1, n + 1):
        rate = lua.eval(f"itemRows[{i}].sort and itemRows[{i}].sort[3]")
        cell = str(lua.eval(f"itemRows[{i}].cells[3]"))
        assert isinstance(rate, (int, float)), (i, rate, cell)
        assert "~" in cell, cell  # three kills: a low-confidence cell, sorted by its number anyway
    print("ok test_low_confidence_rate_cell_sorts_numerically")


def test_instance_runs_are_split_by_difficulty():
    lua, ns = start()
    lua.execute("""
      GoldPerHourDB.runs = {
        { started = time() - 5000, elapsed = 600, instance = "Testkeep", difficulty = "Normal", total = 30000 },
        { started = time() - 4000, elapsed = 600, instance = "Testkeep", difficulty = "Heroic", total = 90000 },
        { started = time() - 3000, elapsed = 600, instance = "Testkeep", difficulty = "Heroic", total = 70000 },
        { started = time() - 2000, elapsed = 600, instance = "Testkeep", total = 10000 },
      }
    """)
    agg = lua.eval("NS.Stats.Cmp.AggregateRuns(GoldPerHourDB.runs)")
    assert int(lua.eval("#NS.Stats.Cmp.AggregateRuns(GoldPerHourDB.runs)")) == 3
    heroic = lua.eval("(function() for _, a in ipairs(NS.Stats.Cmp.AggregateRuns(GoldPerHourDB.runs)) do if a.difficulty == 'Heroic' then return a end end end)()")
    assert heroic.runs == 2 and abs(heroic.avgGold - 80000) < 1
    lua.execute("NS.Stats.Cmp.runsByInstance = true; NS.Stats.Show('loot', 'runs')")
    shown = [cells(ns, i) for i in (1, 2, 3)]
    assert any("Testkeep" in c and "(Heroic)" in c for c in shown), shown
    assert any("Testkeep" in c and "(Normal)" in c for c in shown), shown
    print("ok test_instance_runs_are_split_by_difficulty")


def test_best_session_needs_five_minutes():
    lua, ns = start()
    lua.execute("""
      GoldPerHourDB.history = {
        { id = 1, name = "Steady", started = time() - 3 * 86400, archived = time() - 3 * 86400,
          elapsed = 3600, gold = { loot = 100000 } },
        { id = 2, name = "Lucky", started = time() - 2 * 86400, archived = time() - 2 * 86400,
          elapsed = 120, gold = { loot = 100000 } },
      }
    """)
    lua.execute("NS.Stats.Show('loot', 'sessions')")
    best = lua.eval("NS.Stats.Cmp.SessionSummary(GoldPerHourDB.history)")
    assert str(best.best.name) == "Steady", best.best.name  # the 2 minute session is faster but too short
    assert abs(best.avgGph - (200000 / 3720 * 3600)) < 1, best.avgGph  # averages still count it (60 s rule)
    assert "Steady" in str(ns.statsUi.kpis[4].sub.text), ns.statsUi.kpis[4].sub.text
    assert "5 minutes" in str(ns.statsUi.kpis[4].sub.text), ns.statsUi.kpis[4].sub.text
    starred = [i for i in (1, 2) if "UI-RaidTargetingIcon_1" in cells(ns, i)]
    assert len(starred) == 1 and "Steady" in cells(ns, starred[0]), [cells(ns, i) for i in (1, 2)]
    lua.execute("GoldPerHourDB.history[1].elapsed = 200")  # now nothing reaches five minutes
    lua.execute("NS.Stats.Show('loot', 'sessions')")
    assert not any("UI-RaidTargetingIcon_1" in cells(ns, i) for i in (1, 2))
    lua.execute('GoldPerHourDB.settings.language = "de"; NS.ApplyLanguage()')
    assert "5 Minuten" in str(lua.eval("NS.L.sessionsBestHelp"))
    print("ok test_best_session_needs_five_minutes")


def test_chat_report_uses_core_line_when_available():
    lua, ns = start()
    lua.execute(SESSIONS)
    lua.execute("""
      sent = {}
      SendChatMessage = function(msg, chan) sent[#sent + 1] = chan .. ":" .. msg end
      IsInGroup = function() return true end
      IsInRaid = function() return false end
      NS.Stats.Show('loot', 'sessions')
    """)
    row = next(i for i in (1, 2, 3) if "Fast run" in cells(ns, i))
    lua.execute(f"NS.statsUi.rows[{row}].scripts.OnClick(NS.statsUi.rows[{row}])")
    lua.execute("local b = NS.statsUi.sessionBtns.report; b.scripts.OnClick(b)")
    assert "PARTY:[GoldPerHour] Fast run" in str(lua.eval("sent[1]")), lua.eval("sent[1]")
    lua.execute("NS.BuildReportLine = function(t) return 'RICH ' .. tostring(t.name) end")
    lua.execute("local b = NS.statsUi.sessionBtns.report; b.scripts.OnClick(b)")
    assert str(lua.eval("sent[2]")) == "PARTY:RICH Fast run", lua.eval("sent[2]")
    # A failing builder falls back to the plain line.
    lua.execute("NS.BuildReportLine = function() error('boom') end")
    lua.execute("local b = NS.statsUi.sessionBtns.report; b.scripts.OnClick(b)")
    assert "PARTY:[GoldPerHour] Fast run" in str(lua.eval("sent[3]")), lua.eval("sent[3]")
    print("ok test_chat_report_uses_core_line_when_available")


if __name__ == "__main__":
    test_sessions_summary_and_best_marker()
    test_tooltip_has_expense_breakdown_and_category_average()
    test_ctrl_click_compares_two_sessions()
    test_per_instance_runs()
    test_low_sample_rates()
    test_goal_settings_rows_and_missing_choices()
    test_chat_report_uses_core_line_when_available()
    test_goal_cyclers_label_gold_choices_and_step_from_odd_values()
    test_compare_popup_keeps_column_a_when_a_has_no_rate()
    test_low_confidence_rate_cell_sorts_numerically()
    test_instance_runs_are_split_by_difficulty()
    test_best_session_needs_five_minutes()
    print("all ok")
