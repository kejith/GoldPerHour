# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for release 0.19: the price override browser (sorted rows, paging, removal, popup, command).

    uv run tests/test_release19.py

Reuses the stubbed WoW API of test_addon.py.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from test_addon import lua_to_py, load_addon, new_runtime, printed, values  # noqa: E402

# Synthetic items on top of the shared stub: A..N, uncached ones are simply missing from ITEMS.
ITEMS_LUA = """
  ITEMS[9701] = { name = "Zebra Hide", q = 2, sell = 30, cls = 7, sub = 6, bind = 0, ah = 1000 }
  ITEMS[9702] = { name = "apple Core", q = 1, sell = 5, cls = 7, sub = 6, bind = 0, ah = 400 }
  ITEMS[9703] = { name = "Moon Ring", q = 4, sell = 20000, cls = 4, sub = 0, bind = 0, ah = 80000 }
  inserted = {}
  ChatEdit_InsertLink = function(link) inserted[#inserted + 1] = link; return true end
  IsShiftKeyDown = function() return false end
"""


def start():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    lua.execute(ITEMS_LUA)
    return lua, ns


def cmd(lua, text):
    lua.execute("printed = {}")
    lua.execute(f'SlashCmdList.GOLDPERHOUR("{text}")')
    return printed(lua)


def test_rows_are_sorted_by_name_with_fallbacks():
    lua, ns = start()
    rows = lua_to_py(lua.eval("""NS.OverrideBrowser.BuildRows({
      { itemID = 30, mode = "ignore", name = "stored name" },
      { itemID = 9701, mode = "fixed", price = 5000 },
      { itemID = 9702, mode = "vendor" },
      { itemID = 99999, mode = "ignore" },
      { itemID = 29, mode = "ignore", name = "Stored Name" },
    }, NS.OverrideBrowser.Lookup)"""))
    names = [r["name"] for r in values(rows)]
    # Case-insensitive: "apple Core" < "item:99999" < "Stored Name" (id 29) < "stored name" (id 30) < "Zebra Hide".
    assert names == ["apple Core", "item:99999", "Stored Name", "stored name", "Zebra Hide"], names
    by_id = {r["itemID"]: r for r in values(rows)}
    assert by_id[9701]["cached"] is True and by_id[9701]["quality"] == 2 and by_id[9701]["vendor"] == 30
    # Not cached: no quality, and the stored name only stands in for the missing one.
    assert by_id[99999]["cached"] is False and by_id[99999].get("quality") is None
    assert by_id[30]["cached"] is False and by_id[30]["name"] == "stored name"
    print("ok test_rows_are_sorted_by_name_with_fallbacks")


def test_paging_clamps_and_counts():
    lua, ns = start()
    f = lambda expr: lua_to_py(lua.eval(expr))  # noqa: E731
    assert f("NS.OverrideBrowser.PageCount(0)") == 1
    assert f("NS.OverrideBrowser.PageCount(12)") == 1
    assert f("NS.OverrideBrowser.PageCount(13)") == 2
    lua.execute("rows = {}; for i = 1, 30 do rows[i] = { itemID = i } end")
    page, p, pages = lua.eval("(function() local s, p, n = NS.OverrideBrowser.Slice(rows, 9); return #s, p, n end)()")
    assert (page, p, pages) == (6, 3, 3), (page, p, pages)  # 30 rows: page 3 holds 6, an overshoot is clamped
    page, p, pages = lua.eval("(function() local s, p, n = NS.OverrideBrowser.Slice(rows, -4); return s[1].itemID, p, n end)()")
    assert (page, p, pages) == (1, 1, 3)
    page, p, pages = lua.eval("(function() local s, p, n = NS.OverrideBrowser.Slice({}, 2); return #s, p, n end)()")
    assert (page, p, pages) == (0, 1, 1)
    print("ok test_paging_clamps_and_counts")


