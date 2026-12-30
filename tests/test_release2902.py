# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Release 0.29.2: a separate running session per character.

    uv run tests/test_release2902.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import SERIALIZE, load_addon, new_runtime  # noqa: E402


def login(saved=None, char="Aelin", reload=False, on=None):
    """Logs a character in with the save of the previous one; on: sets the setting in that save first."""
    lua = new_runtime()
    if saved:
        lua.execute(saved)
    if on is not None:
        lua.execute(f"GoldPerHourDB.settings.sessionPerChar = {'true' if on else 'false'}")
    lua.execute(f'charName = "{char}"')
    lua.globals().NS = load_addon(lua)
    lua.execute(f'fire("PLAYER_ENTERING_WORLD", {"false, true" if reload else "true, false"}); flushTimers()')
    return lua


def farm(lua, seconds=600):
    lua.execute(f"""
      SlashCmdList.GOLDPERHOUR("start")
      loot = {{ {{ link = LINK, qty = 3, guid = "Creature-0-1-2-3-4-5" }} }}
      fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1); loot = {{}}; fire("LOOT_CLOSED")
      flushTimers()
      now = now + {seconds}
    """)


def logout(lua):
    lua.execute('fire("PLAYER_LOGOUT")')
    return lua.execute(SERIALIZE)("GoldPerHourDB", lua.globals().GoldPerHourDB)


def state(lua):
    """Seconds, looted value and history length of what is live."""
    return lua.eval("math.floor(NS.SessionElapsed())"), lua.eval(
        "(function() local n = 0; for _, v in pairs(GoldPerHourDB.gold) do n = n + v end; return n end)()"
    ), lua.eval("#GoldPerHourDB.history")


def first_farm(on):
    lua = login()
    lua.execute(f"GoldPerHourDB.settings.sessionPerChar = {'true' if on else 'false'}")
    farm(lua)
    elapsed, gold, _ = state(lua)
    assert elapsed >= 600 and gold > 0, (elapsed, gold)
    return logout(lua), elapsed, gold


def test_every_character_keeps_its_session():
    saved, elapsed, gold = first_farm(True)
    lua = login(saved, "Borin")
    assert state(lua) == (0, 0, 0), state(lua)
    farm(lua, 120)
    b_elapsed, b_gold, _ = state(lua)
    saved = logout(lua)
    lua = login(saved, "Aelin")
    assert state(lua) == (elapsed, gold, 0), state(lua)
    lua = login(logout(lua), "Borin")
    assert state(lua) == (b_elapsed, b_gold, 0), state(lua)
    print("ok test_every_character_keeps_its_session")


def test_off_keeps_one_shared_session():
    saved, elapsed, gold = first_farm(False)
    lua = login(saved, "Borin")
    assert state(lua) == (elapsed, gold, 0), state(lua)
    assert lua.eval("GoldPerHourDB.charSessions") is None
    print("ok test_off_keeps_one_shared_session")


def test_turned_on_later_the_session_stays_with_the_current_character():
    saved, elapsed, gold = first_farm(False)
    lua = login(saved, "Borin")
    lua.execute("GoldPerHourDB.settings.sessionPerChar = true")
    lua = login(logout(lua), "Aelin")
    assert state(lua) == (0, 0, 0), state(lua)
    lua = login(logout(lua), "Borin")
    assert state(lua) == (elapsed, gold, 0), state(lua)
    print("ok test_turned_on_later_the_session_stays_with_the_current_character")


def test_turned_off_the_waiting_sessions_go_to_the_history():
    saved, elapsed, gold = first_farm(True)
    lua = login(saved, "Borin")
    farm(lua, 120)
    b_elapsed, b_gold, _ = state(lua)
    lua = login(logout(lua), "Borin", on=False)
    assert state(lua) == (b_elapsed, b_gold, 1), state(lua)
    assert lua.eval("GoldPerHourDB.charSessions") is None
    assert lua.eval("GoldPerHourDB.history[1].elapsed") == elapsed
    assert lua.eval("GoldPerHourDB.history[1].chars.Aelin") is True
    print("ok test_turned_off_the_waiting_sessions_go_to_the_history")


def test_reload_keeps_the_session_running():
    saved, elapsed, gold = first_farm(True)
    lua = login(saved, "Aelin", reload=True)
    assert state(lua)[:2] == (elapsed, gold), state(lua)
    assert lua.eval("GoldPerHourDB.charSessions") is None
    lua.execute("now = now + 30")
    assert state(lua)[0] == elapsed + 30, "the session did not resume"
    print("ok test_reload_keeps_the_session_running")


def test_save_without_owner_and_unknown_name():
    saved, elapsed, gold = first_farm(True)
    lua = login(saved + "\nGoldPerHourDB.sessionChar = nil", "Borin")
    assert state(lua)[:2] == (elapsed, gold), "an unowned session goes to whoever logs in"
    lua = login(logout(lua), "")
    assert state(lua)[:2] == (elapsed, gold)
    assert lua.eval("GoldPerHourDB.sessionChar").startswith("Borin")
    print("ok test_save_without_owner_and_unknown_name")


def test_empty_session_is_not_parked():
    lua = login()
    lua.execute("GoldPerHourDB.settings.sessionPerChar = true")
    lua = login(logout(lua), "Borin")
    assert lua.eval("next(GoldPerHourDB.charSessions or {})") is None
    print("ok test_empty_session_is_not_parked")


if __name__ == "__main__":
    for name, fn in list(globals().items()):
        if name.startswith("test_") and callable(fn):
            fn()
