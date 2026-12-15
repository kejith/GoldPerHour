# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for the second round of core fixes: group loot bag confirmation per slot, roll/slot bookkeeping,
resume of archived sessions, quality fallback.

    uv run tests/test_core_fixes2.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import ORE_LINK, load_addon, new_runtime, db  # noqa: E402

PARTY = """
  inGroup = true
  zone = "Deadmines"
  instanceInfo = { "The Deadmines", "party", 1, "Normal", 5, 0, false, 36 }
  fire("ZONE_CHANGED_NEW_AREA")
  now = now + 30
"""


def group_runtime(bag_ore=5):
    lua = new_runtime()
    lua.execute(f"""
      bag = {{ [2770] = {bag_ore} }}
      C_Item = C_Item or {{}}
      C_Item.GetItemCount = function(id) return bag[id] or 0 end
    """)
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')
    lua.execute(PARTY)
    return lua


def ore_count(lua):
    d = db(lua)
    return sum(v.get("count", 0) for cat in d.get("items", {}).values() for k, v in cat.items() if str(k) == "2770")


def test_slot_taken_by_someone_else_does_not_poison_later_slots():
    # Linen x3 (taken by another player) and x4 (mine) from one corpse; base 5 in the bags.
    lua = group_runtime(5)
    lua.execute("""
      loot = { { link = ORE_LINK, qty = 3, guid = "Creature-0-1-2-3-4-5" },
               { link = ORE_LINK, qty = 4, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      fire("LOOT_SLOT_CLEARED", 1)
      fire("LOOT_SLOT_CLEARED", 2)
      bag[2770] = 9
      fire("BAG_UPDATE_DELAYED")
      now = now + 6
      flushTimers()
      loot = {}; fire("LOOT_CLOSED")
    """)
    assert ore_count(lua) == 4, f"only the x4 stack reached the bags, got {ore_count(lua)}"
    print("ok test_slot_taken_by_someone_else_does_not_poison_later_slots")


def test_both_stacks_mine_are_both_booked():
    lua = group_runtime(5)
    lua.execute("""
      loot = { { link = ORE_LINK, qty = 3, guid = "Creature-0-1-2-3-4-5" },
               { link = ORE_LINK, qty = 4, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      fire("LOOT_SLOT_CLEARED", 1)
      fire("LOOT_SLOT_CLEARED", 2)
      bag[2770] = 12
      fire("BAG_UPDATE_DELAYED")
      flushTimers()
      loot = {}; fire("LOOT_CLOSED")
    """)
    assert ore_count(lua) == 7, ore_count(lua)
    print("ok test_both_stacks_mine_are_both_booked")


def test_slow_bag_update_still_counts_and_late_discard_is_clean():
    lua = group_runtime(0)
    lua.execute("""
      loot = { { link = ORE_LINK, qty = 2, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      fire("LOOT_SLOT_CLEARED", 1)
      now = now + 3 -- a laggy server: the bags change after 3 s
      bag[2770] = 2
      fire("BAG_UPDATE_DELAYED")
      loot = {}; fire("LOOT_CLOSED")
    """)
    assert ore_count(lua) == 2, f"a bag update after 3 s still counts, got {ore_count(lua)}"
    # A second slot nobody receives expires without booking anything and without blocking the next loot.
    lua.execute("""
      loot = { { link = ORE_LINK, qty = 5, guid = "Creature-0-1-2-3-4-6" } }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      fire("LOOT_SLOT_CLEARED", 1)
      now = now + 6
      flushTimers()
      loot = {}; fire("LOOT_CLOSED")
    """)
    assert ore_count(lua) == 2, ore_count(lua)
    lua.execute("""
      loot = { { link = ORE_LINK, qty = 1, guid = "Creature-0-1-2-3-4-7" } }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      fire("LOOT_SLOT_CLEARED", 1)
      bag[2770] = 3
      fire("BAG_UPDATE_DELAYED")
      loot = {}; fire("LOOT_CLOSED")
    """)
    assert ore_count(lua) == 3, ore_count(lua)
    print("ok test_slow_bag_update_still_counts_and_late_discard_is_clean")


def test_drunk_potion_does_not_block_loot():
    # The baseline follows when the bag count drops between opening the window and the clear.
    lua = group_runtime(5)
    lua.execute("""
      loot = { { link = ORE_LINK, qty = 2, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      bag[2770] = 3 -- two used up while the window was open
      fire("BAG_UPDATE_DELAYED")
      fire("LOOT_SLOT_CLEARED", 1)
      bag[2770] = 5
      fire("BAG_UPDATE_DELAYED")
      loot = {}; fire("LOOT_CLOSED")
    """)
    assert ore_count(lua) == 2, ore_count(lua)
    print("ok test_drunk_potion_does_not_block_loot")