def test_value_and_difference_to_the_quote():
    lua, ns = start()
    f = lambda expr: lua.eval(expr)  # noqa: E731
    assert f('NS.OverrideBrowser.EffectiveValue({ mode = "ignore" })') == 0
    assert f('NS.OverrideBrowser.EffectiveValue({ mode = "vendor", vendor = 30 })') == 30
    assert f('NS.OverrideBrowser.EffectiveValue({ mode = "vendor" })') is None
    assert f('NS.OverrideBrowser.EffectiveValue({ mode = "fixed", price = 1200 })') == 1200
    assert f('NS.OverrideBrowser.VsQuote({ mode = "fixed", price = 1200 }, 1000)') == 20
    assert f('NS.OverrideBrowser.VsQuote({ mode = "ignore" }, 1000)') == -100
    assert f('NS.OverrideBrowser.VsQuote({ mode = "fixed", price = 1200 }, nil)') is None
    assert f('NS.OverrideBrowser.VsQuote({ mode = "fixed", price = 1200 }, 0)') is None
    assert f('NS.OverrideBrowser.VsQuote({ mode = "vendor" }, 1000)') is None
    print("ok test_value_and_difference_to_the_quote")


def test_remove_only_touches_the_one_override():
    lua, ns = start()
    lua.execute("NS.SetItemOverride(9701, 'ignore'); NS.SetItemOverride(9702, 'fixed', 700)")
    assert lua.eval("NS.OverrideBrowser.Remove(9701)") is True
    assert lua.eval("NS.GetItemOverride(9701)") is None
    assert lua.eval("NS.GetItemOverride(9702).price") == 700
    assert lua.eval("NS.OverrideBrowser.Remove(9701)") is False, "nothing left to remove"
    assert lua.eval("NS.OverrideBrowser.Remove(nil)") is False
    print("ok test_remove_only_touches_the_one_override")


def row_texts(lua):
    lua.execute("""
      rowTexts = {}
      local m = NS.OverrideBrowser.frame
      for i, rf in ipairs(m.rows) do
        if rf.shown ~= false then
          rowTexts[#rowTexts + 1] = tostring(rf.name.text) .. " | " .. tostring(rf.mode.text) .. " | " .. tostring(rf.quote.text)
        end
      end
    """)
    return [str(x) for x in values(lua_to_py(lua.globals().rowTexts))]


def test_popup_lists_overrides_with_quote_and_removes_rows():
    lua, ns = start()
    lua.execute("""
      NS.SetItemOverride(9701, 'fixed', 15000)   -- Zebra Hide, quote 1000
      NS.SetItemOverride(9702, 'ignore')         -- apple Core
      NS.SetItemOverride(9703, 'vendor')         -- Moon Ring
      NS.SetItemOverride(424242, 'ignore')       -- not cached
    """)
    lua.execute("NS.OverrideBrowser.Show()")
    assert lua.eval("NS.OverrideBrowser.frame.shown") is True
    texts = row_texts(lua)
    assert len(texts) == 4, texts
    assert "apple Core" in texts[0] and "Ignored" in texts[0], texts[0]
    assert "item:424242" in texts[1], texts[1]
    assert "Moon Ring" in texts[2] and "Vendor:" in texts[2] and "ffa335ee" in texts[2], texts[2]  # epic colour
    assert "Zebra Hide" in texts[3] and "Custom:" in texts[3], texts[3]
    # The quote column reads the price source: apple Core 400c, an uncached item has none.
    assert "4s" in texts[0] and "--" in texts[1], (texts[0], texts[1])
    assert "Price overrides" in str(lua.eval("NS.OverrideBrowser.frame.hdr.text")) and "(4)" in str(
        lua.eval("NS.OverrideBrowser.frame.hdr.text")
    )
    # The x button of the first row removes exactly that override and the list shrinks at once.
    lua.execute("local x = NS.OverrideBrowser.frame.rows[1].x; x.scripts.OnClick(x)")
    assert lua.eval("NS.GetItemOverride(9702)") is None
    assert lua.eval("NS.GetItemOverride(9701).mode") == "fixed"
    texts = row_texts(lua)
    assert len(texts) == 3 and "apple Core" not in "".join(texts), texts
    assert any("9702" in line for line in printed(lua)), "removal is confirmed in chat"
    # A plain right-click changes nothing; Alt+right-click removes the row, the other rows keep their overrides.
    lua.execute("IsAltKeyDown = function() return false end")
    lua.execute("local r = NS.OverrideBrowser.frame.rows[1]; r.scripts.OnClick(r, 'RightButton')")
    assert len(row_texts(lua)) == 3 and lua.eval("NS.GetItemOverride(424242)") is not None
    lua.execute("IsAltKeyDown = function() return true end")
    lua.execute("local r = NS.OverrideBrowser.frame.rows[1]; r.scripts.OnClick(r, 'RightButton')")
    assert lua.eval("NS.GetItemOverride(424242)") is None
    lua.execute("IsAltKeyDown = function() return false end")
    assert len(row_texts(lua)) == 2
    # A left click without Shift changes nothing; with Shift it inserts the link of a cached item.
    lua.execute("local r = NS.OverrideBrowser.frame.rows[1]; r.scripts.OnClick(r, 'LeftButton')")
    assert len(row_texts(lua)) == 2 and lua.eval("#inserted") == 0
    lua.execute("IsShiftKeyDown = function() return true end")
    lua.execute("local r = NS.OverrideBrowser.frame.rows[1]; r.scripts.OnClick(r, 'LeftButton')")
    assert lua.eval("#inserted") == 1 and "Hitem:9703" in str(lua.eval("inserted[1]")), lua.eval("inserted[1]")
    assert len(row_texts(lua)) == 2
    print("ok test_popup_lists_overrides_with_quote_and_removes_rows")


