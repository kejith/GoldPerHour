# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for release 0.20.0: the time of day / weekday analysis (ns.TimeOfDay.Build, the Daytime dashboard view,
its CSV export and the /gph tod command).

    uv run tests/test_release20.py

Reuses the stubbed WoW API of test_addon.py. All data is synthetic.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from test_addon import lua_to_py, load_addon, new_runtime  # noqa: E402

# Fake local clocks: a zone is an offset in hours from UTC; ts 0 is Thursday 1970-01-01 00:00 UTC (wday 5).
CLOCK = """
  function clock(offsetHours)
    return function(ts)
      local local_ts = ts + offsetHours * 3600
      return { hour = math.floor(local_ts / 3600) % 24, wday = (math.floor(local_ts / 86400) + 4) % 7 + 1 }
    end
  end
  DAY = 86400
  -- session helper: start = day + hour (UTC), elapsed minutes, gold in copper
  function S(day, hour, minutes, gold, extra)
    local h = { started = day * DAY + hour * 3600, elapsed = minutes * 60, gold = { loot = gold } }
    for k, v in pairs(extra or {}) do h[k] = v end
    return h
  end
"""


def start():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    lua.execute(CLOCK)
    return lua, ns


def build(lua, sessions_lua, opts_lua="{ localtime = clock(0) }"):
    lua.execute(f"RES = NS.TimeOfDay.Build({sessions_lua}, {opts_lua})")
    return lua


def row(lua, which, i):
    return lua_to_py(lua.eval(f"RES.{which}[{i}]"))


def test_weighted_rate_not_mean_of_rates():
    lua, ns = start()
    # Same block (09-12): a 1 h session with 100000 and a 10 min session with 100000 -> weighted
    # 200000 / (70/60 h) = 171428.6/h, not the mean of 100000 and 600000.
    build(lua, "{ S(100, 9, 60, 100000), S(101, 10, 10, 100000), S(102, 9, 60, 0) }")
    b = row(lua, "blocks", 4)
    assert b["sessions"] == 3 and b["elapsed"] == 60 * 60 * 2 + 600, b
    assert abs(b["gph"] - 200000 / (7800 / 3600)) < 0.01, b["gph"]
    assert abs(b["bestGph"] - 600000) < 0.01, b
    assert lua.eval("RES.bestBlock") == 4 and lua.eval("RES.ok") is True
    assert abs(lua.eval("RES.gph") - 200000 / (7800 / 3600)) < 0.01
    print("ok test_weighted_rate_not_mean_of_rates")


def test_blocks_and_weekdays_follow_the_local_clock():
    lua, ns = start()
    sessions = "{ S(100, 1, 30, 1000), S(100, 2, 30, 1000), S(100, 3, 30, 1000), S(100, 23, 30, 1000), S(101, 12, 30, 1000) }"
    build(lua, sessions, "{ localtime = clock(0) }")
    assert [row(lua, "blocks", i)["sessions"] for i in range(1, 9)] == [2, 1, 0, 0, 1, 0, 0, 1]
    day100 = (100 + 4) % 7 + 1  # wday of day 100 in UTC
    wd = [row(lua, "weekdays", i)["sessions"] for i in range(1, 8)]
    assert wd[day100 - 1] == 4 and sum(wd) == 5, wd
    # Another timezone moves the same sessions: UTC+2 shifts 01:00, 02:00 and 03:00 into the 03-06 block, and 23:00 into
    # the next day's 00-03 block (and the next weekday).
    build(lua, sessions, "{ localtime = clock(2) }")
    assert [row(lua, "blocks", i)["sessions"] for i in range(1, 9)] == [1, 3, 0, 0, 1, 0, 0, 0]
    wd2 = [row(lua, "weekdays", i)["sessions"] for i in range(1, 8)]
    assert wd2[day100 - 1] == 3 and wd2[day100 % 7] == 2, wd2
    # Midnight crossing: a session starting at 23:30 belongs to its start block, not the block it ends in.
    build(lua, "{ { started = 100 * DAY + 23.5 * 3600, elapsed = 3600, gold = { loot = 5 } } }", "{ localtime = clock(0), minSessions = 1 }")
    assert row(lua, "blocks", 8)["sessions"] == 1 and row(lua, "blocks", 1)["sessions"] == 0
    print("ok test_blocks_and_weekdays_follow_the_local_clock")


