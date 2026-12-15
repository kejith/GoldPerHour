# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Regression tests for the 0.18.1 patch release: group coin attribution in the mob tracker, batched money events,
the live tracker cap, bag watches that still hold chat lines, lone chat-booked items, the level-up XP clamp, the idle
auto-pause during flights and fights, other players' money lines, and a SavedVariables size budget.

    uv run tests/test_release1801.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import db, load_addon, lua_to_py, new_runtime  # noqa: E402
from test_group_loot_scenarios import counts, open_loot, runtime, settle, MOB  # noqa: E402

MONEY_STRINGS = """
  YOU_LOOT_MONEY = "You loot %s"
  YOU_LOOT_MONEY_GUILD = "You loot %s (%s deposited to guild bank)"
  LOOT_MONEY = "%s loots %s."
"""


def coin_slot(lua, copper, guid=MOB):
    lua.execute(
        f"""
      loot = {{ {{ slotType = 2, text = "{copper} Copper", sources = {{ "{guid}", {copper} }}, guid = "{guid}" }} }}
      fire('LOOT_READY'); fire('LOOT_OPENED')
    """
    )


def tracker_coin(lua):
    mobs = lua_to_py(lua.globals().GoldPerHourDB)["lootTracker"]["live"]["mobs"]
    return sum(m.get("coin", 0) for m in mobs.values())


def ledger_coin(lua):
    return sum(db(lua)["coin"].values())


# --- 1. group coin slot: full corpse coin vs the player's share ------------------------------------------------------


def run_share(order, group=True, slot=50, share=10):
    lua = runtime(group=group)
    coin_slot(lua, slot)
    events = {
        "clear_chat_pm": f"""fire('LOOT_SLOT_CLEARED', 1)
            fire('CHAT_MSG_MONEY', "Your share of the loot is {share} Copper."); money = money + {share}; fire('PLAYER_MONEY')""",
        "clear_pm_chat": f"""fire('LOOT_SLOT_CLEARED', 1)
            money = money + {share}; fire('PLAYER_MONEY'); fire('CHAT_MSG_MONEY', "Your share of the loot is {share} Copper.")""",
        "chat_pm_clear": f"""fire('CHAT_MSG_MONEY', "Your share of the loot is {share} Copper."); money = money + {share}
            fire('PLAYER_MONEY'); fire('LOOT_SLOT_CLEARED', 1)""",
        "pm_clear_chat": f"""money = money + {share}; fire('PLAYER_MONEY'); fire('LOOT_SLOT_CLEARED', 1)
            fire('CHAT_MSG_MONEY', "Your share of the loot is {share} Copper.")""",
    }[order]
    lua.execute(events)
    lua.execute("closeLoot()")
    settle(lua)
    return lua


def test_group_share_is_not_booked_on_top_of_the_slot_coin():
    for order in ("clear_chat_pm", "clear_pm_chat", "chat_pm_clear", "pm_clear_chat"):
        lua = run_share(order)
        # The card shows the corpse coin once (never slot + share); the ledger holds what the player received.
        assert tracker_coin(lua) == 50, (order, tracker_coin(lua))
        assert ledger_coin(lua) == 10, (order, ledger_coin(lua))
    print("ok test_group_share_is_not_booked_on_top_of_the_slot_coin")


def test_solo_coin_is_unchanged():
    for order in ("clear_chat_pm", "chat_pm_clear"):
        lua = run_share(order, group=False, slot=50, share=50)
        assert tracker_coin(lua) == 50, (order, tracker_coin(lua))
        assert ledger_coin(lua) == 50, (order, ledger_coin(lua))
    print("ok test_solo_coin_is_unchanged")


def test_group_share_of_a_second_corpse_is_still_credited_when_no_slot_stands_behind_it():
    # A later money event nobody claimed (no coin slot left) is still attributed to the window sources.
    lua = run_share("clear_chat_pm")
    coin_slot(lua, 40, "Creature-0-1-2-3-4-6")
    lua.execute(
        """now = now + 10; flushTimers()
        fire('CHAT_MSG_MONEY', "Your share of the loot is 8 Copper."); money = money + 8; fire('PLAYER_MONEY')"""
    )
    lua.execute("closeLoot()")
    settle(lua)
    assert tracker_coin(lua) == 50 + 8, tracker_coin(lua)
    print("ok test_group_share_of_a_second_corpse_is_still_credited_when_no_slot_stands_behind_it")