def test_popup_pages_after_twelve_rows():
    lua, ns = start()
    lua.execute("for i = 1, 14 do NS.SetItemOverride(500000 + i, 'ignore') end")
    lua.execute("NS.OverrideBrowser.Show()")
    assert len(row_texts(lua)) == 12
    assert str(lua.eval("NS.OverrideBrowser.frame.pageText.text")) == "1 / 2"
    lua.execute("local n = NS.OverrideBrowser.frame.next; n.scripts.OnClick(n)")
    assert len(row_texts(lua)) == 2 and str(lua.eval("NS.OverrideBrowser.frame.pageText.text")) == "2 / 2"
    # Past the last page the view stays on it; the wheel steps the page like the buttons.
    lua.execute("local n = NS.OverrideBrowser.frame.next; n.scripts.OnClick(n)")
    assert str(lua.eval("NS.OverrideBrowser.frame.pageText.text")) == "2 / 2"
    lua.execute("local m = NS.OverrideBrowser.frame; m.scripts.OnMouseWheel(m, 1)")
    assert len(row_texts(lua)) == 12 and str(lua.eval("NS.OverrideBrowser.frame.pageText.text")) == "1 / 2"
    # Removing the only row of the last page falls back to the previous page.
    lua.execute("local n = NS.OverrideBrowser.frame.next; n.scripts.OnClick(n)")
    lua.execute("for i = 1, 2 do local x = NS.OverrideBrowser.frame.rows[1].x; x.scripts.OnClick(x) end")
    assert str(lua.eval("NS.OverrideBrowser.frame.pageText.text")) == "1 / 1" and len(row_texts(lua)) == 12
    print("ok test_popup_pages_after_twelve_rows")


def test_empty_state_and_language():
    lua, ns = start()
    lua.execute("NS.OverrideBrowser.Show()")
    assert row_texts(lua) == []
    assert lua.eval("NS.OverrideBrowser.frame.empty.shown") is True
    assert str(lua.eval("NS.OverrideBrowser.frame.empty.text")) == "No price overrides."
    lua.execute('GoldPerHourDB.settings.language = "de"; NS.ApplyLanguage()')
    assert str(lua.eval("NS.OverrideBrowser.frame.empty.text")) == "Keine Preis-Overrides."
    assert "Preis-Overrides" in str(lua.eval("NS.OverrideBrowser.frame.hdr.text"))
    print("ok test_empty_state_and_language")


def test_slash_command_opens_popup_and_chat_listing_is_unchanged():
    lua, ns = start()
    lua.execute("NS.SetItemOverride(9701, 'ignore')")
    out = cmd(lua, "overrides")
    assert any("Item price overrides: 1" in line for line in out), out
    assert any("#9701" in line for line in out), out
    assert not lua.eval("NS.OverrideBrowser.frame"), "the plain command must not open the popup"
    assert cmd(lua, "overrides show") == []
    assert lua.eval("NS.OverrideBrowser.frame.shown") is True and len(row_texts(lua)) == 1
    # `clear` empties the popup that is open.
    out = cmd(lua, "overrides clear")
    assert any("cleared" in line for line in out), out
    assert row_texts(lua) == []
    assert any("overrides [show|clear]" in line for line in cmd(lua, "help")), "help names the new subcommand"
    print("ok test_slash_command_opens_popup_and_chat_listing_is_unchanged")


