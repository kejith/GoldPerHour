# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Scenario tests for loot attribution through the three doors: the loot window (LOOT_SLOT_CLEARED), a won roll
(LOOT_ITEM_ROLL_WON) and the player's own CHAT_MSG_LOOT line. Each test plays a realistic event sequence and counts
how often the item reached the books.

    uv run tests/test_group_loot_scenarios.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import ORE_LINK, EPIC_LINK, load_addon, new_runtime, db, lua_to_py  # noqa: E402

GLOBAL_STRINGS = """
  LOOT_ITEM_SELF = "You receive loot: %s."
  LOOT_ITEM_SELF_MULTIPLE = "You receive loot: %sx%d."
  LOOT_ITEM_BONUS_ROLL_SELF = "You receive bonus loot: %s."
  LOOT_ITEM_BONUS_ROLL_SELF_MULTIPLE = "You receive bonus loot: %sx%d."
  LOOT_ITEM_PUSHED_SELF = "You receive item: %s."
  LOOT_ITEM_PUSHED_SELF_MULTIPLE = "You receive item: %sx%d."
  LOOT_ITEM_CREATED_SELF = "You create: %s."
  LOOT_ITEM_CREATED_SELF_MULTIPLE = "You create: %sx%d."
  LOOT_ITEM = "%s receives loot: %s."
  LOOT_ROLL_YOU_WON = "You won: %s"
  function mine(link, n)
    if n and n > 1 then return "You receive loot: " .. link .. "x" .. n .. "." end
    return "You receive loot: " .. link .. "."
  end
  function theirs(who, link) return who .. " receives loot: " .. link .. "." end
  function ledgerCount(id)
    local n = 0
    for _, d in pairs(GoldPerHourDB.daily or {}) do
      local it = d.items and (d.items[id] or d.items[tostring(id)])
      if it then n = n + (it.n or 0) end
    end
    return n
  end
  function sessionCount(id)
    local n = 0
    for _, cat in pairs(GoldPerHourDB.items or {}) do
      local it = cat[id]
      if it then n = n + (it.count or 0) end
    end
    return n
  end
  function closeLoot() loot = {}; fire("LOOT_CLOSED") end
"""

PARTY = """
  inGroup = true
  zone = "Deadmines"
  instanceInfo = { "The Deadmines", "party", 1, "Normal", 5, 0, false, 36 }
  fire("ZONE_CHANGED_NEW_AREA")
  now = now + 30
"""


def runtime(group=False, bag=None):
    lua = new_runtime()
    lua.execute(GLOBAL_STRINGS)
    lua.execute(
        f"""
      bag = {{ [2770] = {bag if bag is not None else 0}, [9906] = 0 }}
      C_Item = C_Item or {{}}
      C_Item.GetItemCount = function(id) return bag[id] or 0 end
    """
    )
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')
    if group:
        lua.execute(PARTY)
    return lua


def settle(lua, seconds=7):
    """Advances the clock second by second, running the timers due each second (like the client would)."""
    lua.execute(f"for _ = 1, {seconds} do now = now + 1; flushTimers() end; flushTimers()")


def counts(lua, id=2770):
    return int(lua.eval(f"ledgerCount({id})")), int(lua.eval(f"sessionCount({id})"))


def open_loot(lua, slots):
    """slots: list of (link_var, qty, guid)."""
    parts = ", ".join(f'{{ link = {l}, qty = {q}, guid = "{g}" }}' for l, q, g in slots)
    lua.execute(f"loot = {{ {parts} }}; fire('LOOT_READY'); fire('LOOT_OPENED')")


MOB = "Creature-0-1-2-3-4-5"


def test_solo_slot_then_chat_line_books_once():
    lua = runtime()
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); fire('CHAT_MSG_LOOT', mine(ORE_LINK)); closeLoot()")
    settle(lua)
    assert counts(lua) == (1, 1), counts(lua)
    print("ok test_solo_slot_then_chat_line_books_once")


def test_solo_chat_line_before_slot_clear_books_once_with_slot_category():
    lua = runtime()
    open_loot(lua, [("ORE_LINK", 2, MOB)])
    # The chat line arrives first; the loot window books it a moment later through the slot door.
    lua.execute("fire('CHAT_MSG_LOOT', mine(ORE_LINK, 2)); fire('LOOT_SLOT_CLEARED', 1); closeLoot()")
    settle(lua)
    assert counts(lua) == (2, 2), counts(lua)
    print("ok test_solo_chat_line_before_slot_clear_books_once_with_slot_category")


