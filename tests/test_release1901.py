# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for release 0.19.1 (UI polish): the HUD tooltip line budget, wrapped hint lines, the dashboard scale
cycler stepping from an off-list value and the shortened labels.

    uv run tests/test_release1901.py

Reuses the stubbed WoW API of test_addon.py.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from test_addon import lua_to_py, load_addon, new_runtime, values  # noqa: E402


def start(locale="enUS"):
    lua = new_runtime(locale)
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua, ns


CATEGORIES = ["herbalism", "mining", "skinning", "fishing", "treasure", "overworld"]


def seed(lua, categories, items_each=20, tooltip_items=None):
    cats = ", ".join(f'"{c}"' for c in categories)
    lua.execute(f"""
      local db = GoldPerHourDB
      db.gold = db.gold or {{}}; db.coin = db.coin or {{}}; db.items = db.items or {{}}
      for ci, cat in ipairs({{ {cats} }}) do
        db.gold[cat] = 100000 * (10 - ci)
        db.coin[cat] = 500
        db.items[cat] = {{}}
        for i = 1, {items_each} do
          db.items[cat][i] = {{ id = ci * 1000 + i, name = cat .. " item " .. i, value = 1000 * (100 - i), count = 1 }}
        end
      end
    """)
    if tooltip_items is not None:
        lua.execute(f"GoldPerHourDB.settings.tooltipItems = {tooltip_items}")


def hud_tooltip(lua):
    """Fill the HUD tooltip; returns (lines, wrap flags of the AddLine calls by text)."""
    lua.execute("""
      ttLines, ttWrap = {}, {}
      GameTooltip.AddLine = function(_, t, r, g, b, wrap)
        ttLines[#ttLines + 1] = tostring(t); ttWrap[tostring(t)] = wrap
      end
      GameTooltip.AddDoubleLine = function(_, l, r) ttLines[#ttLines + 1] = tostring(l) .. " | " .. tostring(r) end
    """)
    lua.execute("NS.ui.frame.scripts.OnEnter(NS.ui.frame, true)")
    lines = [str(x) for x in values(lua_to_py(lua.globals().ttLines))]
    wrap = lua_to_py(lua.globals().ttWrap)
    return lines, wrap


def test_tooltip_line_budget_with_many_categories():
    lua, ns = start()
    seed(lua, CATEGORIES, 20, tooltip_items=30)
    lines, _ = hud_tooltip(lua)
    assert sum("item " in x for x in lines) >= len(CATEGORIES), lines  # every category still lists something
    assert len(lines) <= 45, (len(lines), lines)
    assert len(lines) >= 30, lines  # still a useful tooltip
    # Every category keeps its "+N more" line so nothing is silently hidden.
    assert sum("more" in x for x in lines) == len(CATEGORIES), lines
    print("ok test_tooltip_line_budget_with_many_categories")


def test_tooltip_default_output_is_unchanged_for_few_categories():
    for n in (1, 2, 3):
        lua, ns = start()
        seed(lua, CATEGORIES[:n], 20)  # default tooltipItems = 6
        assert ns.Setting("tooltipItems") == 6
        lines, _ = hud_tooltip(lua)
        shown = [x for x in lines if "item " in x]
        assert len(shown) == 6 * n, (n, len(shown))
        assert sum("more" in x for x in lines) == n, lines
    # 20 items fit when there is a single category: the setting wins, the budget does not cut it.
    lua, ns = start()
    seed(lua, CATEGORIES[:1], 20, tooltip_items=30)
    lines, _ = hud_tooltip(lua)
    assert len([x for x in lines if "item " in x]) == 20, lines
    print("ok test_tooltip_default_output_is_unchanged_for_few_categories")


def test_hud_hint_lines_wrap():
    lua, ns = start()
    seed(lua, CATEGORIES[:1], 2)
    lines, wrap = hud_tooltip(lua)
    for key in ("headlineClickHint",):
        text = str(lua.eval(f"NS.L.{key}"))
        assert wrap.get(text) is True, (key, wrap)
    lua.execute("GoldPerHourDB.settings.hudLocked = false")
    lines, wrap = hud_tooltip(lua)
    assert wrap.get(str(lua.eval("NS.L.hint"))) is True, wrap
    print("ok test_hud_hint_lines_wrap")


def test_rep_hint_and_toast_hint_wrap():
    lua, ns = start()
    lua.execute("""
      ttWrap = {}
      GameTooltip.SetHyperlink = function() end
      GameTooltip.AddLine = function(_, t, r, g, b, wrap) ttWrap[tostring(t)] = wrap end
      GameTooltip.AddDoubleLine = function() end
      SlashCmdList.GOLDPERHOUR("start")
      fire("CHAT_MSG_COMBAT_FACTION_CHANGE", "Reputation with Argent Dawn increased by 500.")
      now = now + 90; tick()
    """)
    lua.execute("local bar = NS.ui.metricBars.rep; bar.scripts.OnEnter(bar)")
    assert lua_to_py(lua.globals().ttWrap).get(str(lua.eval("NS.L.repClickHint"))) is True, lua_to_py(lua.globals().ttWrap)
    lua.execute('NS.OnNotableDrop({ id = 19019, name = "X", quality = 4, count = 1, value = 300000 }, nil)')
    lua.execute("local t = NS.ui.dropToast; t.hovered = false; t.scripts.OnEnter(t)")
    assert lua_to_py(lua.globals().ttWrap).get(str(lua.eval("NS.L.toastHint"))) is True, lua_to_py(lua.globals().ttWrap)
    print("ok test_rep_hint_and_toast_hint_wrap")


