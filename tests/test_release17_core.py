# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Release 17 core: rolling current rate and hour forecast, gold goals, the chat report line, debug categories.

    uv run tests/test_release17_core.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import load_addon, new_runtime, printed, db, values, lua_to_py  # noqa: E402
from test_group_loot_scenarios import settle  # noqa: E402, F401


def fresh(seed=None, locale="enUS", request=None):
    lua = new_runtime(locale)
    if seed:
        lua.execute(seed)
    ns = load_addon(lua, request)
    lua.globals().NS = ns
    lua.execute("printed = {}")
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua, ns


def cmd(lua, text):
    lua.execute("printed = {}")
    lua.execute(f'SlashCmdList.GOLDPERHOUR("{text}")')
    return printed(lua)


def loot_once(lua):
    lua.execute("""
      loot = { { link = LINK, qty = 3, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1)
      money = money + 500; fire("PLAYER_MONEY"); loot = {}; fire("LOOT_CLOSED")""")


def craft_session(lua, elapsed, samples, gold, extra=""):
    """A stopped session with a hand-made curve: samples = [(t, copper)], gold = copper now."""
    points = ", ".join(f"{{ t = {t}, c = {{ loot = {v} }} }}" for t, v in samples)
    lua.execute(f"""
      local d = GoldPerHourDB
      d.elapsed = {elapsed}
      d.gold.loot = {gold}
      d.session.samples = {{ {points} }}
      {extra}
    """)


def rolling(lua, metric="gold", scope=None):
    arg = f', "{scope}"' if scope else ""
    lua.execute(f'rr = {{ NS.Metrics.RollingRate("{metric}"{arg}) }}')
    out = values(lua_to_py(lua.globals().rr))
    return out or None


def tooltip_lines(lua):
    lua.execute("""
      ttLines = {}
      GameTooltip.AddLine = function(_, t) ttLines[#ttLines + 1] = t end
      GameTooltip.AddDoubleLine = function(_, l, r) ttLines[#ttLines + 1] = tostring(l) .. " | " .. tostring(r) end
    """)
    lua.execute("NS.ui.frame.scripts.OnEnter(NS.ui.frame, true)")
    return values(lua_to_py(lua.globals().ttLines))


def test_rolling_rate_uses_the_last_ten_active_minutes():
    lua, ns = fresh()
    craft_session(lua, 1200, [(0, 0), (300, 3000), (600, 6000), (900, 12000)], 24000)
    rate, span, projected, avg = rolling(lua)
    assert span == 600 and abs(rate - 108000) < 1e-6, (rate, span)
    assert abs(avg - 72000) < 1e-6 and abs(projected - (24000 + rate)) < 1e-6
    # The value ten minutes ago is interpolated between the two samples around it.
    craft_session(lua, 1100, [(0, 0), (300, 3000), (600, 6000), (900, 12000)], 24000)
    rate, span, *_ = rolling(lua)
    assert abs(rate - (24000 - 5000) / 600 * 3600) < 1e-6, rate
    print("ok test_rolling_rate_uses_the_last_ten_active_minutes")


def test_rolling_rate_needs_two_minutes_and_covers_short_sessions():
    lua, ns = fresh()
    craft_session(lua, 100, [(0, 0)], 5000)
    assert rolling(lua) is None
    craft_session(lua, 119, [(0, 0)], 5000)
    assert rolling(lua) is None
    craft_session(lua, 150, [(0, 0)], 5000)
    rate, span, projected, avg = rolling(lua)
    assert span == 150 and abs(rate - 5000 / 150 * 3600) < 1e-6 and abs(rate - avg) < 1e-6
    # No samples at all (older save): a short session still reads from zero, a long one has no baseline.
    craft_session(lua, 300, [], 6000)
    assert rolling(lua) is not None
    craft_session(lua, 3000, [], 6000)
    assert rolling(lua) is None
    # XP, honor and rep read their own fields of the curve points.
    craft_session(lua, 1200, [(0, 0), (600, 100)], 100, "d.session.xp = 700; d.session.samples[2].xp = 100")
    rate, *_ = rolling(lua, "xp")
    assert abs(rate - 600 / 600 * 3600) < 1e-6, rate
    assert rolling(lua, "honor")[0] == 0
    print("ok test_rolling_rate_needs_two_minutes_and_covers_short_sessions")