def test_chat_line_waits_for_a_slow_slot_clear():
    lua = runtime()
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute("fire('CHAT_MSG_LOOT', mine(ORE_LINK)); now = now + 1.2; flushTimers()")
    assert counts(lua) == (0, 0), "the open slot books it; the chat line must not jump ahead"
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); closeLoot()")
    settle(lua)
    assert counts(lua) == (1, 1), counts(lua)
    print("ok test_chat_line_waits_for_a_slow_slot_clear")


def test_party_roll_won_by_me_books_once_and_counts_the_roll():
    lua = runtime(group=True, bag=0)
    open_loot(lua, [("EPIC_LINK", 1, MOB)])
    lua.execute(
        """
      fire('LOOT_ITEM_ROLL_WON', EPIC_LINK, 1)
      fire('LOOT_SLOT_CLEARED', 1)
      bag[9906] = 1
      fire('CHAT_MSG_LOOT', mine(EPIC_LINK))
      fire('BAG_UPDATE_DELAYED')
      closeLoot()
    """
    )
    settle(lua)
    assert counts(lua, 9906) == (1, 1), counts(lua, 9906)
    assert db(lua)["activeRun"]["rollsWon"] == 1
    print("ok test_party_roll_won_by_me_books_once_and_counts_the_roll")


def test_roll_won_event_arrives_after_chat_line():
    lua = runtime(group=True)
    open_loot(lua, [("EPIC_LINK", 1, MOB)])
    lua.execute(
        """
      bag[9906] = 1
      fire('LOOT_SLOT_CLEARED', 1)
      fire('CHAT_MSG_LOOT', mine(EPIC_LINK))
      fire('LOOT_ITEM_ROLL_WON', EPIC_LINK, 1)
      fire('BAG_UPDATE_DELAYED')
      closeLoot()
    """
    )
    settle(lua)
    assert counts(lua, 9906) == (1, 1), counts(lua, 9906)
    assert db(lua)["activeRun"]["rollsWon"] == 1
    print("ok test_roll_won_event_arrives_after_chat_line")


def test_roll_won_by_someone_else_books_nothing():
    lua = runtime(group=True)
    open_loot(lua, [("EPIC_LINK", 1, MOB)])
    lua.execute(
        """
      fire('LOOT_SLOT_CLEARED', 1)
      fire('CHAT_MSG_LOOT', theirs("Thrall", EPIC_LINK))
      fire('CHAT_MSG_LOOT', "Thrall won: " .. EPIC_LINK)
      fire('BAG_UPDATE_DELAYED')
      closeLoot()
    """
    )
    settle(lua)
    assert counts(lua, 9906) == (0, 0), counts(lua, 9906)
    print("ok test_roll_won_by_someone_else_books_nothing")


def test_master_loot_to_other_player_books_nothing():
    lua = runtime(group=True)
    open_loot(lua, [("EPIC_LINK", 1, MOB)])
    lua.execute(
        """
      -- I am the master looter: the slot clears when I hand the item to another player.
      fire('LOOT_SLOT_CLEARED', 1)
      fire('CHAT_MSG_LOOT', theirs("Jaina", EPIC_LINK))
      fire('BAG_UPDATE_DELAYED')
      closeLoot()
    """
    )
    settle(lua)
    assert counts(lua, 9906) == (0, 0), counts(lua, 9906)
    print("ok test_master_loot_to_other_player_books_nothing")


def test_master_loot_awarded_to_me_without_a_slot_is_booked_from_the_chat_line():
    lua = runtime(group=True)
    lua.execute("fire('CHAT_MSG_LOOT', mine(EPIC_LINK)); bag[9906] = 1; fire('BAG_UPDATE_DELAYED')")
    assert counts(lua, 9906) == (0, 0), "waits one settle period for the loot window first"
    settle(lua, 2)
    assert counts(lua, 9906) == (1, 1), counts(lua, 9906)
    # The same line again later is a second item.
    lua.execute("now = now + 30; fire('CHAT_MSG_LOOT', mine(EPIC_LINK))")
    settle(lua, 2)
    assert counts(lua, 9906) == (2, 2), counts(lua, 9906)
    print("ok test_master_loot_awarded_to_me_without_a_slot_is_booked_from_the_chat_line")


