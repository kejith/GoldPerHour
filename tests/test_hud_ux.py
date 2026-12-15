# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""HUD-side UX fixes: first-run defaults and welcome, notable-drop sound throttle, slash help, headline cycling,
tooltip wording and hints, auto-pause chat lines, and the extra idle-activity events.

    uv run tests/test_hud_ux.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import load_addon, new_runtime, printed, db, values, lua_to_py  # noqa: E402


def cmd(lua, text):
    lua.execute("printed = {}")
    lua.execute(f'SlashCmdList.GOLDPERHOUR("{text}")')
    return printed(lua)


def fresh(seed=None, locale="enUS"):
    lua = new_runtime(locale)
    if seed:
        lua.execute(seed)
    ns = load_addon(lua)
    lua.execute("printed = {}")
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua, ns


def test_new_install_defaults_and_welcome_once():
    lua, ns = fresh()
    assert ns.Setting("autoStart") is True and ns.Setting("minDropValue") == 250000
    out = printed(lua)
    assert sum("/gph help" in p and "dashboard" in p for p in out) == 1, out
    assert db(lua)["welcomed"] is True
    # A second login of the same save: no welcome, settings stay.
    lua.execute('fire("PLAYER_LOGOUT")')
    lua.execute("printed = {}")
    ns2 = load_addon(lua)
    lua.execute('entered = nil; fire("PLAYER_ENTERING_WORLD", true, false)')
    assert not any("/gph help" in p and "dashboard" in p for p in printed(lua)), printed(lua)
    assert ns2.Setting("autoStart") is True
    print("ok test_new_install_defaults_and_welcome_once")


def test_new_install_first_loot_starts_session():
    lua, ns = fresh()
    lua.execute("""
      loot = { { link = LINK, qty = 2, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1)
      loot = {}; fire("LOOT_CLOSED")""")
    assert ns.IsSessionRunning() is True
    print("ok test_new_install_first_loot_starts_session")


def test_existing_save_keeps_its_settings_and_gets_no_welcome():
    lua, ns = fresh('GoldPerHourDB = { elapsed = 120, settings = { scale = 1.1 }, gold = { loot = 500 } }')
    assert ns.Setting("autoStart") is False and ns.Setting("minDropValue") == 50000
    assert not any("/gph help" in p and "dashboard" in p for p in printed(lua)), printed(lua)
    assert db(lua)["welcomed"] is True
    print("ok test_existing_save_keeps_its_settings_and_gets_no_welcome")


def test_drop_sound_is_throttled_and_follows_the_toast():
    lua, ns = fresh()
    lua.execute("""
      playedSounds = {}
      PlaySound = function(kit, ch) playedSounds[#playedSounds + 1] = kit end
      for i = 1, 5 do
        NS_OnDrop = NS_OnDrop or nil
      end
    """)
    lua.globals().NS = ns
    drop = 'NS.OnNotableDrop({ id = 19019, name = "X", quality = 4, count = 1, value = 300000 }, nil)'
    # Toast on: five drops, one banner on screen, one sound.
    lua.execute("; ".join([drop] * 5))
    assert lua.eval("#playedSounds") == 1, lua.eval("#playedSounds")
    # Toast off: sound at most once per 2 seconds.
    lua.execute("""
      GoldPerHourDB.settings.dropAlertToast = false
      playedSounds = {}
      now = now + 10
    """)
    lua.execute("; ".join([drop] * 3))
    assert lua.eval("#playedSounds") == 1
    lua.execute("now = now + 3")
    lua.execute(drop)
    assert lua.eval("#playedSounds") == 2
    # Sound off: silent.
    lua.execute("GoldPerHourDB.settings.dropAlertSound = false; playedSounds = {}; now = now + 10")
    lua.execute(drop)
    assert lua.eval("#playedSounds") == 0
    print("ok test_drop_sound_is_throttled_and_follows_the_toast")


def test_slash_help_unknown_and_toast_reset():
    lua, ns = fresh()
    out = cmd(lua, "bogus")
    assert out and "Unknown command" in out[-1] and len(out) == 1, out
    short = " ".join(cmd(lua, "help"))
    assert "capture" not in short and "debug" not in short and "herbid" not in short and "help all" in short
    full = " ".join(cmd(lua, "help all"))
    assert "capture" in full and "debug" in full and "toast reset" in full and "herbid" in full
    # Malformed arguments of known commands still show the full usage.
    assert "herbid <id|-id|list>" in " ".join(cmd(lua, "herbid"))
    # Bare /gph still toggles the HUD.
    lua.globals().NS = ns
    shown = lua.eval("NS.ui.frame:IsShown()")
    cmd(lua, "")
    assert lua.eval("NS.ui.frame:IsShown()") != shown
    cmd(lua, "")
    # Toast position: reset clears the saved place.
    lua.execute('GoldPerHourDB.toastPos = { "TOP", "TOP", 50, -50 }')
    out = cmd(lua, "toast reset")
    assert db(lua).get("toastPos") is None and any("reset" in p for p in out), out
    print("ok test_slash_help_unknown_and_toast_reset")


def test_headline_cycling_skips_metrics_without_data():
    lua, ns = fresh("playerLevel = 58; playerXP = 90000; playerXPMax = 100000")
    lua.globals().NS = ns
    assert lua.eval('NS.NextHudMetric("gold")') == "gold"  # nothing else has data
    lua.execute('SlashCmdList.GOLDPERHOUR("start")')
    lua.execute("""
      fire("CHAT_MSG_COMBAT_XP_GAIN", "Wolf dies, you gain 2000 experience.")
      playerXP = 92000; fire("PLAYER_XP_UPDATE", "player")
      now = now + 60; tick()
    """)
    assert lua.eval('NS.NextHudMetric("gold")') == "xp"
    assert lua.eval('NS.NextHudMetric("xp")') == "gold"  # honor and rep are empty
    lua.execute("""
      fire("CHAT_MSG_COMBAT_FACTION_CHANGE", "Reputation with Argent Dawn increased by 500.")
    """)
    assert lua.eval('NS.NextHudMetric("xp")') in ("rep", "gold")
    print("ok test_headline_cycling_skips_metrics_without_data")