def test_rolling_rate_excludes_pauses():
    lua, ns = fresh()
    lua.execute('SlashCmdList.GOLDPERHOUR("start")')
    for _ in range(2):
        lua.execute("now = now + 300")
        loot_once(lua)
        lua.execute("tick()")
    lua.execute('SlashCmdList.GOLDPERHOUR("stop"); now = now + 7200; SlashCmdList.GOLDPERHOUR("start")')
    lua.execute("now = now + 300")
    loot_once(lua)
    lua.execute("tick()")
    elapsed = lua.eval("NS.SessionElapsed()")
    assert abs(elapsed - 900) < 2, elapsed  # the two paused hours are not part of the clock
    gold = lua.eval("NS.SessionGoldTotal()")
    rate, span, _, avg = rolling(lua)
    assert abs(avg - gold / elapsed * 3600) < 1e-6
    assert span <= 600 and rate > 0
    print("ok test_rolling_rate_excludes_pauses")


def test_tooltip_shows_rate_marker_and_forecast_only_with_data():
    lua, ns = fresh()
    craft_session(lua, 100, [(0, 0)], 5000)
    lines = " || ".join(tooltip_lines(lua))
    assert "Now " not in lines and "Next hour" not in lines, lines
    craft_session(lua, 1200, [(0, 0), (300, 3000), (600, 6000), (900, 12000)], 24000)
    lines = tooltip_lines(lua)
    now_line = next(x for x in lines if "Now " in x)
    assert "Avg " in now_line and "g/h" in now_line, now_line
    assert "55dd55" in now_line, now_line  # above the average: green marker
    assert any(x.startswith("Next hour: +") for x in lines), lines
    craft_session(lua, 1200, [(0, 0), (300, 9000), (600, 18000), (900, 23000)], 24000)
    now_line = next(x for x in tooltip_lines(lua) if "Now " in x)
    assert "dd5555" in now_line, now_line  # below the average: red marker
    # German wording.
    lua.execute('GoldPerHourDB.settings.language = "de"; NS.ApplyLanguage()')
    lines = tooltip_lines(lua)
    assert any("Jetzt " in x and "Schnitt " in x for x in lines), lines
    assert any(x.startswith("Nächste Stunde: +") for x in lines), lines
    print("ok test_tooltip_shows_rate_marker_and_forecast_only_with_data")


def test_status_reports_current_rate_and_goals():
    lua, ns = fresh()
    craft_session(lua, 1200, [(0, 0), (300, 3000), (600, 6000), (900, 12000)], 24000)
    out = " | ".join(cmd(lua, "status"))
    assert "Rates:" in out and "Now " in out and "Avg " in out, out
    assert "Goal" not in out, out
    lua.execute("GoldPerHourDB.settings.goalGoldPerHour = 100; GoldPerHourDB.settings.goalDailyGold = 500")
    out = cmd(lua, "status")
    assert any("Goal gold/h:" in x for x in out) and any("Goal today:" in x for x in out), out
    print("ok test_status_reports_current_rate_and_goals")