def aoe_coin(amounts, events, group=False):
    """Several coin slots (one corpse each); `events` is Lua run while the window is open."""
    lua = runtime(group=group)
    slots = ", ".join(
        f'{{ slotType = 2, text = "{a} Copper", guid = "Creature-0-1-2-3-4-{10 + i}" }}' for i, a in enumerate(amounts)
    )
    lua.execute(f"loot = {{ {slots} }}; fire('LOOT_READY'); fire('LOOT_OPENED')")
    lua.execute(events)
    lua.execute("closeLoot()")
    settle(lua)
    return lua


def money_pair(copper):
    return (
        f"fire('CHAT_MSG_MONEY', 'You loot {copper} Copper'); money = money + {copper}; fire('PLAYER_MONEY'); "
    )


def test_solo_aoe_coin_slots_are_not_double_booked_whatever_the_clear_order():
    cases = [
        ([3, 5], money_pair(3) + money_pair(5) + "fire('LOOT_SLOT_CLEARED', 2); fire('LOOT_SLOT_CLEARED', 1)"),
        ([3, 5], money_pair(3) + money_pair(5) + "fire('LOOT_SLOT_CLEARED', 1); fire('LOOT_SLOT_CLEARED', 2)"),
        (
            [3, 5, 3, 5],
            money_pair(3) + money_pair(5) + money_pair(3) + money_pair(5)
            + "for s = 4, 1, -1 do fire('LOOT_SLOT_CLEARED', s) end",
        ),
        (
            [3, 5, 3, 5],
            money_pair(3) + money_pair(5) + money_pair(3) + money_pair(5)
            + "for s = 1, 4 do fire('LOOT_SLOT_CLEARED', s) end",
        ),
        ([4, 4], money_pair(4) + money_pair(4) + "fire('LOOT_SLOT_CLEARED', 2); fire('LOOT_SLOT_CLEARED', 1)"),
    ]
    for amounts, events in cases:
        lua = aoe_coin(amounts, events)
        assert tracker_coin(lua) == sum(amounts), (amounts, events[-40:], tracker_coin(lua))
        assert ledger_coin(lua) == sum(amounts), (amounts, ledger_coin(lua))
    print("ok test_solo_aoe_coin_slots_are_not_double_booked_whatever_the_clear_order")


def test_group_share_before_its_slot_prefers_the_exact_then_the_largest_smaller_entry():
    # Shares 2 and 1 of slots 5 and 3 arrive first; the slots clear afterwards (descending).
    events = (
        "fire('CHAT_MSG_MONEY', 'Your share of the loot is 2 Copper.'); money = money + 2; fire('PLAYER_MONEY'); "
        "fire('CHAT_MSG_MONEY', 'Your share of the loot is 1 Copper.'); money = money + 1; fire('PLAYER_MONEY'); "
        "fire('LOOT_SLOT_CLEARED', 2); fire('LOOT_SLOT_CLEARED', 1)"
    )
    lua = aoe_coin([3, 5], events, group=True)
    assert tracker_coin(lua) == 8, tracker_coin(lua)
    print("ok test_group_share_before_its_slot_prefers_the_exact_then_the_largest_smaller_entry")


# --- 2. batched PLAYER_MONEY and several chat lines ------------------------------------------------------------------


def run_money(script):
    lua = runtime(group=False)
    lua.execute(
        """
      loot = { { slotType = 2, text = "5 Copper", guid="Creature-0-1-2-3-4-5" }, { slotType = 2, text = "5 Copper", guid="Creature-0-1-2-3-4-6" } }
      fire('LOOT_READY'); fire('LOOT_OPENED')
    """
    )
    lua.execute(script)
    lua.execute("closeLoot()")
    settle(lua)
    return ledger_coin(lua)