def test_personal_loot_stack_without_loot_window():
    lua = runtime(group=True)
    lua.execute("fire('CHAT_MSG_LOOT', mine(ORE_LINK, 3))")
    settle(lua, 2)
    assert counts(lua) == (3, 3), counts(lua)
    print("ok test_personal_loot_stack_without_loot_window")


def test_bonus_roll_line_is_loot():
    lua = runtime(group=True)
    lua.execute('fire("CHAT_MSG_LOOT", "You receive bonus loot: " .. EPIC_LINK .. ".")')
    settle(lua, 2)
    assert counts(lua, 9906) == (1, 1), counts(lua, 9906)
    print("ok test_bonus_roll_line_is_loot")


def test_aoe_pull_three_corpses_three_lines():
    lua = runtime(group=True, bag=10)
    open_loot(
        lua,
        [("ORE_LINK", 1, "Creature-0-1-2-3-4-1"), ("ORE_LINK", 1, "Creature-0-1-2-3-4-2"), ("ORE_LINK", 1, "Creature-0-1-2-3-4-3")],
    )
    lua.execute(
        """
      for slot = 1, 3 do
        fire('LOOT_SLOT_CLEARED', slot)
        bag[2770] = bag[2770] + 1
        fire('CHAT_MSG_LOOT', mine(ORE_LINK))
        fire('BAG_UPDATE_DELAYED')
      end
      closeLoot()
    """
    )
    settle(lua)
    assert counts(lua) == (3, 3), counts(lua)
    print("ok test_aoe_pull_three_corpses_three_lines")


def test_two_slots_same_item_one_taken_by_other():
    lua = runtime(group=True, bag=5)
    open_loot(lua, [("ORE_LINK", 1, MOB), ("ORE_LINK", 1, MOB)])
    lua.execute(
        """
      fire('LOOT_SLOT_CLEARED', 1)
      fire('LOOT_SLOT_CLEARED', 2)
      bag[2770] = 6
      fire('CHAT_MSG_LOOT', mine(ORE_LINK))
      fire('CHAT_MSG_LOOT', theirs("Thrall", ORE_LINK))
      fire('BAG_UPDATE_DELAYED')
      closeLoot()
    """
    )
    settle(lua)
    assert counts(lua) == (1, 1), counts(lua)
    print("ok test_two_slots_same_item_one_taken_by_other")


def test_chat_line_confirms_before_bags_and_does_not_confirm_the_other_slot():
    # Two stacks of 2; one is mine (the chat line comes before the bag count moves), one went to someone else.
    lua = runtime(group=True, bag=5)
    open_loot(lua, [("ORE_LINK", 2, MOB), ("ORE_LINK", 2, MOB)])
    lua.execute(
        """
      fire('LOOT_SLOT_CLEARED', 1)
      fire('LOOT_SLOT_CLEARED', 2)
      fire('CHAT_MSG_LOOT', mine(ORE_LINK, 2))
      bag[2770] = 7
      fire('BAG_UPDATE_DELAYED')
      closeLoot()
    """
    )
    settle(lua)
    assert counts(lua) == (2, 2), "the second stack must not be confirmed by the growth the chat line already explained: " + str(counts(lua))
    print("ok test_chat_line_confirms_before_bags_and_does_not_confirm_the_other_slot")


def test_slot_confirmed_by_chat_even_when_bag_count_never_changes():
    # An item class the bag count does not report: the own line is the proof.
    lua = runtime(group=True, bag=5)
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); fire('CHAT_MSG_LOOT', mine(ORE_LINK)); closeLoot()")
    assert counts(lua) == (1, 1), "confirmed at once by the line, no timer needed"
    settle(lua)
    assert counts(lua) == (1, 1), counts(lua)
    print("ok test_slot_confirmed_by_chat_even_when_bag_count_never_changes")


def test_slot_cleared_taken_by_other_expires_without_chat_line():
    lua = runtime(group=True, bag=5)
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); fire('BAG_UPDATE_DELAYED'); closeLoot()")
    settle(lua)
    assert counts(lua) == (0, 0), counts(lua)
    print("ok test_slot_cleared_taken_by_other_expires_without_chat_line")


def test_own_line_books_when_slot_was_rejected_by_bag_check():
    # The bag count is misleading (item stacked into a reserved bag the API ignores): the slot expires, the own line
    # still arrives after the window timed out and books the item.
    lua = runtime(group=True, bag=5)
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); closeLoot()")
    settle(lua, 7)
    assert counts(lua) == (0, 0)
    lua.execute("fire('CHAT_MSG_LOOT', mine(ORE_LINK))")
    settle(lua, 2)
    assert counts(lua) == (1, 1), counts(lua)
    print("ok test_own_line_books_when_slot_was_rejected_by_bag_check")


