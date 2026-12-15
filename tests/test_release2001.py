# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for release 0.20.1 (performance): TrimOldDaily skips mobs that are within the limit, slower event-driven
refreshes of heavy views, the Aggregate cache dropping stale entries, and the C_Item guards.

    uv run tests/test_release2001.py

Reuses the stubbed WoW API of test_addon.py. All data is synthetic.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from test_addon import load_addon, new_runtime  # noqa: E402


def start():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua, ns


# A scheduler for C_Timer.After that honours the delay, and a burst driver: `burst(call, seconds, step)` calls
# `call()` every `step` simulated seconds and runs the timers that are due.
SCHEDULER = """
  sched = {}
  C_Timer.After = function(delay, fn) sched[#sched + 1] = { due = now + delay, fn = fn } end
  function runDue()
    local keep = {}
    for _, t in ipairs(sched) do
      if t.due <= now then t.fn() else keep[#keep + 1] = t end
    end
    sched = keep
  end
  function burst(call, seconds, step)
    local t0 = now
    while now < t0 + seconds - 1e-9 do
      now = now + step
      call()
      runDue()
    end
  end
"""


def items_lua(n, first=1):
    return (
        "{"
        + ",".join(
            f'[{1000 + i}] = {{ id = {1000 + i}, name = "Item{i}", q = 2, n = 1, v = {i}, vv = 0 }}'
            for i in range(first, first + n)
        )
        + "}"
    )


# ---------------------------------------------------------------------------------------------------------------------
# 1. TrimOldDaily
# ---------------------------------------------------------------------------------------------------------------------


def test_trim_old_daily_skips_mobs_within_the_limit_and_trims_the_rest():
    lua, ns = start()
    lua.execute(f"""
      local t = time()
      local old = date("%Y-%m-%d", t - 20 * 86400)
      local function mob(key, items)
        return {{ key = key, kind = "mob", npcID = 1, name = key, kills = 5, coin = 50, val = 999, vval = 10,
          zone = "Barrens", last = t, items = items }}
      end
      GoldPerHourDB.daily[old] = {{ mobs = {{
        ["npc:small"] = mob("npc:small", {items_lua(5)}),
        ["npc:exact"] = mob("npc:exact", {items_lua(10)}),
        ["npc:empty"] = mob("npc:empty", {{}}),
        ["npc:big"] = mob("npc:big", {items_lua(30)}),
        ["npc:odd"] = mob("npc:odd", {{ [1] = "junk", [2] = false, [3] = {{ id = 3, name = "Real", q = 1, n = 1, v = 7, vv = 0 }} }}),
      }} }}
      OLD = old
      sortCalls = 0
      realSort = table.sort
      table.sort = function(...) sortCalls = sortCalls + 1; return realSort(...) end
    """)
    dropped = lua.eval("NS.LootTracker.TrimOldDaily()")
    lua.execute("table.sort = realSort")
    assert dropped == 20, dropped  # only the 30-item mob loses rows
    assert lua.eval("sortCalls") == 1, "only the mob above the limit is sorted"

    def count(key):
        return lua.eval(
            f"(function() local n = 0 for _ in pairs(GoldPerHourDB.daily[OLD].mobs['{key}'].items) do n = n + 1 end return n end)()"
        )

    assert count("npc:small") == 5 and count("npc:exact") == 10 and count("npc:empty") == 0
    assert count("npc:big") == 10
    assert lua.eval("GoldPerHourDB.daily[OLD].mobs['npc:big'].itemsTrimmed") is True
    for key in ("npc:small", "npc:exact", "npc:empty", "npc:odd"):
        assert lua.eval(f"GoldPerHourDB.daily[OLD].mobs['{key}'].itemsTrimmed") is None, key
    # the ten most valuable rows survive (v = 21..30)
    assert lua.eval("GoldPerHourDB.daily[OLD].mobs['npc:big'].items[1030] ~= nil")
    assert lua.eval("GoldPerHourDB.daily[OLD].mobs['npc:big'].items[1021] ~= nil")
    assert lua.eval("GoldPerHourDB.daily[OLD].mobs['npc:big'].items[1020] == nil")
    assert lua.eval("GoldPerHourDB.daily[OLD].mobs['npc:odd'].items[3] ~= nil")
    # a second pass finds nothing and sorts nothing
    lua.execute("sortCalls = 0; table.sort = function(...) sortCalls = sortCalls + 1; return realSort(...) end")
    assert lua.eval("NS.LootTracker.TrimOldDaily()") == 0
    lua.execute("table.sort = realSort")
    assert lua.eval("sortCalls") == 0
    print("ok test_trim_old_daily_skips_mobs_within_the_limit_and_trims_the_rest")


