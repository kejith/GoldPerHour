# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Round 3 tests: the dashboard scale setting (statsScale) and chat-line credit of identical items.

    uv run tests/test_round3_a.py

Reuses the stubbed WoW API of test_addon.py (run under Lua 5.1).
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import test_group_loot_scenarios as G  # noqa: E402
import test_ux_fixes as U  # noqa: E402


# The shared stub frames remember neither scale nor anchor: teach them (on top of the sizes test_ux_fixes remembers).
SCALE_PATCH = r"""
  local meta = getmetatable(UIParent)
  local old = meta.__index
  meta.__index = function(t, k)
    if k == "SetScale" then return function(self, v) rawset(self, "_scale", v) end end
    if k == "GetScale" then return function(self) return rawget(self, "_scale") or 1 end end
    if k == "ClearAllPoints" then return function(self) rawset(self, "_pt", nil) end end
    if k == "SetPoint" then return function(self, p, rel, rp, x, y)
      if type(rel) ~= "table" then rel, rp, x, y = nil, rel, p, nil end
      rawset(self, "_pt", { p, rel, rp, x, y }) end end
    if k == "GetPoint" then return function(self)
      local pt = rawget(self, "_pt")
      if not pt then return nil end
      return pt[1], pt[2], pt[3], pt[4], pt[5] end end
    if k == "GetWidth" then return function(self) return rawget(self, "_w") end end
    if k == "GetHeight" then return function(self) return rawget(self, "_h") end end
    return old(t, k)
  end
"""


def start_scaled(**kw):
    lua, ns = U.start(**kw)
    lua.execute(SCALE_PATCH)
    return lua, ns


# --- dashboard scale ---------------------------------------------------------------------------------------------


def stats_frame(lua):
    lua.execute("NS.Stats.Show('overview')")
    return lua.eval("NS.Stats.GetFrame()")


def test_default_scale_is_one_and_known_to_defaults():
    lua, ns = U.start()
    assert lua.eval("NS.Setting('statsScale')") == 1
    assert lua.eval("NS.Stats.GetScale()") == 1
    print("ok test_default_scale_is_one_and_known_to_defaults")


def test_scale_is_applied_to_the_frame_and_garbage_falls_back():
    lua, ns = start_scaled()
    lua.execute("GoldPerHourDB.settings.statsScale = 1.2")
    lua.execute("NS.Stats.Show('overview')")
    assert abs(lua.eval("NS.Stats.GetFrame():GetScale()") - 1.2) < 1e-9
    for bad, want in (("0.1", 0.8), ("9", 1.4), ("'x'", 1), ("0/0", 1)):
        lua.execute(f"GoldPerHourDB.settings.statsScale = {bad}")
        assert abs(lua.eval("NS.Stats.GetScale()") - want) < 1e-9, (bad, lua.eval("NS.Stats.GetScale()"))
    print("ok test_scale_is_applied_to_the_frame_and_garbage_falls_back")


def test_live_change_rescales_keeps_position_and_clamps_size():
    lua, ns = start_scaled(uiparent=(1400, 900))
    lua.execute("GoldPerHourDB.statsSize = { 1200, 800 }; GoldPerHourDB.statsPos = { 'TOPLEFT', 'TOPLEFT', 100, -50 }")
    lua.execute("NS.Stats.Show('overview')")
    lua.execute("GoldPerHourDB.settings.statsScale = 1.4; NS.ApplyLiveSettings()")
    assert abs(lua.eval("NS.Stats.GetFrame():GetScale()") - 1.4) < 1e-9
    pos = lua.eval("GoldPerHourDB.statsPos")
    # The on-screen offset (offset times scale) is unchanged by the rescale: 100 * 1 == x * 1.4.
    assert abs(float(pos[3]) * 1.4 - 100) < 0.01 and abs(float(pos[4]) * 1.4 + 50) < 0.01, dict(pos)
    # 95% of 1400x900 divided by the scale 1.4 limits the size in the window's own units (950 x 610).
    w, h = lua.eval("NS.Stats.GetFrame():GetWidth()"), lua.eval("NS.Stats.GetFrame():GetHeight()")
    assert w * 1.4 <= 1400 * 0.95 + 1 and h * 1.4 <= 900 * 0.95 + 1, (w, h)
    assert w < 1200 and h < 800, (w, h)
    assert w >= 740 and h >= 500, (w, h)
    print("ok test_live_change_rescales_keeps_position_and_clamps_size")


def test_scale_setting_is_validated_for_app_requests():
    for sent, want in (("3", 1.4), ("0.2", 0.8), ("1.1", 1.1)):
        lua = U.new_runtime()
        lua.execute(U.PATCH)
        U.load_addon(lua, request="{ id = 77, settings = { statsScale = %s } }" % sent)
        lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
        got = lua.eval("GoldPerHourDB.settings.statsScale")
        assert abs(got - want) < 1e-9, (sent, got)
    print("ok test_scale_setting_is_validated_for_app_requests")


def test_settings_page_has_a_dashboard_scale_row_in_both_languages():
    for locale, label in (("enUS", "Dashboard scale"), ("deDE", "Dashboard-Skalierung")):
        lua, ns = U.start(locale)
        assert str(ns.L.setStatsScale) == label, ns.L.setStatsScale
        assert ns.L.tipStatsScale
    print("ok test_settings_page_has_a_dashboard_scale_row_in_both_languages")


# --- chat lines for identical items ------------------------------------------------------------------------------