def test_default_clock_is_the_games_date_function():
    lua, ns = start()
    # The stubbed `date` is UTC; 100 * DAY + 13:00 is block 5 (12-15) whatever the host timezone is.
    lua.execute("RES = NS.TimeOfDay.Build({ S(100, 13, 30, 10), S(100, 13, 30, 10), S(100, 13, 30, 10) })")
    assert row(lua, "blocks", 5)["sessions"] == 3
    print("ok test_default_clock_is_the_games_date_function")


def test_minimum_length_and_count():
    lua, ns = start()
    build(lua, "{ S(100, 9, 4, 1000), S(100, 9, 5, 1000), S(100, 9, 5, 1000) }")
    assert lua.eval("RES.qualifying") == 2 and lua.eval("RES.skipped") == 1 and lua.eval("RES.ok") is False
    build(lua, "{ S(100, 9, 5, 1000), S(100, 9, 5, 1000), S(100, 9, 5, 1000) }")
    assert lua.eval("RES.qualifying") == 3 and lua.eval("RES.ok") is True
    build(lua, "{ S(100, 9, 5, 1000), S(100, 9, 5, 1000) }", "{ localtime = clock(0), minSessions = 2, minElapsed = 60 }")
    assert lua.eval("RES.ok") is True
    print("ok test_minimum_length_and_count")


def test_bad_data_is_skipped_not_fatal():
    lua, ns = start()
    build(
        lua,
        """{ 5, "x", false, {},
             { started = 100 * DAY, elapsed = 0, gold = { loot = 10 } },
             { started = 100 * DAY, elapsed = 1/0, gold = { loot = 10 } },
             { started = 100 * DAY, elapsed = 0/0, gold = { loot = 10 } },
             { started = "soon", elapsed = 900, gold = { loot = 10 } },
             { started = -5, elapsed = 900, gold = { loot = 10 } },
             { elapsed = 900, gold = { loot = 10 } },
             { started = 100 * DAY + 9 * 3600, elapsed = "900", gold = "lots" },
             { started = 100 * DAY + 9 * 3600, elapsed = 900, gold = { a = "x", b = -50, c = 0/0, d = 700 } } }""",
    )
    # Only the last two are usable: "900" is a number string; gold = "lots" counts as 0 gold.
    assert lua.eval("RES.qualifying") == 2, lua.eval("RES.qualifying")
    assert lua.eval("RES.skipped") == 10
    assert row(lua, "blocks", 4)["gold"] == 700
    for bad in ("nil", "5", '"x"', "{}"):
        build(lua, bad)
        assert lua.eval("RES.qualifying") == 0 and lua.eval("RES.ok") is False and lua.eval("RES.bestBlock") is None
    # A clock that fails or returns nonsense skips the session.
    build(lua, "{ S(100, 9, 30, 10) }", "{ localtime = function() return { hour = 99, wday = 1 } end, minSessions = 1 }")
    assert lua.eval("RES.qualifying") == 0 and lua.eval("RES.skipped") == 1
    build(lua, "{ S(100, 9, 30, 10) }", "{ localtime = function() return nil end }")
    assert lua.eval("RES.qualifying") == 0
    build(lua, "{ S(100, 9, 30, 10) }", "nil")  # no opts at all: defaults
    assert lua.eval("RES.qualifying") == 1
    print("ok test_bad_data_is_skipped_not_fatal")


def test_start_time_fallback_and_best_row():
    lua, ns = start()
    # Entries without `started` use ended - elapsed, then archived - elapsed.
    build(
        lua,
        """{ { ended = 100 * DAY + 10 * 3600, elapsed = 3600, gold = { loot = 100 } },
             { archived = 100 * DAY + 10 * 3600, elapsed = 3600, gold = { loot = 100 } },
             S(100, 20, 60, 5000), S(101, 20, 60, 5000) }""",
        "{ localtime = clock(0), minSessions = 1 }",
    )
    assert row(lua, "blocks", 4)["sessions"] == 2  # 09:00 start -> block 09-12
    assert lua.eval("RES.bestBlock") == 7 and row(lua, "blocks", 7)["sessions"] == 2  # 20:00 -> 18-21
    assert lua.eval("RES.blocks[1].gph") is None and lua.eval("RES.blocks[1].bestGph") is None
    print("ok test_start_time_fallback_and_best_row")


