# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Release 0.33: typed commands that delete data ask first.

    uv run tests/test_release33.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import printed  # noqa: E402
from test_release17_core import fresh  # noqa: E402

POPUPS = """popups = {}
StaticPopup_Show = function(which, text, _, data) popups[#popups + 1] = { which = which, text = text, data = data } end"""


def start():
    lua, ns = fresh()
    lua.execute(POPUPS)
    return lua, ns


def slash(lua, text):
    lua.execute(f'printed = {{}}; SlashCmdList.GOLDPERHOUR("{text}")')
    return printed(lua)


def overrides(lua):
    return lua.eval("#NS.ListItemOverrides()")


def test_overrides_clear_asks_first():
    lua, ns = start()
    lua.execute("NS.SetItemOverride(9701, 'ignore'); NS.SetItemOverride(9702, 'vendor')")
    assert slash(lua, "overrides clear") == []
    assert overrides(lua) == 2, "nothing is deleted before the answer"
    assert lua.eval("popups[1].text") == "Delete all 2 item price overrides?"
    lua.execute("printed = {}; StaticPopupDialogs[popups[1].which].OnAccept(nil, popups[1].data)")
    assert overrides(lua) == 0 and any("cleared" in line for line in printed(lua))
    print("ok test_overrides_clear_asks_first")


def test_nothing_to_clear_needs_no_question():
    lua, ns = start()
    assert any("cleared" in line for line in slash(lua, "overrides clear"))
    assert lua.eval("#popups") == 0
    print("ok test_nothing_to_clear_needs_no_question")


def test_resetglobal_asks_first():
    lua, ns = start()
    lua.execute("resets = 0; NS.Metrics.ResetGlobal = function() resets = resets + 1 end")
    assert slash(lua, "resetglobal") == []
    assert lua.eval("resets") == 0 and lua.eval("popups[1].which") == "GOLDPERHOUR_RESET_GLOBAL"
    lua.execute("printed = {}; StaticPopupDialogs.GOLDPERHOUR_RESET_GLOBAL.OnAccept()")
    assert lua.eval("resets") == 1 and printed(lua), "the answer yes resets and says so"
    print("ok test_resetglobal_asks_first")


if __name__ == "__main__":
    for name, test in list(globals().items()):
        if name.startswith("test_"):
            test()