# ---------------------------------------------------------------------------------------------------------------------
# 2. Tracker window refresh throttle
# ---------------------------------------------------------------------------------------------------------------------


def seed_live_tiles(lua, mobs, per_mob):
    lua.execute(f"""
      local lt = NS.LootTracker.GetState()
      lt.scope = "live"; lt.view = "grouped"
      for m = 1, {mobs} do
        local items = {{}}
        for i = 1, {per_mob} do
          items[m * 10000 + i] = {{ id = m * 10000 + i, name = "I" .. m .. "_" .. i, q = 2, n = 1, v = i, vv = 0 }}
        end
        lt.live.mobs["mob:" .. m] = {{ key = "mob:" .. m, kind = "mob", npcID = m, name = "Mob" .. m, kills = 1, coin = 0,
          val = 100, vval = 0, zone = "Z", last = time(), items = items }}
      end
      NS.LootTracker.revision = (NS.LootTracker.revision or 0) + 1
    """)


def count_tracker_renders(lua, per_burst_seconds=5, step=0.1):
    lua.execute(SCHEDULER)
    lua.execute("""
      renders = 0
      local ui = NS.LootTrackerUI
      local orig = ui.Refresh
      ui.Refresh = function(...) renders = renders + 1; return orig(...) end
    """)
    lua.execute(f"""
      burst(function()
        NS.LootTracker.revision = NS.LootTracker.revision + 1
        NS.LootTracker.NotifyChanged()
      end, {per_burst_seconds}, {step})
    """)
    return lua.eval("renders")


def test_tracker_event_refresh_is_throttled_to_about_one_second_for_many_tiles():
    lua, ns = start()
    seed_live_tiles(lua, 3, 250)  # 750 tiles
    ns.LootTrackerUI.Show()
    assert lua.eval("NS.LootTrackerUI.lastTiles") == 750
    renders = count_tracker_renders(lua)
    # 5 simulated seconds of one kill per 0.1 s: one render per second, not one per 0.2 s
    assert 3 <= renders <= 7, renders
    print("ok test_tracker_event_refresh_is_throttled_to_about_one_second_for_many_tiles", renders)


def test_tracker_event_refresh_unchanged_for_few_tiles():
    lua, ns = start()
    seed_live_tiles(lua, 2, 10)  # 20 tiles
    ns.LootTrackerUI.Show()
    assert lua.eval("NS.LootTrackerUI.lastTiles") == 20
    renders = count_tracker_renders(lua)
    # unchanged 0.2 s window: a render every 0.2 s over 5 s
    assert 15 <= renders <= 26, renders
    print("ok test_tracker_event_refresh_unchanged_for_few_tiles", renders)


def test_tracker_clicks_still_refresh_immediately_when_heavy():
    lua, ns = start()
    seed_live_tiles(lua, 3, 250)
    ns.LootTrackerUI.Show()
    lua.execute(SCHEDULER)
    lua.execute("""
      renders = 0
      local ui = NS.LootTrackerUI
      local orig = ui.Refresh
      ui.Refresh = function(...) renders = renders + 1; return orig(...) end
      NS.LootTrackerUI.RefreshIfShown()      -- first: runs at once
      now = now + 0.1
      NS.LootTrackerUI.RefreshIfShown()      -- coalesced
      NS.LootTrackerUI.RefreshIfShown(true)  -- a click: at once
    """)
    assert lua.eval("renders") == 2
    print("ok test_tracker_clicks_still_refresh_immediately_when_heavy")


def test_tracker_scope_all_is_throttled_too():
    lua, ns = start()
    seed_live_tiles(lua, 1, 5)
    lua.execute('NS.LootTracker.GetState().scope = "all"')
    ns.LootTrackerUI.Show()
    renders = count_tracker_renders(lua)
    assert 3 <= renders <= 7, renders
    print("ok test_tracker_scope_all_is_throttled_too", renders)


# ---------------------------------------------------------------------------------------------------------------------
# 3. Dashboard refresh throttle
# ---------------------------------------------------------------------------------------------------------------------


def test_refresh_delay_helper():
    lua, ns = start()
    f = ns.StatsUI.EventRefreshDelay
    assert f() == 0.2 and f("7d") == 0.2 and f("today", "live", 20) == 0.2
    assert f("all") == 1 and f(None, "all") == 1 and f(None, None, 501) == 1
    assert f(None, None, 500) == 0.2
    print("ok test_refresh_delay_helper")


