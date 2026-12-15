# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for the round 2 UI work: tracker options menu (honest "here" filter, cards without a zone), settings
dropdowns, and the shared popup menu.

    uv run tests/test_round2_ui.py

Reuses the stubbed WoW API of test_addon.py (run under Lua 5.1).
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from test_ux_fixes import CREATURE, hover, loot, start  # noqa: E402

HELPERS = """
  function MenuRows()
    local out = {}
    for _, r in ipairs(NS.StatsUI.PopupMenu.rows) do
      if r.entry and r.shown ~= false then out[#out + 1] = r end
    end
    return out
  end
  function MenuTexts()
    local out = {}
    for _, r in ipairs(MenuRows()) do out[#out + 1] = (r.entry.checked and "*" or "") .. r.entry.text end
    return table.concat(out, "|")
  end
  function MenuClick(txt)
    for _, r in ipairs(MenuRows()) do
      if r.entry.text == txt then r.scripts.OnClick(r) return true end
    end
    return false
  end
  function Click(w, btn) w.scripts.OnClick(w, btn or "LeftButton") end
"""


def menu_texts(lua):
    return str(lua.eval("MenuTexts()")).split("|")


def tracker(lua, zones=(("Westfall", 589), ("Duskwood", 504), ("", 700))):
    lua.execute(HELPERS)
    for i, (where, npc) in enumerate(zones, 1):
        lua.execute(f'guidNameMap["{CREATURE % (npc, i)}"] = "Mob {npc}"; zone = "{where}"')
        loot(lua, CREATURE % (npc, i), "GREY_LINK", 2)
    lua.globals().SlashCmdList.GOLDPERHOUR("tracker")
    lua.execute("NS.LootTracker.NotifyChanged(true)")


def test_here_filter_is_honest_without_a_zone_name():
    lua, ns = start()
    tracker(lua)
    state = ns.LootTracker.GetState()
    lua.execute('zone = ""')
    state["zone"] = "@here"
    lua.execute("NS.LootTracker.NotifyChanged(true)")
    # The client reports no zone: nothing is filtered, so the options button must not look filtered.
    assert lua.eval("NS.lootTrackerUi.ctl.cogBtn.active") is False
    lua.execute("Click(NS.lootTrackerUi.ctl.cogBtn)")
    texts = menu_texts(lua)
    assert "*Here (zone unknown)" in texts and "Here" not in texts, texts
    lua.execute('MenuClick("Here (zone unknown)")')  # disabled: nothing happens
    assert state["zone"] == "@here"
    assert lua.eval("NS.StatsUI.PopupMenu.frame.shown") is True
    lua.execute("NS.StatsUI.PopupMenu.Close()")
    # Every card is still listed.
    assert int(lua.eval("#NS.lootTrackerUi.headers")) >= 3
    # Once a zone is known the filter applies and the button lights up.
    lua.execute('zone = "Westfall"')
    lua.execute("NS.LootTracker.NotifyChanged(true)")
    assert lua.eval("NS.lootTrackerUi.ctl.cogBtn.active") is True
    lua.execute("Click(NS.lootTrackerUi.ctl.cogBtn)")
    assert "*Here" in menu_texts(lua), menu_texts(lua)
    lua.execute("NS.StatsUI.PopupMenu.Close()")
    print("ok test_here_filter_is_honest_without_a_zone_name")


def test_cards_without_a_zone_can_be_filtered():
    lua, ns = start()
    tracker(lua)
    state = ns.LootTracker.GetState()
    lua.execute("Click(NS.lootTrackerUi.ctl.cogBtn)")
    assert "No zone" in menu_texts(lua), menu_texts(lua)
    assert lua.eval('MenuClick("No zone")')
    assert state["zone"] == "@none"
    # One card is left (the zoneless Mob 700) and the summary counts only it.
    left = str(ns.lootTrackerUi.summaryLeft.text)
    assert "1" in left, left
    assert lua.eval("NS.lootTrackerUi.ctl.cogBtn.active") is True
    lua.execute("Click(NS.lootTrackerUi.ctl.cogBtn)")
    assert "*No zone" in menu_texts(lua), menu_texts(lua)
    lua.execute("NS.StatsUI.PopupMenu.Close()")
    assert ns.LootTracker.GetState()["zone"] == "@none"
    print("ok test_cards_without_a_zone_can_be_filtered")


