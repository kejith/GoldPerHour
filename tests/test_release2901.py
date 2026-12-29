# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Release 0.29.1: a disenchanted item stops counting; /gph price takes a shift-clicked link.

    uv run tests/test_release2901.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_release17_core import cmd, fresh  # noqa: E402

BAGS = """bag = {}
C_Container = {
  GetContainerNumSlots = function(b) return b == 0 and 16 or 0 end,
  GetContainerItemInfo = function(b, s)
    local e = bag[s]
    return e and { hyperlink = e.link, quality = e.q, stackCount = 1 } or nil
  end,
}"""


def start():
    lua, ns = fresh()
    lua.execute(BAGS)
    lua.execute('SlashCmdList.GOLDPERHOUR("start")')
    return lua, ns


def loot_sword(lua, slot=1):
    lua.execute(f"""
      loot = {{ {{ link = FLOOR_LINK, qty = 1, guid = "Creature-0-1-2-3-4-{slot}" }} }}
      fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1); loot = {{}}; fire("LOOT_CLOSED")
      bag[{slot}] = {{ link = FLOOR_LINK, q = 2 }}; fire("BAG_UPDATE_DELAYED")""")


def disenchant(lua, *slots, guid="Cast-1"):
    gone = "".join(f"bag[{s}] = nil; " for s in slots)
    lua.execute(f"""
      fire("UNIT_SPELLCAST_SENT", "player", "", "{guid}", 13262)
      fire("UNIT_SPELLCAST_SUCCEEDED", "player", "{guid}", 13262)
      {gone}fire("BAG_UPDATE_DELAYED")""")


def books(lua):
    return lua.eval("""(function()
      local d = GoldPerHourDB.daily[NS.Ledger.DayKey()]
      local g = NS.Metrics.GetGlobal()
      local session, ledger, total = NS.SessionGoldTotal(), 0, 0
      for _, c in pairs(d.loot) do ledger = ledger + c.v end
      for _, v in pairs(g.gold) do total = total + v end
      return { session, ledger, total, d.items[9905] and d.items[9905].n or 0 }
    end)()""").values()


def test_disenchanted_item_leaves_all_books():
    lua, _ = start()
    loot_sword(lua, 1)
    loot_sword(lua, 2)
    session, ledger, total, count = books(lua)
    assert session > 0 and count == 2
    disenchant(lua, 1)
    assert list(books(lua)) == [session // 2, ledger // 2, total // 2, 1]
    disenchant(lua, 2, guid="Cast-2")
    assert list(books(lua)) == [0, 0, 0, 0]
    print("ok test_disenchanted_item_leaves_all_books")


def test_item_removed_later_still_counts():
    lua, _ = start()
    loot_sword(lua)
    disenchant(lua)  # the cast is through, the item is still in the bags
    assert list(books(lua))[3] == 1
    lua.execute('bag[1] = nil; fire("BAG_UPDATE_DELAYED")')
    assert list(books(lua)) == [0, 0, 0, 0]
    print("ok test_item_removed_later_still_counts")


def test_interrupted_cast_takes_nothing():
    lua, _ = start()
    loot_sword(lua)
    before = list(books(lua))
    lua.execute("""
      fire("UNIT_SPELLCAST_SENT", "player", "", "Cast-1", 13262)
      fire("UNIT_SPELLCAST_INTERRUPTED", "player", "Cast-1", 13262)
      bag[1] = nil; fire("BAG_UPDATE_DELAYED")""")
    assert list(books(lua)) == before
    print("ok test_interrupted_cast_takes_nothing")


def test_second_press_keeps_the_running_cast():
    lua, _ = start()
    loot_sword(lua)
    lua.execute("""
      fire("UNIT_SPELLCAST_SENT", "player", "", "Cast-1", 13262)
      fire("UNIT_SPELLCAST_FAILED", "player", "Cast-2", 13262)
      fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", 13262)
      bag[1] = nil; fire("BAG_UPDATE_DELAYED")""")
    assert list(books(lua)) == [0, 0, 0, 0]
    print("ok test_second_press_keeps_the_running_cast")


def test_gear_the_session_never_booked_takes_nothing():
    lua, _ = start()
    loot_sword(lua)  # an earlier session books it
    lua.execute('SlashCmdList.GOLDPERHOUR("reset")')
    lua.execute('SlashCmdList.GOLDPERHOUR("start")')
    lua.execute("loot = { { link = ORE_LINK, qty = 1, guid = 'Creature-0-1-2-3-4-9' } } "
                "fire('LOOT_READY'); fire('LOOT_OPENED'); fire('LOOT_SLOT_CLEARED', 1); loot = {}; fire('LOOT_CLOSED')")
    session = list(books(lua))[0]
    disenchant(lua, 1)
    assert list(books(lua))[0] == session > 0 and list(books(lua))[3] == 0
    print("ok test_gear_the_session_never_booked_takes_nothing")


def test_two_items_gone_take_nothing():
    lua, _ = start()
    loot_sword(lua, 1)
    lua.execute("bag[2] = { link = BOP_LINK, q = 3 }")
    before = list(books(lua))
    disenchant(lua, 1, 2)
    assert list(books(lua)) == before
    print("ok test_two_items_gone_take_nothing")


def test_later_removal_takes_nothing_more():
    lua, _ = start()
    loot_sword(lua, 1)
    loot_sword(lua, 2)
    disenchant(lua, 1)
    after = list(books(lua))
    lua.execute('bag[2] = nil; fire("BAG_UPDATE_DELAYED")')  # equipped or sold afterwards
    assert list(books(lua)) == after and after[3] == 1
    print("ok test_later_removal_takes_nothing_more")


def test_price_takes_a_shift_clicked_link():
    lua, _ = fresh()
    for color in ("|cnIQ1:", "|cffffffff"):
        link = f"{color}|Hitem:10940::::::::20:::::|h[Strange Dust]|h|r"
        lua.execute("NS.SetItemOverride(10940, 'clear')")
        cmd(lua, f"price {link} 80s")
        assert lua.eval("NS.GetItemOverride(10940).price") == 8000, color
    print("ok test_price_takes_a_shift_clicked_link")


if __name__ == "__main__":
    for name, test in list(globals().items()):
        if name.startswith("test_"):
            test()