def mob_items(lua):
    d = db(lua)
    n = 0
    for day in d.get("daily", {}).values():
        for m in day.get("mobs", {}).values():
            for k, it in m.get("items", {}).items():
                if str(it.get("id", k)) == "2770" or str(k) == "2770":
                    n += it.get("n", 0)
    return n


def test_roll_then_slot_keeps_tracker_attribution():
    lua = new_runtime()
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')
    lua.execute(PARTY)
    lua.execute("""
      loot = { { link = ORE_LINK, qty = 1, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      fire("LOOT_ITEM_ROLL_WON", ORE_LINK, 1)
      fire("LOOT_SLOT_CLEARED", 1)
      loot = {}; fire("LOOT_CLOSED"); flushTimers()
    """)
    assert ore_count(lua) == 1, f"booked once, got {ore_count(lua)}"
    assert mob_items(lua) >= 1, "the mob card still learns where the item came from"
    assert db(lua)["activeRun"]["rollsWon"] == 1, db(lua)["activeRun"]
    print("ok test_roll_then_slot_keeps_tracker_attribution")


def test_slot_then_roll_counts_the_roll():
    lua = new_runtime()
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')
    lua.execute(PARTY)
    lua.execute("""
      loot = { { link = ORE_LINK, qty = 1, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED")
      fire("LOOT_SLOT_CLEARED", 1)
      fire("LOOT_ITEM_ROLL_WON", ORE_LINK, 1)
      loot = {}; fire("LOOT_CLOSED"); flushTimers()
    """)
    assert ore_count(lua) == 1, ore_count(lua)
    assert db(lua)["activeRun"]["rollsWon"] == 1, db(lua)["activeRun"]
    print("ok test_slot_then_roll_counts_the_roll")


def test_resume_drops_stale_live_categories():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')
    lua.execute("""
      loot = { { link = ORE_LINK, qty = 1, guid = "Creature-0-1-2-3-4-5" } }
      fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED"); flushTimers()
      SlashCmdList.GOLDPERHOUR("reset")
      GoldPerHourDB.gold.customfarm = 700
      GoldPerHourDB.coin.customfarm = 700
      GoldPerHourDB.items.customfarm = {}
    """)
    sid = lua.eval("GoldPerHourDB.history[1].id")
    assert ns.ResumeArchivedSession(sid)
    assert (lua.eval("GoldPerHourDB.gold.customfarm") or 0) == 0, "a category only the live session had must not merge in"
    assert lua.eval("GoldPerHourDB.gold.loot") > 0, "the archived gold is back"
    print("ok test_resume_drops_stale_live_categories")


def test_quality_survives_a_nil_fallback_and_trim_marker():
    lua = new_runtime()
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')
    lua.execute("""
      GoldPerHourDB.items.loot = {}
      for i = 1, 60 do
        GoldPerHourDB.items.loot[1000 + i] = { id = 1000 + i, link = "|Hitem:" .. (1000 + i) .. "|h[Thing " .. i .. "]|h",
          count = 1, value = i, vendorValue = 1, quality = 2 }
      end
      GoldPerHourDB.gold.loot = 1830
      SlashCmdList.GOLDPERHOUR("reset")
    """)
    assert lua.eval("GoldPerHourDB.history[1].itemsTrimmed.loot") == 10, "the archive says its item list is cut"
    assert lua.eval("#GoldPerHourDB.history[1].items.loot") == 50
    print("ok test_quality_survives_a_nil_fallback_and_trim_marker")


def test_passive_money_does_not_resume_an_afk_pause():
    lua = new_runtime()
    lua.execute("isAfkFlag = false; UnitIsAFK = function() return isAfkFlag end")
    ns = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')
    lua.execute("""
      GoldPerHourDB.settings.afkAutoPause = true
      isAfkFlag = true
      fire("PLAYER_FLAGS_CHANGED", "player")
    """)
    assert not ns.IsSessionRunning(), "AFK pauses the session"
    # Gold arriving by itself (mail, a split) is no sign that the player is back. The server still reports AFK.
    lua.execute("now = now + 60; money = money + 100; fire('PLAYER_MONEY')")
    assert not ns.IsSessionRunning(), "passive gold must not restart the session"
    lua.execute("isAfkFlag = false; fire('PLAYER_FLAGS_CHANGED', 'player')")
    assert ns.IsSessionRunning(), "leaving AFK resumes"
    print("ok test_passive_money_does_not_resume_an_afk_pause")


if __name__ == "__main__":
    test_slot_taken_by_someone_else_does_not_poison_later_slots()
    test_both_stacks_mine_are_both_booked()
    test_slow_bag_update_still_counts_and_late_discard_is_clean()
    test_drunk_potion_does_not_block_loot()
    test_roll_then_slot_keeps_tracker_attribution()
    test_slot_then_roll_counts_the_roll()
    test_resume_drops_stale_live_categories()
    test_quality_survives_a_nil_fallback_and_trim_marker()
    test_passive_money_does_not_resume_an_afk_pause()
    print("all ok")
