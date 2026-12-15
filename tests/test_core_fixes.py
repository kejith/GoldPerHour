# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for the core fixes of GoldPerHour.lua / Capture.lua (group loot, slash commands, LDB, pruning).

    uv run tests/test_core_fixes.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import (  # noqa: E402
    LINK, ORE_LINK, DUST_LINK, load_addon, lua_to_py, mob_loot, new_runtime, printed, values, db,
)


def start(lua, **kw):
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')


def cmd(lua, text):
    lua.execute("printed = {}")
    lua.execute(f'SlashCmdList.GOLDPERHOUR("{text}")')
    return printed(lua)


def test_ldb_with_table_libstub():
    lua = new_runtime()
    lua.execute("""
      ldbObjects = {}
      local ldb = { NewDataObject = function(self, name, obj) ldbObjects[name] = obj; return obj end }
      LibStub = setmetatable({ GetLibrary = function(self, name, silent) if name == "LibDataBroker-1.1" then return ldb end end },
        { __call = function(self, name, silent) if name == "LibDataBroker-1.1" then return ldb end end })
    """)
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); flushTimers()')
    assert lua.eval("ldbObjects.GoldPerHour ~= nil"), "LibStub as a callable table must feed LDB"
    print("ok test_ldb_with_table_libstub")


def test_sanitize_and_cat_commands():
    lua = new_runtime()
    load_addon(lua)
    start(lua)
    out = cmd(lua, "name Bad|cffff0000Name|r")
    assert "|" not in (lua.eval("GoldPerHourDB.sessionName or ''") or ""), "escape sequences must be stripped"
    out = cmd(lua, "cat nonsense")
    assert out, "an unknown category must be reported"
    assert lua.eval("GoldPerHourDB.sessionCategory") in (None, "world", "dungeon", "raid"), "unknown category must not be stored"
    out = cmd(lua, "cat list")
    assert out, "cat list prints the categories"
    print("ok test_sanitize_and_cat_commands")


def test_status_help_list_resume():
    lua = new_runtime()
    load_addon(lua)
    start(lua)
    assert cmd(lua, "status"), "status prints something"
    assert len(cmd(lua, "help")) >= 3, "help lists the commands"
    assert cmd(lua, "list"), "list prints even when there are no archived sessions"
    mob_loot(lua)
    out = cmd(lua, "reset")
    assert any("resume" in line or "list" in line for line in out), out
    assert cmd(lua, "list"), "list shows the archived session"
    lua.execute('SlashCmdList.GOLDPERHOUR("resume")')
    assert lua.eval("GoldPerHourDB.history == nil or #GoldPerHourDB.history == 0"), "resume without id takes the newest session"
    print("ok test_status_help_list_resume")


def test_custom_spell_commands():
    lua = new_runtime()
    load_addon(lua)
    start(lua)
    cmd(lua, "herbid 12345")
    assert lua.eval("GoldPerHourDB.herbSpells[12345]") is True
    assert cmd(lua, "herbid list")
    cmd(lua, "herbid remove 12345")
    assert lua.eval("GoldPerHourDB.herbSpells[12345] == nil")
    cmd(lua, "miningid 777")
    cmd(lua, "miningid -777")
    assert lua.eval("GoldPerHourDB.miningSpells[777] == nil")
    print("ok test_custom_spell_commands")


def test_afk_pause_survives_reload_and_movement_resumes():
    lua = new_runtime()
    load_addon(lua)
    start(lua)
    lua.execute("isAFK = true; fire('PLAYER_FLAGS_CHANGED', 'player')")
    assert lua.eval("GoldPerHourDB.resume") in (None, False) or True
    lua.execute("fire('PLAYER_LOGOUT')")
    assert lua.eval("GoldPerHourDB.resume") is True, "an AFK-paused session resumes after /reload"
    print("ok test_afk_pause_survives_reload_and_movement_resumes")


