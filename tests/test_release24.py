# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Release 0.24: the daily goal shows the time left at the current rate.

    uv run tests/test_release24.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_release17_core import cmd, craft_session, fresh, tooltip_lines  # noqa: E402


def running_session(gold, today, goal=100):
    """20 minutes of session, `gold` copper of it in the last ten, `today` copper looted today, a goal in gold."""
    lua, ns = fresh()
    lua.execute('SlashCmdList.GOLDPERHOUR("start")')
    craft_session(lua, 1200, [(0, 0), (300, 0), (600, 0), (900, gold // 2)], gold)
    lua.execute(f"""
      GoldPerHourDB.settings.goalDailyGold = {goal}
      local real = NS.Ledger.TodayTotals
      NS.Ledger.TodayTotals = function() return {today}, select(2, real()) end
    """)
    return lua, ns


def goal_row(lua):
    return next(x for x in tooltip_lines(lua) if x.startswith("Goal today"))


def test_time_left_follows_the_current_rate():
    # 10g in the last ten minutes is 60g/h; 38g to go take 38 minutes.
    lua, ns = running_session(gold=100000, today=620000)
    assert goal_row(lua) == "Goal today | 62g of 100g (62%) · ~38m", goal_row(lua)
    assert any(x.endswith("(62%) · ~38m") for x in cmd(lua, "status")), cmd(lua, "status")
    lua, ns = running_session(gold=100000, today=995000)
    assert goal_row(lua).endswith("· <1m"), goal_row(lua)
    print("ok test_time_left_follows_the_current_rate")


def test_no_estimate_without_a_basis():
    lua, ns = running_session(gold=100000, today=1000000)
    assert "·" not in goal_row(lua), goal_row(lua)  # reached
    lua, ns = running_session(gold=0, today=620000)
    assert "·" not in goal_row(lua), goal_row(lua)  # nothing looted lately
    lua, ns = running_session(gold=100, today=0, goal=5000)
    assert "·" not in goal_row(lua), goal_row(lua)  # more than a day
    lua, ns = running_session(gold=100000, today=620000)
    lua.execute('SlashCmdList.GOLDPERHOUR("stop")')
    assert "·" not in goal_row(lua), goal_row(lua)  # paused
    lua, ns = running_session(gold=100000, today=620000)
    craft_session(lua, 60, [(0, 0)], 5000)
    assert "·" not in goal_row(lua), goal_row(lua)  # under two minutes of data
    print("ok test_no_estimate_without_a_basis")


if __name__ == "__main__":
    test_time_left_follows_the_current_rate()
    test_no_estimate_without_a_basis()
    print("all ok")
