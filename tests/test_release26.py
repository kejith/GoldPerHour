# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Release 0.26: a chat summary when a dungeon or raid run ends.

    uv run tests/test_release26.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import printed  # noqa: E402
from test_release17_core import fresh  # noqa: E402

INSIDE = 'instanceInfo = { "Deadmines", "party", 1, "Normal", 5, 0, false, 36 }'
OUTSIDE = 'instanceInfo = { "Westfall", "none", 0, "", 0, 0, false, 0 }'
ENTER = 'fire("PLAYER_ENTERING_WORLD", false, false)'


def run_dungeon(lua, copper, seconds, leave=ENTER):
    lua.execute(f"""
      {INSIDE}; {ENTER}
      GoldPerHourDB.activeRun.started = GoldPerHourDB.activeRun.started - {seconds}
      GoldPerHourDB.activeRun.coin = {copper}
      printed = {{}}
      {OUTSIDE}; {leave}""")
    return [x for x in printed(lua) if "Deadmines: " in x]


def earlier(lua, *rows):
    """Earlier one-hour runs: (instanceID, difficulty, gold)."""
    text = ", ".join(
        f'{{ instance = "Deadmines", instanceID = {i}, difficulty = "{d}", elapsed = 3600, total = {g * 10000} }}'
        for i, d, g in rows
    )
    lua.execute(f"GoldPerHourDB.runs = {{ {text} }}")


def test_line_compares_with_the_same_instance():
    lua, ns = fresh()
    earlier(lua, (36, "Normal", 10), (36, "Normal", 30), (36, "Heroic", 900), (99, "Normal", 900))
    lines = run_dungeon(lua, 250000, 3600)
    assert len(lines) == 1 and "(+25% against your average of 2 runs)" in lines[0] and "1h 00m" in lines[0], lines
    lua, ns = fresh()
    earlier(lua, (36, "Normal", 10), (36, "Normal", 20))
    assert "(your best of 3 runs)" in run_dungeon(lua, 250000, 3600)[0]
    lua, ns = fresh()
    earlier(lua, (36, "Normal", 10))
    assert "(" not in run_dungeon(lua, 250000, 3600)[0].split("Deadmines: ")[1]
    print("ok test_line_compares_with_the_same_instance")


def test_quiet_cases():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.settings.runSummary = false")
    assert run_dungeon(lua, 250000, 3600) == []
    lua, ns = fresh()
    assert run_dungeon(lua, 0, 3600) == []  # nothing earned
    lua, ns = fresh()
    lua.execute("UnitIsDeadOrGhost = function() return true end")
    assert run_dungeon(lua, 250000, 3600) == []  # corpse run after a wipe
    assert lua.eval("#GoldPerHourDB.runs") == 1  # recorded all the same
    lua, ns = fresh()
    lua.execute(f"{INSIDE}; {ENTER}; GoldPerHourDB.activeRun.coin = 5000; printed = {{}}; {ENTER}")
    assert not [x for x in printed(lua) if "Deadmines: " in x]  # a /reload inside goes on with the run
    print("ok test_quiet_cases")


def test_a_run_that_ended_with_a_logout_is_not_announced():
    lua, ns = fresh()
    lines = run_dungeon(lua, 250000, 3600, 'GoldPerHourDB.activeRun.char = "Other-Realm"; ' + ENTER)
    assert lines == [] and lua.eval("#GoldPerHourDB.runs") == 1, lines
    print("ok test_a_run_that_ended_with_a_logout_is_not_announced")


if __name__ == "__main__":
    test_line_compares_with_the_same_instance()
    test_quiet_cases()
    test_a_run_that_ended_with_a_logout_is_not_announced()
    print("all ok")
