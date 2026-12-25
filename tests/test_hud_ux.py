# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""HUD-side UX fixes: first-run defaults and welcome, notable-drop sound throttle, slash help, the HUD menu,
right-click, Start/Pause/Resume button, idle text and layout, tooltip wording and hints, auto-pause chat lines, and the extra idle-activity events.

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


# Records anchors and script hooks, so a test can look at the layout and at every script a widget has.
RECORD_LAYOUT = """
  local meta = getmetatable(CreateFrame())
  local base = meta.__index
  meta.__index = function(t, k)
    if k == "SetPoint" then return function(self, point, ...)
      local pts = rawget(self, "points") or {}
      pts[point] = { ... }
      rawset(self, "points", pts)
    end end
    if k == "ClearAllPoints" then return function(self) rawset(self, "points", {}) end end
    if k == "SetWordWrap" then return function(self, v) rawset(self, "wrap", v) end end
    if k == "RegisterForClicks" then return function(self, ...) rawset(self, "clicks", table.concat({ ... }, ",")) end end
    return base(t, k)
  end
"""


def open_hud_menu(lua, button="LeftButton"):
    lua.execute(f'NS.ui.menu.scripts.OnClick(NS.ui.menu, "{button}")')


def menu_shown(lua):
    return lua.eval("NS.StatsUI.PopupMenu.frame ~= nil and NS.StatsUI.PopupMenu.frame.shown == true")


def menu_texts(lua):
    return [e["text"] for e in values(lua_to_py(lua.eval("NS.HudMenuEntries()")))]


def pick(lua, text):
    """Clicks the row of the open menu with this text."""
    lua.globals().WANT = text
    lua.execute("""
      local hit
      for _, r in ipairs(NS.StatsUI.PopupMenu.rows) do
        if r.shown and r.entry and r.entry.text == WANT then hit = r end
      end
      assert(hit, "no row " .. WANT)
      hit.scripts.OnClick(hit)
    """)


def test_hud_menu_entries_do_what_the_icons_did():
    lua, ns = fresh()
    lua.globals().NS = ns
    lua.execute("popups = {}; StaticPopup_Show = function(name) popups[#popups + 1] = name end")
    assert menu_texts(lua) == [
        "Display & Filter...", "Loot Tracker", "Dashboard", "End & reset session...",
        "Headline metric", "Gold", "Experience (XP)", "Honor", "Reputation", "Cash", "Settings", "Feedback...",
    ]
    open_hud_menu(lua)
    assert menu_shown(lua) and ns.ui.menu.active is True
    # Without a session there is nothing to end: the row is dead and the menu stays open.
    pick(lua, "End & reset session...")
    assert menu_shown(lua) and lua.eval("#popups") == 0
    pick(lua, "Display & Filter...")
    assert ns.ui.filterMenu.shown is True and not menu_shown(lua) and ns.ui.menu.active is True
    open_hud_menu(lua)
    assert ns.ui.filterMenu.shown is False, "one menu at a time"
    pick(lua, "Loot Tracker")
    assert lua.eval("NS.LootTrackerUI.IsShown()") is True
    assert lua.eval("NS.HudMenuEntries()[2].checked") is True
    open_hud_menu(lua)
    pick(lua, "Dashboard")
    assert ns.statsUi.frame.shown is True
    open_hud_menu(lua)
    pick(lua, "Settings")
    assert ns.Stats.ActiveTab() == "settings"
    # Ending a session asks first, with the same dialog as before.
    cmd(lua, "start")
    lua.execute("now = now + 30")
    open_hud_menu(lua)
    pick(lua, "End & reset session...")
    assert values(lua_to_py(lua.globals().popups)) == ["GOLDPERHOUR_RESET"]
    assert ns.IsSessionRunning() is True, "nothing happens before the confirmation"
    print("ok test_hud_menu_entries_do_what_the_icons_did")


def test_hud_menu_metric_is_a_radio_list():
    lua, ns = fresh()
    lua.globals().NS = ns
    for text, key in (("Experience (XP)", "xp"), ("Honor", "honor"), ("Reputation", "rep"), ("Cash", "cash"), ("Gold", "gold")):
        open_hud_menu(lua)
        pick(lua, text)
        assert db(lua)["settings"]["hudMetric"] == key
        radios = [e for e in values(lua_to_py(lua.eval("NS.HudMenuEntries()"))) if e.get("radio")]
        assert len(radios) == 5 and [e["text"] for e in radios if e["checked"]] == [text], radios
    # The rate itself no longer switches the metric: it opens the graph, and the tooltip says so.
    lua.execute('NS.ui.headline.scripts.OnClick(NS.ui.headline, "LeftButton")')
    assert db(lua)["settings"]["hudMetric"] == "gold" and ns.Stats.ActiveTab() == "rates"
    assert ns.L.headlineClickHint in tooltip_lines(lua, ns)
    print("ok test_hud_menu_metric_is_a_radio_list")