def test_goal_settings_defaults_ranges_and_app_request():
    lua, ns = fresh()
    assert ns.Setting("goalGoldPerHour") == 0 and ns.Setting("goalDailyGold") == 0
    assert lua_to_py(ns.SETTING_RANGES)["goalGoldPerHour"] == [0, 100000]
    assert lua_to_py(ns.SETTING_RANGES)["goalDailyGold"] == [0, 10000000]
    choices = lua_to_py(ns.GOAL_CHOICES)
    assert choices["gph"] == [0, 5, 10, 25, 50, 100, 250, 500]
    assert choices["daily"] == [0, 50, 100, 250, 500, 1000, 2500, 5000]
    # A saved value outside the range is clamped at load, a wrong type is dropped.
    lua, ns = fresh("GoldPerHourDB = { elapsed = 1, settings = { goalGoldPerHour = 5e9, goalDailyGold = 'x' } }")
    assert ns.Setting("goalGoldPerHour") == 100000 and ns.Setting("goalDailyGold") == 0
    # The desktop app is clamped the same way.
    lua, ns = fresh(request="{ id = 5, settings = { goalGoldPerHour = 999999.7, goalDailyGold = -4 } }")
    assert ns.Setting("goalGoldPerHour") == 100000 and ns.Setting("goalDailyGold") == 0, db(lua)["settings"]
    lua, ns = fresh(request="{ id = 5, settings = { goalGoldPerHour = 25, goalDailyGold = 1000 } }")
    assert ns.Setting("goalGoldPerHour") == 25 and ns.Setting("goalDailyGold") == 1000
    print("ok test_goal_settings_defaults_ranges_and_app_request")


def test_daily_goal_is_announced_once_per_day_and_survives_reload():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.settings.goalDailyGold = 1")  # 1g = 10000c
    lua.execute("printed = {}")
    for _ in range(2):
        loot_once(lua)
    lua.execute("tick()")
    assert not any("Daily goal" in p for p in printed(lua)), printed(lua)
    for _ in range(3):
        loot_once(lua)
    lua.execute("tick()")
    notices = [p for p in printed(lua) if "Daily goal reached" in p]
    assert len(notices) == 1, printed(lua)
    lua.execute("tick(); tick()")
    assert len([p for p in printed(lua) if "Daily goal reached" in p]) == 1
    assert db(lua)["goalDay"]
    # A /reload on the same day does not announce it again.
    lua.execute('fire("PLAYER_LOGOUT")')
    lua.execute("printed = {}")
    ns2 = load_addon(lua)
    lua.globals().NS = ns2
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); tick(); tick()')
    assert not any("Daily goal" in p for p in printed(lua)), printed(lua)
    # The next day counts again.
    lua.execute("now = now + 86400; printed = {}")
    for _ in range(5):
        loot_once(lua)
    lua.execute("tick()")
    assert len([p for p in printed(lua) if "Daily goal reached" in p]) == 1, printed(lua)
    print("ok test_daily_goal_is_announced_once_per_day_and_survives_reload")


def test_gph_goal_waits_for_warmup_and_fires_once_per_session():
    lua, ns = fresh()
    lua.execute('GoldPerHourDB.settings.goalGoldPerHour = 1; SlashCmdList.GOLDPERHOUR("start")')
    for _ in range(3):
        loot_once(lua)
    lua.execute("printed = {}; now = now + 30; tick()")
    assert not any("Goal reached" in p for p in printed(lua)), printed(lua)  # still warming up
    lua.execute("now = now + 60; tick()")
    assert len([p for p in printed(lua) if "Goal reached" in p]) == 1, printed(lua)
    lua.execute("now = now + 5; tick(); tick()")
    assert len([p for p in printed(lua) if "Goal reached" in p]) == 1
    # A new session announces it again; a day change resets it as well.
    lua.execute('SlashCmdList.GOLDPERHOUR("reset"); SlashCmdList.GOLDPERHOUR("start"); printed = {}')
    for _ in range(3):
        loot_once(lua)
    lua.execute("now = now + 90; tick()")
    assert len([p for p in printed(lua) if "Goal reached" in p]) == 1, printed(lua)
    lua.execute("now = now + 86400; printed = {}; tick()")
    assert len([p for p in printed(lua) if "Goal reached" in p]) <= 1
    print("ok test_gph_goal_waits_for_warmup_and_fires_once_per_session")