def test_delayed_item_info_books_once():
    lua = runtime(group=True)
    lua.execute(
        """
      pendingLoads = {}
      Item = { CreateFromItemLink = function(_, link)
        return { IsItemEmpty = function() return false end,
                 ContinueOnItemLoad = function(_, fn) pendingLoads[#pendingLoads + 1] = fn end,
                 GetItemID = function() return tonumber(link:match("item:(%d+)")) end }
      end }
      fire('CHAT_MSG_LOOT', mine(EPIC_LINK))
      now = now + 1.5; flushTimers()
    """
    )
    assert counts(lua, 9906) == (0, 0), "nothing is booked before the item data is there"
    lua.execute("for _, fn in ipairs(pendingLoads) do fn() end; now = now + 6; flushTimers()")
    assert counts(lua, 9906) == (1, 1), counts(lua, 9906)
    print("ok test_delayed_item_info_books_once")


def test_item_that_never_loads_is_booked_after_five_seconds():
    lua = runtime(group=True)
    lua.execute(
        """
      Item = { CreateFromItemLink = function(_, link)
        return { IsItemEmpty = function() return false end,
                 ContinueOnItemLoad = function() end,
                 GetItemID = function() return tonumber(link:match("item:(%d+)")) end }
      end }
      fire('LOOT_ITEM_ROLL_WON', EPIC_LINK, 1)
    """
    )
    assert counts(lua, 9906) == (0, 0)
    settle(lua, 6)
    assert counts(lua, 9906) == (1, 1), counts(lua, 9906)
    assert db(lua)["activeRun"]["rollsWon"] == 1
    print("ok test_item_that_never_loads_is_booked_after_five_seconds")


def test_group_forms_between_open_and_clear():
    # Loot opened solo (no bag watch), the group forms before the slot clears: booked immediately, the chat line
    # joins instead of booking a second time.
    lua = runtime(bag=0)
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute(PARTY)
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); bag[2770] = 1; fire('CHAT_MSG_LOOT', mine(ORE_LINK)); closeLoot()")
    settle(lua)
    assert counts(lua) == (1, 1), counts(lua)
    print("ok test_group_forms_between_open_and_clear")


def test_lines_that_are_not_loot_are_ignored():
    lua = runtime(group=True)
    lua.execute(
        """
      fire('CHAT_MSG_LOOT', "You won: " .. EPIC_LINK)
      fire('CHAT_MSG_LOOT', "You create: " .. EPIC_LINK .. ".")
      fire('CHAT_MSG_LOOT', "You receive item: " .. EPIC_LINK .. ".")
      fire('CHAT_MSG_LOOT', "You receive item: " .. ORE_LINK .. "x5.")
      fire('CHAT_MSG_LOOT', "You receive currency: |cffffffff|Hcurrency:1792:0|h[Honor Points]|h|r x20.")
      fire('CHAT_MSG_LOOT', "You receive loot: Nothing at all.")
      fire('CHAT_MSG_LOOT', "Thrall receives loot: " .. ORE_LINK .. "x2.")
      fire('CHAT_MSG_LOOT', nil)
    """
    )
    settle(lua)
    assert counts(lua) == (0, 0) and counts(lua, 9906) == (0, 0)
    print("ok test_lines_that_are_not_loot_are_ignored")


def test_money_lines_untouched():
    lua = runtime(group=True)
    lua.execute(
        """
      fire('CHAT_MSG_MONEY', "Your share of the loot is 2 Gold.")
      money = money + 20000
      fire('PLAYER_MONEY')
      fire('CHAT_MSG_LOOT', "Your share of the loot is 2 Gold.")
    """
    )
    settle(lua)
    assert counts(lua) == (0, 0)
    d = db(lua)
    total = sum(v for k, v in d["coin"].items()) if "coin" in d else 0
    assert total == 20000, total
    print("ok test_money_lines_untouched")


def test_secret_text_is_ignored():
    lua = runtime(group=True)
    lua.execute(
        """
      local text = mine(ORE_LINK)
      secretValues[text] = true
      fire('CHAT_MSG_LOOT', text)
    """
    )
    settle(lua)
    assert counts(lua) == (0, 0), counts(lua)
    print("ok test_secret_text_is_ignored")


