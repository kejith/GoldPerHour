# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for the second round of dashboard / tracker fixes (period cutoffs across clock changes, sort keys,
table state per tab, filter case folding, help icons, tracker sizing).

    uv run tests/test_ui_fixes2.py

Reuses the stubbed WoW API of test_addon.py.
"""

import os
import sys
import time as pytime

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from test_addon import load_addon, new_runtime  # noqa: E402

CREATURE = "Creature-0-4211-0-10-%d-%05d"


def start(now=None):
    lua = new_runtime()
    if now is not None:
        lua.execute(f"now = {now}")
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('zone = "Westfall"; fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua, ns


def with_timezone(tz, fn):
    """Runs fn with the C library's local time zone set to tz (the stubbed `date` is UTC, the tests swap in the real one)."""
    old = os.environ.get("TZ")
    os.environ["TZ"] = tz
    pytime.tzset()
    try:
        return fn()
    finally:
        if old is None:
            os.environ.pop("TZ", None)
        else:
            os.environ["TZ"] = old
        pytime.tzset()


REAL_CLOCK = """
  function date(fmt, ts) return os.date(fmt, ts) end
  function time(t) if t then return os.time(t) end return fakeNow end
"""


def cutoff(lua, y, mo, d, hh, period):
    """PeriodCutoffs at the local time y-mo-d hh:00 -> (day key, formatted start time)."""
    lua.execute(REAL_CLOCK)
    lua.execute(f"fakeNow = os.time{{ year = {y}, month = {mo}, day = {d}, hour = {hh}, min = 0, sec = 0 }}")
    key, start_ts = lua.eval(f"(function() local k, t = NS.Stats.PeriodCutoffs('{period}') return k, t end)")()
    return str(key), str(lua.eval(f"os.date('%Y-%m-%d %H:%M:%S', {start_ts})"))


def test_period_cutoffs_survive_clock_changes():
    def run():
        lua, _ = start()
        # Spring forward 2026-03-29 (02:00 -> 03:00 in Berlin): "today" after the jump is still that day's midnight.
        assert cutoff(lua, 2026, 3, 29, 10, "today") == ("2026-03-29", "2026-03-29 00:00:00")
        # Seven days ending on 2026-04-04 start on 03-29 (the 23-hour day is one whole day).
        assert cutoff(lua, 2026, 4, 4, 10, "7d") == ("2026-03-29", "2026-03-29 00:00:00")
        # Thirty days spanning the change.
        assert cutoff(lua, 2026, 4, 20, 10, "30d") == ("2026-03-22", "2026-03-22 00:00:00")
        # Fall back 2026-10-25 (03:00 -> 02:00): the 25-hour day.
        assert cutoff(lua, 2026, 10, 25, 10, "today") == ("2026-10-25", "2026-10-25 00:00:00")
        assert cutoff(lua, 2026, 10, 31, 23, "7d") == ("2026-10-25", "2026-10-25 00:00:00")
        # An ordinary day.
        assert cutoff(lua, 2026, 6, 15, 12, "7d") == ("2026-06-09", "2026-06-09 00:00:00")

    with_timezone("Europe/Berlin", run)
    print("ok test_period_cutoffs_survive_clock_changes")


def test_sort_keys_of_cell_text():
    lua, ns = start()
    key = lambda text: tuple(lua.eval("function(t) local a, b = NS.Stats.SortKeyOfCell(t) return a, b end")(text))  # noqa: E731
    assert key("12g 34s 56c") == (1, 123456)
    assert key("12.3g") == (1, 123000)  # decimal gold used to parse as "3g"
    assert key("3g")[1] < key("12.3g")[1]
    assert key("-5s") == (1, -500)
    assert key("+1g") == (1, 10000)
    assert key("12 grunts") == (1, 12)  # a name, not 12 gold
    assert key("1.2k") == (1, 1200)
    assert key("2.50M") == (1, 2500000)
    assert key("1.2k")[1] > key("950")[1]
    assert key("2h 05m") == (1, (2 * 3600 + 5 * 60) * 100)
    assert key("2026-12-14")[1] > key("2026-03-01")[1]
    assert key("2026-12-14 09:30")[1] > key("2026-12-14 09:29")[1]
    assert key("12-14 09:30")[1] > key("12-14 09:29")[1]
    assert key("Wolf")[0] == 0
    print("ok test_sort_keys_of_cell_text")


def seed_runs(lua):
    lua.execute("""
      local t = time()
      local day = 86400
      GoldPerHourDB.runs = {
        { instance = "Alpha", started = t - 1 * day, elapsed = 600, total = 100, items = {} },  -- 01-01
        { instance = "Bravo", started = t - 3 * day, elapsed = 900, total = 200, items = {} },  -- 12-30
        { instance = "Charlie", started = t - 4 * day, elapsed = 300, total = 300, items = {} }, -- 12-29
      }""")