def test_batched_player_money_and_chat_lines_book_once():
    cases = {
        "PM(10) then two chat lines": """money = money + 10; fire('PLAYER_MONEY')
            fire('CHAT_MSG_MONEY', "You loot 5 Copper"); fire('CHAT_MSG_MONEY', "You loot 5 Copper")""",
        "two chat lines then PM(10)": """fire('CHAT_MSG_MONEY', "You loot 5 Copper"); fire('CHAT_MSG_MONEY', "You loot 5 Copper")
            money = money + 10; fire('PLAYER_MONEY')""",
        "PM, PM, chat, chat": """money = money + 5; fire('PLAYER_MONEY'); money = money + 5; fire('PLAYER_MONEY')
            fire('CHAT_MSG_MONEY', "You loot 5 Copper"); fire('CHAT_MSG_MONEY', "You loot 5 Copper")""",
        "chat, PM, chat, PM": """fire('CHAT_MSG_MONEY', "You loot 5 Copper"); money = money + 5; fire('PLAYER_MONEY')
            fire('CHAT_MSG_MONEY', "You loot 5 Copper"); money = money + 5; fire('PLAYER_MONEY')""",
        "PM, chat, PM, chat": """money = money + 5; fire('PLAYER_MONEY'); fire('CHAT_MSG_MONEY', "You loot 5 Copper")
            money = money + 5; fire('PLAYER_MONEY'); fire('CHAT_MSG_MONEY', "You loot 5 Copper")""",
        "PM(10) then chat 7 and chat 3": """money = money + 10; fire('PLAYER_MONEY')
            fire('CHAT_MSG_MONEY', "You loot 7 Copper"); fire('CHAT_MSG_MONEY', "You loot 3 Copper")""",
        "PM(5), PM(5), one chat line of 10": """money = money + 5; fire('PLAYER_MONEY'); money = money + 5; fire('PLAYER_MONEY')
            fire('CHAT_MSG_MONEY', "You loot 10 Copper")""",
    }
    for name, script in cases.items():
        total = run_money(script)
        assert total == 10, (name, total)
    print("ok test_batched_player_money_and_chat_lines_book_once")


def test_expired_player_money_does_not_swallow_a_later_chat_line():
    lua = runtime(group=False)
    lua.execute("""
      loot = { { slotType = 2, text = "10 Copper", guid="Creature-0-1-2-3-4-5" } }
      fire('LOOT_READY'); fire('LOOT_OPENED')
      money = money + 10; fire('PLAYER_MONEY')
      now = now + 5
      fire('CHAT_MSG_MONEY', "You loot 4 Copper")
    """)
    assert ledger_coin(lua) == 14, ledger_coin(lua)
    print("ok test_expired_player_money_does_not_swallow_a_later_chat_line")


# --- 3. live tracker cap ---------------------------------------------------------------------------------------------


def test_live_tracker_is_capped_and_keeps_valuable_and_current_cards():
    lua = fresh(group=False)
    lua.execute(
        """
      for i = 1, 340 do
        now = now + 1
        local guid = "Creature-0-1-2-3-" .. (1000 + i) .. "-" .. i
        -- the first 40 mobs are worth far more than the rest
        NS.LootTracker.RecordSlotMoney({ { guid = guid, qty = 1 } }, i <= 40 and 100000 or 10, "loot", false, "Elwynn Forest")
      end
    """
    )
    mobs = lua_to_py(lua.globals().GoldPerHourDB)["lootTracker"]["live"]["mobs"]
    assert len(mobs) <= 300, len(mobs)
    names = set(mobs)
    assert any(k.endswith(":1340") for k in names), "the card just credited must stay"
    assert sum(1 for k in names if any(k.endswith(f":{1000 + i}") for i in range(1, 41))) == 40, "valuable cards stay"
    # Cards of ClearLive and the repair of an oversized save.
    lua.execute("NS.LootTracker.ClearLive()")
    assert not lua_to_py(lua.globals().GoldPerHourDB)["lootTracker"]["live"]["mobs"]
    lua.execute(
        """
      local live = GoldPerHourDB.lootTracker.live
      for i = 1, 420 do
        live.mobs["mob:" .. i] = { key = "mob:" .. i, kind = "mob", npcID = i, name = "M" .. i, kills = 1, coin = i,
          val = i, vval = i, last = 1000 + i, items = {} }
      end
      NS.LootTracker.Init(GoldPerHourDB)
    """
    )
    mobs = lua_to_py(lua.globals().GoldPerHourDB)["lootTracker"]["live"]["mobs"]
    assert len(mobs) == 300, len(mobs)
    print("ok test_live_tracker_is_capped_and_keeps_valuable_and_current_cards")


def fresh(group=False, bag=None):
    """Like runtime() but keeps the addon namespace for direct calls."""
    from test_group_loot_scenarios import GLOBAL_STRINGS

    lua = new_runtime()
    lua.execute(GLOBAL_STRINGS)
    lua.execute(MONEY_STRINGS)
    lua.execute(f"bag = {{ [2770] = {bag or 0}, [9906] = 0 }}; C_Item = C_Item or {{}}; C_Item.GetItemCount = function(id) return bag[id] or 0 end")
    lua.globals().NS = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')
    if group:
        from test_group_loot_scenarios import PARTY

        lua.execute(PARTY)
    return lua