def test_best_row_needs_two_sessions():
    lua, ns = start()
    build(lua, "{ S(100, 1, 30, 9000), S(100, 10, 30, 1000), S(100, 20, 30, 1000) }")
    assert lua.eval("RES.ok") is True
    assert lua.eval("RES.bestBlock") is None and lua.eval("RES.bestWeekday") is not None  # all three on one weekday
    assert row(lua, "blocks", 1)["gph"] == 18000  # the rate is still reported, only the star is withheld
    build(lua, "{ S(100, 1, 30, 9000), S(100, 10, 30, 1000), S(101, 10, 30, 1000) }")
    assert lua.eval("RES.bestBlock") == 4, lua.eval("RES.bestBlock")
    build(lua, "{ S(100, 1, 30, 9000), S(101, 10, 30, 1000), S(102, 20, 30, 1000) }")
    assert lua.eval("RES.bestWeekday") is None
    build(lua, "{ S(100, 1, 30, 9000), S(100, 1, 30, 1000), S(101, 10, 30, 99999) }", "{ localtime = clock(0), minRowSessions = 1 }")
    assert lua.eval("RES.bestBlock") == 4
    print("ok test_best_row_needs_two_sessions")


def test_sessions_with_long_pauses_are_skipped():
    lua, ns = start()
    build(
        lua,
        """{ S(100, 9, 300, 1000, { ended = 103 * DAY + 9 * 3600 }),
             S(100, 9, 300, 1000, { archived = 103 * DAY }),
             S(100, 9, 60, 1000, { ended = 100 * DAY + 9 * 3600 + 80 * 60 }),
             S(100, 9, 60, 1000, { ended = 100 * DAY + 9 * 3600 + 4 * 3600 + 1 }),
             S(100, 9, 60, 1000, { ended = 100 * DAY + 9 * 3600 + 4 * 3600 }) }""",
        "{ localtime = clock(0), minSessions = 1 }",
    )
    # Multi-day sessions and one paused for 3 h 1 min are skipped; 20 min pause and exactly one block of pause count.
    assert lua.eval("RES.qualifying") == 2 and lua.eval("RES.skipped") == 3, (lua.eval("RES.qualifying"), lua.eval("RES.skipped"))
    print("ok test_sessions_with_long_pauses_are_skipped")


def test_block_hours_option_and_labels():
    lua, ns = start()
    build(lua, "{ S(100, 5, 30, 10) }", "{ localtime = clock(0), blockHours = 6, minSessions = 1 }")
    assert lua.eval("#RES.blocks") == 4 and row(lua, "blocks", 1)["sessions"] == 1
    build(lua, "{ S(100, 5, 30, 10) }", "{ localtime = clock(0), blockHours = 5, minSessions = 1 }")  # not a divisor of 24
    assert lua.eval("#RES.blocks") == 8 and lua.eval("RES.blockHours") == 3
    assert str(lua.eval("NS.TimeOfDay.BlockLabel(1)")) == "00:00-03:00"
    assert str(lua.eval("NS.TimeOfDay.BlockLabel(8)")) == "21:00-24:00"
    print("ok test_block_hours_option_and_labels")


def test_toc_lists_the_file_and_locales_have_parity():
    lua, ns = start()
    toc = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "GoldPerHour.toc"), encoding="utf-8").read()
    assert "TimeOfDay.lua" in toc.splitlines()
    en = lua_to_py(ns.L)
    de_lua = new_runtime("deDE")
    de = lua_to_py(load_addon(de_lua).L)
    keys = [k for k in en if k.startswith("tod") and k != "today"] + ["subTod"]
    assert len(keys) == 17, keys
    for k in keys:
        assert k in de and de[k] != en[k], k
    assert de["todDay2"] == "Montag" and de["todBlock"] == "Tageszeit"
    print("ok test_toc_lists_the_file_and_locales_have_parity")


HISTORY = """
  local base = math.floor(time() / DAY) * DAY - 3 * DAY  -- midnight UTC, three days ago (stubbed date is UTC)
  GoldPerHourDB.history = {
    { id = 1, started = base + 9 * 3600, archived = base + 11 * 3600, elapsed = 3600, gold = { loot = 100000 } },
    { id = 2, started = base + 10 * 3600, archived = base + 12 * 3600, elapsed = 1800, gold = { loot = 200000 } },
    { id = 3, started = base + 22 * 3600, archived = base + 23 * 3600, elapsed = 3600, gold = { loot = 50000 } },
    { id = 4, started = base + 22 * 3600, archived = base + 23 * 3600, elapsed = 120, gold = { loot = 999999 } },
  }
"""