def tooltip_lines(lua, ns):
    lua.execute("""
      ttLines = {}
      GameTooltip.AddLine = function(_, t) ttLines[#ttLines + 1] = t end
      GameTooltip.AddDoubleLine = function(_, l, r) ttLines[#ttLines + 1] = tostring(l) .. " | " .. tostring(r) end
    """)
    lua.globals().NS = ns
    lua.execute("NS.ui.frame.scripts.OnEnter(NS.ui.frame, true)")
    return values(lua_to_py(lua.globals().ttLines))


def test_hud_tooltip_wording_and_lock_hint():
    lua, ns = fresh()
    lua.execute('SlashCmdList.GOLDPERHOUR("start"); now = now + 20')
    lines = " || ".join(tooltip_lines(lua, ns))
    assert "per hour after 1 minute" in lines, lines  # warm-up explained while the headline shows "--"
    assert "Drag to move" in lines and "All sessions" in lines
    assert "Session |" not in lines  # clock and state are on the HUD itself
    lua.execute("GoldPerHourDB.settings.hudLocked = true; now = now + 120")
    lines = " || ".join(tooltip_lines(lua, ns))
    assert "Drag to move" not in lines and "Right-click for dashboard" in lines, lines
    assert "per hour after 1 minute" not in lines
    print("ok test_hud_tooltip_wording_and_lock_hint")


def test_hidden_hint_is_one_line_and_only_once():
    lua, ns = fresh()
    out = cmd(lua, "hide")
    assert len(out) == 1 and "AddOn Compartment" in out[0] and "minimap" not in out[0].lower(), out
    cmd(lua, "show")
    out = cmd(lua, "hide")
    assert len(out) == 1 and "hidden" in out[0] and "Compartment" not in out[0], out
    print("ok test_hidden_hint_is_one_line_and_only_once")


def test_autopause_chat_lines_only_once_per_session():
    lua, ns = fresh()
    lua.execute("""
      isAFK = false
      SlashCmdList.GOLDPERHOUR("start")
      GoldPerHourDB.settings.afkAutoPause = true
    """)
    lua.execute("printed = {}")
    for _ in range(3):
        lua.execute("""
          isAFK = true; fire("PLAYER_FLAGS_CHANGED", "player")
          isAFK = false; fire("PLAYER_FLAGS_CHANGED", "player")
        """)
    out = printed(lua)
    assert sum("auto-paused" in p for p in out) == 1 and sum("auto-resumed" in p for p in out) == 1, out
    assert ns.IsSessionRunning() is True  # the pauses and resumes still happened
    # A new session says it again.
    lua.execute('SlashCmdList.GOLDPERHOUR("reset"); SlashCmdList.GOLDPERHOUR("start"); printed = {}')
    lua.execute('isAFK = true; fire("PLAYER_FLAGS_CHANGED", "player")')
    assert sum("auto-paused" in p for p in printed(lua)) == 1
    print("ok test_autopause_chat_lines_only_once_per_session")


def test_crafting_and_bank_count_as_activity():
    lua, ns = fresh()
    lua.execute("""
      GoldPerHourDB.settings.afkAutoPause = true
      GoldPerHourDB.settings.idlePauseMinutes = 1
      SlashCmdList.GOLDPERHOUR("start")
      fire("PLAYER_STARTED_MOVING")
      now = now + 50
      fire("TRADE_SKILL_SHOW")
      now = now + 50
      tick()
    """)
    assert ns.IsSessionRunning() is True, "crafting counts as activity"
    lua.execute("""
      now = now + 50
      fire("BANKFRAME_OPENED")
      now = now + 50
      tick()
    """)
    assert ns.IsSessionRunning() is True, "banking counts as activity"
    lua.execute("now = now + 70; tick()")
    assert ns.IsSessionRunning() is False, "real idleness still pauses"
    print("ok test_crafting_and_bank_count_as_activity")


def test_locale_keys_in_both_languages():
    en = lua_to_py(load_addon(new_runtime("enUS")).L)
    de = lua_to_py(load_addon(new_runtime("deDE")).L)
    for key in ("welcome", "helpMore", "unknownCmd", "toastPosReset", "toastHint", "ttGlobal", "ttVendorShare", "ttToday", "hintLocked"):
        assert en[key] and de[key] and en[key] != de[key], key
    assert "OR" in en["tipDropAlert"] and "ODER" in de["tipDropAlert"]
    print("ok test_locale_keys_in_both_languages")


if __name__ == "__main__":
    test_new_install_defaults_and_welcome_once()
    test_new_install_first_loot_starts_session()
    test_existing_save_keeps_its_settings_and_gets_no_welcome()
    test_drop_sound_is_throttled_and_follows_the_toast()
    test_slash_help_unknown_and_toast_reset()
    test_headline_cycling_skips_metrics_without_data()
    test_hud_tooltip_wording_and_lock_hint()
    test_hidden_hint_is_one_line_and_only_once()
    test_autopause_chat_lines_only_once_per_session()
    test_crafting_and_bank_count_as_activity()
    test_locale_keys_in_both_languages()
    print("all ok")