# --- 4. bag watch ----------------------------------------------------------------------------------------------------


def test_bag_watch_with_live_chat_entries_is_not_replaced():
    lua = fresh(group=True, bag=5)
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    # My own line confirms the slot before the bags move: its share of the growth stays reserved in the watch.
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); fire('CHAT_MSG_LOOT', mine(ORE_LINK)); closeLoot()")
    # A second window with a slot of the same item (another player takes it) opens before the bag update arrives.
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); bag[2770] = 6; fire('BAG_UPDATE_DELAYED'); closeLoot()")
    settle(lua)
    # The growth belongs to my own line, so the second slot is not confirmed: only one item is booked.
    assert counts(lua) == (1, 1), counts(lua)
    print("ok test_bag_watch_with_live_chat_entries_is_not_replaced")


def test_bag_watch_is_replaced_when_nothing_is_live():
    lua = fresh(group=True, bag=5)
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); bag[2770] = 6; fire('BAG_UPDATE_DELAYED'); closeLoot()")
    settle(lua)
    assert counts(lua) == (1, 1), counts(lua)
    # Nothing waits any more: the next window starts from the new bag count and books its slot once the bags grow.
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); bag[2770] = 7; fire('BAG_UPDATE_DELAYED'); closeLoot()")
    settle(lua)
    assert counts(lua) == (2, 2), counts(lua)
    print("ok test_bag_watch_is_replaced_when_nothing_is_live")


# --- 5. lone chat-booked item ----------------------------------------------------------------------------------------


def test_a_slot_after_a_lone_chat_booked_item_is_not_swallowed():
    for group in (False, True):
        lua = runtime(group=group, bag=0)
        lua.execute("bag[2770]=1; fire('CHAT_MSG_LOOT', mine(ORE_LINK))")  # master loot: no window at all
        settle(lua, 3)
        assert counts(lua) == (1, 1), (group, counts(lua))
        open_loot(lua, [("ORE_LINK", 1, MOB)])
        # A real slot of the same item and size; no own chat line follows (it was lost or filtered).
        lua.execute("fire('LOOT_SLOT_CLEARED', 1); bag[2770]=2; fire('BAG_UPDATE_DELAYED'); closeLoot()")
        settle(lua, 8)
        assert counts(lua) == (2, 2), (group, counts(lua))
    print("ok test_a_slot_after_a_lone_chat_booked_item_is_not_swallowed")


def test_late_slot_clear_after_the_window_closed_joins_the_chat_line():
    # Own line, the window closes with the slot uncleared, the slot clears more than a second later: one item.
    for group in (False, True):
        lua = runtime(group=group, bag=0)
        open_loot(lua, [("ORE_LINK", 1, MOB)])
        lua.execute("bag[2770] = 1; fire('CHAT_MSG_LOOT', mine(ORE_LINK))")
        lua.execute("fire('LOOT_CLOSED')")  # keeps the uncleared slot, like the game
        settle(lua, 3)
        lua.execute("fire('LOOT_SLOT_CLEARED', 1); fire('BAG_UPDATE_DELAYED')")
        settle(lua, 8)
        assert counts(lua) == (1, 1), (group, counts(lua))
    print("ok test_late_slot_clear_after_the_window_closed_joins_the_chat_line")


def test_slot_then_chat_and_roll_then_chat_still_book_once():
    lua = runtime(group=False)
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); fire('CHAT_MSG_LOOT', mine(ORE_LINK)); closeLoot()")
    settle(lua)
    assert counts(lua) == (1, 1), counts(lua)
    lua = runtime(group=True, bag=0)
    lua.execute("fire('LOOT_ITEM_ROLL_WON', EPIC_LINK, 1); bag[9906] = 1; fire('CHAT_MSG_LOOT', mine(EPIC_LINK))")
    lua.execute("fire('BAG_UPDATE_DELAYED')")
    settle(lua)
    assert counts(lua, 9906) == (1, 1), counts(lua, 9906)
    print("ok test_slot_then_chat_and_roll_then_chat_still_book_once")