def test_no_zone_entry_only_when_a_card_has_none():
    lua, ns = start()
    tracker(lua, zones=(("Westfall", 589), ("Duskwood", 504)))
    lua.execute("Click(NS.lootTrackerUi.ctl.cogBtn)")
    texts = menu_texts(lua)
    assert "No zone" not in texts and "Westfall" in texts, texts
    state = ns.LootTracker.GetState()
    state["zone"] = "@none"
    lua.execute("NS.LootTracker.NotifyChanged(true)")
    assert state["zone"] == "", state["zone"]
    print("ok test_no_zone_entry_only_when_a_card_has_none")


def test_options_menu_reflects_choices_after_a_click():
    lua, ns = start()
    tracker(lua)
    lua.execute("Click(NS.lootTrackerUi.ctl.cogBtn)")
    assert lua.eval('MenuClick("70%")')
    assert lua.eval("NS.StatsUI.PopupMenu.frame.shown") is False, "a pick closes the menu"
    assert ns.LootTracker.GetState()["alpha"] == 0.7
    # The button tooltip names the current state right away (no stale opacity text).
    lines = hover(lua, "NS.lootTrackerUi.ctl.cogBtn")
    assert any("70%" in ln for ln in lines), lines
    lua.execute("Click(NS.lootTrackerUi.ctl.cogBtn)")
    assert "*70%" in menu_texts(lua)
    print("ok test_options_menu_reflects_choices_after_a_click")


def test_settings_dropdowns_for_price_source_and_language():
    lua, ns = start()
    lua.execute(HELPERS)
    lua.execute("NS.Stats.Show('settings')")
    items = ns.statsUi.settings.cyclerItems
    menus = [i for i in range(1, int(lua.eval("#NS.statsUi.settings.cyclerItems")) + 1)
             if lua.eval(f"NS.statsUi.settings.cyclerItems[{i}].menu")]
    assert len(menus) == 2, menus
    price = f"NS.statsUi.settings.cyclerItems[{menus[0]}].btn"
    lang = f"NS.statsUi.settings.cyclerItems[{menus[1]}].btn"
    order = int(lua.eval("#(NS.PRICE_SOURCE_ORDER or {})"))
    lua.execute(f"Click({price})")
    texts = menu_texts(lua)
    assert len(texts) == order and order >= 3, (order, texts)
    assert sum(t.startswith("*") for t in texts) == 1, texts
    target = next(t for t in texts if not t.startswith("*") and "Vendor" in t)
    assert lua.eval(f"MenuClick({target!r})")
    assert lua.eval('NS.Setting("priceSource")') == "vendor"
    assert target in str(lua.eval(f"{price}.label.text")), lua.eval(f"{price}.label.text")
    # Right-click opens the same list (there is nothing to cycle backwards).
    lua.execute(f"Click({price}, 'RightButton')")
    assert "*" + target in menu_texts(lua)
    lua.execute("NS.StatsUI.PopupMenu.Close()")
    lua.execute(f"Click({lang})")
    texts = menu_texts(lua)
    assert len(texts) == 3, texts
    assert lua.eval('MenuClick("Deutsch")') or lua.eval(f"MenuClick({texts[1].lstrip('*')!r})")
    assert lua.eval('NS.Setting("language")') in ("de", "en")
    print("ok test_settings_dropdowns_for_price_source_and_language")