def test_goal_rows_and_footer_only_when_a_goal_is_set():
    lua, ns = fresh()
    craft_session(lua, 1200, [(0, 0), (600, 6000)], 24000)
    assert not any("Goal" in x for x in tooltip_lines(lua))
    assert ns.Metrics.DailyGoalSuffix(5000) == ""
    lua.execute("GoldPerHourDB.settings.goalGoldPerHour = 1; GoldPerHourDB.settings.goalDailyGold = 50")
    lines = tooltip_lines(lua)
    assert any(x.startswith("Goal gold/h |") and "%" in x for x in lines), lines
    assert any(x.startswith("Goal today |") and "of 50g" in x for x in lines), lines
    assert ns.Metrics.DailyGoalSuffix(250000) == " (50%)"
    print("ok test_goal_rows_and_footer_only_when_a_goal_is_set")


def test_build_report_line():
    lua, ns = fresh()
    line = lua.eval(
        'NS.BuildReportLine({ name = "Run", gold = { loot = 12345678 }, elapsed = 7500, xp = 25000, honor = 0, rep = 600 })'
    )
    assert line.startswith("[GoldPerHour] Run: "), line
    assert "in 2h 05m" in line and "XP/h" in line and "rep/h" in line and "honor" not in line, line
    assert "|T" not in line and "|c" not in line, line
    # Sessions without XP/honor/rep keep the old wording; short sessions give no per-hour extras.
    plain = lua.eval('NS.BuildReportLine({ gold = { loot = 20000 }, elapsed = 3600 })')
    assert plain.startswith("[GoldPerHour] Session: ") and plain.endswith("in 1h 00m"), plain
    short = lua.eval('NS.BuildReportLine({ gold = { loot = 20000 }, elapsed = 30, xp = 500 })')
    assert "XP/h" not in short, short
    # nil = the live session, including its XP.
    craft_session(lua, 3600, [(0, 0)], 20000, "d.session.xp = 7200; d.session.honor = 1800")
    live = lua.eval("NS.BuildReportLine()")
    assert "in 1h 00m" in live and "7.2k XP/h" in live and "honor/h" in live and "rep/h" not in live, live
    live2 = lua.eval("NS.BuildReportLine(GoldPerHourDB.session)")  # the Rates view passes the live session itself
    assert live2 == live, (live, live2)
    lua.execute('GoldPerHourDB.settings.language = "de"; NS.ApplyLanguage()')
    de = lua.eval("NS.BuildReportLine({ gold = { loot = 20000 }, elapsed = 3600, honor = 1800 })")
    assert "Ehre/h" in de, de
    print("ok test_build_report_line")


def test_gph_goal_notice_is_once_per_session_across_reload_and_midnight():
    lua, ns = fresh()
    lua.execute('GoldPerHourDB.settings.goalGoldPerHour = 1; SlashCmdList.GOLDPERHOUR("start")')
    for _ in range(3):
        loot_once(lua)
    lua.execute("printed = {}; now = now + 90; tick()")
    assert len([p for p in printed(lua) if "Goal reached" in p]) == 1, printed(lua)
    assert db(lua)["session"]["goalGphDone"] is True
    # Neither a /reload nor the next midnight announces it again for the same session.
    lua.execute('fire("PLAYER_LOGOUT")')
    lua.execute("printed = {}")
    lua.globals().NS = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); tick(); tick()')
    assert db(lua)["session"]["goalGphDone"] is True
    lua.execute("now = now + 86400; tick(); tick()")
    assert not any("Goal reached" in p for p in printed(lua)), printed(lua)
    # Archiving keeps the flag out of the history; the next session can announce again.
    lua.execute('SlashCmdList.GOLDPERHOUR("reset")')
    assert all("goalGphDone" not in h for h in values(lua_to_py(lua.eval("GoldPerHourDB.history")))), db(lua)["history"]
    assert not db(lua)["session"].get("goalGphDone")
    lua.execute('SlashCmdList.GOLDPERHOUR("start"); printed = {}')
    for _ in range(3):
        loot_once(lua)
    lua.execute("now = now + 90; tick()")
    assert len([p for p in printed(lua) if "Goal reached" in p]) == 1, printed(lua)
    print("ok test_gph_goal_notice_is_once_per_session_across_reload_and_midnight")


