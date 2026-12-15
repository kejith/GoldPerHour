# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for the Mob Loot Tracker window features: search, zone filter, item order, opacity, lock.

    uv run tests/test_tracker_features.py

Reuses the stubbed WoW API of test_addon.py.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from test_addon import db, load_addon, new_runtime  # noqa: E402

CREATURE = "Creature-0-4211-0-10-%d-%05d"


def start():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('zone = "Westfall"; fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua, ns


def loot(lua, guid, link="GREY_LINK", qty=1, where=None):
    zone = f'zone = "{where}"' if where else ""
    lua.execute(f"""
      {zone}
      now = now + 1
      loot = {{ {{ slotType = 1, link = {link}, qty = {qty}, sources = {{ "{guid}", {qty} }} }} }}
      fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1); loot = {{}}; fire("LOOT_CLOSED")""")


def cards(lua, search="", zone="", item_sort="value"):
    lua.execute(
        f"""
      local list = NS.LootTracker.Aggregate('live', 'mob')
      local shown, summary = NS.LootTracker.ApplyViewFilter(list, {search!r}, {zone!r}, {item_sort!r})
      CARDS, SUMMARY = shown, summary"""
    )
    return lua.globals().CARDS, lua.globals().SUMMARY


def populate(lua):
    for i, npc in enumerate((589, 504, 700), 1):
        lua.execute(f'guidNameMap["{CREATURE % (npc, i)}"] = "Mob {npc}"')
    loot(lua, CREATURE % (589, 1), "GREY_LINK", 4, "Westfall")
    loot(lua, CREATURE % (504, 2), "EPIC_LINK", 1, "Duskwood")
    loot(lua, CREATURE % (700, 3), "FLOOR_LINK", 1, "Westfall")


def card_names(shown):
    return [shown[i]["name"] for i in range(1, len(shown) + 1)]


def test_search_matches_card_or_item_names():
    lua, ns = start()
    populate(lua)
    shown, summary = cards(lua, "")
    assert len(shown) == 3 and summary is None  # no filter, no copy, no summary override
    shown, summary = cards(lua, "mob 70")
    assert card_names(shown) == ["Mob 700"], card_names(shown)
    assert summary["uniqueMobs"] == 1 and summary["totalKills"] == 1
    # An item name finds the card and narrows its item list to the matching item.
    shown, _ = cards(lua, "epic boe")
    assert card_names(shown) == ["Mob 504"] and len(shown[1]["itemList"]) == 1
    # Upper case umlaut-style folding works and nothing matches nonsense.
    assert len(cards(lua, "BROKEN FANG")[0]) == 1
    shown, summary = cards(lua, "zzz")
    assert len(shown) == 0 and summary["totalKills"] == 0
    assert ns.LootTracker.FoldText("ÄLTER ÖL") == "älter öl"
    print("ok test_search_matches_card_or_item_names")


def test_zone_filter_and_zone_list():
    lua, ns = start()
    populate(lua)
    zones_t = lua.eval("(function() return NS.LootTracker.ZonesOf((NS.LootTracker.Aggregate('live', 'mob'))) end)()")
    zones = [zones_t[i] for i in range(1, len(zones_t) + 1)]
    assert zones == ["Duskwood", "Westfall"], zones
    shown, summary = cards(lua, "", "Westfall")
    assert sorted(card_names(shown)) == ["Mob 589", "Mob 700"], card_names(shown)
    assert summary["uniqueMobs"] == 2
    lua.execute('zone = "Duskwood"')
    shown, _ = cards(lua, "", "@here")
    assert card_names(shown) == ["Mob 504"], card_names(shown)
    print("ok test_zone_filter_and_zone_list")


def test_item_order_does_not_change_shared_cards():
    lua, ns = start()
    for i in range(1, 3):
        lua.execute(f'guidNameMap["{CREATURE % (589, i)}"] = "Mob 589"')
    loot(lua, CREATURE % (589, 1), "GREY_LINK", 5)
    loot(lua, CREATURE % (589, 2), "EPIC_LINK", 1)
    first = "(function() return (NS.LootTracker.Aggregate('live', 'mob'))[1].itemList[1].name end)()"
    first_by_value = lua.eval(first)
    shown, _ = cards(lua, "", "", "count")
    assert shown[1]["itemList"][1]["name"] == "Broken Fang", shown[1]["itemList"][1]["name"]
    shown, _ = cards(lua, "", "", "unit")
    assert shown[1]["itemList"][1]["name"] == "Epic BoE Ring"
    # The aggregate cache still hands out the original order.
    assert lua.eval(first) == first_by_value
    print("ok test_item_order_does_not_change_shared_cards")


MENU_HELPERS = """
  function MenuClick(txt)
    for _, r in ipairs(NS.StatsUI.PopupMenu.rows) do
      if r.entry and r.shown ~= false and r.entry.text == txt then r.scripts.OnClick(r) return true end
    end
    return false
  end
  function MenuTexts()
    local out = {}
    for _, r in ipairs(NS.StatsUI.PopupMenu.rows) do
      if r.entry and r.shown ~= false then out[#out + 1] = (r.entry.checked and "*" or "") .. r.entry.text end
    end
    return table.concat(out, "|")
  end
  function OpenCog() local b = NS.lootTrackerUi.ctl.cogBtn; b.scripts.OnClick(b) end
"""


def open_cog(lua):
    lua.execute(MENU_HELPERS)
    lua.execute("OpenCog()")


def menu_texts(lua):
    return str(lua.eval("MenuTexts()")).split("|")


def menu_click(lua, text):
    assert lua.eval(f"MenuClick({text!r})"), (text, menu_texts(lua))


def test_window_controls_state_lock_and_opacity():
    lua, ns = start()
    populate(lua)
    lua.globals().SlashCmdList.GOLDPERHOUR("tracker")
    ui = ns.lootTrackerUi
    assert ui.ctl.cogBtn is not None
    state = ns.LootTracker.GetState()
    assert state["alpha"] == 1 and not state["locked"] and state["itemSort"] == "value" and state["zone"] == ""
    # One options menu holds zone filter, item order, opacity and lock; the current choice is marked.
    open_cog(lua)
    texts = menu_texts(lua)
    assert "*All zones" in texts and "Here" in texts and "Westfall" in texts and "Duskwood" in texts, texts
    assert "*Items: Gold" in texts and "*100%" in texts and "Lock window" in texts, texts
    # Opacity: picking a step sets it and the menu shows it next time.
    for pct, want in (("85%", 0.85), ("70%", 0.7), ("50%", 0.5), ("100%", 1)):
        open_cog(lua)
        menu_click(lua, pct)
        assert ns.LootTracker.GetState()["alpha"] == want, pct
        open_cog(lua)
        assert f"*{pct}" in menu_texts(lua)
    # Lock: toggles, hides the resize grip and refuses the title bar drag.
    open_cog(lua)
    menu_click(lua, "Lock window")
    assert ns.LootTracker.GetState()["locked"] is True
    assert lua.eval("NS.lootTrackerUi.frame.grip.shown") is False, "a locked window must hide the resize grip"
    open_cog(lua)
    assert "*Unlock window" in menu_texts(lua)
    menu_click(lua, "Unlock window")
    assert ns.LootTracker.GetState()["locked"] is False
    # Zone and item order.
    open_cog(lua)
    menu_click(lua, "Here")
    assert ns.LootTracker.GetState()["zone"] == "@here"
    open_cog(lua)
    menu_click(lua, "All zones")
    assert ns.LootTracker.GetState()["zone"] == ""
    for text, want in (("Items: Count", "count"), ("Items: Unit", "unit"), ("Items: Gold", "value")):
        open_cog(lua)
        menu_click(lua, text)
        assert ns.LootTracker.GetState()["itemSort"] == want
    print("ok test_window_controls_state_lock_and_opacity")


def test_search_box_filters_the_window_and_saved_options_validate():
    lua, ns = start()
    populate(lua)
    lua.globals().SlashCmdList.GOLDPERHOUR("tracker")
    ui = ns.lootTrackerUi
    box = ui.ctl.searchBox
    lua.execute("NS.lootTrackerUi.ctl.searchBox.GetText = function(self) return self.text or '' end")
    lua.execute("NS.lootTrackerUi.ctl.searchBox.text = 'mob 504'; "
                "NS.lootTrackerUi.ctl.searchBox.scripts.OnTextChanged(NS.lootTrackerUi.ctl.searchBox)")
    assert "1" in ui.summaryLeft.text and "x1" in ui.headers[1].nameFS.text, ui.summaryLeft.text
    assert lua.eval("NS.lootTrackerUi.headers[2] == nil or NS.lootTrackerUi.headers[2].shown == false")
    lua.execute("NS.lootTrackerUi.ctl.searchBox.text = ''; "
                "NS.lootTrackerUi.ctl.searchBox.scripts.OnTextChanged(NS.lootTrackerUi.ctl.searchBox)")
    # The search text is never saved.
    assert "search" not in db(lua)["lootTracker"]
    # Invalid saved values fall back to the defaults.
    lua.execute('GoldPerHourDB.lootTracker.alpha = 3; GoldPerHourDB.lootTracker.itemSort = "x"; GoldPerHourDB.lootTracker.zone = 5')
    state = ns.LootTracker.GetState()
    assert state["alpha"] == 1 and state["itemSort"] == "value" and state["zone"] == ""
    print("ok test_search_box_filters_the_window_and_saved_options_validate")


def test_tile_tooltip_has_no_drop_chance_line():
    lua, ns = start()
    lua.execute(f'guidNameMap["{CREATURE % (589, 1)}"] = "Mob 589"; guidNameMap["{CREATURE % (589, 2)}"] = "Mob 589"')
    loot(lua, CREATURE % (589, 1), "GREY_LINK", 1)
    loot(lua, CREATURE % (589, 2), "EPIC_LINK", 1)
    lua.globals().SlashCmdList.GOLDPERHOUR("tracker")
    lua.execute("""
      local ui = NS.lootTrackerUi
      TOOLTIP_LINES = {}
      GameTooltip.AddDoubleLine = function(_, l, r) TOOLTIP_LINES[#TOOLTIP_LINES + 1] = tostring(l) .. "=" .. tostring(r) end
      for _, tile in ipairs(ui.tiles) do
        if tile.shown and tile.tileData and tile.tileData.item and tile.tileData.item.name == "Epic BoE Ring" then
          tile.scripts.OnEnter(tile)
        end
      end""")
    lines = [lua.globals().TOOLTIP_LINES[i] for i in range(1, len(lua.globals().TOOLTIP_LINES) + 1)]
    assert any(l.startswith("Dropped=") for l in lines), lines
    assert not any(l.endswith("%") for l in lines), lines
    print("ok test_tile_tooltip_has_no_drop_chance_line")


def set_search(lua, text):
    lua.execute("NS.lootTrackerUi.ctl.searchBox.GetText = function(self) return self.text or '' end")
    lua.execute(
        f"NS.lootTrackerUi.ctl.searchBox.text = {text!r}; "
        "NS.lootTrackerUi.ctl.searchBox.scripts.OnTextChanged(NS.lootTrackerUi.ctl.searchBox)"
    )


def test_narrowed_card_totals_and_cyrillic_fold():
    lua, ns = start()
    populate(lua)
    loot(lua, CREATURE % (589, 1), "EPIC_LINK", 1)
    full, _ = cards(lua)
    full_val = {full[i]["name"]: full[i]["val"] for i in range(1, len(full) + 1)}
    shown, summary = cards(lua, "epic")
    card = [shown[i] for i in range(1, len(shown) + 1) if shown[i]["name"] == "Mob 589"][0]
    items_sum = sum(card["itemList"][i]["v"] for i in range(1, len(card["itemList"]) + 1))
    assert card["val"] == items_sum and card["val"] < full_val["Mob 589"], (card["val"], items_sum)
    expect = sum(shown[i]["val"] for i in range(1, len(shown) + 1))
    assert summary["totalValue"] == expect and summary["totalCoin"] == 0
    fold = lua.eval("NS.LootTracker.FoldText")
    assert fold("\u0414\u0420\u0410\u041a\u041e\u041d \u0401\u0436") == "\u0434\u0440\u0430\u043a\u043e\u043d \u0451\u0436"
    print("ok test_narrowed_card_totals_and_cyrillic_fold")


def test_feed_summary_ignores_filters_and_empty_states():
    lua, ns = start()
    populate(lua)
    lua.globals().SlashCmdList.GOLDPERHOUR("tracker")
    ui = ns.lootTrackerUi
    state = ns.LootTracker.GetState()
    state["view"] = "recent"
    lua.execute("NS.LootTracker.NotifyChanged(true)")
    ns.lootTrackerUi  # noqa: B018
    state["zone"] = "Westfall"
    lua.execute("NS.LootTracker.NotifyChanged(true)")
    unfiltered = ui.summaryLeft.text
    set_search(lua, "zzzz")
    assert ui.summaryLeft.text == unfiltered, (ui.summaryLeft.text, unfiltered)
    assert ui.emptyFS.text == "no row matches the filter", ui.emptyFS.text
    # Grouped view: an active filter with no hits says so; no data at all keeps the generic text.
    state["view"] = "grouped"
    lua.execute("NS.LootTracker.NotifyChanged(true)")
    set_search(lua, "zzzz")
    assert ui.emptyFS.text == "no row matches the filter", ui.emptyFS.text
    set_search(lua, "")
    # A persisted zone that no card has any more is dropped.
    state["zone"] = "Nowhere"
    lua.execute("NS.LootTracker.NotifyChanged(true)")
    assert state["zone"] == "", state["zone"]
    print("ok test_feed_summary_ignores_filters_and_empty_states")


def test_search_box_keys():
    lua, ns = start()
    populate(lua)
    lua.globals().SlashCmdList.GOLDPERHOUR("tracker")
    ui = ns.lootTrackerUi
    set_search(lua, "mob")
    lua.execute("FOCUS_CLEARED = 0; NS.lootTrackerUi.ctl.searchBox.ClearFocus = function() FOCUS_CLEARED = FOCUS_CLEARED + 1 end")
    lua.execute("NS.lootTrackerUi.ctl.searchBox.scripts.OnEnterPressed(NS.lootTrackerUi.ctl.searchBox)")
    lua.execute("NS.lootTrackerUi.ctl.searchBox.scripts.OnEscapePressed(NS.lootTrackerUi.ctl.searchBox)")
    assert lua.globals().FOCUS_CLEARED == 2
    assert ns.LootTracker.search == "mob", "Enter/Esc only leave the box, the filter stays"
    print("ok test_search_box_keys")


if __name__ == "__main__":
    test_search_matches_card_or_item_names()
    test_zone_filter_and_zone_list()
    test_item_order_does_not_change_shared_cards()
    test_window_controls_state_lock_and_opacity()
    test_search_box_filters_the_window_and_saved_options_validate()
    test_tile_tooltip_has_no_drop_chance_line()
    test_narrowed_card_totals_and_cyrillic_fold()
    test_feed_summary_ignores_filters_and_empty_states()
    test_search_box_keys()
    print("all ok")
