# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Release 0.29: HUD opacity.

    uv run tests/test_release29.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_release17_core import fresh  # noqa: E402


def watch(lua):
    lua.execute("""
      local f = NS.ui.frame
      f.SetAlpha = function(_, a) hudAlphaNow = a end
      NS.ApplyLiveSettings()""")


def alpha(lua):
    return round(lua.eval("hudAlphaNow"), 2)


def test_default_is_solid():
    lua, ns = fresh()
    watch(lua)
    assert ns.Setting("hudAlpha") == 1 and alpha(lua) == 1
    print("ok test_default_is_solid")


def test_solid_under_the_mouse():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.settings.hudAlpha = 0.5")
    watch(lua)
    assert alpha(lua) == 0.5
    lua.execute("local f = NS.ui.frame; f.IsMouseOver = function() return true end; f.scripts.OnEnter(f, true)")
    assert alpha(lua) == 1
    lua.execute("local f = NS.ui.frame; f.scripts.OnLeave(f)")
    assert alpha(lua) == 1  # onto one of its own bars
    lua.execute("local f = NS.ui.frame; f.IsMouseOver = function() return false end; f.scripts.OnLeave(f)")
    assert alpha(lua) == 0.5
    lua.execute("GoldPerHourDB.settings.hudDarkTheme = true; NS.ApplyLiveSettings()")
    assert alpha(lua) == 0.5
    print("ok test_solid_under_the_mouse")


def test_range():
    lua, ns = fresh("GoldPerHourDB = { elapsed = 1, settings = { hudAlpha = 0 } }")
    assert abs(ns.Setting("hudAlpha") - 0.4) < 1e-9  # never invisible
    lua, ns = fresh(request="{ id = 5, settings = { hudAlpha = 7 } }")
    assert ns.Setting("hudAlpha") == 1
    print("ok test_range")


if __name__ == "__main__":
    test_default_is_solid()
    test_solid_under_the_mouse()
    test_range()
    print("all ok")
