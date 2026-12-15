# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for the dashboard / tracker UX round: price overrides need Alt, settings scrollbar, button tooltips,
tracker row fit in German, empty states, dashboard size clamp.

    uv run tests/test_ux_fixes.py

Reuses the stubbed WoW API of test_addon.py (run under Lua 5.1).
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from test_addon import load_addon, new_runtime  # noqa: E402

CREATURE = "Creature-0-4211-0-10-%d-%05d"

# The shared stub frames have no HookScript and do not remember sizes: teach them both, and make GameTooltip record.
PATCH = r"""
  local meta = getmetatable(UIParent)
  local old = meta.__index
  meta.__index = function(t, k)
    if k == "HookScript" then
      return function(self, name, fn)
        local scripts = rawget(self, "scripts") or {}
        rawset(self, "scripts", scripts)
        local prev = scripts[name]
        scripts[name] = prev and function(...) prev(...) return fn(...) end or fn
      end
    end
    if k == "SetSize" then return function(self, w, h) rawset(self, "_w", w); rawset(self, "_h", h) end end
    if k == "SetWidth" then return function(self, w) rawset(self, "_w", w) end end
    return old(t, k)
  end
  tipLines = {}
  GameTooltip.SetOwner = function(self, owner) tipOwner = owner; tipLines = {} end
  GameTooltip.SetText = function(self, text) tipLines[#tipLines + 1] = text end
  GameTooltip.AddLine = function(self, text) tipLines[#tipLines + 1] = text end
  GameTooltip.AddDoubleLine = function(self, a, b) tipLines[#tipLines + 1] = tostring(a) .. " " .. tostring(b) end
  GameTooltip.Show = function() end
  GameTooltip.Hide = function() end
  GameTooltip.IsOwned = function(self, o) return tipOwner == o end
  function GetCursorPosition() return 0, 0 end
  IsAltKeyDown = function() return altDown end
  altDown = false
"""