def test_settings_button_and_dashboard_closing():
    lua, ns = start()
    lua.execute("NS.SetItemOverride(9701, 'ignore'); NS.SetItemOverride(9702, 'vendor')")
    lua.execute("NS.Stats.Show('settings')")
    assert not lua.eval("NS.OverrideBrowser.frame")
    # The settings page offers the browser; its label carries the count and a click opens the popup.
    lua.execute("NS.statsUi.settings.refresh()")
    assert "(2)" in str(lua.eval("NS.statsUi.settings.manageOvBtn.label.text")), lua.eval("NS.statsUi.settings.manageOvBtn.label.text")
    lua.execute("local b = NS.statsUi.settings.manageOvBtn; b.scripts.OnClick(b)")
    assert lua.eval("NS.OverrideBrowser.frame.shown") is True and len(row_texts(lua)) == 2
    # Removing there updates the count on the settings page.
    lua.execute("local x = NS.OverrideBrowser.frame.rows[1].x; x.scripts.OnClick(x)")
    assert "(1)" in str(lua.eval("NS.statsUi.settings.manageOvBtn.label.text"))
    assert "GoldPerHourOverridesFrame" in values(lua_to_py(lua.globals().UISpecialFrames)), "Escape closes it"
    # Hiding the dashboard hides the popup as well.
    lua.execute("local f = NS.statsUi.frame; f.scripts.OnHide(f)")
    assert lua.eval("NS.OverrideBrowser.frame.shown") is False
    print("ok test_settings_button_and_dashboard_closing")


def test_corrupt_prices_do_not_crash_the_popup():
    lua, ns = start()
    lua.execute("""
      GoldPerHourDB.itemOverrides = {
        [9701] = { mode = "fixed", price = "abc" },
        [9702] = { mode = "fixed" },
        [9703] = { mode = "fixed", price = 0 },
        [9704] = { mode = "fixed", price = -5 },
        [9705] = { mode = "fixed", price = 0 / 0 },
        [9706] = { mode = "fixed", price = 2500 },
      }
    """)
    lua.execute("NS.OverrideBrowser.Show()")
    texts = row_texts(lua)
    assert len(texts) == 6, texts
    defaults = [t for t in texts if "default" in t]
    assert len(defaults) == 5, texts  # the five invalid fixed entries read as "default"
    assert any("Custom:" in t for t in texts)
    rows = lua_to_py(lua.eval("NS.OverrideBrowser.BuildRows(NS.ListItemOverrides(), NS.OverrideBrowser.Lookup)"))
    for r in values(rows):
        if r["itemID"] != 9706:
            assert r.get("price") is None, r
    assert lua.eval('NS.OverrideBrowser.EffectiveValue({ mode = "fixed" })') is None
    # Tooltips on such rows must not throw either.
    lua.execute("local r = NS.OverrideBrowser.frame.rows[1]; r.scripts.OnEnter(r)")
    print("ok test_corrupt_prices_do_not_crash_the_popup")


def test_tooltip_is_released_with_hidden_rows_and_popup():
    lua, ns = start()
    lua.execute("""
      owner = nil
      hidden = 0
      GameTooltip.IsOwned = function(_, f) return owner == f end
      GameTooltip.Hide = function() hidden = hidden + 1; owner = nil end
      NS.SetItemOverride(9701, 'ignore'); NS.SetItemOverride(9702, 'ignore')
    """)
    lua.execute("NS.OverrideBrowser.Show()")
    # The tooltip belongs to the second row; removing the first row moves the list up and empties slot 2.
    lua.execute("owner = NS.OverrideBrowser.frame.rows[2]")
    lua.execute("local x = NS.OverrideBrowser.frame.rows[1].x; x.scripts.OnClick(x)")
    assert lua.eval("owner") is None and lua.globals().hidden >= 1, "the tooltip of a hidden row is gone"
    # The x button of a row owns it as well.
    lua.execute("owner = NS.OverrideBrowser.frame.rows[1].x; hidden = 0")
    lua.execute("NS.OverrideBrowser.Refresh()")
    assert lua.eval("owner") is not None, "a visible, unchanged row keeps its tooltip"
    # Closing the popup releases whatever a row still shows.
    lua.execute("local m = NS.OverrideBrowser.frame; m:Hide(); m.scripts.OnHide(m)")
    assert lua.eval("owner") is None and lua.globals().hidden >= 1
    print("ok test_tooltip_is_released_with_hidden_rows_and_popup")


