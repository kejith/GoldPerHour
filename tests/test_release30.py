# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Release 0.30: selling gray items when a merchant opens.

    uv run tests/test_release30.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import lua_to_py, printed  # noqa: E402
from test_release18 import BAGS  # noqa: E402
from test_release17_core import fresh  # noqa: E402

# The client's side: SellAllJunkItems sells one stack per look at the bags (junk = stacks it is willing to sell).
MERCHANT = """
  sellCalls, enabled, blocked = 0, true, false
  junk = { { 0, 1 }, { 1, 1 } }                       -- 3 and 2 gray items, 50 copper each
  C_MerchantFrame = {
    IsSellAllJunkEnabled = function() return enabled end,
    GetNumJunkItems = function() return #junk end,
    SellAllJunkItems = function()
      sellCalls = sellCalls + 1
      if blocked then return end
      for i, at in ipairs(junk) do
        C_Timer.After(0.5 * i, function()
          local it = bagData[at[1]].items[at[2]]
          bagData[at[1]].items[at[2]] = nil
          money = money + it.stack * 50; fire("PLAYER_MONEY")
        end)
      end
      junk = {}
    end,
  }
"""


def start(on=True, **kw):
    lua, ns = fresh(**kw)
    lua.execute(BAGS)
    lua.execute(MERCHANT)
    # A gray item without known price would keep the sale open in the shared fixture.
    lua.execute(f"bagData[1].items[2] = nil; GoldPerHourDB.settings.autoSellJunk = {str(on).lower()}; printed = {{}}")
    return lua, ns


def visit(lua, seconds=15):
    lua.execute('now = now + 5; fire("MERCHANT_SHOW")')
    lua.execute(f"for _ = 1, {seconds} do now = now + 1; flushTimers() end")
    lua.execute('fire("MERCHANT_CLOSED")')
    return [x for x in printed(lua) if "gray items" in x or "graue" in x]


def vendor_income(lua):
    day = lua_to_py(lua.eval("GoldPerHourDB.daily[NS.Ledger.DayKey()]")) or {}
    return day.get("cashflow", {}).get("income", {}).get("vendor", 0)


def test_off_by_default():
    lua, ns = fresh()
    assert ns.Setting("autoSellJunk") is False
    lua, ns = start(on=False)
    assert visit(lua) == [] and lua.eval("sellCalls") == 0
    print("ok test_off_by_default")


def test_sells_reports_and_books_once():
    lua, ns = start()
    lines = visit(lua)
    assert len(lines) == 1 and "Sold 5 gray items for " in lines[0], lines
    assert lua.eval("sellCalls") == 1
    assert vendor_income(lua) == 250, vendor_income(lua)
    assert lua.eval("bagData[0].items[2].stack") == 5  # the white herb is still there
    lua.execute("printed = {}")
    assert visit(lua) == [] and lua.eval("sellCalls") == 1  # nothing left: the next visit is quiet
    print("ok test_sells_reports_and_books_once")


def test_items_the_client_keeps_are_not_reported():
    lua, ns = start()
    lua.execute("junk = { { 1, 1 } }")  # the backpack is excluded from selling junk
    lines = visit(lua)
    assert len(lines) == 1 and "Sold 2 gray items" in lines[0], lines
    assert vendor_income(lua) == 100
    print("ok test_items_the_client_keeps_are_not_reported")


def test_skipped_with_shift_and_where_the_client_does_not_offer_it():
    lua, ns = start()
    lua.execute("IsShiftKeyDown = function() return true end")
    assert visit(lua) == [] and lua.eval("sellCalls") == 0
    lua, ns = start()
    lua.execute("enabled = false")
    assert visit(lua) == [] and lua.eval("sellCalls") == 0
    lua, ns = start()
    lua.execute("C_MerchantFrame = nil")
    assert visit(lua) == []
    print("ok test_skipped_with_shift_and_where_the_client_does_not_offer_it")


def test_a_blocked_sale_is_said_once():
    lua, ns = start()
    lua.execute("blocked = true")
    lines = visit(lua)
    assert len(lines) == 1 and "did not sell" in lines[0], lines
    lua.execute("printed = {}")
    assert visit(lua) == [] and vendor_income(lua) == 0
    print("ok test_a_blocked_sale_is_said_once")


if __name__ == "__main__":
    test_off_by_default()
    test_sells_reports_and_books_once()
    test_items_the_client_keeps_are_not_reported()
    test_skipped_with_shift_and_where_the_client_does_not_offer_it()
    test_a_blocked_sale_is_said_once()
    print("all ok")