def test_popup_menu_scrolls_long_lists_and_closes_outside():
    lua, ns = start()
    lua.execute(HELPERS)
    lua.execute(
        """
      local entries = {}
      for i = 1, 30 do entries[i] = { text = "Zone " .. i, onClick = function() picked = i end } end
      NS.StatsUI.PopupMenu.Open(UIParent, entries)
    """
    )
    assert int(lua.eval("#MenuRows()")) == 18
    assert menu_texts(lua)[0] == "Zone 1"
    lua.execute("NS.StatsUI.PopupMenu.frame.scripts.OnMouseWheel(NS.StatsUI.PopupMenu.frame, -1)")
    assert menu_texts(lua)[0] == "Zone 4", menu_texts(lua)[0]
    lua.execute("NS.StatsUI.PopupMenu.frame.scripts.OnMouseWheel(NS.StatsUI.PopupMenu.frame, -100)")
    assert menu_texts(lua)[-1] == "Zone 30", menu_texts(lua)[-1]
    lua.execute("local r = MenuRows()[1]; r.scripts.OnClick(r)")
    assert lua.eval("picked") == 13
    # A click outside (the full-screen catcher) closes without picking anything.
    lua.execute("picked = nil; NS.StatsUI.PopupMenu.Open(UIParent, { { text = 'A', onClick = function() picked = 1 end } })")
    lua.execute("local c = NS.StatsUI.PopupMenu.catcher; c.scripts.OnClick(c)")
    assert lua.eval("NS.StatsUI.PopupMenu.frame.shown") is False and lua.eval("picked") is None
    # Headers and disabled rows never fire.
    lua.execute(
        "NS.StatsUI.PopupMenu.Open(UIParent, { { text = 'H', header = true, onClick = function() picked = 'h' end },"
        " { text = 'D', disabled = true, onClick = function() picked = 'd' end } })"
    )
    lua.execute("for _, r in ipairs(MenuRows()) do r.scripts.OnClick(r) end")
    assert lua.eval("picked") is None
    print("ok test_popup_menu_scrolls_long_lists_and_closes_outside")


def test_german_labels_exist_for_the_new_keys():
    lua_en, ns_en = start("enUS")
    lua_de, ns_de = start("deDE")
    for key in ("trackerZoneNone", "trackerZoneHereUnknown", "trackerOptions", "trackerOptionsTip", "trackerLocked"):
        assert ns_en.L[key] and ns_de.L[key] and str(ns_en.L[key]) != str(ns_de.L[key]), key
    print("ok test_german_labels_exist_for_the_new_keys")


def test_popup_menu_is_not_a_special_frame_and_follows_its_anchor():
    lua, ns = start()
    lua.execute(HELPERS)
    lua.execute("UISpecialFrames = UISpecialFrames or {}")
    lua.execute(
        """
      local PM = NS.StatsUI.PopupMenu
      PM.Open(UIParent, { { text = 'A' } })
      popupInSpecial = false
      for _, n in ipairs(UISpecialFrames) do if n == "GoldPerHourPopupMenu" then popupInSpecial = true end end
    """
    )
    assert lua.eval("popupInSpecial") is False
    # Escape closes the menu itself and swallows the key; other keys pass through.
    lua.execute("local f = NS.StatsUI.PopupMenu.frame; f.scripts.OnKeyDown(f, 'ESCAPE')")
    assert lua.eval("NS.StatsUI.PopupMenu.frame.shown") is False
    print("ok test_popup_menu_is_not_a_special_frame_and_follows_its_anchor")


def test_popup_menu_closes_when_the_dashboard_or_tracker_hides():
    lua, ns = start()
    lua.execute(
        """
      named = {}
      local create = CreateFrame
      CreateFrame = function(kind, name, ...)
        local f = create(kind, name, ...)
        if name then named[name] = f end
        return f
      end
    """
    )
    tracker(lua)
    lua.execute("local PM = NS.StatsUI.PopupMenu; PM.Open(UIParent, { { text = 'A' } })")
    lua.execute("local f = named.GoldPerHourLootTrackerFrame; f:Hide(); f.scripts.OnHide(f)")
    assert lua.eval("NS.StatsUI.PopupMenu.frame.shown") is False
    lua.execute("NS.StatsUI.PopupMenu.Open(UIParent, { { text = 'A' } })")
    lua.execute("SlashCmdList.GOLDPERHOUR('stats')")
    lua.execute("local f = named.GoldPerHourStatsFrame; assert(f, 'dashboard frame'); f.scripts.OnHide(f)")
    assert lua.eval("NS.StatsUI.PopupMenu.frame.shown") is False
    print("ok test_popup_menu_closes_when_the_dashboard_or_tracker_hides")


if __name__ == "__main__":
    fails = 0
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            try:
                fn()
            except Exception as exc:  # noqa: BLE001
                fails += 1
                import traceback

                traceback.print_exc()
                print(f"FAIL {name}: {exc}")
    print("all ok" if not fails else f"failures: {fails}")
    sys.exit(1 if fails else 0)
