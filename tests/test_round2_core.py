# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Round 2 tests: conservative bag confirmation, key bindings, HUD tooltip, performance guards.

    uv run tests/test_round2_core.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_group_loot_scenarios import runtime, settle, counts, open_loot, MOB  # noqa: E402


def test_unrelated_chat_stack_does_not_confirm_other_players_slots():
    # Two identical slots are taken by other players; my own stack of 2 arrives separately (master loot, no window).
    lua = runtime(group=True, bag=0)
    open_loot(lua, [("ORE_LINK", 1, MOB), ("ORE_LINK", 1, MOB)])
    lua.execute(
        """
      fire('LOOT_SLOT_CLEARED', 1)
      fire('LOOT_SLOT_CLEARED', 2)
      fire('CHAT_MSG_LOOT', mine(ORE_LINK, 2))
      bag[2770] = 2
      fire('BAG_UPDATE_DELAYED')
      closeLoot()
    """
    )
    settle(lua, 8)
    assert counts(lua) == (2, 2), counts(lua)
    print("ok test_unrelated_chat_stack_does_not_confirm_other_players_slots")


def test_slot_clearing_after_its_chat_line_is_still_confirmed():
    # The chat line precedes the slot clear; the growth reserved for it must convert to the slot, not be lost.
    lua = runtime(group=True, bag=0)
    open_loot(lua, [("ORE_LINK", 2, MOB)])
    lua.execute(
        """
      fire('CHAT_MSG_LOOT', mine(ORE_LINK, 2))
      bag[2770] = 2
      fire('LOOT_SLOT_CLEARED', 1)
      fire('BAG_UPDATE_DELAYED')
      closeLoot()
    """
    )
    settle(lua, 8)
    assert counts(lua) == (2, 2), counts(lua)
    print("ok test_slot_clearing_after_its_chat_line_is_still_confirmed")


def test_unexplained_growth_is_not_kept_for_later_slots():
    # A purchase grows the bags while no slot waits; a later slot taken by someone else must not be credited.
    lua = runtime(group=True, bag=0)
    open_loot(lua, [("ORE_LINK", 1, MOB), ("ORE_LINK", 1, MOB)])
    lua.execute(
        """
      fire('LOOT_SLOT_CLEARED', 1)
      bag[2770] = 1
      fire('BAG_UPDATE_DELAYED')
      fire('LOOT_SLOT_CLEARED', 2)
      closeLoot()
    """
    )
    settle(lua, 8)
    # Slot 1 is confirmed by the growth; slot 2 (nobody's growth explains it) is not.
    assert counts(lua) == (1, 1), counts(lua)
    print("ok test_unexplained_growth_is_not_kept_for_later_slots")


def test_growth_matching_a_subset_of_slots_confirms_only_that_subset():
    lua = runtime(group=True, bag=0)
    open_loot(lua, [("ORE_LINK", 1, MOB), ("ORE_LINK", 3, MOB)])
    lua.execute(
        """
      fire('LOOT_SLOT_CLEARED', 1)
      fire('LOOT_SLOT_CLEARED', 2)
      bag[2770] = 3
      fire('BAG_UPDATE_DELAYED')
      closeLoot()
    """
    )
    settle(lua, 8)
    assert counts(lua) == (3, 3), counts(lua)
    print("ok test_growth_matching_a_subset_of_slots_confirms_only_that_subset")


def test_key_bindings_have_labels_functions_and_xml():
    import re

    root = os.path.join(HERE, "..")
    xml = open(os.path.join(root, "Bindings.xml"), encoding="utf-8").read()
    names = re.findall(r'<Binding name="([A-Z_]+)"', xml)
    funcs = re.findall(r"(GoldPerHour_\w+)\(\)", xml)
    assert len(names) == 4 and len(funcs) == 4, (names, funcs)
    assert 'header="GOLDPERHOUR"' in xml
    from test_hud_ux import fresh

    lua, ns = fresh()
    for name in names:
        assert lua.eval(f'type(BINDING_NAME_{name}) == "string" and BINDING_NAME_{name} ~= ""'), name
    assert lua.eval('type(BINDING_HEADER_GOLDPERHOUR) == "string"')
    for fn in funcs:
        assert lua.eval(f'type({fn}) == "function"'), fn
    # The actions work: the session toggles, the HUD toggles.
    lua.execute("GoldPerHour_ToggleSession()")
    first = ns.IsSessionRunning()
    lua.execute("GoldPerHour_ToggleSession()")
    assert first != ns.IsSessionRunning()
    lua.execute("GoldPerHour_ToggleHud()")
    lua.execute("GoldPerHour_ToggleHud()")
    lua.execute("GoldPerHour_ToggleDashboard(); GoldPerHour_ToggleTracker()")
    print("ok test_key_bindings_have_labels_functions_and_xml")


def test_known_units_are_not_looked_up_again():
    from test_hud_ux import fresh

    lua, ns = fresh()
    lua.execute(
        """
      unitNameCalls = 0
      UnitGUID = function(u) return "Creature-0-1-2-3-4567-0000000001" end
      UnitName = function(u) unitNameCalls = unitNameCalls + 1; return "Kobold" end
      GoldPerHourDB.settings.trackAlways = true
      for _ = 1, 50 do fire("NAME_PLATE_UNIT_ADDED", "nameplate1"); fire("PLAYER_TARGET_CHANGED") end
    """
    )
    assert int(lua.eval("unitNameCalls")) == 1, lua.eval("unitNameCalls")
    print("ok test_known_units_are_not_looked_up_again")