def set_upvalue(lua, fn_expr, name, value_lua):
    lua.execute(f"""
      local fn = {fn_expr}
      local i = 1
      while true do
        local n = debug.getupvalue(fn, i)
        if not n then error("no upvalue {name}") end
        if n == "{name}" then debug.setupvalue(fn, i, {value_lua}); break end
        i = i + 1
      end
    """)


def set_period_all(lua):
    """activePeriod is a chunk local of StatsFrame.lua: reach it through the upvalues of the overview renderer."""
    lua.execute("""
      local fn = NS.Stats.Refresh
      local i = 1
      while true do
        local n, v = debug.getupvalue(fn, i)
        if not n then error("no RENDERERS") end
        if n == "RENDERERS" then renderer = v.overview; break end
        i = i + 1
      end
    """)
    set_upvalue(lua, "renderer", "activePeriod", '"all"')


def count_stats_renders(lua):
    lua.execute(SCHEDULER)
    lua.execute("""
      statsRenders = 0
      local orig = NS.Stats.Refresh
      NS.Stats.Refresh = function(...) statsRenders = statsRenders + 1; return orig(...) end
      burst(function() NS.Stats.RefreshIfShown() end, 5, 0.1)
    """)
    return lua.eval("statsRenders")


def test_dashboard_event_refresh_slower_for_period_all():
    lua, ns = start()
    ns.Stats.Show("overview")
    set_period_all(lua)
    renders = count_stats_renders(lua)
    assert 3 <= renders <= 7, renders
    lua2, ns2 = start()
    ns2.Stats.Show("overview")
    light = count_stats_renders(lua2)
    assert 15 <= light <= 26, light  # "7d": unchanged 0.2 s window
    print("ok test_dashboard_event_refresh_slower_for_period_all", renders, light)


def test_dashboard_click_refresh_is_immediate_for_period_all():
    lua, ns = start()
    ns.Stats.Show("overview")
    set_period_all(lua)
    lua.execute(SCHEDULER)
    lua.execute("""
      statsRenders = 0
      local orig = NS.Stats.Refresh
      NS.Stats.Refresh = function(...) statsRenders = statsRenders + 1; return orig(...) end
      NS.Stats.RefreshIfShown()
      now = now + 0.1
      NS.Stats.RefreshIfShown()      -- coalesced
      NS.Stats.RefreshIfShown(true)  -- a click
    """)
    assert lua.eval("statsRenders") == 2
    print("ok test_dashboard_click_refresh_is_immediate_for_period_all")


# ---------------------------------------------------------------------------------------------------------------------
# 4. Aggregate cache eviction
# ---------------------------------------------------------------------------------------------------------------------


def agg_cache_size(lua):
    """Number of live entries: the cache table is an upvalue of Aggregate."""
    lua.execute("""
      aggSize = -1
      local fn = NS.LootTracker.Aggregate
      local i = 1
      while true do
        local n, v = debug.getupvalue(fn, i)
        if not n then break end
        if n == "aggCache" then
          aggSize = 0
          for _ in pairs(v.map) do aggSize = aggSize + 1 end
        end
        i = i + 1
      end
    """)
    return lua.eval("aggSize")


def test_aggregate_cache_drops_stale_entries_on_revision_and_day_change():
    lua, ns = start()
    seed_live_tiles(lua, 2, 3)
    lua.execute("""
      local LT = NS.LootTracker
      LT.Aggregate("live", "mob"); LT.Aggregate("live", "all"); LT.Aggregate("all", "mob"); LT.Aggregate("today", "mob")
    """)
    assert agg_cache_size(lua) == 4
    # cached while nothing changed: same card tables come back
    same = lua.eval("""(function()
      local a = NS.LootTracker.Aggregate("live", "mob")
      local b = NS.LootTracker.Aggregate("live", "mob")
      return a[1] == b[1]
    end)()""")
    assert same is True
    assert agg_cache_size(lua) == 4
    # a new revision: only the entry asked for again stays
    lua.execute('NS.LootTracker.revision = NS.LootTracker.revision + 1; NS.LootTracker.Aggregate("live", "mob")')
    assert agg_cache_size(lua) == 1
    # cutoffs of several days pile up under one revision, and a new day drops them
    lua.execute("""
      local LT = NS.LootTracker
      LT.Aggregate("daily", "mob", "2026-01-01"); LT.Aggregate("daily", "mob", "2026-01-02"); LT.Aggregate("live", "mob")
    """)
    assert agg_cache_size(lua) == 3
    lua.execute("now = now + 86400 * 2; NS.LootTracker.Aggregate('all', 'mob')")
    assert agg_cache_size(lua) == 1
    # results stay correct after the eviction
    assert lua.eval("#NS.LootTracker.Aggregate('live', 'mob')") == 2
    print("ok test_aggregate_cache_drops_stale_entries_on_revision_and_day_change")


