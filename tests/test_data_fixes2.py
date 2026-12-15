# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Regression tests for the second data-layer review: wealth point collapsing, split-gold bursts, lockout resets,
reputation partial consumption.

    uv run tests/test_data_fixes2.py
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from test_addon import db, load_addon, new_runtime, values  # noqa: E402,F401
from test_data_fixes import ENTER_DUNGEON, LEAVE_DUNGEON, started  # noqa: E402


def test_wealth_points_do_not_slide():
    """Steady farming with gaps under the collapse window still produces points (the old code kept only two)."""
    lua = new_runtime()
    started(lua)
    lua.execute("""
      for i = 1, 40 do
        now = now + 33
        money = money + 1000
        fire("PLAYER_MONEY")
        flushTimers()
      end
    """)
    hist = values(db(lua)["wealth"]["chars"]["Tester-Everlook"]["history"])
    assert len(hist) >= 10, [list(values(p)) for p in hist]
    stamps = [list(values(p))[0] for p in hist]
    assert stamps == sorted(stamps), "points stay chronological"
    print("ok test_wealth_points_do_not_slide")


def test_split_gold_burst_books_each_coin_once():
    """Two equal split-gold PLAYER_MONEY events before their two chat lines: both coins are loot, none is 'other'."""
    lua = new_runtime()
    started(lua)
    lua.execute(ENTER_DUNGEON)
    lua.execute("""
      now = now + 45
      money = money + 1000; fire("PLAYER_MONEY")
      money = money + 1000; fire("PLAYER_MONEY")
      fire("CHAT_MSG_MONEY", "Your share of the loot is 10 Silver.")
      fire("CHAT_MSG_MONEY", "Your share of the loot is 10 Silver.")
    """)
    d = db(lua)
    assert d["coin"]["dungeon"] == 2000, d["coin"]
    day = next(iter(d["daily"].values()))
    assert day["cashflow"]["income"].get("other", 0) == 0, day["cashflow"]
    assert not [e for e in values(d["ledger"]) if e["kind"] == "other"], d["ledger"]
    print("ok test_split_gold_burst_books_each_coin_once")


def test_split_gold_during_vendor_window_is_reclassified():
    lua = new_runtime()
    started(lua)
    lua.execute(ENTER_DUNGEON)
    lua.execute("""
      now = now + 45
      fire("MERCHANT_SHOW")
      money = money + 1000; fire("PLAYER_MONEY")
      fire("CHAT_MSG_MONEY", "Your share of the loot is 10 Silver.")
    """)
    d = db(lua)
    assert d["coin"]["dungeon"] == 1000, d["coin"]
    day = next(iter(d["daily"].values()))
    assert day["cashflow"]["income"].get("vendor", 0) == 0, day["cashflow"]
    print("ok test_split_gold_during_vendor_window_is_reclassified")


def _enter(lua, name, ident):
    lua.execute(f"""
      instanceInfo = {{ "{name}", "party", 1, "Normal", 5, 0, false, {ident} }}
      fire("ZONE_CHANGED_NEW_AREA")
    """)


def test_lockout_reset_from_outside_the_addon():
    """A reset through ResetInstances() (portrait menu, another addon) or the system message makes the next entry new."""
    lua = new_runtime()
    lua.execute("ResetInstances = function() end")  # exists before the addon installs its hooks
    started(lua)
    lua.execute("inGroup = true; zone = 'Deadmines'")
    _enter(lua, "The Deadmines", 36)
    lua.execute(LEAVE_DUNGEON)
    lua.execute("now = now + 120")
    _enter(lua, "The Deadmines", 36)
    n = len(values(db(lua)["lockouts"]))
    assert n == 1, ("re-entry within the hour is the same instance", n)
    lua.execute(LEAVE_DUNGEON)
    # An in-game reset that this addon did not trigger itself.
    lua.execute("now = now + 120; ResetInstances()")
    _enter(lua, "The Deadmines", 36)
    n = len(values(db(lua)["lockouts"]))
    assert n == 2, ("entry after a reset is a new instance", n)
    # The reset system message of a group leader.
    lua.execute(LEAVE_DUNGEON)
    lua.execute('now = now + 120; INSTANCE_RESET_SUCCESS = "%s has been reset."; fire("CHAT_MSG_SYSTEM", "The Deadmines has been reset.")')
    _enter(lua, "The Deadmines", 36)
    n = len(values(db(lua)["lockouts"]))
    assert n == 3, ("entry after the leader's reset is a new instance", n)
    print("ok test_lockout_reset_from_outside_the_addon")


if __name__ == "__main__":
    test_wealth_points_do_not_slide()
    test_split_gold_burst_books_each_coin_once()
    test_split_gold_during_vendor_window_is_reclassified()
    test_lockout_reset_from_outside_the_addon()
    print("all ok")
