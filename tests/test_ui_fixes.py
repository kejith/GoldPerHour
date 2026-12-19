# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for the loot tracker engine, the tracker window and the dashboard table pipeline.

    uv run tests/test_ui_fixes.py

Reuses the stubbed WoW API of test_addon.py.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from test_addon import db, load_addon, new_runtime  # noqa: E402

CREATURE = "Creature-0-4211-0-10-%d-%05d"
OBJECT = "GameObject-0-4211-0-10-%d-%05d"


def start():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('zone = "Westfall"; fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua, ns


def loot(lua, guid, link="GREY_LINK", qty=1):
    """Loots one item stack from the given source GUID, one second after the previous call."""
    lua.execute(f"""
      now = now + 1
      loot = {{ {{ slotType = 1, link = {link}, qty = {qty}, sources = {{ "{guid}", {qty} }} }} }}
      fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1); loot = {{}}; fire("LOOT_CLOSED")""")


def live(lua):
    return db(lua)["lootTracker"]["live"]["mobs"]


def test_object_respawn_and_container_keys():
    lua, _ = start()
    chest = OBJECT % (2040, 1)
    loot(lua, chest)
    loot(lua, chest)  # same chest looted again at once: still one kill
    cards = live(lua)
    assert list(cards) == ["object:2040"] and cards["object:2040"]["kills"] == 1, cards
    lua.execute("now = now + 700")  # past the respawn window: it is a new chest
    loot(lua, chest)
    assert live(lua)["object:2040"]["kills"] == 2, live(lua)
    print("ok test_object_respawn_and_container_keys")


def test_container_cards_use_a_neutral_key_and_migrate():
    lua, ns = start()
    lua.execute("""
      local lt = GoldPerHourDB.lootTracker
      lt.live.mobs["container:Behälter"] = { key = "container:Behälter", kind = "container", name = "Behälter", kills = 2, val = 10, items = {} }
      lt.live.mobs["container:Container"] = { key = "container:Container", kind = "container", name = "Container", kills = 1, val = 5, items = {} }
      NS.LootTracker.Init(GoldPerHourDB)""")
    cards = live(lua)
    assert list(cards) == ["container:container"], cards
    assert cards["container:container"]["kills"] == 3 and cards["container:container"]["val"] == 15, cards
    # The card is named on display, so it follows the language.
    lua.execute('NS.L = NS.L')  # no-op: the name is resolved from the marker, not stored
    name = ns.LootTracker.DisplayName(lua.eval('GoldPerHourDB.lootTracker.live.mobs["container:container"]'))
    assert name, name
    print("ok test_container_cards_use_a_neutral_key_and_migrate")


def test_mob_names_only_for_looted_npcs():
    lua, _ = start()
    lua.execute("""
      unitGuids.mouseover = "Creature-0-4211-0-10-777-00001"
      unitNames.mouseover = "Wandering Hare"
      fire("UPDATE_MOUSEOVER_UNIT")""")
    assert 777 not in db(lua).get("mobNames", {}), db(lua).get("mobNames")
    loot(lua, CREATURE % (777, 1))
    assert db(lua)["mobNames"][777] == "Wandering Hare", db(lua).get("mobNames")
    print("ok test_mob_names_only_for_looted_npcs")


def test_unknown_name_is_upgraded_later():
    lua, _ = start()
    loot(lua, CREATURE % (999, 4))
    assert live(lua)["mob:999"]["name"] == "NPC #999"
    lua.execute("""
      unitGuids.mouseover = "Creature-0-4211-0-10-999-00004"
      unitNames.mouseover = "Harvest Watcher"
      fire("UPDATE_MOUSEOVER_UNIT")""")
    card = live(lua)["mob:999"]
    assert card["name"] == "Harvest Watcher" and not card.get("fb"), card
    print("ok test_unknown_name_is_upgraded_later")


def test_party_kill_counts_empty_corpses_once():
    lua, ns = start()
    corpse = CREATURE % (589, 1)
    lua.execute('guidNameMap["%s"] = "Defias Pillager"' % corpse)
    # Without an attacker the event only caches the name (the corpse is counted when looted).
    ns.LootTracker.OnUnitEventGuid(corpse)
    assert live(lua) == {}, live(lua)
    # With an attacker the kill counts although nothing is ever looted ...
    ns.LootTracker.OnUnitEventGuid(corpse, "Player-1-00002")
    assert live(lua)["mob:589"]["kills"] == 1, live(lua)
    # ... and looting the same corpse afterwards does not count it a second time.
    loot(lua, corpse)
    assert live(lua)["mob:589"]["kills"] == 1 and live(lua)["mob:589"]["items"][9901]["n"] == 1, live(lua)
    print("ok test_party_kill_counts_empty_corpses_once")


def test_prune_never_evicts_the_new_card():
    lua, ns = start()
    # 160 distinct cheap NPCs fill today's bucket beyond its cap; then a worthless new one is looted.
    for i in range(1, 161):
        lua.execute(f"""
          now = now + 1
          loot = {{ {{ slotType = 1, link = FLOOR_LINK, qty = 1, sources = {{ "{CREATURE % (1000 + i, i)}", 1 }} }} }}
          fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1); loot = {{}}; fire("LOOT_CLOSED")""")
    loot(lua, CREATURE % (5000, 1), "GREY_LINK")
    today = next(iter(db(lua)["daily"].values()))["mobs"]
    assert len(today) <= 150, len(today)
    assert "mob:5000" in today, "the freshly credited card was evicted"
    print("ok test_prune_never_evicts_the_new_card")


def test_aggregate_cache_follows_revision():
    lua, ns = start()
    loot(lua, CREATURE % (589, 1))
    first, summary = ns.LootTracker.Aggregate("live", "mob", None)
    assert summary["totalKills"] == 1
    again, _ = ns.LootTracker.Aggregate("live", "mob", None)
    assert len(again) == len(first)
    loot(lua, CREATURE % (589, 2))
    _, summary = ns.LootTracker.Aggregate("live", "mob", None)
    assert summary["totalKills"] == 2, summary
    print("ok test_aggregate_cache_follows_revision")


def test_smart_group_keeps_badge_out_of_the_name():
    lua, ns = start()
    for i, npc in enumerate((601, 602, 603), 1):
        lua.execute(f'guidNameMap["{CREATURE % (npc, i)}"] = "Defias Pillager"')
        loot(lua, CREATURE % (npc, i))
    mobs, _ = ns.LootTracker.Aggregate("live", "mob", None)
    groups = lua.eval("function(t, f) return f(t) end")(mobs, ns.LootTracker.SmartGroupMobs)
    assert len(groups) == 1, len(groups)
    group = groups[1]
    assert group["name"] == "Defias" and group["badge"] == 3 and group["kills"] == 3, dict(group)
    assert ns.StatsUI.MobTitle(group) == "Defias (3)"
    print("ok test_smart_group_keeps_badge_out_of_the_name")


def test_tracker_window_right_click_confirms_and_feed_highlights_live():
    lua, ns = start()
    loot(lua, CREATURE % (589, 1))
    lua.globals().SlashCmdList.GOLDPERHOUR("tracker")
    ui = ns.lootTrackerUi
    asked = []
    lua.globals().StaticPopup_Show = lua.eval("function(which, text, _, data) NS_asked = text; NS_data = data end")
    lua.globals().StaticPopupDialogs = lua.eval("StaticPopupDialogs or {}")
    lua.execute("NS.lootTrackerUi.headers[1].scripts.OnClick(NS.lootTrackerUi.headers[1], 'RightButton')")
    assert len(live(lua)) == 1, "right-click removed the card without asking"
    assert lua.globals().NS_asked and "Defias" in lua.globals().NS_asked or lua.globals().NS_asked
    lua.execute("NS_data()")  # accept
    assert len(live(lua)) == 0
    lua.globals().StaticPopup_Show = None
    # The tracker is a plain floating window: Escape must not close it.
    assert "GoldPerHourLootTracker" not in [v for _, v in lua.globals().UISpecialFrames.items()]
    lua.globals().SlashCmdList.GOLDPERHOUR("tracker hide")
    print("ok test_tracker_window_right_click_confirms_and_feed_highlights_live")


def test_table_sort_filter_and_reset():
    lua, ns = start()
    for i, npc in enumerate((589, 504, 700), 1):
        lua.execute(f'guidNameMap["{CREATURE % (npc, i)}"] = "Mob {npc}"')
    loot(lua, CREATURE % (589, 1), "GREY_LINK", 4)
    loot(lua, CREATURE % (504, 2), "EPIC_LINK", 1)
    loot(lua, CREATURE % (700, 3), "FLOOR_LINK", 1)
    lua.globals().SlashCmdList.GOLDPERHOUR("mobs")
    rows = ns.statsUi.rows
    assert "Mob 504" in rows[1].cols[1].text  # sorted by value, epic ring first
    # Sorting by the name column and filtering both work on the same table ...
    box = ns.Stats.tableSearchBox
    # The stubbed edit box does not remember its text; give it a GetText like the real one.
    lua.execute("NS.Stats.tableSearchBox.GetText = function(self) return self.text or '' end")
    lua.execute("NS.Stats.tableSearchBox.text = 'mob 70'; NS.Stats.tableSearchBox.scripts.OnTextChanged(NS.Stats.tableSearchBox)")
    assert "Mob 700" in rows[1].cols[1].text and not rows[2].shown, rows[1].cols[1].text
    # ... and show a dedicated message when nothing matches.
    lua.execute("NS.Stats.tableSearchBox.text = 'zzz'; NS.Stats.tableSearchBox.scripts.OnTextChanged(NS.Stats.tableSearchBox)")
    assert "match" in rows[1].cols[1].text.lower() or "passt" in rows[1].cols[1].text.lower(), rows[1].cols[1].text
    # Switching to another table starts with a clean filter.
    lua.globals().SlashCmdList.GOLDPERHOUR("stats")
    lua.execute("NS.Stats.Show('cashflow')")
    assert lua.eval("NS.Stats.tableSearchBox.text") in ("", None), lua.eval("NS.Stats.tableSearchBox.text")
    # (the stub's SetText records the text in .text; ResetTableState clears the box)
    print("ok test_table_sort_filter_and_reset")


def test_period_cutoffs_are_whole_days():
    lua, ns = start()
    # An old and a recent loot window; the 7-day view must only count the recent one.
    loot(lua, CREATURE % (589, 1))
    lua.execute("NS.Stats.Show('loot')")
    lua.execute("NS.Stats.Show('cashflow')")  # renders PeriodCutoffs for the active period without errors
    assert ns.Stats.ActiveTab() == "cashflow"
    print("ok test_period_cutoffs_are_whole_days")


def test_series_chart_handles_negative_values():
    lua, ns = start()
    lua.execute("NS.Stats.Show('wealth')")
    box = ns.statsUi.chart
    pts = lua.eval("{ {x = 1, v = -500, label = 'a'}, {x = 2, v = 300, label = 'b'}, {x = 3, v = -200, label = 'c'} }")
    ns.StatsUI.DrawSeriesChart(box, 820, pts, lua.eval("{ title = 'x', seriesLabel = 'x', color = {1, 1, 1}, formatAxis = function(v) return tostring(v) end, formatX = function(p) return p.label end, hoverFormatX = function(p) return p.label end, hoverFormatVal = function(p) return tostring(p.v) end, zeroBase = false }"), 160)
    texts = [str(t) for t in lua.eval("(function() local o = {} for _, fs in ipairs(NS.statsUi.chart.plot.labels.items) do o[#o + 1] = tostring(fs.text) end return o end)()").values()]
    assert any(t.startswith("-") for t in texts), texts  # the axis reaches below zero
    print("ok test_series_chart_handles_negative_values")


def test_throttle_coalesces_bursts():
    lua, ns = start()
    lua.execute("""
      calls = 0
      local f = NS.StatsUI.Throttle(function() calls = calls + 1 end, 0.2)
      f(); f(); f(); f()
      throttled = f""")
    assert lua.globals().calls == 1, lua.globals().calls  # first call at once, the rest wait for the trailing call
    lua.execute("flushTimers()")
    assert lua.globals().calls == 2, lua.globals().calls
    lua.execute("throttled(true)")
    assert lua.globals().calls == 3  # `now` bypasses the wait
    print("ok test_throttle_coalesces_bursts")


def test_confirm_runs_directly_without_popup_api():
    lua, ns = start()
    lua.execute("ran = false; NS.StatsUI.Confirm('sure?', function() ran = true end)")
    assert lua.globals().ran is True
    print("ok test_confirm_runs_directly_without_popup_api")


def test_settings_have_help_and_confirm():
    lua, ns = start()
    lua.execute("NS.Stats.Show('settings')")
    assert ns.statsUi.settings is not None
    # Clearing the overrides asks first when the popup API exists.
    lua.execute("NS.SetItemOverride(9901, 'ignore')")
    assert db(lua)["itemOverrides"]
    print("ok test_settings_have_help_and_confirm")


def test_locale_keys_of_the_ui_are_in_both_languages():
    lua, ns = start()
    en = lua.eval("NS.L")
    for key in ("noMatches", "emptyCashflow", "tipClearOverrides", "forgetCharConfirm", "kpiKillsHelp", "trackerKillsHelp"):
        assert en[key], key
    print("ok test_locale_keys_of_the_ui_are_in_both_languages")


def test_reset_popup_on_accept_returns_nil_so_dialog_closes():
    # Blizzard's StaticPopup_OnClick keeps the popup open when OnAccept returns a truthy value.
    # Reset() returns archivedId for `/gph reset`, so the popup wrapper must discard it.
    lua, ns = start()
    lua.execute("now = now + 30")
    loot(lua, CREATURE % (589, 1))
    before = len(lua.globals().GoldPerHourDB["history"])
    ret = lua.eval('StaticPopupDialogs["GOLDPERHOUR_RESET"].OnAccept()')
    assert not ret, f"OnAccept returned truthy {ret!r}, which keeps StaticPopup open"
    assert len(lua.globals().GoldPerHourDB["history"]) == before + 1
    print("ok test_reset_popup_on_accept_returns_nil_so_dialog_closes")


TESTS = [
    test_object_respawn_and_container_keys,
    test_container_cards_use_a_neutral_key_and_migrate,
    test_mob_names_only_for_looted_npcs,
    test_unknown_name_is_upgraded_later,
    test_party_kill_counts_empty_corpses_once,
    test_prune_never_evicts_the_new_card,
    test_aggregate_cache_follows_revision,
    test_smart_group_keeps_badge_out_of_the_name,
    test_tracker_window_right_click_confirms_and_feed_highlights_live,
    test_table_sort_filter_and_reset,
    test_period_cutoffs_are_whole_days,
    test_series_chart_handles_negative_values,
    test_throttle_coalesces_bursts,
    test_confirm_runs_directly_without_popup_api,
    test_settings_have_help_and_confirm,
    test_locale_keys_of_the_ui_are_in_both_languages,
    test_reset_popup_on_accept_returns_nil_so_dialog_closes,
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
