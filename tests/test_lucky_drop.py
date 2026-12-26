# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""The gold/h without the one drop that carries a session.

    uv run tests/test_lucky_drop.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import printed  # noqa: E402
from test_release17_core import fresh, tooltip_lines  # noqa: E402


def session(lua, items, elapsed=3600):
    """items = (name, count, gold of the stack), looted in the running session."""
    lua.execute(f'GoldPerHourDB.elapsed = {elapsed}; GoldPerHourDB.items.overworld = {{}}')
    total = 0
    for index, (name, count, gold) in enumerate(items, 1):
        total += gold * 10000
        lua.execute(f"""GoldPerHourDB.items.overworld[{index}] = {{ id = {index}, link = "[{name}]",
          count = {count}, value = {gold * 10000}, vendorValue = 0 }}""")
    lua.execute(f"GoldPerHourDB.gold.overworld = {total}")


def row(lua):
    return next((x for x in tooltip_lines(lua) if x.startswith("Without ")), None)


def test_tooltip_shows_the_rate_without_the_drop():
    lua, ns = fresh()
    session(lua, [("Blade", 1, 30), ("Cloth", 200, 10)])
    assert row(lua) == "Without [Blade] | 10g/h", row(lua)
    print("ok test_tooltip_shows_the_rate_without_the_drop")


def test_quiet_cases():
    lua, ns = fresh()
    session(lua, [("Ore", 200, 30), ("Cloth", 200, 10)])  # big stacks, no single piece stands out
    assert row(lua) is None, row(lua)
    session(lua, [("Blade", 1, 9), ("Cloth", 200, 31)])  # under a quarter
    assert row(lua) is None, row(lua)
    session(lua, [("Blade", 1, 30)])  # nothing besides it
    assert row(lua) is None, row(lua)
    session(lua, [("Blade", 1, 30), ("Cloth", 200, 10)], elapsed=200)  # too short
    assert row(lua) is None, row(lua)
    print("ok test_quiet_cases")


def test_session_summary_names_it():
    lua, ns = fresh()
    session(lua, [("Blade", 1, 30), ("Cloth", 200, 10)])
    lua.execute('printed = {}; SlashCmdList.GOLDPERHOUR("reset")')
    line = next(x for x in printed(lua) if "Session: " in x)
    assert "without [Blade]: " in line, line
    print("ok test_session_summary_names_it")


if __name__ == "__main__":
    test_tooltip_shows_the_rate_without_the_drop()
    test_quiet_cases()
    test_session_summary_names_it()
    print("all ok")