def test_german_formats_with_positional_arguments():
    lua = new_runtime()
    lua.execute(GLOBAL_STRINGS)
    lua.execute(
        """
      LOOT_ITEM_SELF = "Ihr erhaltet Beute: %s."
      LOOT_ITEM_SELF_MULTIPLE = "Ihr erhaltet Beute: %2$dx %1$s."
      LOOT_ITEM_BONUS_ROLL_SELF = "Ihr erhaltet Bonusbeute: %s."
      LOOT_ITEM_BONUS_ROLL_SELF_MULTIPLE = "Ihr erhaltet Bonusbeute: %2$dx %1$s."
    """
    )
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')
    lua.execute(
        """
      fire('CHAT_MSG_LOOT', "Ihr erhaltet Beute: " .. ORE_LINK .. ".")
      now = now + 20
      fire('CHAT_MSG_LOOT', "Ihr erhaltet Beute: 4x " .. ORE_LINK .. ".")
    """
    )
    settle(lua, 2)
    assert counts(lua) == (5, 5), counts(lua)
    print("ok test_german_formats_with_positional_arguments")


def test_chat_line_does_not_confirm_a_second_slot_after_the_bags_confirmed_the_first():
    # Two identical slots; mine reaches the bags, the other player's slot clears afterwards; then my line arrives.
    lua = runtime(group=True, bag=5)
    open_loot(lua, [("ORE_LINK", 1, MOB), ("ORE_LINK", 1, MOB)])
    lua.execute(
        """
      fire('LOOT_SLOT_CLEARED', 1)
      bag[2770] = 6
      fire('BAG_UPDATE_DELAYED')
      fire('LOOT_SLOT_CLEARED', 2)
      fire('CHAT_MSG_LOOT', mine(ORE_LINK))
      closeLoot()
    """
    )
    settle(lua)
    assert counts(lua) == (1, 1), counts(lua)
    print("ok test_chat_line_does_not_confirm_a_second_slot_after_the_bags_confirmed_the_first")


def test_chat_line_after_both_slots_cleared_and_bag_update_books_once():
    lua = runtime(group=True, bag=5)
    open_loot(lua, [("ORE_LINK", 1, MOB), ("ORE_LINK", 1, MOB)])
    lua.execute(
        """
      fire('LOOT_SLOT_CLEARED', 1)
      fire('LOOT_SLOT_CLEARED', 2)
      bag[2770] = 6
      fire('BAG_UPDATE_DELAYED')
      fire('CHAT_MSG_LOOT', mine(ORE_LINK))
      closeLoot()
    """
    )
    settle(lua)
    assert counts(lua) == (1, 1), counts(lua)
    print("ok test_chat_line_after_both_slots_cleared_and_bag_update_books_once")


def test_chat_confirmed_slot_consumes_its_bag_growth_so_a_late_pickup_by_others_is_not_mine():
    lua = runtime(group=True, bag=5)
    open_loot(lua, [("ORE_LINK", 1, MOB), ("ORE_LINK", 1, MOB)])
    lua.execute(
        """
      fire('LOOT_SLOT_CLEARED', 1)
      fire('CHAT_MSG_LOOT', mine(ORE_LINK))
      bag[2770] = 6
      fire('BAG_UPDATE_DELAYED')
    """
    )
    settle(lua, 10)
    # Ten seconds later another player takes the second stack: the bag count has not moved since.
    lua.execute("fire('LOOT_SLOT_CLEARED', 2); fire('BAG_UPDATE_DELAYED'); closeLoot()")
    settle(lua)
    assert counts(lua) == (1, 1), counts(lua)
    print("ok test_chat_confirmed_slot_consumes_its_bag_growth_so_a_late_pickup_by_others_is_not_mine")


def category_of(lua, id=2770):
    return sorted(
        cat for cat, items in lua_to_py(lua.globals().GoldPerHourDB)["items"].items() if any(str(k) == str(id) for k in items)
    )