def test_runs_sort_by_real_time_across_new_year():
    # 2026-01-02 12:00 UTC: the three runs are on 01-01, 12-30 and 12-29. The "When" text ("%m-%d") would put January
    # first when read back as a number.
    lua, ns = start(now=1767355200 - 1763400000)
    seed_runs(lua)
    lua.execute("NS.Stats.Show('loot', 'runs')")
    rows = ns.statsUi.rows
    heads = ns.statsUi.headers
    heads[1].scripts.OnClick(heads[1])  # first click: newest first
    texts = [str(rows[i].cols[2].text) for i in (1, 2, 3)]
    assert [("Alpha" in t, "Bravo" in t, "Charlie" in t) for t in texts] == [
        (True, False, False),
        (False, True, False),
        (False, False, True),
    ], texts
    heads[1].scripts.OnClick(heads[1])  # second click: oldest first
    texts = [str(rows[i].cols[2].text) for i in (1, 2, 3)]
    assert "Charlie" in texts[0] and "Alpha" in texts[2], texts
    print("ok test_runs_sort_by_real_time_across_new_year")


def test_sort_state_does_not_leak_between_tabs_and_grouped_tables_ignore_clicks():
    lua, ns = start()
    lua.execute(f"""
      now = now + 1
      loot = {{ {{ slotType = 1, link = GREY_LINK, qty = 1, sources = {{ "{CREATURE % (589, 1)}", 1 }} }} }}
      fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1); loot = {{}}; fire("LOOT_CLOSED")""")
    lua.execute("NS.Stats.Show('cashflow')")  # categories table (4 columns)
    heads = ns.statsUi.headers
    heads[3].scripts.OnClick(heads[3])
    assert " v" in str(heads[3].fs.text), heads[3].fs.text
    lua.execute("NS.Stats.Show('overview')")  # grouped sections, also 4 columns
    assert " v" not in str(heads[3].fs.text) and " ^" not in str(heads[3].fs.text), heads[3].fs.text
    heads[2].scripts.OnClick(heads[2])  # a grouped table keeps its order: nothing happens, no arrow
    assert " v" not in str(heads[2].fs.text) and " ^" not in str(heads[2].fs.text), heads[2].fs.text
    print("ok test_sort_state_does_not_leak_between_tabs_and_grouped_tables_ignore_clicks")


def test_filter_folds_upper_case_umlauts_and_shows_only_the_no_match_text():
    lua, ns = start()
    lua.execute(f'guidNameMap["{CREATURE % (589, 1)}"] = "Älterer Wolf"')
    lua.execute(f"""
      now = now + 1
      loot = {{ {{ slotType = 1, link = GREY_LINK, qty = 1, sources = {{ "{CREATURE % (589, 1)}", 1 }} }} }}
      fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1); loot = {{}}; fire("LOOT_CLOSED")""")
    lua.globals().SlashCmdList.GOLDPERHOUR("mobs")
    rows = ns.statsUi.rows
    lua.execute("NS.Stats.tableSearchBox.GetText = function(self) return self.text or '' end")
    box = "NS.Stats.tableSearchBox"
    lua.execute(f"{box}.text = 'ÄLTER'; {box}.scripts.OnTextChanged({box})")
    assert "Älterer" in str(rows[1].cols[1].text), rows[1].cols[1].text
    lua.execute(f"{box}.text = 'zzz'; {box}.scripts.OnTextChanged({box})")
    shown = str(rows[1].cols[1].text)
    assert ns.L.noMatches in shown and ns.L.nothing not in shown, shown
    print("ok test_filter_folds_upper_case_umlauts_and_shows_only_the_no_match_text")


def test_help_icon_hides_only_its_own_tooltip():
    lua, ns = start()
    lua.execute("""
      hides = 0
      GameTooltip.Hide = function() hides = hides + 1 end
      icon = NS.StatsUI.HelpIcon(UIParent, 'Title', 'Body')
      owned = false
      GameTooltip.IsOwned = function() return owned end
      GameTooltip.GetOwner = function() return nil end""")
    lua.execute("icon.scripts.OnLeave(icon)")
    assert lua.globals().hides == 0  # another widget owns the tooltip: leave it alone
    lua.execute("owned = true; icon.scripts.OnLeave(icon)")
    assert lua.globals().hides == 1
    lua.execute("icon.scripts.OnHide(icon)")  # hidden while hovered: OnLeave never comes, OnHide must clean up
    assert lua.globals().hides == 2
    print("ok test_help_icon_hides_only_its_own_tooltip")


def test_tracker_sizing_ends_when_hidden_or_reshown():
    lua, ns = start()
    ui = ns.LootTrackerUI
    ui.Show()
    frame = ui.GetFrame()
    frame.sizing = True  # a drag whose mouse-up was lost
    frame.scripts.OnHide(frame)
    assert frame.sizing is False
    frame.sizing = True
    ui.Show()
    assert frame.sizing is False
    print("ok test_tracker_sizing_ends_when_hidden_or_reshown")


def test_forget_confirmation_names_everything_it_deletes():
    lua, ns = start()
    text = str(ns.L.forgetCharConfirm)
    for word in ("history", "pending", "per-hour", "undone"):
        assert word in text, (word, text)
    print("ok test_forget_confirmation_names_everything_it_deletes")


TESTS = [
    test_period_cutoffs_survive_clock_changes,
    test_sort_keys_of_cell_text,
    test_runs_sort_by_real_time_across_new_year,
    test_sort_state_does_not_leak_between_tabs_and_grouped_tables_ignore_clicks,
    test_filter_folds_upper_case_umlauts_and_shows_only_the_no_match_text,
    test_help_icon_hides_only_its_own_tooltip,
    test_tracker_sizing_ends_when_hidden_or_reshown,
    test_forget_confirmation_names_everything_it_deletes,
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
