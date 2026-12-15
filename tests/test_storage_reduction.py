# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Coverage for the SavedVariables size reductions: trimmed old daily mob items, slim wealth series, no stored
item links in the global tracker, shorter feed, zero-value daily items and junk sessions.

    uv run tests/test_storage_reduction.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import load_addon, new_runtime  # noqa: E402

DAY = 86400


def seeded(seed_lua):
    lua = new_runtime()
    lua.execute(seed_lua)
    lua.globals().NS = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua


def items_lua(n):
    # n items with ascending value 1..n
    return "{" + ",".join(
        f'[{1000 + i}] = {{ id = {1000 + i}, name = "Item{i}", q = 2, n = 1, v = {i}, vv = 0 }}' for i in range(1, n + 1)
    ) + "}"


def test_old_daily_mob_items_trimmed_to_top_ten():
    lua = seeded(f"""
      local t = time()
      local old = date("%Y-%m-%d", t - 20 * 86400)
      local recent = date("%Y-%m-%d", t - 2 * 86400)
      local function mob() return {{ key = "npc:1", kind = "mob", npcID = 1, name = "Boar", kills = 5, coin = 50,
        val = 999, vval = 10, zone = "Barrens", last = t - 100, items = {items_lua(30)} }} end
      GoldPerHourDB = {{ daily = {{
        [old] = {{ mobs = {{ ["npc:1"] = mob() }} }},
        [recent] = {{ mobs = {{ ["npc:1"] = mob() }} }},
      }} }}
      OLD, RECENT = old, recent
    """)
    old = lua.eval("GoldPerHourDB.daily[OLD].mobs['npc:1']")
    recent = lua.eval("GoldPerHourDB.daily[RECENT].mobs['npc:1']")
    n_old = lua.eval("(function() local n = 0 for _ in pairs(GoldPerHourDB.daily[OLD].mobs['npc:1'].items) do n = n + 1 end return n end)()")
    n_recent = lua.eval("(function() local n = 0 for _ in pairs(GoldPerHourDB.daily[RECENT].mobs['npc:1'].items) do n = n + 1 end return n end)()")
    assert n_old == 10, n_old
    assert n_recent == 30, n_recent
    assert old.itemsTrimmed is True
    assert recent.itemsTrimmed is None
    # totals stay exact and the best items survive
    assert old.kills == 5 and old.val == 999 and old.coin == 50
    assert lua.eval("GoldPerHourDB.daily[OLD].mobs['npc:1'].items[1030] ~= nil")
    assert lua.eval("GoldPerHourDB.daily[OLD].mobs['npc:1'].items[1001] == nil")
    print("ok test_old_daily_mob_items_trimmed_to_top_ten")


def test_trim_is_idempotent_and_flag_reaches_aggregate():
    lua = seeded(f"""
      local t = time()
      local old = date("%Y-%m-%d", t - 20 * 86400)
      GoldPerHourDB = {{ daily = {{ [old] = {{ mobs = {{ ["npc:1"] = {{ key = "npc:1", kind = "mob", npcID = 1,
        name = "Boar", kills = 5, coin = 50, val = 99, vval = 0, zone = "Z", last = t, items = {items_lua(12)} }} }} }} }} }}
    """)
    assert lua.eval("NS.LootTracker.TrimOldDaily()") == 0, "a second pass finds nothing left to trim"
    agg = lua.eval("(function() local l = NS.LootTracker.Aggregate('all'); return l[1] and l[1].itemsTrimmed or false end)()")
    assert agg is True, agg
    print("ok test_trim_is_idempotent_and_flag_reaches_aggregate")


def test_account_bank_zero_history_dropped_and_not_grown():
    lua = seeded("""
      accountBankMoney = 0
      local t = time()
      GoldPerHourDB = { wealth = { accountBank = { money = 0, updated = t, history = {
        { t - 400, 0 }, { t - 300, 0 }, { t - 200, 0 }, { t - 100, 0 } } } } }
    """)
    n = lua.eval("#GoldPerHourDB.wealth.accountBank.history")
    assert n == 0, n
    lua.execute("now = now + 700; NS.Wealth.Record('interval')")
    assert lua.eval("#GoldPerHourDB.wealth.accountBank.history") == 0
    print("ok test_account_bank_zero_history_dropped_and_not_grown")


def test_dedupe_flat_keeps_ends_and_changes():
    lua = new_runtime()
    lua.globals().NS = load_addon(lua)
    res = lua.eval("""(function()
      local out = NS.Wealth.DedupeFlat({ {1,0}, {2,0}, {3,5}, {4,5}, {5,5}, {6,5}, {7,9} })
      local s = {}
      for _, p in ipairs(out) do s[#s + 1] = p[1] .. ":" .. p[2] end
      return table.concat(s, ",")
    end)()""")
    assert res == "2:0,3:5,6:5,7:9", res
    print("ok test_dedupe_flat_keeps_ends_and_changes")


