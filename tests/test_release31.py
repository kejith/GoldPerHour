# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Release 0.31: the age of the auction data and the warning when it is older than 24 hours.

    uv run tests/test_release31.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import printed  # noqa: E402
from test_release17_core import cmd, fresh, tooltip_lines  # noqa: E402

HOUR = 3600
SCAN = "Visit an auction house"
SYNC = "Sync the prices in the WoW Tools Forever app"

# Noon of day 2000 after Auctionator's day zero. addScan(day, n) files n items under that day.
SETUP = """
  DAY0 = 1577836800
  epoch = DAY0 + 2000 * 86400 + 43200
  time = function() return epoch end
  Auctionator.Constants = { SCAN_DAY_0 = DAY0 }
  Auctionator.SavedState = {}
  Auctionator.Database = { db = {} }
  nextItem = 1000
  function addScan(day, n)
    for _ = 1, n do
      nextItem = nextItem + 1
      Auctionator.Database.db[tostring(nextItem)] = { m = 5, l = {}, a = {}, h = { ["1990"] = 5, [tostring(day)] = 5 } }
    end
  end
  function sync(day, generated)
    WoWToolsForever_SyncHistory = { day0 = DAY0, generated = generated, items = {} }
    for id = 1, 50 do WoWToolsForever_SyncHistory.items[id] = "9|1980,9,,1;" .. day .. ",9,12,3" end
  end
  printed = {}
"""


def start(setup=""):
    lua, ns = fresh()
    lua.execute(SETUP)
    lua.execute(setup)
    return lua, ns


def scanned(hours, n=50):
    """A completed Auctionator scan that many hours ago."""
    return f"""
      Auctionator.SavedState.TimeOfLastBrowseScan = epoch - {hours} * 3600
      addScan(math.floor((epoch - {hours} * 3600 - DAY0) / 86400), {n})"""


def age_hours(lua):
    lua.execute("NS.PriceAge.Invalidate(); st = NS.PriceAge.Get()")
    return lua.eval("st and st.age and st.age / 3600"), lua.eval("st and st.source")


def warn(lua):
    lua.execute("printed = {}; NS.PriceAge.CheckWarn()")
    return [x for x in printed(lua) if "Auction prices" in x]


def row(lua):
    lua.execute("NS.PriceAge.Invalidate()")
    lines = tooltip_lines(lua)
    at = next((i for i, x in enumerate(lines) if x.startswith("Auction prices")), None)
    return (None, None) if at is None else (lines[at], at + 1 < len(lines) and SCAN in lines[at + 1])


def test_fresh_scan_shows_its_age_without_a_warning():
    lua, ns = start(scanned(5))
    assert age_hours(lua) == (5, "auctionator")
    assert row(lua) == ("Auction prices | 5h old (Auctionator)", False), row(lua)
    assert warn(lua) == []
    print("ok test_fresh_scan_shows_its_age_without_a_warning")


def test_limit_is_24_hours():
    lua, ns = start(scanned(24))
    assert warn(lua) == []
    lua.execute("epoch = epoch + 60")
    lines = warn(lua)
    assert len(lines) == 1 and "24h old (Auctionator). " + SCAN in lines[0], lines
    assert row(lua) == ("Auction prices | 24h old (Auctionator)", True), row(lua)
    print("ok test_limit_is_24_hours")


def test_warning_repeats_after_four_hours_and_rearms_with_a_scan():
    lua, ns = start(scanned(72))
    assert len(warn(lua)) == 1 and "3d old" in row(lua)[0]
    lua.execute(f"epoch = epoch + {4 * HOUR - 1}")
    assert warn(lua) == []
    lua.execute("epoch = epoch + 1")
    assert len(warn(lua)) == 1
    lua.execute(scanned(0))
    assert warn(lua) == [] and lua.eval("GoldPerHourDB.priceAgeWarned == nil")
    print("ok test_warning_repeats_after_four_hours_and_rearms_with_a_scan")


def test_warns_after_login_and_when_a_session_starts():
    lua, ns = start(scanned(30))
    lua.execute("printed = {}; flushTimers()")  # the check that the login scheduled
    assert sum("Auction prices" in x for x in printed(lua)) == 1, printed(lua)
    lua.execute("GoldPerHourDB.priceAgeWarned = nil")
    assert sum("Auction prices" in x for x in cmd(lua, "start")) == 1
    lua, ns = start(scanned(30) + "\nGoldPerHourDB.settings.priceAgeWarn = false")
    lua.execute("printed = {}; flushTimers()")
    assert not any("Auction prices" in x for x in printed(lua) + cmd(lua, "start"))
    assert row(lua)[0] is not None  # the age itself stays visible
    print("ok test_warns_after_login_and_when_a_session_starts")