def test_chat_line_waiting_for_a_slow_slot_still_joins_it():
    # The documented slow-window case: the line precedes the clear of its own slot (a slot of that size is open).
    lua = runtime(group=False)
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute("fire('CHAT_MSG_LOOT', mine(ORE_LINK))")
    settle(lua, 4)
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); closeLoot()")
    settle(lua)
    assert counts(lua) == (1, 1), counts(lua)
    print("ok test_chat_line_waiting_for_a_slow_slot_still_joins_it")


# --- 6. level-up XP clamp --------------------------------------------------------------------------------------------


def test_level_up_with_a_lagging_xp_read_cannot_credit_more_than_a_level():
    lua = new_runtime()
    lua.execute("playerLevel = 58; playerXP = 90000; playerXPMax = 100000")
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    # UnitLevel already reports 59 while UnitXP/UnitXPMax still show the old level: 10000 + 95000 would be 105000.
    lua.execute("playerLevel = 59; playerXP = 95000; fire('PLAYER_LEVEL_UP', 59)")
    g = db(lua)["global"]["chars"]["Tester-Everlook"]
    assert g["xp"] == 5000, g  # XP values that still belong to the old level: only the growth counts
    # A normal level-up still credits the rest of the old level plus the new level's XP.
    lua2 = new_runtime()
    lua2.execute("playerLevel = 58; playerXP = 90000; playerXPMax = 100000")
    load_addon(lua2)
    lua2.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    lua2.execute("playerLevel = 59; playerXP = 2000; playerXPMax = 120000; fire('PLAYER_LEVEL_UP', 59)")
    assert db(lua2)["global"]["chars"]["Tester-Everlook"]["xp"] == 12000
    print("ok test_level_up_with_a_lagging_xp_read_cannot_credit_more_than_a_level")


# --- 7. idle auto-pause ----------------------------------------------------------------------------------------------


def idle_setup():
    lua = new_runtime()
    lua.globals().NS = load_addon(lua)
    lua.execute(
        """
      fire("PLAYER_ENTERING_WORLD", true, false)
      GoldPerHourDB.settings.afkAutoPause = true
      GoldPerHourDB.settings.idlePauseMinutes = 1
      SlashCmdList.GOLDPERHOUR("start")
      unitSpeed, inCombat = 0, false
      function GetUnitSpeed() return unitSpeed end
      function UnitAffectingCombat() return inCombat end
    """
    )
    return lua


def test_idle_pause_still_happens_when_the_player_really_is_idle():
    lua = idle_setup()
    lua.execute("now = now + 70; tick()")
    assert not session_running(lua)
    print("ok test_idle_pause_still_happens_when_the_player_really_is_idle")


def session_running(lua):
    return lua.eval("NS.ui.state") == "running"


def test_moving_or_fighting_counts_as_activity_for_the_idle_pause():
    for what in ("unitSpeed = 14", "inCombat = true"):
        lua = idle_setup()
        lua.execute(what)
        for _ in range(4):
            lua.execute("now = now + 20; tick()")
        assert session_running(lua), what
        lua.execute("unitSpeed, inCombat = 0, false; now = now + 70; tick()")
        assert not session_running(lua), what
    print("ok test_moving_or_fighting_counts_as_activity_for_the_idle_pause")


# --- 8. other players' money lines -----------------------------------------------------------------------------------


def test_other_players_money_lines_are_not_income():
    lua = fresh(group=True)
    lua.execute("loot = {}; fire('LOOT_READY'); fire('LOOT_OPENED')")
    lua.execute("fire('CHAT_MSG_MONEY', 'Thrall loots 5 Silver.')")
    assert ledger_coin(lua) == 0, ledger_coin(lua)
    for text in (
        "You loot 5 Silver",
        "Your share of the loot is 3 Silver.",
        "You loot 1 Silver (10 Copper deposited to guild bank)",
    ):
        lua.globals().TEXT = text
        lua.execute("now = now + 5; fire('CHAT_MSG_MONEY', TEXT)")
    assert ledger_coin(lua) == 500 + 300 + 100, ledger_coin(lua)
    print("ok test_other_players_money_lines_are_not_income")


def test_money_guard_is_inert_without_the_other_player_format():
    # Without the LOOT_MONEY global string nothing is rejected.
    lua = runtime(group=True)
    lua.execute("fire('CHAT_MSG_MONEY', 'Thrall loots 5 Silver.')")
    assert ledger_coin(lua) == 500, ledger_coin(lua)
    print("ok test_money_guard_is_inert_without_the_other_player_format")


if __name__ == "__main__":
    fails = 0
    for name, fn in list(globals().items()):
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