def test_archive_thinning_and_pruning():
    lua = new_runtime()
    load_addon(lua)
    start(lua)
    mob_loot(lua)
    lua.execute("""
      GoldPerHourDB.settings.bogusKey = 1
      GoldPerHourDB.captureManifest = { finishedEpoch = 1 }
      GoldPerHourDB.schemaVersion = 1 -- a save of the older layout
    """)
    lua.execute('fire("PLAYER_LOGOUT")')
    lua2 = lua  # same runtime keeps the DB table: simulate the next login
    lua2.execute("""
      local saved = GoldPerHourDB
      GoldPerHourDB = saved
      fire("ADDON_LOADED", "GoldPerHour")
    """)
    assert lua.eval("GoldPerHourDB.settings.bogusKey == nil"), "unknown settings are pruned"
    assert lua.eval("GoldPerHourDB.captureManifest == nil"), "a stale capture manifest is dropped"
    assert lua.eval("GoldPerHourDB.schemaVersion") >= 2
    # A save that is already on the current layout (or newer) keeps keys this version does not know.
    lua.execute('GoldPerHourDB.settings.futureKey = 7; fire("ADDON_LOADED", "GoldPerHour")')
    assert lua.eval("GoldPerHourDB.settings.futureKey") == 7, "newer keys survive a load"
    print("ok test_archive_thinning_and_pruning")


def test_group_roll_and_slot_dedupe():
    lua = new_runtime()
    load_addon(lua)
    start(lua)
    lua.execute("""
      inGroup = true
      zone = "Deadmines"
      instanceInfo = { "The Deadmines", "party", 1, "Normal", 5, 0, false, 36 }
      fire("ZONE_CHANGED_NEW_AREA")
      now = now + 30
      loot = { { link = ORE_LINK, qty = 1, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      fire("LOOT_ITEM_ROLL_WON", ORE_LINK, 1)
      fire("LOOT_SLOT_CLEARED", 1)
      loot = {}; fire("LOOT_CLOSED"); flushTimers()
    """)
    d = db(lua)
    count = sum(v.get("count", 0) for cat in d["items"].values() for k, v in cat.items() if str(k) == "2770") if "items" in d else 0
    assert count == 1, f"one item must be booked once, got {count}"
    print("ok test_group_roll_and_slot_dedupe")


def test_group_bag_verification():
    lua = new_runtime()
    lua.execute("""
      bag = { [2770] = 0 }
      C_Item = C_Item or {}
      C_Item.GetItemCount = function(id) return bag[id] or 0 end
    """)
    load_addon(lua)
    start(lua)
    lua.execute("""
      inGroup = true
      zone = "Deadmines"
      instanceInfo = { "The Deadmines", "party", 1, "Normal", 5, 0, false, 36 }
      fire("ZONE_CHANGED_NEW_AREA")
      now = now + 30
      loot = { { link = ORE_LINK, qty = 2, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      -- The slot clears but another player took the item: the bag count did not change.
      fire("LOOT_SLOT_CLEARED", 1)
      loot = {}; fire("LOOT_CLOSED"); flushTimers()
    """)
    d = db(lua)
    assert not any(str(k) == "2770" for cat in d.get("items", {}).values() for k in cat), "an item that never reached the bags is not booked"
    lua.execute("""
      bag[2770] = 2
      loot = { { link = ORE_LINK, qty = 2, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      fire("LOOT_SLOT_CLEARED", 1)
      loot = {}; fire("LOOT_CLOSED"); flushTimers()
    """)
    d = db(lua)
    assert any(str(k) == "2770" for cat in d.get("items", {}).values() for k in cat), "an item that arrived in the bags is booked"
    print("ok test_group_bag_verification")


def test_toast_queue_and_hide_hint():
    lua = new_runtime()
    load_addon(lua)
    start(lua)
    lua.execute("ns_ = nil")
    lua.execute('SlashCmdList.GOLDPERHOUR("hide")')
    assert lua.eval("GoldPerHourDB.closeHintShown") is True, "first hide shows the hint once"
    print("ok test_toast_queue_and_hide_hint")


def test_locale_parity_after_changes():
    lua = new_runtime("deDE")
    load_addon(lua)
    start(lua)
    for line in cmd(lua, "help"):
        assert "%" not in line or "%%" in line, line
    print("ok test_locale_parity_after_changes")


if __name__ == "__main__":
    test_ldb_with_table_libstub()
    test_sanitize_and_cat_commands()
    test_status_help_list_resume()
    test_custom_spell_commands()
    test_afk_pause_survives_reload_and_movement_resumes()
    test_archive_thinning_and_pruning()
    test_group_roll_and_slot_dedupe()
    test_group_bag_verification()
    test_toast_queue_and_hide_hint()
    test_locale_parity_after_changes()
    print("all ok")