def cells(ns, i):
    r = ns.statsUi.rows[i]
    return [str(r.cols[c].text) if r.cols[c] is not None else "" for c in range(1, 7)]


def test_dashboard_view_rows_star_export_and_toggle():
    lua, ns = start()
    lua.execute(HISTORY)
    lua.execute("NS.Stats.Show('loot', 'tod')")
    # The fourth session is too short, so three sessions qualify.
    rows = [cells(ns, i) for i in range(1, 9)]
    hdr = [str(ns.statsUi.headers[c].fs.text) for c in range(1, 7)]
    assert hdr[0] == "Time of day" and hdr[1] == "Sessions" and hdr[5] == "Best session", hdr
    assert rows[3][0] == "09:00-12:00" and rows[3][1] == "2", rows[3]
    assert "UI-RaidTargetingIcon_1" in rows[3][4], rows[3]  # 300000 / 1.5 h = 200000/h beats 50000/h
    assert "UI-RaidTargetingIcon_1" not in rows[7][4], rows[7]
    assert "--" in rows[0][1], rows[0]
    csv = str(ns.Stats.ExportCurrentCSV()).split("\n")
    assert csv[0].split(",")[0] == "Time of day" and len(csv) == 9, csv
    assert csv[4] == "09:00-12:00,2,5400,300000,200000,400000", csv[4]
    assert csv[8] == "21:00-24:00,1,3600,50000,50000,50000", csv[8]
    assert csv[1] == "00:00-03:00,0,0,0,--,--", csv[1]
    # KPI: sessions counted and the best block.
    assert str(ns.statsUi.kpis[1].value.text) == "3" and "3 of 4" in str(ns.statsUi.kpis[1].sub.text)
    assert str(ns.statsUi.kpis[2].value.text) == "09:00-12:00"
    # The bar button toggles to the weekday table: seven rows, all three sessions on one day.
    assert ns.statsUi.runsBar.shown is True
    btn = ns.statsUi.runsBar.aggBtn
    assert str(btn.label.text) == "Weekday"
    btn.scripts.OnClick(btn)
    hdr = [str(ns.statsUi.headers[c].fs.text) for c in range(1, 7)]
    assert hdr[0] == "Weekday", hdr
    names = [cells(ns, i)[0] for i in range(1, 8)]
    assert names == ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"], names
    counts = [cells(ns, i)[1] for i in range(1, 8)]
    assert sum(1 for c in counts if "--" not in c) == 1 and "3" in counts, counts
    assert str(ns.statsUi.kpis[3].value.text) == names[[("--" not in c) for c in counts].index(True)]
    assert str(btn.label.text) == "Time of day"
    btn.scripts.OnClick(btn)
    assert cells(ns, 4)[0] == "09:00-12:00"
    print("ok test_dashboard_view_rows_star_export_and_toggle")


def test_empty_state_and_command():
    lua, ns = start()
    lua.execute(
        "GoldPerHourDB.history = { { id = 1, started = time() - 3600, elapsed = 1800, gold = { loot = 10 } },"
        " { id = 2, started = time() - 7200, elapsed = 1800, gold = { loot = 10 } } }"
    )
    lua.globals().SlashCmdList.GOLDPERHOUR("tod")
    assert str(ns.statsUi.kpis[1].value.text) == "2"
    assert "at least 3 sessions" in str(ns.statsUi.rows[1].cols[1].text), ns.statsUi.rows[1].cols[1].text
    assert not ns.statsUi.rows[2].shown, "no table rows below three sessions"
    assert "--" in str(ns.statsUi.kpis[2].value.text)
    assert "--" in str(ns.statsUi.kpis[4].value.text)
    print("ok test_empty_state_and_command")


if __name__ == "__main__":
    test_weighted_rate_not_mean_of_rates()
    test_blocks_and_weekdays_follow_the_local_clock()
    test_default_clock_is_the_games_date_function()
    test_minimum_length_and_count()
    test_bad_data_is_skipped_not_fatal()
    test_start_time_fallback_and_best_row()
    test_best_row_needs_two_sessions()
    test_sessions_with_long_pauses_are_skipped()
    test_block_hours_option_and_labels()
    test_toc_lists_the_file_and_locales_have_parity()
    test_dashboard_view_rows_star_export_and_toggle()
    test_empty_state_and_command()
    print("all ok")
