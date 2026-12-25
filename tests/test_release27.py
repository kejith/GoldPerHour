# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Release 0.27: a warning before the instance limit is reached.

    uv run tests/test_release27.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import printed  # noqa: E402
from test_release17_core import fresh  # noqa: E402

ENTER = 'fire("PLAYER_ENTERING_WORLD", false, false)'


def enter(lua, instance_id=36):
    lua.execute(f"""
      printed = {{}}
      instanceInfo = {{ "Deadmines", "party", 1, "Normal", 5, 0, false, {instance_id} }}; {ENTER}""")
    return [x for x in printed(lua) if "Instan" in x and "imit" in x]


def used(lua, *minutes_ago):
    rows = ", ".join(
        f'{{ instanceID = {i}, char = "Alt-Realm", difficulty = "Normal", entered = time() - {m * 60} }}'
        for i, m in enumerate(minutes_ago, 1000)
    )
    lua.execute(f"GoldPerHourDB.lockouts = {{ {rows} }}")


def test_hourly_limit():
    lua, ns = fresh()
    used(lua, 48, 20)
    assert enter(lua) == []  # the third entry
    lua, ns = fresh()
    used(lua, 48, 20, 10)
    lines = enter(lua)
    assert len(lines) == 1, lines
    assert "4 of 5 this hour. One more entry is free. The next one frees up in 12m" in lines[0], lines
    assert enter(lua) == []  # still the same run
    lua, ns = fresh()
    used(lua, 48, 20, 10, 5)
    assert "5 of 5 this hour. No entry is left." in enter(lua)[0]
    print("ok test_hourly_limit")


def test_daily_limit_wins_when_it_is_the_tighter_one():
    lua, ns = fresh()
    used(lua, *[1380 - 10 * i for i in range(28)])  # the oldest one is 23 hours ago
    lines = enter(lua)
    assert "29 of 30 in 24 hours. One more entry is free. The next one frees up in 1h 00m" in lines[0], lines
    print("ok test_daily_limit_wins_when_it_is_the_tighter_one")


def test_quiet_when_off_and_when_walking_back_in():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.settings.lockoutWarn = false")
    used(lua, 48, 20, 10)
    assert enter(lua) == []
    lua, ns = fresh()
    used(lua, 48, 20, 10)
    assert len(enter(lua)) == 1
    lua.execute(f'instanceInfo = {{ "Westfall", "none", 0, "", 0, 0, false, 0 }}; {ENTER}')
    assert enter(lua) == []  # a corpse run is not a new instance
    print("ok test_quiet_when_off_and_when_walking_back_in")


def test_german():
    lua, ns = fresh(locale="deDE")
    used(lua, 48, 20, 10)
    assert "4 von 5 in dieser Stunde. Ein Eintritt ist noch frei." in enter(lua)[0]
    print("ok test_german")


if __name__ == "__main__":
    test_hourly_limit()
    test_daily_limit_wins_when_it_is_the_tighter_one()
    test_quiet_when_off_and_when_walking_back_in()
    test_german()
    print("all ok")