def test_session_hints_wrap():
    lua, ns = start()
    lua.execute(
        """
      GoldPerHourDB.history = {
        { id = 1, name = "Run", started = time() - 86400, archived = time() - 86400, elapsed = 3600,
          gold = { loot = 100000 }, items = { loot = { { id = 1, name = "A", quality = 2, count = 1, value = 10 } } } },
      }
      ttWrap = {}
      GameTooltip.SetText = function() end
      GameTooltip.AddLine = function(_, t, r, g, b, wrap) ttWrap[tostring(t)] = wrap end
      GameTooltip.AddDoubleLine = function() end
      NS.Stats.Show("loot", "sessions")
    """
    )
    lua.execute("local row = NS.statsUi.rows[1]; row.entry.onTooltip()")
    wrap = lua_to_py(lua.globals().ttWrap)
    assert wrap.get(str(lua.eval("NS.L.sessionHint"))) is True, wrap
    assert wrap.get(str(lua.eval("NS.L.sessionCompareHint"))) is True, wrap
    print("ok test_session_hints_wrap")


def cycler(lua, key):
    return int(
        lua.eval(
            "(function() for i, c in ipairs(NS.statsUi.settings.cyclerItems) do "
            f"if c.labelKey == '{key}' then return i end end end)()"
        )
    )


def click(lua, idx, button="LeftButton"):
    lua.execute(f"local b = NS.statsUi.settings.cyclerItems[{idx}].btn; b.scripts.OnClick(b, '{button}')")
    return lua.eval("GoldPerHourDB.settings.statsScale")


def test_stats_scale_cycler_steps_from_an_off_list_value():
    lua, ns = start()
    lua.execute("NS.Stats.Show('settings')")
    idx = cycler(lua, "setStatsScale")
    lua.execute("GoldPerHourDB.settings.statsScale = 1.37")
    assert click(lua, idx) == 1.4  # next larger neighbour
    lua.execute("GoldPerHourDB.settings.statsScale = 1.37")
    assert click(lua, idx, "RightButton") == 1.3  # next smaller neighbour
    lua.execute("GoldPerHourDB.settings.statsScale = 1.4")
    assert click(lua, idx) == 0.8  # exact last value wraps
    lua.execute("GoldPerHourDB.settings.statsScale = 1")
    assert click(lua, idx) == 1.1  # on-list values step as before
    print("ok test_stats_scale_cycler_steps_from_an_off_list_value")


def test_short_labels_and_parity():
    en = lua_to_py(load_addon(new_runtime("enUS")).L)
    de = lua_to_py(load_addon(new_runtime("deDE")).L)
    expect_en = {
        "setAhCut": "Deduct 5% AH cut",
        "setVendorFloor": "Vendor price as floor",
        "setTooltipItems": "Tooltip items per category",
        "trackerFeedLiveOnly": "Live kills only",
        "subMobs": "Tracker",
        "subRuns": "Runs",
    }
    expect_de = {
        "setAhCut": "AH-Gebühr (5%) abziehen",
        "setVendorFloor": "Händlerpreis als Untergrenze",
        "setTooltipItems": "Tooltip-Items pro Kategorie",
        "trackerFeedLiveOnly": "Nur Live-Kills",
        "subMobs": "Tracker",
        "subRuns": "Runs",
        "ahCut": "AH-Gebühr",
        "viewSessionGraphs": "Graphen",
        "blizzOptionsBtn": "GoldPerHour-Einstellungen",
    }
    for k, v in expect_en.items():
        assert en[k] == v, (k, en[k])
    for k, v in expect_de.items():
        assert de[k] == v, (k, de[k])
    # The long explanations live in the "?" tooltips.
    assert "vendor price is used whenever it is higher" in en["tipVendorFloor"]
    assert "Händlerpreis gilt" in de["tipVendorFloor"]
    assert "5%" in en["tipAhCut"] and "5%" in de["tipAhCut"]
    assert set(en) == set(de), sorted(set(en) ^ set(de))
    print("ok test_short_labels_and_parity")


def test_footer_reads_well():
    en = lua_to_py(load_addon(new_runtime("enUS")).L)
    footer = en["trackerFeedFooter"] % 12 + " · " + en["trackerFeedLiveOnly"]
    assert footer == "12 recent kills · Live kills only", footer
    print("ok test_footer_reads_well")


if __name__ == "__main__":
    test_tooltip_line_budget_with_many_categories()
    test_tooltip_default_output_is_unchanged_for_few_categories()
    test_hud_hint_lines_wrap()
    test_rep_hint_and_toast_hint_wrap()
    test_session_hints_wrap()
    test_stats_scale_cycler_steps_from_an_off_list_value()
    test_short_labels_and_parity()
    test_footer_reads_well()
    print("all ok")
