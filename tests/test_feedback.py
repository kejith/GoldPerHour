# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""The feedback window: its links, the HUD menu entry and the slash command.

    uv run tests/test_feedback.py
"""

import os
import sys
from urllib.parse import parse_qs, urlsplit

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import toc  # noqa: E402
from test_hud_ux import cmd, fresh  # noqa: E402

BUILD = 'GetBuildInfo = function() return "1.60.1", "70009" end'


def shown(lua):
    return lua.eval("NS.Feedback.window:IsShown()")


def test_command_shows_links_without_personal_data():
    lua, ns = fresh(BUILD, "deDE")
    lua.globals().NS = ns
    cmd(lua, "feedback")
    assert shown(lua)
    github = urlsplit(ns.Feedback.window.github.url)
    assert github.path == "/kejith/GoldPerHour/issues/new"
    query = parse_qs(github.query)
    assert query == {"template": ["feedback.yml"], "version": [toc()[0]["Version"]], "client": ["deDE 1.60.1 70009"]}, query
    assert ns.Feedback.window.curseforge.url.endswith("/goldperhour-forever/comments")
    print("ok test_command_shows_links_without_personal_data")


def test_form_has_the_fields_the_link_fills():
    with open(os.path.join(HERE, "..", ".github", "ISSUE_TEMPLATE", "feedback.yml"), encoding="utf-8") as f:
        form = f.read()
    for field in ("version", "client"):
        assert f"id: {field}\n" in form, field
    print("ok test_form_has_the_fields_the_link_fills")


def test_menu_entry_opens_the_window():
    lua, ns = fresh()
    lua.globals().NS = ns
    lua.execute('for _, e in ipairs(NS.HudMenuEntries()) do if e.text == NS.L.feedback .. "..." then e.onClick() end end')
    assert shown(lua)
    print("ok test_menu_entry_opens_the_window")


if __name__ == "__main__":
    test_command_shows_links_without_personal_data()
    test_form_has_the_fields_the_link_fills()
    test_menu_entry_opens_the_window()
    print("all ok")