def test_aggregate_results_follow_data_changes():
    lua, ns = start()
    seed_live_tiles(lua, 2, 3)
    assert lua.eval("#NS.LootTracker.Aggregate('live', 'mob')") == 2
    seed_live_tiles(lua, 3, 3)
    assert lua.eval("#NS.LootTracker.Aggregate('live', 'mob')") == 3
    print("ok test_aggregate_results_follow_data_changes")


# ---------------------------------------------------------------------------------------------------------------------
# 5. C_Item guards
# ---------------------------------------------------------------------------------------------------------------------


def test_valuation_and_tooltip_survive_a_missing_c_item():
    lua, ns = start()
    lua.execute(f"""
      local db = GoldPerHourDB
      db.gold = db.gold or {{}}; db.coin = db.coin or {{}}; db.items = db.items or {{}}
      db.gold.mining = 5000; db.coin.mining = 0
      db.items.mining = {{ {{ id = 2770, name = "Copper Ore", value = 5000, count = 1 }} }}
      savedCItem = C_Item
      C_Item = nil
      legacyCalls = 0
    """)
    # no C_Item and no legacy global: an uncached item, valued at 0
    lua.execute("savedLegacy = GetItemInfo; GetItemInfo = nil")
    res = lua.eval("{ NS.ItemValue(LINK) }")
    assert res[1] == 0 and res[2] == 0 and res[3] is None and res[4] == "vendor", dict(res)
    # the legacy global stands in when the client has one
    lua.execute("""
      GetItemInfo = function(l) legacyCalls = legacyCalls + 1; return "Thing", l, 1, 1, 1, "Misc", "Junk", 1, "", 1, 250, 15, 0, 0 end
    """)
    res = lua.eval("{ NS.ItemValue(LINK) }")
    assert lua.eval("legacyCalls") == 1
    assert res[2] == 250 or res[1] == 250, dict(res)
    # the HUD tooltip lists the item without an icon instead of erroring
    lua.execute("""
      ttLines = {}
      GameTooltip.AddLine = function(_, t) ttLines[#ttLines + 1] = tostring(t) end
      GameTooltip.AddDoubleLine = function(_, l) ttLines[#ttLines + 1] = tostring(l) end
    """)
    lua.execute("NS.ui.frame.scripts.OnEnter(NS.ui.frame, true)")
    assert any("Copper Ore" in str(x) or "mining" in str(x).lower() for x in lua.eval("ttLines").values()), list(
        lua.eval("ttLines").values()
    )
    # ... and with C_Item back it still works
    lua.execute("C_Item = savedCItem; GetItemInfo = savedLegacy")
    lua.execute("NS.ui.frame.scripts.OnEnter(NS.ui.frame, true)")
    print("ok test_valuation_and_tooltip_survive_a_missing_c_item")


TESTS = [
    test_trim_old_daily_skips_mobs_within_the_limit_and_trims_the_rest,
    test_tracker_event_refresh_is_throttled_to_about_one_second_for_many_tiles,
    test_tracker_event_refresh_unchanged_for_few_tiles,
    test_tracker_clicks_still_refresh_immediately_when_heavy,
    test_tracker_scope_all_is_throttled_too,
    test_refresh_delay_helper,
    test_dashboard_event_refresh_slower_for_period_all,
    test_dashboard_click_refresh_is_immediate_for_period_all,
    test_aggregate_cache_drops_stale_entries_on_revision_and_day_change,
    test_aggregate_results_follow_data_changes,
    test_valuation_and_tooltip_survive_a_missing_c_item,
]

if __name__ == "__main__":
    failed = 0
    for t in TESTS:
        try:
            t()
        except Exception as e:  # noqa: BLE001
            failed += 1
            import traceback

            traceback.print_exc()
            print(f"FAIL {t.__name__}: {type(e).__name__}: {e}")
    print(f"failures: {failed}")
    sys.exit(1 if failed else 0)
