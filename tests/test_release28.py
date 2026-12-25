# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Release 0.28: the average of the current zone in the HUD tooltip.

    uv run tests/test_release28.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_release17_core import fresh, tooltip_lines  # noqa: E402


def seed(lua, zone, *days):
    """days = (days ago, gold, minutes)"""
    for ago, gold, minutes in days:
        lua.execute(f"""
          local key = NS.Ledger.DayKey(time() - {ago} * 86400)
          local d = GoldPerHourDB.daily[key] or {{ loot = {{}}, zones = {{}}, chars = {{}} }}
          GoldPerHourDB.daily[key] = d
          d.zones["{zone}"] = {{ v = {gold * 10000}, c = 0, t = {minutes * 60} }}""")


def row(lua):
    return next((x for x in tooltip_lines(lua) if x.startswith("This zone")), None)


def in_zone(lua, name):
    lua.execute(f'GetRealZoneText = function() return "{name}" end')


def test_average_is_weighted_and_leaves_out_today_and_old_days():
    lua, ns = fresh()
    in_zone(lua, "Westfall")
    seed(lua, "Westfall", (1, 10, 30), (5, 20, 60), (0, 500, 60), (31, 500, 60))
    assert row(lua) == "This zone, last 30 days | 20g/h", row(lua)
    print("ok test_average_is_weighted_and_leaves_out_today_and_old_days")


def test_follows_the_zone_and_needs_half_an_hour():
    lua, ns = fresh()
    seed(lua, "Westfall", (1, 10, 60))
    seed(lua, "Duskwood", (1, 30, 60))
    seed(lua, "Redridge", (1, 30, 20))
    in_zone(lua, "Westfall")
    assert row(lua).endswith("| 10g/h"), row(lua)
    in_zone(lua, "Duskwood")
    assert row(lua).endswith("| 30g/h"), row(lua)
    in_zone(lua, "Redridge")
    assert row(lua) is None, row(lua)
    in_zone(lua, "Nowhere")
    assert row(lua) is None, row(lua)
    print("ok test_follows_the_zone_and_needs_half_an_hour")


def test_scans_once_per_zone_and_day():
    lua, ns = fresh()
    in_zone(lua, "Westfall")
    seed(lua, "Westfall", (1, 10, 60))
    lua.execute("""
      scans = 0
      local real = NS.Summary.ZoneAverage
      NS.Summary.ZoneAverage = function(...) scans = scans + 1; return real(...) end""")
    for _ in range(3):
        row(lua)
    assert lua.eval("scans") == 1, lua.eval("scans")
    print("ok test_scans_once_per_zone_and_day")


def test_damaged_days_are_skipped():
    lua, ns = fresh()
    in_zone(lua, "Westfall")
    seed(lua, "Westfall", (1, 10, 60))
    lua.execute("""
      GoldPerHourDB.daily[NS.Ledger.DayKey(time() - 2 * 86400)] = { zones = "x" }
      GoldPerHourDB.daily[NS.Ledger.DayKey(time() - 3 * 86400)] = { zones = { Westfall = { v = "a" } } }""")
    assert row(lua).endswith("| 10g/h"), row(lua)
    print("ok test_damaged_days_are_skipped")


if __name__ == "__main__":
    test_average_is_weighted_and_leaves_out_today_and_old_days()
    test_follows_the_zone_and_needs_half_an_hour()
    test_scans_once_per_zone_and_day()
    test_damaged_days_are_skipped()
    print("all ok")