def test_own_stack_reaching_the_bags_before_its_slot_is_not_given_to_another_player():
    # Another player's x1 slot clears; my x3 reaches the bags before its slot event: truth 3, never the x1.
    lua = runtime(group=True, bag=0)
    open_loot(lua, [("ORE_LINK", 1, MOB), ("ORE_LINK", 3, MOB)])
    lua.execute(
        """
      fire('LOOT_SLOT_CLEARED', 1)
      bag[2770] = bag[2770] + 3; fire('BAG_UPDATE_DELAYED')
      fire('LOOT_SLOT_CLEARED', 2)
      closeLoot()
    """
    )
    settle(lua, 12)
    assert counts(lua) == (3, 3), counts(lua)
    print("ok test_own_stack_reaching_the_bags_before_its_slot_is_not_given_to_another_player")


def test_chat_entries_take_the_growth_that_matches_them_not_the_first_that_fits():
    # My x3 and x1 slots are confirmed by their lines; another player's x1 clears; the x3 growth lands first.
    lua = runtime(group=True, bag=0)
    open_loot(lua, [("ORE_LINK", 3, MOB), ("ORE_LINK", 1, MOB), ("ORE_LINK", 1, MOB)])
    lua.execute(
        """
      fire('LOOT_SLOT_CLEARED', 1); fire('CHAT_MSG_LOOT', mine(ORE_LINK, 3))
      fire('LOOT_SLOT_CLEARED', 2); fire('CHAT_MSG_LOOT', mine(ORE_LINK, 1))
      fire('LOOT_SLOT_CLEARED', 3)
      bag[2770] = bag[2770] + 3; fire('BAG_UPDATE_DELAYED')
      bag[2770] = bag[2770] + 1; fire('BAG_UPDATE_DELAYED')
      closeLoot()
    """
    )
    settle(lua, 12)
    assert counts(lua) == (4, 4), counts(lua)
    print("ok test_chat_entries_take_the_growth_that_matches_them_not_the_first_that_fits")


def test_many_pending_slots_still_find_the_matching_subset():
    from test_hud_ux import fresh

    lua, _ = fresh()
    lua.globals().NS = _
    picks = lua.eval(
        """(function()
      local p = {}
      for i = 1, 12 do p[i] = { qty = 1 } end
      p[13] = { qty = 5 }
      return table.concat(NS.PickSlotsForGrowth(p, 5), ",") .. "|" .. #NS.PickSlotsForGrowth(p, 40) ..
        "|" .. #NS.PickSlotsForGrowth({ { qty = 3 }, { qty = 3 } }, 4)
    end)()"""
    )
    first, over, none = str(picks).split("|")
    # The single x5 slot (fewest slots) explains a growth of 5; nothing explains a growth no subset adds up to.
    assert first == "13", first
    assert over == "0", over
    assert none == "0", none
    # Eleven or more x1 slots with a growth of 5 confirm exactly five.
    lua.execute("pk = {}; for i = 1, 11 do pk[i] = { qty = 1 } end")
    assert int(lua.eval("#NS.PickSlotsForGrowth(pk, 5)")) == 5
    assert int(lua.eval("#NS.PickSlotsForGrowth(pk, 12)")) == 0
    print("ok test_many_pending_slots_still_find_the_matching_subset")


def test_pick_is_bounded_for_huge_piles():
    from test_hud_ux import fresh

    lua, _ = fresh()
    lua.globals().NS = _
    assert int(lua.eval("(function() local p = {} for i = 1, 60 do p[i] = { qty = 1 } end return #NS.PickSlotsForGrowth(p, 30) end)()")) == 0
    assert int(lua.eval("#NS.PickSlotsForGrowth({ { qty = 1 } }, 5000)")) == 0
    print("ok test_pick_is_bounded_for_huge_piles")


def test_random_group_sequences_never_lose_credit_without_noise():
    import random

    rnd = random.Random(7)
    lost = 0
    for _ in range(25):
        k = rnd.randint(1, 4)
        qtys = [rnd.choice([1, 1, 2, 3]) for _ in range(k)]
        mine = [rnd.random() < 0.5 for _ in range(k)]
        lua = runtime(group=True, bag=0)
        open_loot(lua, [("ORE_LINK", q, MOB) for q in qtys])
        for i, q in enumerate(qtys):
            lua.execute(f"fire('LOOT_SLOT_CLEARED', {i + 1})")
            if mine[i]:
                lua.execute(f"bag[2770] = bag[2770] + {q}; fire('BAG_UPDATE_DELAYED'); fire('CHAT_MSG_LOOT', mine(ORE_LINK, {q}))")
        lua.execute("closeLoot()")
        settle(lua, 12)
        truth = sum(q for q, m in zip(qtys, mine) if m)
        got = counts(lua)
        if got[0] < truth:
            lost += 1
    assert lost == 0, lost
    print("ok test_random_group_sequences_never_lose_credit_without_noise")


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
