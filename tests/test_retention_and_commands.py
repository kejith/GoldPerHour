# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Coverage for the retention caps (history, ledger, runs, drops, samples), the id-less history migration and
the /gph resume and /gph testalert commands.

    uv run tests/test_retention_and_commands.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import load_addon, new_runtime, printed, db  # noqa: E402


def cmd(lua, text):
    lua.execute("printed = {}")
    lua.execute(f'SlashCmdList.GOLDPERHOUR("{text}")')
    return printed(lua)


def seeded(seed_lua):
    lua = new_runtime()
    lua.execute(seed_lua)
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua


def test_history_trimmed_to_200_on_load():
    lua = seeded("""
      GoldPerHourDB = { history = {} }
      for i = 1, 230 do
        GoldPerHourDB.history[i] = { id = i, started = 1000 + i, archived = 2000 + i, elapsed = 60, gold = {}, coin = {}, items = {} }
      end
      GoldPerHourDB.nextSessionId = 230
    """)
    h = lua.eval("#GoldPerHourDB.history")
    assert h == 200, h
    assert lua.eval("GoldPerHourDB.history[1].id") == 31, "the oldest entries go first"
    assert lua.eval("GoldPerHourDB.history[200].id") == 230
    print("ok test_history_trimmed_to_200_on_load")


def test_archive_keeps_history_at_200():
    lua = seeded("""
      GoldPerHourDB = { history = {} }
      for i = 1, 200 do
        GoldPerHourDB.history[i] = { id = i, started = 1000 + i, archived = 2000 + i, elapsed = 60, gold = {}, coin = {}, items = {} }
      end
      GoldPerHourDB.nextSessionId = 200
    """)
    lua.execute('SlashCmdList.GOLDPERHOUR("start"); now = now + 30; SlashCmdList.GOLDPERHOUR("stop"); SlashCmdList.GOLDPERHOUR("reset")')
    n = lua.eval("#GoldPerHourDB.history")
    assert n <= 200, n
    last = lua.eval("GoldPerHourDB.history[#GoldPerHourDB.history].id")
    assert last == 201 or n == 200, (n, last)
    print("ok test_archive_keeps_history_at_200")


def test_idless_history_gets_unique_ids():
    lua = seeded("""
      GoldPerHourDB = { history = {
        { started = 100, archived = 200, elapsed = 60, gold = {}, coin = {}, items = {} },
        { id = 7, started = 300, archived = 400, elapsed = 60, gold = {}, coin = {}, items = {} },
        { started = 500, archived = 600, elapsed = 60, gold = {}, coin = {}, items = {} },
      } }
    """)
    ids = [lua.eval(f"GoldPerHourDB.history[{i}].id") for i in (1, 2, 3)]
    assert ids[1] == 7, ids
    assert None not in ids and len(set(ids)) == 3, ids
    assert min(ids[0], ids[2]) > 7, f"new ids must continue after the highest existing one: {ids}"
    assert lua.eval("GoldPerHourDB.nextSessionId") >= max(ids)
    print("ok test_idless_history_gets_unique_ids")


def test_ledger_rings_are_capped():
    lua = seeded("""
      GoldPerHourDB = { ledger = {}, runs = {}, drops = {} }
      for i = 1, 1100 do GoldPerHourDB.ledger[i] = { t = i, dir = "in", kind = "quest", amount = 1 } end
      for i = 1, 260 do GoldPerHourDB.runs[i] = { t = i } end
      for i = 1, 260 do GoldPerHourDB.drops[i] = { t = i } end
    """)
    assert lua.eval("#GoldPerHourDB.ledger") == 1000
    assert lua.eval("GoldPerHourDB.ledger[1].t") == 101
    assert lua.eval("#GoldPerHourDB.runs") == 200
    assert lua.eval("GoldPerHourDB.runs[1].t") == 61
    assert lua.eval("#GoldPerHourDB.drops") == 200
    assert lua.eval("GoldPerHourDB.drops[200].t") == 260
    print("ok test_ledger_rings_are_capped")


def test_ledger_push_overshoot_stays_bounded():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    lua.execute('GoldPerHourDB.settings.trackAlways = true')
    ledger = ns.Ledger
    for i in range(1500):
        ledger.RecordCashflow("in", "quest", 10 + i)
    n = lua.eval("#GoldPerHourDB.ledger")
    assert n <= 1000 + 100, n
    assert n >= 1000, n
    lua.execute('fire("PLAYER_LOGOUT")')
    print("ok test_ledger_push_overshoot_stays_bounded")


def test_samples_stay_under_cap():
    lua = new_runtime()
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')
    for _ in range(700):
        lua.execute("now = now + 60; money = money + 100; fire('PLAYER_MONEY'); flushTimers()")
    n = lua.eval("#GoldPerHourDB.session.samples")
    assert 0 < n <= 288, n
    print("ok test_samples_stay_under_cap")


def test_resume_without_argument_and_errors():
    lua = new_runtime()
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    out = cmd(lua, "resume")
    assert any("no archived" in m for m in out), out
    lua.execute("""
      GoldPerHourDB.history = {
        { id = 3, name = "old", started = 100, archived = 200, elapsed = 120, gold = { mobs = 5000 }, coin = { mobs = 5000 }, items = {} },
        { id = 4, name = "new", started = 300, archived = 400, elapsed = 90, gold = { mobs = 7000 }, coin = { mobs = 7000 }, items = {} },
      }
      GoldPerHourDB.nextSessionId = 4
    """)
    out = cmd(lua, "resume 99")
    assert any("99" in m for m in out), out
    assert lua.eval("#GoldPerHourDB.history") == 2, "an unknown id changes nothing"
    cmd(lua, "resume")
    assert lua.eval("#GoldPerHourDB.history") == 1, "the newest session is taken out of the archive"
    assert lua.eval("GoldPerHourDB.history[1].id") == 3
    assert lua.eval("GoldPerHourDB.session.name") == "new"
    cmd(lua, "resume 3")
    names = {lua.eval("GoldPerHourDB.session.name")}
    assert names == {"old"}, names
    d = db(lua)
    assert any(h.get("name") == "new" for h in d["history"]), "the session that was active is archived, not lost"
    print("ok test_resume_without_argument_and_errors")


def test_testalert_plays_sound_and_toast():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.execute("""
      playedSounds = {}
      PlaySound = function(kit, ch) playedSounds[#playedSounds + 1] = { kit = kit, ch = ch } end
      fire("PLAYER_ENTERING_WORLD", true, false)
    """)
    cmd(lua, "testalert")
    assert lua.eval("#playedSounds") >= 1, "testalert plays the alert sound"
    assert ns.ui.dropToast is not None and ns.ui.dropToast.IsShown(ns.ui.dropToast) is True
    print("ok test_testalert_plays_sound_and_toast")


if __name__ == "__main__":
    test_history_trimmed_to_200_on_load()
    test_archive_keeps_history_at_200()
    test_idless_history_gets_unique_ids()
    test_ledger_rings_are_capped()
    test_ledger_push_overshoot_stays_bounded()
    test_samples_stay_under_cap()
    test_resume_without_argument_and_errors()
    test_testalert_plays_sound_and_toast()
    print("all ok")