def test_redraw_when_item_data_arrives_only_while_shown():
    lua, ns = start()
    lua.execute("""
      regs = {}
      NS.SetItemOverride(424242, 'ignore')
      local build = NS.OverrideBrowser.Build
      local create = CreateFrame
      CreateFrame = function(...)
        local f = create(...)
        f.RegisterEvent = function(_, e) regs[e] = (regs[e] or 0) + 1 end
        f.UnregisterEvent = function(_, e) regs[e] = (regs[e] or 0) - 1 end
        return f
      end
      local h = handler
      NS.OverrideBrowser.Show()
      handler = h   -- the stub keeps the last OnEvent script as the addon's handler
      CreateFrame = create
    """)
    assert lua.eval("regs.GET_ITEM_INFO_RECEIVED") is None, "registration happens on the popup's OnShow, not in Build"
    lua.execute("local m = NS.OverrideBrowser.frame; m.scripts.OnShow(m)")
    assert lua.eval("regs.GET_ITEM_INFO_RECEIVED") == 1
    assert "item:424242" in row_texts(lua)[0]
    # The client delivers the item: the row shows the real name after a (throttled) redraw.
    lua.execute("ITEMS[424242] = { name = 'Late Gem', q = 3, sell = 7, cls = 7, bind = 0, ah = 900 }")
    lua.execute("now = now + 1; local ev = NS.OverrideBrowser.frame.events; ev.scripts.OnEvent(ev, 'GET_ITEM_INFO_RECEIVED', 424242, true)")
    assert "Late Gem" in row_texts(lua)[0], row_texts(lua)
    # A burst inside the throttle window is merged into one redraw.
    lua.execute("calls = 0; local r = NS.OverrideBrowser.Refresh; NS.OverrideBrowser.Refresh = function() calls = calls + 1; r() end")
    lua.execute("now = now + 1; local ev = NS.OverrideBrowser.frame.events; for i = 1, 5 do ev.scripts.OnEvent(ev, 'GET_ITEM_INFO_RECEIVED', i, true) end")
    assert lua.globals().calls <= 2, lua.globals().calls
    # Hidden popup: unregistered and no work at all.
    lua.execute("local m = NS.OverrideBrowser.frame; m:Hide(); m.scripts.OnHide(m)")
    assert lua.eval("regs.GET_ITEM_INFO_RECEIVED") == 0
    lua.execute("calls = 0; now = now + 5; local ev = NS.OverrideBrowser.frame.events; ev.scripts.OnEvent(ev, 'GET_ITEM_INFO_RECEIVED', 1, true)")
    assert lua.globals().calls == 0
    print("ok test_redraw_when_item_data_arrives_only_while_shown")


def test_locale_keys_in_both_languages():
    keys = (
        "ovBrowserTitle", "ovBrowserEmpty", "ovBrowserHelp", "ovColItem", "ovColOverride", "ovColQuote",
        "ovVendorValue", "ovVsQuote", "ovRowHint", "ovRemoveTip", "ovPage", "ovManageBtn", "tipManageOverrides",
    )
    # Compare the two catalogs directly in the file: every key added for the browser exists twice.
    text = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Locales.lua"), encoding="utf-8").read()
    for key in keys:
        assert text.count(f"    {key} = ") >= 2, f"{key} must be in the English and the German catalog"
    de = text[text.index("local translations"):]
    assert "Händler:" in de and "Preis-Overrides" in de
    print("ok test_locale_keys_in_both_languages")


TESTS = [
    test_rows_are_sorted_by_name_with_fallbacks,
    test_paging_clamps_and_counts,
    test_value_and_difference_to_the_quote,
    test_remove_only_touches_the_one_override,
    test_popup_lists_overrides_with_quote_and_removes_rows,
    test_popup_pages_after_twelve_rows,
    test_empty_state_and_language,
    test_slash_command_opens_popup_and_chat_listing_is_unchanged,
    test_settings_button_and_dashboard_closing,
    test_corrupt_prices_do_not_crash_the_popup,
    test_tooltip_is_released_with_hidden_rows_and_popup,
    test_redraw_when_item_data_arrives_only_while_shown,
    test_locale_keys_in_both_languages,
]

if __name__ == "__main__":
    failed = 0
    for t in TESTS:
        try:
            t()
        except Exception as e:  # noqa: BLE001
            failed += 1
            import traceback

            traceback.print_exc()
            print(f"FAIL {t.__name__}: {type(e).__name__}: {e}")
    print(f"failures: {failed}")
    sys.exit(1 if failed else 0)