def test_login_zero_money_not_charted_as_drop():
    lua = seeded("""
      local t = time()
      GoldPerHourDB = { wealth = { chars = { ["Tester-Realm"] = { name = "Tester", realm = "Realm", money = 500000,
        updated = t - 3600, history = { { t - 7200, 400000 }, { t - 3600, 500000 } } } } } }
    """)
    lua.execute("money = 0; now = now + 120; NS.Wealth.Record('login')")
    last = lua.eval("(function() local h = NS.db.wealth.chars[NS.CharKey()].history; return h[#h][2] end)()")
    assert last != 0, last
    print("ok test_login_zero_money_not_charted_as_drop")


def test_global_items_drop_links_when_id_known():
    lua = seeded("""
      GoldPerHourDB = { global = { chars = { ["A-R"] = { items = { cloth = {
        [1] = { id = 1, link = "|cff1eff00|Hitem:1::::|h[Linen]|h|r", name = "Linen", count = 3, value = 5 },
        Bare = { link = "|Hitem:2|h[Bare]|h", name = "Bare", count = 1, value = 0 } } } } } } }
    """)
    assert lua.eval("GoldPerHourDB.global.chars['A-R'].items.cloth[1].link") is None
    assert lua.eval("GoldPerHourDB.global.chars['A-R'].items.cloth.Bare.link") is not None
    print("ok test_global_items_drop_links_when_id_known")


def test_recent_feed_capped_and_old_events_slimmed():
    lua = seeded("""
      local t = time()
      local recent = {}
      for i = 1, 80 do
        local items = {}
        for j = 1, 8 do items[j] = { id = j, name = "I" .. j, q = 1, n = 1, v = j, vv = 0 } end
        recent[i] = { t = t - 1000 + i, key = "npc:" .. i, kind = "mob", name = "M" .. i, coin = 0, val = 0, vval = 0,
          items = items }
      end
      GoldPerHourDB = { lootTracker = { live = { mobs = {}, recent = recent } } }
    """)
    n = lua.eval("#GoldPerHourDB.lootTracker.live.recent")
    assert n == 50, n
    assert lua.eval("#GoldPerHourDB.lootTracker.live.recent[1].items") == 4
    assert lua.eval("GoldPerHourDB.lootTracker.live.recent[1].items[1].v") == 8, "best items stay"
    assert lua.eval("#GoldPerHourDB.lootTracker.live.recent[50].items") == 8, "newest keep everything"
    print("ok test_recent_feed_capped_and_old_events_slimmed")


def test_old_zero_value_daily_items_dropped():
    lua = seeded("""
      local t = time()
      local old = date("%Y-%m-%d", t - 40 * 86400)
      local fresh = date("%Y-%m-%d", t - 5 * 86400)
      local function items() return {
        [1] = { id = 1, name = "Junk", q = 0, n = 4, v = 0, vv = 0 },
        [2] = { id = 2, name = "Vendor", q = 1, n = 1, v = 0, vv = 30 },
        [3] = { id = 3, name = "Good", q = 3, n = 1, v = 500, vv = 10 } } end
      GoldPerHourDB = { daily = { [old] = { items = items() }, [fresh] = { items = items() } } }
      OLD, FRESH = old, fresh
    """)
    assert lua.eval("GoldPerHourDB.daily[OLD].items[1]") is None
    assert lua.eval("GoldPerHourDB.daily[OLD].items[2] ~= nil and GoldPerHourDB.daily[OLD].items[3] ~= nil")
    assert lua.eval("GoldPerHourDB.daily[FRESH].items[1] ~= nil")
    print("ok test_old_zero_value_daily_items_dropped")


def test_junk_session_not_archived():
    lua = seeded("GoldPerHourDB = { history = {} }")
    lua.execute('SlashCmdList.GOLDPERHOUR("start"); now = now + 3; SlashCmdList.GOLDPERHOUR("stop"); SlashCmdList.GOLDPERHOUR("reset")')
    assert lua.eval("#GoldPerHourDB.history") == 0
    print("ok test_junk_session_not_archived")


if __name__ == "__main__":
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_") and callable(v)]
    failures = 0
    for t in tests:
        try:
            t()
        except Exception as exc:  # noqa: BLE001
            failures += 1
            print(f"FAIL {t.__name__}: {exc!r}")
    print("all ok" if failures == 0 else f"failures: {failures}")
    sys.exit(1 if failures else 0)