def test_goal_flag_survives_repair_and_junk_is_dropped():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.session.goalGphDone = true; GoldPerHourDB.history = { { id = 1, elapsed = 100 } }")
    lua.execute("NS.RepairSaved(GoldPerHourDB)")
    assert lua.eval("GoldPerHourDB.session.goalGphDone") is True
    lua.execute('GoldPerHourDB.session.goalGphDone = "yes"; NS.RepairSaved(GoldPerHourDB)')
    assert lua.eval("GoldPerHourDB.session.goalGphDone") is None
    print("ok test_goal_flag_survives_repair_and_junk_is_dropped")


def test_gold_short_uses_coins_below_one_gold():
    lua, ns = fresh()
    fmt = lambda c: str(lua.eval(f'NS.Metrics.FormatAmount("gold", {c})'))
    assert fmt(3520) == "35s 20c", fmt(3520)
    assert fmt(3500) == "35s" and fmt(20) == "20c" and fmt(0) == "0g", (fmt(3500), fmt(20), fmt(0))
    assert fmt(10000) == "1g" and fmt(15000) == "1.5g" and fmt(1500000) == "150g"
    assert fmt(25000000) == "2.5kg", fmt(25000000)
    print("ok test_gold_short_uses_coins_below_one_gold")


def test_build_report_line_never_mixes_an_archived_entry_with_the_live_session():
    lua, ns = fresh()
    craft_session(lua, 3600, [(0, 0)], 20000, "d.session.xp = 7200; d.session.honor = 1800; d.session.rep = 900")
    old = lua.eval("NS.BuildReportLine({ name = 'Old', gold = { loot = 40000 }, xp = 500 })")  # no elapsed field
    assert "Old" in old and "in 0m" in old, old
    assert "XP/h" not in old and "honor/h" not in old and "rep/h" not in old, old
    live = lua.eval("NS.BuildReportLine()")
    assert "XP/h" in live and "in 1h 00m" in live, live
    print("ok test_build_report_line_never_mixes_an_archived_entry_with_the_live_session")


def test_debug_log_records_goal_and_rate_categories():
    lua, ns = fresh()
    lua.execute('GoldPerHourDB.settings.debugLog = true; SlashCmdList.GOLDPERHOUR("debug on")')
    lua.execute("GoldPerHourDB.settings.goalDailyGold = 1")
    craft_session(lua, 1200, [(0, 0), (600, 6000)], 24000)
    tooltip_lines(lua)
    cmd(lua, "status")
    for _ in range(3):
        loot_once(lua)
    lua.execute("tick()")
    out = " ".join(cmd(lua, "debug report"))
    assert "goal" in out and "rate" in out, out
    print("ok test_debug_log_records_goal_and_rate_categories")


if __name__ == "__main__":
    test_rolling_rate_uses_the_last_ten_active_minutes()
    test_rolling_rate_needs_two_minutes_and_covers_short_sessions()
    test_rolling_rate_excludes_pauses()
    test_tooltip_shows_rate_marker_and_forecast_only_with_data()
    test_status_reports_current_rate_and_goals()
    test_goal_settings_defaults_ranges_and_app_request()
    test_daily_goal_is_announced_once_per_day_and_survives_reload()
    test_gph_goal_waits_for_warmup_and_fires_once_per_session()
    test_goal_rows_and_footer_only_when_a_goal_is_set()
    test_build_report_line()
    test_gph_goal_notice_is_once_per_session_across_reload_and_midnight()
    test_goal_flag_survives_repair_and_junk_is_dropped()
    test_gold_short_uses_coins_below_one_gold()
    test_build_report_line_never_mixes_an_archived_entry_with_the_live_session()
    test_debug_log_records_goal_and_rate_categories()
    print("all tests passed")