def test_a_few_searched_items_are_no_scan():
    lua, ns = start(scanned(72, 200) + "\naddScan(2000, 5)")
    assert age_hours(lua) == (72, "auctionator"), age_hours(lua)
    print("ok test_a_few_searched_items_are_no_scan")


def test_scan_time_of_another_realm_or_a_failed_scan_does_not_count():
    lua, ns = start("addScan(1997, 50); Auctionator.SavedState.TimeOfLastBrowseScan = epoch - 60")
    assert age_hours(lua) == (72, "auctionator"), age_hours(lua)  # noon of day 1997
    print("ok test_scan_time_of_another_realm_or_a_failed_scan_does_not_count")


def test_scan_after_midnight_is_filed_under_the_day_before():
    lua, ns = start("addScan(1999, 50); Auctionator.SavedState.TimeOfLastBrowseScan = epoch - 11 * 3600")
    assert age_hours(lua) == (11, "auctionator"), age_hours(lua)
    print("ok test_scan_after_midnight_is_filed_under_the_day_before")


def test_synced_prices_count_and_get_their_own_hint():
    lua, ns = start(scanned(72) + "\nsync(2000, epoch - 7200)")
    assert age_hours(lua) == (2, "wtf") and warn(lua) == []  # Auto uses the freshest source
    lua.execute('GoldPerHourDB.settings.priceSource = "auctionator"')
    assert age_hours(lua) == (72, "auctionator") and len(warn(lua)) == 1
    lua, ns = start("Auctionator = nil; sync(1997, epoch - 7200)")
    assert age_hours(lua) == (72, "wtf")
    lines = warn(lua)
    assert len(lines) == 1 and SYNC in lines[0] and SCAN not in lines[0], lines
    print("ok test_synced_prices_count_and_get_their_own_hint")


def test_no_scan_yet_unknown_age_and_vendor_prices():
    lua, ns = start()
    assert row(lua) == ("Auction prices | no scan yet", True), row(lua)
    lines = warn(lua)
    assert len(lines) == 1 and "no scan yet. " + SCAN in lines[0], lines
    lua, ns = start("TSM_API = { GetCustomPriceValue = function() return 5 end }")
    assert row(lua) == (None, None) and warn(lua) == []
    lua, ns = start(scanned(72) + '\nGoldPerHourDB.settings.priceSource = "vendor"')
    assert row(lua) == (None, None) and warn(lua) == []
    lua, ns = start("Auctionator.Database = nil")  # not loaded yet, or an old version
    assert row(lua) == (None, None) and warn(lua) == []
    print("ok test_no_scan_yet_unknown_age_and_vendor_prices")


def test_damaged_data_is_survived():
    lua, ns = start("""
      Auctionator.Database.db = { a = 1, b = { h = "x" }, c = { h = { q = 1 } } }
      WoWToolsForever_SyncHistory = { day0 = "x", items = { [1] = 5 } }""")
    assert row(lua) == (None, None) and warn(lua) == []
    print("ok test_damaged_data_is_survived")


def test_sources_command_prints_the_age():
    lua, ns = start(scanned(30))
    lines = cmd(lua, "sources")
    assert any("30h old (Auctionator). " + SCAN in x for x in lines), lines
    print("ok test_sources_command_prints_the_age")


if __name__ == "__main__":
    test_fresh_scan_shows_its_age_without_a_warning()
    test_limit_is_24_hours()
    test_warning_repeats_after_four_hours_and_rearms_with_a_scan()
    test_warns_after_login_and_when_a_session_starts()
    test_a_few_searched_items_are_no_scan()
    test_scan_time_of_another_realm_or_a_failed_scan_does_not_count()
    test_scan_after_midnight_is_filed_under_the_day_before()
    test_synced_prices_count_and_get_their_own_hint()
    test_no_scan_yet_unknown_age_and_vendor_prices()
    test_damaged_data_is_survived()
    test_sources_command_prints_the_age()
    print("all ok")