def start(locale="enUS", uiparent=None):
    lua = new_runtime()
    lua.execute(f'locale = "{locale}"')
    lua.execute(PATCH)
    if uiparent:
        lua.execute(f"UIParent.GetWidth = function() return {uiparent[0]} end; UIParent.GetHeight = function() return {uiparent[1]} end")
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('zone = "Westfall"; fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua, ns


def loot(lua, guid, link="GREY_LINK", qty=1):
    lua.execute(f"""
      now = now + 1
      loot = {{ {{ slotType = 1, link = {link}, qty = {qty}, sources = {{ "{guid}", {qty} }} }} }}
      fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1); loot = {{}}; fire("LOOT_CLOSED")""")


def override(lua, item_id):
    return lua.eval(f"(function() local o = NS.GetItemOverride({item_id}) return o and o.mode or false end)()")


def hover(lua, expr):
    """Runs the OnEnter script of a widget and returns the tooltip lines it produced."""
    lua.execute(f"local w = {expr}; w.scripts.OnEnter(w)")
    return [str(lua.eval(f"tipLines[{i}]")) for i in range(1, int(lua.eval("#tipLines")) + 1)]


def tile_for(lua, item_id):
    return lua.eval(f"""(function()
      for _, t in ipairs(NS.lootTrackerUi.tiles) do
        if t.shown ~= false and t.tileData and t.tileData.item and t.tileData.item.id == {item_id} then return t end
      end end)()""")


def test_override_cycle_needs_alt_and_names_the_change():
    lua, ns = start()
    loot(lua, CREATURE % (589, 1), "GREY_LINK", 2)
    lua.globals().SlashCmdList.GOLDPERHOUR("tracker")
    tile = tile_for(lua, 9901)
    assert tile is not None, "no tile for the looted item"
    lua.globals().tile = tile
    lua.execute("printed = {}")
    lua.execute("tile.scripts.OnClick(tile, 'RightButton')")  # plain right-click: must not touch prices
    assert override(lua, 9901) is False
    lua.execute("altDown = true")
    expect = ["ignore", "vendor", False]
    for want in expect:
        lua.execute("tile.scripts.OnClick(tile, 'RightButton')")
        assert override(lua, 9901) == want, (want, override(lua, 9901))
    said = [str(lua.eval(f"printed[{i}]")) for i in range(1, int(lua.eval("#printed")) + 1)]
    cycle = [m for m in said if " -> " in m]
    assert len(cycle) == 3, said
    assert "Broken Fang" in cycle[0] and "default" in cycle[0] and "Ignored" in cycle[0], cycle[0]
    assert "Ignored" in cycle[1] and "Vendor" in cycle[1], cycle[1]
    assert "Vendor" in cycle[2] and "default" in cycle[2], cycle[2]
    assert "Alt" in str(ns.L.overrideHint)
    print("ok test_override_cycle_needs_alt_and_names_the_change")


def test_dashboard_item_row_right_click_needs_alt():
    lua, ns = start()
    loot(lua, CREATURE % (589, 1), "GREY_LINK", 2)
    lua.execute("NS.Stats.Show('overview')")
    rows = ns.statsUi.rows
    idx = lua.eval("""(function()
      for i, r in ipairs(NS.statsUi.rows) do
        if r.shown ~= false and r.entry and r.entry.itemID == 9901 then return i end
      end end)()""")
    assert idx, "the overview should list the looted item"
    lua.globals().row = rows[idx]
    lua.execute("row.scripts.OnClick(row, 'RightButton')")
    assert override(lua, 9901) is False
    lua.execute("altDown = true; row.scripts.OnClick(row, 'RightButton')")
    assert override(lua, 9901) == "ignore"
    print("ok test_dashboard_item_row_right_click_needs_alt")


def test_settings_scrollbar_follows_overflow():
    lua, ns = start()
    lua.execute("NS.Stats.Show('settings')")
    lua.execute("""
      local bar = NS.statsUi.settings.scrollBar
      bar.scroll.GetHeight = function() return 300 end
      bar.child.GetHeight = function() return 520 end
      bar.sync()""")
    assert lua.eval("NS.statsUi.settings.scrollBar.track.shown") is True, "content below the fold needs a visible bar"
    lua.execute("""
      local bar = NS.statsUi.settings.scrollBar
      bar.scroll:SetScript('OnMouseWheel', bar.scroll.scripts.OnMouseWheel)
      bar.scroll.scripts.OnMouseWheel(bar.scroll, -1)""")
    assert lua.eval("NS.statsUi.settings.scrollBar.pos") == 28
    lua.execute("NS.statsUi.settings.scrollBar.scrollTo(99999)")
    assert lua.eval("NS.statsUi.settings.scrollBar.pos") == 220, "the scroll stops at the end of the content"
    lua.execute("NS.statsUi.settings.scrollBar.child.GetHeight = function() return 300 end; NS.statsUi.settings.scrollBar.scrollTo(50)")
    assert lua.eval("NS.statsUi.settings.scrollBar.track.shown") is False, "no bar when everything fits"
    assert lua.eval("NS.statsUi.settings.scrollBar.pos") == 0
    print("ok test_settings_scrollbar_follows_overflow")


def test_buttons_explain_themselves():
    lua, ns = start()
    loot(lua, CREATURE % (589, 1))
    lua.globals().SlashCmdList.GOLDPERHOUR("tracker")
    ui = "NS.lootTrackerUi"
    for expr, needle in (
        (f"{ui}.filterBtn", "Mobs"),
        (f"{ui}.sortBtn", "cycle"),
        (f"{ui}.viewBtns[1]", "card"),
        (f"{ui}.viewBtns[2]", "latest"),
        (f"{ui}.scopeBtns[1]", "session"),
        (f"{ui}.scopeBtns[2]", "today"),
        (f"{ui}.scopeBtns[3]", "saved"),
        (f"{ui}.frame.smartBtn", "Smart"),
    ):
        lines = hover(lua, expr)
        assert len(lines) >= 2 and needle in " ".join(lines), (expr, lines)
    # The footer hints moved behind a "?".
    help_lines = hover(lua, f"{ui}.ctl.helpIcon")
    assert any("Right-click" in ln for ln in help_lines), help_lines
    assert str(lua.eval(f"{ui}.frame.smartBtn.label.text")) in ("Smart", "Exact")
    # Dashboard: the chat report says where it posts.
    lua.execute("NS.Stats.Show('history')")
    lua.execute("NS.statsUi.sessionBtns.report.scripts.OnEnter(NS.statsUi.sessionBtns.report)")
    assert "party" in " ".join(str(lua.eval(f"tipLines[{i}]")) for i in range(1, int(lua.eval("#tipLines")) + 1)).lower()
    print("ok test_buttons_explain_themselves")


def test_cycler_tooltips_mention_right_click():
    lua, ns = start()
    lua.execute("NS.Stats.Show('settings')")
    n = int(lua.eval("#NS.statsUi.settings.cyclerItems"))
    assert n >= 5, n
    for i in range(1, n + 1):
        lines = hover(lua, f"NS.statsUi.settings.cyclerItems[{i}].btn")
        assert lines and lines[-1] == str(ns.L.cyclerBackHint), (i, lines)
    assert "Right-click" in str(ns.L.cyclerBackHint)
    print("ok test_cycler_tooltips_mention_right_click")


def test_empty_overview_shows_one_clear_message_without_zero_cards():
    lua, ns = start()
    lua.execute("NS.Stats.Show('overview')")
    kpis = ns.statsUi.kpis
    shown = [i for i in range(1, 5) if kpis[i].shown is not False]
    assert shown == [], f"zero KPI cards still visible: {shown}"
    text = str(ns.statsUi.rows[1].cols[1].text)
    assert ns.L.emptyLootHint in text and "Nothing yet" not in text and " - " not in text, text
    assert text.count("Loot something") == 1
    loot(lua, CREATURE % (589, 1), "GREY_LINK", 2)
    lua.execute("NS.Stats.Show('overview')")
    assert kpis[2].shown is not False, "the cards come back with data"
    print("ok test_empty_overview_shows_one_clear_message_without_zero_cards")


def test_dashboard_size_is_clamped_to_the_screen():
    lua, ns = start(uiparent=(1000, 700))
    lua.execute("GoldPerHourDB.statsSize = { 1280, 920 }")
    lua.execute("NS.Stats.Show('overview')")
    w, h = ns.statsUi.frame._w, ns.statsUi.frame._h
    assert w is not None, "BuildFrame must size the frame"
    assert w <= 950 and h <= 665, (w, h)
    assert w >= 740 and h >= 500
    # A tiny screen never pushes the window below its minimum.
    lua2, ns2 = start(uiparent=(600, 400))
    lua2.execute("NS.Stats.Show('overview')")
    assert (ns2.statsUi.frame._w, ns2.statsUi.frame._h) == (740, 500)
    print("ok test_dashboard_size_is_clamped_to_the_screen")


def label_fits(label, width):
    # About 6 px per character of the small UI font plus the 8 px the buttons keep as padding.
    return len(label) * 6 + 8 <= width


def test_tracker_controls_fit_at_minimum_width_in_both_languages():
    for locale in ("enUS", "deDE"):
        lua, ns = start(locale)
        loot(lua, CREATURE % (589, 1))
        lua.globals().SlashCmdList.GOLDPERHOUR("tracker")
        ui = ns.lootTrackerUi
        L = ns.L
        widths = {}
        for name, expr in (
            ("grouped", "NS.lootTrackerUi.viewBtns[1]"),
            ("feed", "NS.lootTrackerUi.viewBtns[2]"),
            ("smart", "NS.lootTrackerUi.frame.smartBtn"),
            ("sort", "NS.lootTrackerUi.sortBtn"),
            ("filter", "NS.lootTrackerUi.filterBtn"),
            ("zone", "NS.lootTrackerUi.ctl.zoneBtn"),
            ("itemSort", "NS.lootTrackerUi.ctl.itemSortBtn"),
        ):
            widths[name] = lua.eval(f"{expr}._w")
        # Row 2 (view, smart grouping, sort) must fit the 300 px that remain of the 316 px minimum window.
        row2 = widths["grouped"] + widths["feed"] + widths["smart"] + widths["sort"] + 3 * 3
        assert row2 <= 300, (locale, widths)
        checks = [
            ("grouped", L.trackerViewGrouped), ("feed", L.trackerViewFeed),
            ("smart", L.trackerGroupSmart), ("smart", L.trackerGroupExact),
            ("sort", L.trackerSortRecent), ("sort", L.trackerSortGold), ("sort", L.trackerSortKills),
            ("filter", L.trackerFilterMobs), ("filter", L.trackerFilterAll),
            ("zone", L.trackerZoneAll), ("zone", L.trackerZoneHere),
            ("itemSort", L.trackerItemSortValue), ("itemSort", L.trackerItemSortCount), ("itemSort", L.trackerItemSortUnit),
        ]
        for key, label in checks:
            assert label_fits(str(label), widths[key]), (locale, key, str(label), widths[key])
    print("ok test_tracker_controls_fit_at_minimum_width_in_both_languages")


def test_settings_labels_are_short_and_new_keys_exist_in_german():
    lua_en, ns_en = start("enUS")
    lua_de, ns_de = start("deDE")
    for key in ("setTrackAlways", "setAfkAutoPause", "setHudDarkTheme"):
        assert len(str(ns_en.L[key])) <= 40 and len(str(ns_de.L[key])) <= 40, (key, ns_en.L[key], ns_de.L[key])
    keys = (
        "overrideNone", "overrideCycle", "cyclerBackHint", "chatReportTip", "trackerScopeLiveTip", "trackerScopeTodayTip",
        "trackerScopeAllTip", "trackerViewGroupedTip", "trackerViewFeedTip", "trackerFilterTitle", "trackerFilterTip",
        "trackerSmartTitle", "trackerSmartTip", "trackerSortTitle", "trackerSortTip", "emptyLootHint",
    )
    for key in keys:
        assert ns_en.L[key] and ns_de.L[key] and str(ns_en.L[key]) != str(ns_de.L[key]), key
    assert str(ns_de.L.secTracking) != str(ns_en.L.secTracking)
    assert str(ns_en.L.stats) == "Dashboard" == str(ns_de.L.stats)
    print("ok test_settings_labels_are_short_and_new_keys_exist_in_german")


def test_tracker_icons_differ_by_meaning():
    lua, ns = start()
    lua.globals().SlashCmdList.GOLDPERHOUR("tracker")
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "LootTrackerFrame.lua"), encoding="utf-8") as fh:
        src = fh.read()
    assert "UI-GuildButton-PublicNote" not in src and "TimeManager\\\\ResetButton" not in src
    print("ok test_tracker_icons_differ_by_meaning")


TESTS = [
    test_override_cycle_needs_alt_and_names_the_change,
    test_dashboard_item_row_right_click_needs_alt,
    test_settings_scrollbar_follows_overflow,
    test_buttons_explain_themselves,
    test_cycler_tooltips_mention_right_click,
    test_empty_overview_shows_one_clear_message_without_zero_cards,
    test_dashboard_size_is_clamped_to_the_screen,
    test_tracker_controls_fit_at_minimum_width_in_both_languages,
    test_settings_labels_are_short_and_new_keys_exist_in_german,
    test_tracker_icons_differ_by_meaning,
]

if __name__ == "__main__":
    failed = 0
    for t in TESTS:
        try:
            t()
        except Exception as e:  # noqa: BLE001
            failed += 1
            print(f"FAIL {t.__name__}: {type(e).__name__}: {e}")
    print(f"failures: {failed}")
    sys.exit(1 if failed else 0)