def test_late_chat_line_keeps_the_category_of_the_loot_window():
    # Slot door: category the window classified.
    slot = runtime(group=True, bag=0)
    open_loot(slot, [("ORE_LINK", 1, MOB)])
    slot.execute("bag[2770] = 1; fire('LOOT_SLOT_CLEARED', 1); fire('BAG_UPDATE_DELAYED'); closeLoot()")
    settle(slot)
    expected = category_of(slot)
    assert expected, "slot door booked into a category"
    # Chat door after the slot waited longer than the settle time: same category, not the world category.
    chat = runtime(group=True, bag=0)
    open_loot(chat, [("ORE_LINK", 1, MOB)])
    chat.execute("closeLoot(); now = now + 3; flushTimers(); fire('CHAT_MSG_LOOT', mine(ORE_LINK))")
    settle(chat, 3)
    assert counts(chat) == (1, 1), counts(chat)
    assert category_of(chat) == expected, (category_of(chat), expected)
    print("ok test_late_chat_line_keeps_the_category_of_the_loot_window")


def test_unrelated_open_window_with_same_item_does_not_swallow_the_line():
    # Another corpse's window holds one slot of the same item and size that never clears (not mine): the line of a
    # master-loot award must still be booked after the extra settle period.
    lua = runtime(group=True, bag=0)
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute("fire('CHAT_MSG_LOOT', mine(ORE_LINK))")
    settle(lua, 4)
    assert counts(lua) == (1, 1), counts(lua)
    # A slot clearing later joins the entry instead of booking twice.
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); closeLoot()")
    settle(lua)
    assert counts(lua) == (1, 1), counts(lua)
    print("ok test_unrelated_open_window_with_same_item_does_not_swallow_the_line")


def test_fallback_booking_resolves_quality_from_the_item_id():
    lua = runtime(group=True, bag=0)
    lua.execute("C_Item = C_Item or {}; C_Item.GetItemQualityByID = function(id) return 4 end")
    lua.execute("fire('CHAT_MSG_LOOT', mine(ORE_LINK))")
    settle(lua, 7)
    assert counts(lua) == (1, 1), counts(lua)
    print("ok test_fallback_booking_resolves_quality_from_the_item_id")


def test_slot_item_after_a_chat_booked_item_of_the_same_kind_is_not_lost():
    # Item A is booked by its chat line alone (master loot, no window); within 6 s item B (same id and size) clears a
    # slot and is confirmed by its own line: both count.
    for group in (False, True):
        lua = runtime(group=group, bag=0)
        lua.execute("bag[2770]=1; fire('CHAT_MSG_LOOT', mine(ORE_LINK))")
        settle(lua, 3)
        open_loot(lua, [("ORE_LINK", 1, MOB)])
        lua.execute(
            "fire('LOOT_SLOT_CLEARED', 1); bag[2770]=2; fire('CHAT_MSG_LOOT', mine(ORE_LINK)); "
            "fire('BAG_UPDATE_DELAYED'); closeLoot()"
        )
        settle(lua, 8)
        assert counts(lua) == (2, 2), (group, counts(lua))
    print("ok test_slot_item_after_a_chat_booked_item_of_the_same_kind_is_not_lost")


def _money_scenario(lag, grace_over):
    """A 4s 99c coin: money change, then its chat line `lag` seconds later. Returns the session cash that came in as
    other income and the session's looted coin."""
    lua = runtime()
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); closeLoot()")
    if grace_over:
        lua.execute("now = now + 3")  # past MONEY_GRACE: the money change is no loot coin by itself
    lua.execute(
        f"""
      now = now + 0.2; money = money + 499; fire('PLAYER_MONEY')
      now = now + {lag}; fire('CHAT_MSG_MONEY', 'You loot 4 Silver, 99 Copper.')
      flushTimers()
    """
    )
    other = lua.eval("(GoldPerHourDB.session.incomeByKind or {}).other or 0")
    coin = lua.eval("(function() local t = 0; for _, v in pairs(GoldPerHourDB.coin or {}) do t = t + v end return t end)()")
    return int(other), int(coin)


def test_chat_money_line_up_to_one_second_late_books_once():
    # The client delivers a coin's chat line up to ~1.0 s after its money change (measured in the debug log).
    for lag in (0.3, 0.9, 1.01):
        other, coin = _money_scenario(lag, grace_over=False)
        assert (other, coin) == (0, 499), (lag, other, coin)
    print("ok test_chat_money_line_up_to_one_second_late_books_once")


def test_late_chat_line_takes_back_the_other_income_booking():
    for lag in (0.9, 1.01):
        other, coin = _money_scenario(lag, grace_over=True)
        assert (other, coin) == (0, 499), (lag, other, coin)
    print("ok test_late_chat_line_takes_back_the_other_income_booking")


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