def test_right_click_opens_the_menu_everywhere():
    lua, ns = fresh(RECORD_LAYOUT)
    lua.globals().NS = ns
    lua.execute("""
      function rightClick(w)
        NS.StatsUI.PopupMenu.Close()
        if w.scripts.OnClick then
          assert(w.clicks and w.clicks:find("RightButtonUp"), "right-click is not registered")
          w.scripts.OnClick(w, "RightButton")
        else
          if w.scripts.OnMouseDown then w.scripts.OnMouseDown(w, "RightButton") end
          w.scripts.OnMouseUp(w, "RightButton")
        end
      end
    """)
    for w in ("frame", "headline", "toggle", "menu", "close", "dashboard", "bars.loot", "metricBars.xp",
              "metricBars.rep", "metricBars.cash"):
        lua.execute(f"rightClick(NS.ui.{w})")
        assert menu_shown(lua), w
    assert ns.IsSessionRunning() is False and ns.ui.frame.shown is not False
    assert ns.statsUi is None or ns.statsUi.frame.shown is not True, "no right-click opens the dashboard directly"
    print("ok test_right_click_opens_the_menu_everywhere")


def test_hud_menu_closes_on_escape_outside_click_and_hide():
    lua, ns = fresh()
    lua.globals().NS = ns
    open_hud_menu(lua)
    lua.execute('local f = NS.StatsUI.PopupMenu.frame; f.scripts.OnKeyDown(f, "ESCAPE")')
    assert not menu_shown(lua) and ns.ui.menu.active is False
    open_hud_menu(lua)
    lua.execute("local c = NS.StatsUI.PopupMenu.catcher; c.scripts.OnClick(c)")
    assert not menu_shown(lua) and ns.ui.menu.active is False
    open_hud_menu(lua)
    lua.execute("NS.ui.frame.scripts.OnHide(NS.ui.frame)")
    assert not menu_shown(lua) and ns.ui.menu.active is False
    lua.execute("NS.HudMenuEntries()[1].onClick(); NS.ui.frame.scripts.OnHide(NS.ui.frame)")
    assert ns.ui.filterMenu.shown is False and ns.ui.menu.active is False
    # Someone else's menu is not touched when the HUD hides.
    lua.execute("NS.StatsUI.PopupMenu.Open(UIParent, { { text = 'A' } }); NS.ui.frame.scripts.OnHide(NS.ui.frame)")
    assert menu_shown(lua)
    print("ok test_hud_menu_closes_on_escape_outside_click_and_hide")


def test_auto_hidden_title_buttons_stay_while_a_menu_is_open():
    lua, ns = fresh()
    lua.globals().NS = ns
    lua.execute("""
      mouse = {}
      for _, b in ipairs({ "toggle", "menu", "close" }) do
        NS.ui[b].EnableMouse = function(_, v) mouse[b] = v end
      end
      over = false
      NS.ui.frame.IsMouseOver = function() return over end
      GoldPerHourDB.settings.hudAutoHideBar = true
      NS.ApplyLiveSettings()
    """)
    state = lambda: lua_to_py(lua.globals().mouse)  # noqa: E731
    hidden, visible = dict.fromkeys(("toggle", "menu", "close"), False), dict.fromkeys(("toggle", "menu", "close"), True)
    assert state() == hidden
    lua.execute("over = true; NS.ui.frame.scripts.OnEnter(NS.ui.frame)")
    assert state() == visible
    lua.execute("NS.ui.frame.scripts.OnMouseUp(NS.ui.frame, 'RightButton'); over = false; NS.ui.frame.scripts.OnLeave(NS.ui.frame)")
    assert state() == visible
    lua.execute("NS.StatsUI.PopupMenu.Close()")
    assert state() == hidden
    print("ok test_auto_hidden_title_buttons_stay_while_a_menu_is_open")


def test_toggle_button_label_follows_the_session():
    for locale, start, pause, resume in (("enUS", "Start", "Pause", "Resume"), ("deDE", "Start", "Pause", "Weiter")):
        lua, ns = fresh(locale=locale)
        lua.globals().NS = ns
        click = "NS.ui.toggle.scripts.OnClick(NS.ui.toggle, 'LeftButton')"
        assert ns.ui.toggle.label.text == start
        lua.execute(click)
        assert ns.ui.toggle.label.text == pause and ns.IsSessionRunning() is True
        lua.execute("now = now + 90; " + click)
        assert ns.ui.toggle.label.text == resume and ns.IsSessionRunning() is False
        lua.execute(click)
        assert ns.ui.toggle.label.text == pause
        cmd(lua, "reset")
        assert ns.ui.toggle.label.text == start
    # A live language switch relabels both buttons.
    lua.execute('GoldPerHourDB.settings.language = "en"; NS.ApplyLanguage()')
    assert ns.ui.dashboard.label.text == "Open dashboard"
    lua.execute('GoldPerHourDB.settings.language = "de"; NS.ApplyLanguage()')
    assert ns.ui.dashboard.label.text == "Auswertung öffnen"
    print("ok test_toggle_button_label_follows_the_session")


