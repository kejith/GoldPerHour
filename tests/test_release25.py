# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Release 0.25: a chat summary when a session ends.

    uv run tests/test_release25.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import printed  # noqa: E402
from test_release17_core import cmd, craft_session, fresh  # noqa: E402


def history(lua, *rates, elapsed=3600):
    """Earlier sessions of `elapsed` seconds with the given gold per hour."""
    rows = ", ".join(
        f"{{ id = {i}, elapsed = {elapsed}, gold = {{ loot = {int(r * 10000 * elapsed / 3600)} }} }}"
        for i, r in enumerate(rates, 1)
    )
    lua.execute(f"GoldPerHourDB.history = {{ {rows} }}; GoldPerHourDB.nextSessionId = 100")


def summaries(lines):
    return [x for x in lines if "Session: " in x]


def ended(rates, gold, elapsed=3600, **kw):
    lua, ns = fresh()
    history(lua, *rates, **kw)
    craft_session(lua, elapsed, [(0, 0)], gold)
    return lua, summaries(cmd(lua, "reset"))


def test_compares_with_the_average_of_earlier_sessions():
    _, lines = ended([10, 20, 30], 250000)  # 25g/h against 20g/h
    assert len(lines) == 1 and "(+25% against your average)" in lines[0] and "1h 00m" in lines[0], lines
    _, lines = ended([10, 20, 30], 100000)
    assert "(-50% against your average)" in lines[0], lines
    _, lines = ended([10, 20, 30], 310000)
    assert "(your best session so far)" in lines[0], lines
    print("ok test_compares_with_the_average_of_earlier_sessions")


def test_no_comparison_without_a_basis():
    for rates, kw in (([10, 20], {}), ([10, 20, 30], {"elapsed": 200}), ([0, 0, 0], {})):
        _, lines = ended(rates, 250000, **kw)
        assert len(lines) == 1 and "(" not in lines[0].split("Session: ")[1], (rates, lines)
    _, lines = ended([10, 20, 30], 50000, 120)  # a two-minute session is not compared
    assert len(lines) == 1 and "average" not in lines[0], lines
    print("ok test_no_comparison_without_a_basis")


def test_nothing_to_say():
    assert ended([10, 20, 30], 0)[1] == []
    assert ended([10, 20, 30], 5000, 30)[1] == []
    print("ok test_nothing_to_say")


def test_the_confirmation_of_the_menu_prints_it_once_too():
    lua, ns = fresh()
    history(lua, 10, 20, 30)
    craft_session(lua, 3600, [(0, 0)], 250000)
    lua.execute('printed = {}; StaticPopupDialogs["GOLDPERHOUR_RESET"].OnAccept()')
    assert len(summaries(printed(lua))) == 1, printed(lua)
    lua.execute('printed = {}; StaticPopupDialogs["GOLDPERHOUR_RESET"].OnAccept()')
    assert summaries(printed(lua)) == [], printed(lua)  # nothing was archived
    print("ok test_the_confirmation_of_the_menu_prints_it_once_too")


def test_german():
    lua, ns = fresh(locale="deDE")
    history(lua, 10, 20, 30)
    craft_session(lua, 3600, [(0, 0)], 250000)
    out = " | ".join(cmd(lua, "reset"))
    assert "Sitzung: " in out and "(+25% gegenüber deinem Schnitt)" in out, out
    print("ok test_german")


if __name__ == "__main__":
    test_compares_with_the_average_of_earlier_sessions()
    test_no_comparison_without_a_basis()
    test_nothing_to_say()
    test_the_confirmation_of_the_menu_prints_it_once_too()
    test_german()
    print("all ok")