def test_identical_chat_only_items_each_count_at_any_gap():
    # Master loot hands the player the same item twice without a loot window: two lines, two items.
    for group in (False, True):
        for gap in (0, 0.3, 2, 5, 8):
            lua = G.runtime(group=group, bag=0)
            lua.execute("bag[2770]=1; fire('CHAT_MSG_LOOT', mine(ORE_LINK))")
            if gap:
                lua.execute(f"now = now + {gap}")
            lua.execute("bag[2770]=2; fire('CHAT_MSG_LOOT', mine(ORE_LINK))")
            G.settle(lua, 8)
            assert G.counts(lua) == (2, 2), (group, gap, G.counts(lua))
    print("ok test_identical_chat_only_items_each_count_at_any_gap")


def test_three_identical_chat_only_items_count_three():
    lua = G.runtime(group=True, bag=0)
    for i in range(3):
        lua.execute(f"bag[2770]={i + 1}; fire('CHAT_MSG_LOOT', mine(ORE_LINK)); now = now + 1; flushTimers()")
    G.settle(lua, 8)
    assert G.counts(lua) == (3, 3), G.counts(lua)
    print("ok test_three_identical_chat_only_items_count_three")


def test_slot_item_plus_chat_only_item_of_the_same_kind_count_twice_in_either_order():
    # One item from a window slot and one master-loot item (own line, no slot): the lines may come before or after
    # the slot clears.
    scripts = {
        "slot_first": "fire('LOOT_SLOT_CLEARED', 1); bag[2770]=1; fire('CHAT_MSG_LOOT', mine(ORE_LINK)); "
        "bag[2770]=2; fire('CHAT_MSG_LOOT', mine(ORE_LINK))",
        "line_first": "bag[2770]=1; fire('CHAT_MSG_LOOT', mine(ORE_LINK)); fire('LOOT_SLOT_CLEARED', 1); "
        "bag[2770]=2; fire('CHAT_MSG_LOOT', mine(ORE_LINK))",
    }
    for order, script in scripts.items():
        for group in (False, True):
            lua = G.runtime(group=group, bag=0)
            G.open_loot(lua, [("ORE_LINK", 1, G.MOB)])
            lua.execute(script + "; closeLoot()")
            G.settle(lua, 8)
            assert G.counts(lua) == (2, 2), (order, group, G.counts(lua))
    print("ok test_slot_item_plus_chat_only_item_of_the_same_kind_count_twice_in_either_order")


def test_two_identical_window_slots_both_mine_count_twice():
    for group in (False, True):
        lua = G.runtime(group=group, bag=0)
        G.open_loot(lua, [("ORE_LINK", 1, G.MOB), ("ORE_LINK", 1, G.MOB)])
        lua.execute(
            "fire('LOOT_SLOT_CLEARED', 1); fire('LOOT_SLOT_CLEARED', 2); bag[2770]=2; "
            "fire('CHAT_MSG_LOOT', mine(ORE_LINK)); fire('CHAT_MSG_LOOT', mine(ORE_LINK)); "
            "fire('BAG_UPDATE_DELAYED'); closeLoot()"
        )
        G.settle(lua, 8)
        assert G.counts(lua) == (2, 2), (group, G.counts(lua))
    print("ok test_two_identical_window_slots_both_mine_count_twice")


def test_scale_change_while_unbuilt_keeps_the_window_in_place():
    lua, ns = start_scaled(uiparent=(1400, 900))
    lua.execute("GoldPerHourDB.statsPos = { 'TOPLEFT', 'TOPLEFT', 100, -50 }")
    lua.execute("GoldPerHourDB.settings.statsScale = 1.4; NS.ApplyLiveSettings()")  # frame not built yet
    lua.execute("NS.Stats.Show('overview')")
    pt = [lua.eval(f"(select({i}, NS.Stats.GetFrame():GetPoint()))") for i in (4, 5)]
    assert abs(pt[0] * 1.4 - 100) < 0.01 and abs(pt[1] * 1.4 + 50) < 0.01, pt
    # saved again: the scale is stored with the offsets
    lua.execute("local f = NS.Stats.GetFrame(); f.scripts.OnDragStop(f)")
    assert abs(lua.eval("GoldPerHourDB.statsPos[5]") - 1.4) < 1e-9
    print("ok test_scale_change_while_unbuilt_keeps_the_window_in_place")


def test_scale_is_capped_so_the_minimum_size_fits_a_small_screen():
    lua, ns = start_scaled(uiparent=(1024, 768))
    lua.execute("GoldPerHourDB.settings.statsScale = 1.4")
    cap = lua.eval("NS.Stats.GetScale()")
    assert cap < 1.4 and 740 * cap <= 1024 * 0.95 + 1e-6 and 500 * cap <= 768 * 0.95 + 1e-6, cap
    lua2, _ = start_scaled(uiparent=(1920, 1080))
    lua2.execute("GoldPerHourDB.settings.statsScale = 1.4")
    assert abs(lua2.eval("NS.Stats.GetScale()") - 1.4) < 1e-9
    print("ok test_scale_is_capped_so_the_minimum_size_fits_a_small_screen")


def test_grip_reset_uses_the_clamped_default_size():
    lua, ns = start_scaled(uiparent=(1366, 768))
    lua.execute("GoldPerHourDB.settings.statsScale = 1.4")
    lua.execute("NS.Stats.Show('overview')")
    lua.execute("local g = NS.Stats.GetFrame().grip; g.scripts.OnClick(g)")
    h = lua.eval("NS.Stats.GetFrame():GetHeight()")
    assert h * lua.eval("NS.Stats.GetScale()") <= 768 * 0.95 + 1e-6, h
    print("ok test_grip_reset_uses_the_clamped_default_size")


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