def test_idle_text_depends_on_background_recording():
    for locale, on, off, auto, short in (
        ("enUS", "No session running. Loot is still recorded.", "Press start to count your gold",
         "Loot something or press start", "No session running"),
        ("deDE", "Keine Sitzung aktiv. Loot wird trotzdem aufgezeichnet.", "Start drücken, um Gold zu zählen",
         "Etwas looten oder Start drücken", "Keine Sitzung aktiv"),
    ):
        lua, ns = fresh(locale=locale)
        lua.globals().NS = ns

        def text(**settings):
            for k, v in settings.items():
                lua.execute(f"GoldPerHourDB.settings.{k} = {str(v).lower()}")
            lua.execute("NS.ApplyLiveSettings()")
            return ns.ui.session.text.replace("|cff9d9d9d", "").replace("|r", "")

        assert text(trackAlways=True, autoStart=False) == on
        assert text(trackAlways=True, autoStart=True) == on
        assert on in cmd(lua, "status")[-1]
        assert text(trackAlways=False, autoStart=False) == off
        assert text(trackAlways=False, autoStart=True) == auto
        # One line has no room for the full sentence: the tooltip carries it.
        assert text(trackAlways=True, hudCompact=True) == short
        assert on in tooltip_lines(lua, ns)
    print("ok test_idle_text_depends_on_background_recording")


def test_hud_layout_full_wrapped_and_compact():
    lua, ns = fresh(RECORD_LAYOUT)
    lua.globals().NS = ns
    ui = ns.ui
    y = lambda w, p: list(lua_to_py(lua.eval(f"NS.ui.{w}.points.{p}")))[-1]  # noqa: E731
    lua.execute("NS.ApplyLiveSettings()")
    full = ui.frame.height
    assert ui.dashboard.shown is True and ui.session.wrap is False
    # Total and time share one line below the rate; the footer sits above the button.
    assert y("session", "TOPLEFT") == y("clock", "TOPRIGHT") <= y("perHour", "TOPLEFT") - 16
    assert y("footerLeft", "BOTTOMLEFT") == y("footerRight", "BOTTOMRIGHT") >= y("dashboard", "BOTTOMLEFT") + ui.dashboard.height
    # An idle text wider than the window gets a second line and the window grows with it.
    lua.execute("textW = 280; NS.ui.session.GetUnboundedStringWidth = function() return textW end; NS.RefreshHUD()")
    assert ui.session.wrap is True and ui.frame.height == full + 12
    # Running: one line again, and the first bar starts below it.
    lua.execute("""
      SlashCmdList.GOLDPERHOUR("start")
      loot = { { link = LINK, qty = 2, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1)
      loot = {}; fire("LOOT_CLOSED"); flushTimers(); NS.RefreshHUD()
    """)
    assert ui.session.wrap is False and ui.frame.height == full + 20
    assert y("bars.loot", "TOPLEFT") <= y("session", "TOPLEFT") - 12
    # Compact: one line, no bars, no button; switching back restores everything.
    lua.execute("GoldPerHourDB.settings.hudCompact = true; NS.ApplyLiveSettings()")
    assert ui.dashboard.shown is False and ui.bars.loot.shown is False
    assert ui.frame.height == 20 + 26 + 18 + 12
    assert lua.eval("NS.ui.session.points.LEFT ~= nil and NS.ui.session.points.TOPLEFT == nil") is True
    assert y("footerLeft", "BOTTOMLEFT") == 5
    lua.execute("GoldPerHourDB.settings.hudCompact = false; NS.ApplyLiveSettings()")
    assert ui.dashboard.shown is True and ui.frame.height == full + 20
    print("ok test_hud_layout_full_wrapped_and_compact")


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
    assert "Drag to move" not in lines and "Right-click for the menu" in lines, lines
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
    for key in ("welcome", "helpMore", "unknownCmd", "toastPosReset", "toastHint", "ttGlobal", "ttVendorShare", "ttToday", "hintLocked",
                "openDashboard", "hudMenu", "hudMenuTip", "endSession", "idleTracked", "idleShort"):
        assert en[key] and de[key] and en[key] != de[key], key
    assert "OR" in en["tipDropAlert"] and "ODER" in de["tipDropAlert"]
    print("ok test_locale_keys_in_both_languages")


if __name__ == "__main__":
    test_new_install_defaults_and_welcome_once()
    test_new_install_first_loot_starts_session()
    test_existing_save_keeps_its_settings_and_gets_no_welcome()
    test_drop_sound_is_throttled_and_follows_the_toast()
    test_slash_help_unknown_and_toast_reset()
    test_hud_menu_entries_do_what_the_icons_did()
    test_hud_menu_metric_is_a_radio_list()
    test_right_click_opens_the_menu_everywhere()
    test_hud_menu_closes_on_escape_outside_click_and_hide()
    test_auto_hidden_title_buttons_stay_while_a_menu_is_open()
    test_toggle_button_label_follows_the_session()
    test_idle_text_depends_on_background_recording()
    test_hud_layout_full_wrapped_and_compact()
    test_hud_tooltip_wording_and_lock_hint()
    test_hidden_hint_is_one_line_and_only_once()
    test_autopause_chat_lines_only_once_per_session()
    test_crafting_and_bank_count_as_activity()
    test_locale_keys_in_both_languages()
    print("all ok")
