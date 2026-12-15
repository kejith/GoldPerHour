# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for release 0.18: the bag summary (free slots, vendor value of gray items) and the CSV export of the
dashboard tables.

    uv run tests/test_release18.py

Reuses the stubbed WoW API of test_addon.py.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from test_addon import load_addon, lua_to_py, new_runtime, values  # noqa: E402

BAGS = """
  bagCalls = 0
  local function link(id) return "|cff9d9d9d|Hitem:" .. id .. "::::::::20:::::|h[Junk]|h|r" end
  bagData = {
    [0] = { size = 4, family = 0, items = {
      [1] = { itemID = 9901, quality = 0, stack = 3 },       -- gray, 50 copper each
      [2] = { itemID = 2447, quality = 1, stack = 5 },       -- a white herb: not junk
      [3] = { itemID = 9901, quality = 0, stack = 9, noValue = true },  -- flagged without sell value
    } },
    [1] = { size = 6, family = 0, items = {
      [1] = { itemID = 9901, quality = 0, stack = 2 },
      [2] = { itemID = 9999, quality = 0, stack = 1 },       -- item data not loaded yet
    } },
    [2] = { size = 8, family = 1, items = {} },              -- a quiver: neither free nor total
  }
  C_Container = {
    GetContainerNumSlots = function(b) return bagData[b] and bagData[b].size or 0 end,
    GetContainerNumFreeSlots = function(b)
      local d = bagData[b]
      if not d then return 0, 0 end
      local used = 0
      for _ in pairs(d.items) do used = used + 1 end
      return d.size - used, d.family
    end,
    GetContainerItemInfo = function(b, s)
      bagCalls = bagCalls + 1
      local it = bagData[b] and bagData[b].items[s]
      if not it then return nil end
      return { itemID = it.itemID, quality = it.quality, stackCount = it.stack, hasNoValue = it.noValue,
               hyperlink = link(it.itemID) }
    end,
  }
"""


def start():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    lua.execute(BAGS)
    return lua, ns


def tooltip_lines(lua):
    lua.execute("""
      ttLines = {}
      GameTooltip.AddLine = function(_, t) ttLines[#ttLines + 1] = tostring(t) end
      GameTooltip.AddDoubleLine = function(_, l, r) ttLines[#ttLines + 1] = tostring(l) .. " | " .. tostring(r) end
    """)
    lua.execute("NS.ui.frame.scripts.OnEnter(NS.ui.frame, true)")
    return values(lua_to_py(lua.globals().ttLines))


def test_scan_counts_free_slots_and_gray_value():
    lua, ns = start()
    s = lua_to_py(lua.eval("NS.Bags.Scan()"))
    # Bag 0: 1 of 4 free, bag 1: 4 of 6 free; the quiver does not count.
    assert s["free"] == 5 and s["total"] == 10, s
    # 3 x 50 + 2 x 50 = 250 copper; the flagged stack is skipped and the unloaded item is pending, not valued.
    assert s["junkValue"] == 250 and s["junkStacks"] == 2 and s["junkItems"] == 5 and s["pending"] == 1, s
    print("ok test_scan_counts_free_slots_and_gray_value")


def test_scan_survives_missing_api_and_broken_results():
    lua, ns = start()
    lua.execute("C_Container = nil")
    s = lua_to_py(lua.eval("NS.Bags.Scan()"))
    assert s["total"] == 0 and s["junkValue"] == 0
    assert lua.eval("NS.Bags.TooltipLine()") is None
    lua.execute(BAGS)
    lua.execute("C_Container.GetContainerItemInfo = function() error('boom') end")
    s = lua_to_py(lua.eval("NS.Bags.Scan()"))
    assert s["total"] == 10 and s["junkValue"] == 0, s
    lua.execute(BAGS)
    lua.execute("C_Container.GetContainerItemInfo = function() return 'nonsense' end")
    assert lua_to_py(lua.eval("NS.Bags.Scan()"))["junkValue"] == 0
    print("ok test_scan_survives_missing_api_and_broken_results")


def test_cache_ttl_and_invalidation_on_bag_update():
    lua, ns = start()
    lua.execute("NS.Bags.Invalidate()")
    first = lua.eval("NS.Bags.Get()")
    calls = lua.globals().bagCalls
    assert calls > 0
    lua.execute("NS.Bags.Get(); NS.Bags.Get()")
    assert lua.globals().bagCalls == calls, "a cached scan must not touch the bags again"
    # The unloaded item keeps the cache short (3 s), so it is retried soon.
    lua.execute("now = now + 2; NS.Bags.Get()")
    assert lua.globals().bagCalls == calls
    lua.execute("now = now + 2; NS.Bags.Get()")
    assert lua.globals().bagCalls > calls
    # Bag events invalidate at once.
    calls = lua.globals().bagCalls
    lua.execute("bagData[0].items[4] = { itemID = 9901, quality = 0, stack = 1 }")
    lua.execute("NS.Bags.Get()")
    assert lua.globals().bagCalls == calls
    lua.execute('fire("BAG_UPDATE_DELAYED")')
    assert lua.eval("NS.Bags.Get().junkValue") == 300
    # Without pending items the full TTL applies.
    lua.execute("bagData[1].items[2] = nil; fire('BAG_UPDATE_DELAYED'); NS.Bags.Get()")
    calls = lua.globals().bagCalls
    lua.execute("now = now + 9; NS.Bags.Get()")
    assert lua.globals().bagCalls == calls
    lua.execute("now = now + 2; NS.Bags.Get()")
    assert lua.globals().bagCalls > calls
    assert first is not None
    print("ok test_cache_ttl_and_invalidation_on_bag_update")


def test_bag_update_still_runs_the_loot_watches():
    lua, ns = start()
    lua.execute("NS.Bags.Get()")
    lua.execute("watched = 0; local orig = NS.ProcessBagWatches; NS.ProcessBagWatches = function() watched = watched + 1 end")
    lua.execute('fire("BAG_UPDATE_DELAYED")')
    assert lua.globals().watched == 1
    print("ok test_bag_update_still_runs_the_loot_watches")


def test_hud_tooltip_row_only_when_junk_or_low_room():
    lua, ns = start()
    lines = tooltip_lines(lua)
    row = [l for l in lines if l.startswith("Bags | ")]
    assert len(row) == 1, lines
    assert "5 of 10 free" in row[0] and "gray" in row[0] and "(5)" in row[0], row[0]
    # Plenty of room and nothing to sell: no row.
    lua.execute("""
      bagData = { [0] = { size = 16, family = 0, items = {} }, [1] = { size = 16, family = 0, items = {} } }
      fire("BAG_UPDATE_DELAYED")
    """)
    assert not [l for l in tooltip_lines(lua) if l.startswith("Bags | ")]
    # Fewer than five free slots and no junk: the row is back, without a gray part.
    lua.execute("""
      bagData = { [0] = { size = 4, family = 0, items = { [1] = { itemID = 2447, quality = 1, stack = 1 } } } }
      fire("BAG_UPDATE_DELAYED")
    """)
    row = [l for l in tooltip_lines(lua) if l.startswith("Bags | ")]
    assert row == ["Bags | 3 of 4 free"], row
    print("ok test_hud_tooltip_row_only_when_junk_or_low_room")


def test_dashboard_overview_shows_bag_rows():
    lua, ns = start()
    lua.execute(
        "GoldPerHourDB.daily[NS.Ledger.DayKey(time() - 86400)] = { loot = { herbalism = { v = 1000, vv = 10 } } }"
    )
    lua.execute("NS.Stats.Show('overview')")
    texts = []
    for i in range(1, 40):
        row = ns.statsUi.rows[i]
        if row is None or not row.shown:
            break
        texts.append(" | ".join(str(row.cols[c].text) for c in (1, 2, 3, 4) if row.cols[c] is not None))
    free = [t for t in texts if t.startswith("Free bag slots")]
    junk = [t for t in texts if t.startswith("Gray items")]
    assert len(free) == 1 and "5 / 10" in free[0], texts
    assert len(junk) == 1 and "5" in junk[0], texts
    # German strings exist for every new key.
    for key in ("secOverviewBags", "bagsFree", "bagsJunk", "ttBags", "ttBagsFree", "ttBagsJunk"):
        assert lua.eval(f"NS.L.{key}") not in (None, ""), key
    print("ok test_dashboard_overview_shows_bag_rows")


def test_german_keys_are_present():
    lua = new_runtime("deDE")
    ns = load_addon(lua)
    for key in ("secOverviewBags", "bagsFree", "bagsJunk", "ttBags", "ttBagsFree", "ttBagsJunk"):
        assert str(ns.L[key]) not in ("", "None"), key
    assert "Taschen" in str(ns.L["secOverviewBags"]) and "%d" in str(ns.L["ttBagsFree"])
    print("ok test_german_keys_are_present")


# ---------------------------------------------------------------------------------------------------------------------
# CSV


def csv_build(lua, cols_lua, rows_lua, opts="nil"):
    lua.execute(f"csvOut = NS.Csv.Build({cols_lua}, {rows_lua}, {opts})")
    return str(lua.globals().csvOut)


def test_csv_field_quoting_follows_rfc_4180():
    lua, ns = start()
    f = lambda text: str(lua.eval("function(t) return NS.Csv.Field(t) end")(text))  # noqa: E731
    assert f("plain") == "plain"
    assert f("a,b") == '"a,b"'
    assert f('say "hi"') == '"say ""hi"""'
    assert f("two\nlines") == '"two\nlines"'
    assert f("cr\rhere") == '"cr\rhere"'
    assert f("") == ""
    assert f(None) == ""
    assert f(12) == "12"
    assert f("Ä, ö") == '"Ä, ö"'
    print("ok test_csv_field_quoting_follows_rfc_4180")


def test_csv_numbers_are_plain():
    lua, ns = start()
    n = lambda v: lua.eval(f"NS.Csv.Number({v})")  # noqa: E731
    assert str(n(1234567)) == "1234567" and str(n(-5)) == "-5" and str(n(0)) == "0"
    assert str(n(0.5)) == "0.5" and str(n("1/3")) == "0.3333333333"
    assert n("0/0") is None and n("math.huge") is None and n("'x'") is None
    assert str(n(1763400000)) == "1763400000"
    print("ok test_csv_numbers_are_plain")


def test_csv_build_header_rows_and_raw_values():
    lua, ns = start()
    cols = "{ { label = 'Item, name' }, { label = 'Count' }, { label = 'Value' }, { label = 'When' }, { label = 'Rate' } }"
    rows = """{
      { isSection = true, cells = { 'Section', '', '', '', '' } },
      { cells = { '|T134400:15|t |cffffffffWolf "Fang"|r', '12', '|TInterface\\\\Icons\\\\Coin:14|t 1g 20s', '12-14 09:30', '--' },
        sort = { [3] = 12000, [4] = 1765700000, [5] = -1 } },
      { cells = { 'Multi\\nLine', '1,234', '5g', '2026-12-14', '45s' },
        raw = { [3] = 50000 }, sort = { [4] = 1765700000, [5] = 45 } },
      { cells = { 'Fraction', '3', '4c', '-', '~0.50' }, sort = { [5] = 0.5 }, raw = { [4] = false } },
    }"""
    out = csv_build(lua, cols, rows)
    lines = out.split("\n")
    # The "Multi\nLine" field spans two physical lines.
    assert lines[0] == '"Item, name",Count,Value,When,Rate', lines[0]
    # Colour codes and the icon removed, quotes doubled; copper raw; date stays text; the "--" placeholder stays text.
    assert lines[1] == '"Wolf ""Fang""",12,12000,12-14 09:30,--', lines[1]
    assert lines[2] == '"Multi' and lines[3] == 'Line",1234,50000,2026-12-14,45', lines[2:4]
    assert lines[4] == "Fraction,3,4c,-,0.5", lines[4]
    assert len(lines) == 5, lines
    # Line separator option: RFC 4180 uses CRLF.
    crlf = csv_build(lua, "{ { label = 'A' }, { label = 'B' } }", "{ { cells = { '1', 'x' } } }", "{ eol = '\\r\\n' }")
    assert crlf == "A,B\r\n1,x", repr(crlf)
    # No columns and no rows: nothing to write, and nothing breaks.
    assert csv_build(lua, "nil", "nil") == ""
    assert csv_build(lua, "{ { label = 'A' } }", "{}") == "A"
    # A negative raw value (AH cut) keeps its sign; the positive sort key must not override it.
    cut = csv_build(
        lua,
        "{ { label = 'Cut' } }",
        "{ { cells = { '-50c' }, sort = { [1] = 50 }, raw = { [1] = -50 } }, { cells = { '-' }, sort = { [1] = 0 }, raw = { [1] = false } } }",
    )
    assert cut == "Cut\n-50\n-", repr(cut)
    print("ok test_csv_build_header_rows_and_raw_values")


def seed_runs(lua):
    lua.execute("""
      local t = time()
      local day = 86400
      GoldPerHourDB.runs = {
        { instance = "Alpha", started = t - 1 * day, elapsed = 600, total = 100, items = {} },
        { instance = "Bravo, Deep", started = t - 3 * day, elapsed = 900, total = 200, items = {} },
        { instance = "Charlie", started = t - 4 * day, elapsed = 300, total = 300, items = {} },
      }""")


def test_export_follows_sort_and_filter_of_the_table():
    lua, ns = start()
    seed_runs(lua)
    lua.execute("NS.Stats.Show('loot', 'runs')")
    rows = lua_to_py_lines(ns.Stats.ExportCurrentCSV())
    assert rows[0].split(",")[0] == str(ns.L.statsWhen), rows[0]
    # Default order is the table's own (oldest first); duration in seconds, copper total, copper per hour raw.
    assert rows[1].endswith(",Charlie,300,300,3600"), rows[1]
    assert '"Bravo, Deep",900,200,800' in rows[2], rows[2]
    assert rows[3].endswith(",Alpha,600,100,600"), rows[3]
    assert len(rows) == 4
    # Sorting by the duration column (click: descending) changes the export order.
    heads = ns.statsUi.headers
    heads[3].scripts.OnClick(heads[3])
    rows = lua_to_py_lines(ns.Stats.ExportCurrentCSV())
    assert [("Bravo" in rows[1]), ("Alpha" in rows[2]), ("Charlie" in rows[3])] == [True, True, True], rows
    assert lines_head(rows) == str(ns.L.statsWhen)
    # The table filter limits the export to the matching rows; the header stays.
    lua.execute("NS.Stats.tableSearchBox.GetText = function(self) return self.text or '' end")
    box = "NS.Stats.tableSearchBox"
    lua.execute(f"{box}.text = 'charlie'; {box}.scripts.OnTextChanged({box})")
    rows = lua_to_py_lines(ns.Stats.ExportCurrentCSV())
    assert len(rows) == 2 and "Charlie" in rows[1] and ",300,300,3600" in rows[1], rows
    # The popup holds the same text, selected and ready for Ctrl+C.
    modal = ns.Stats.exportModal
    assert str(modal.csv) == "\n".join(rows), modal.csv
    print("ok test_export_follows_sort_and_filter_of_the_table")


def lines_head(rows):
    return rows[0].split(",")[0]


def lua_to_py_lines(text):
    return str(text).split("\n")


def test_export_popup_restores_edited_text():
    lua, ns = start()
    seed_runs(lua)
    lua.execute("NS.Stats.Show('loot', 'runs')")
    csv = str(ns.Stats.ExportCurrentCSV())
    lua.execute("""
      local eb = NS.Stats.exportModal.eb
      eb.cur = 'tampered'
      eb.GetText = function(self) return self.cur end
      eb.SetText = function(self, t) self.cur = t end
      eb.HighlightText = function(self) self.highlighted = true end
      eb.scripts.OnTextChanged(eb, false)
    """)
    assert lua.eval("NS.Stats.exportModal.eb.cur") == "tampered"  # programmatic changes are not touched
    lua.execute("local eb = NS.Stats.exportModal.eb; eb.scripts.OnTextChanged(eb, true)")
    assert str(lua.eval("NS.Stats.exportModal.eb.cur")) == csv
    assert lua.eval("NS.Stats.exportModal.eb.highlighted") is True
    print("ok test_export_popup_restores_edited_text")


def test_sections_are_skipped_and_money_rows_carry_copper():
    lua, ns = start()
    lua.execute(
        "GoldPerHourDB.daily[NS.Ledger.DayKey(time() - 86400)] = { loot = { herbalism = { v = 123456, vv = 10 } } }"
    )
    lua.execute("NS.Stats.Show('overview')")
    out = str(ns.Stats.ExportCurrentCSV()).split("\n")
    assert out[0].startswith(str(ns.L.statsSource)), out[0]
    assert not any(str(ns.L.secOverviewLoot) in l for l in out), out
    assert any("Free bag slots,,5 / 10" in l for l in out), out
    junk = [l for l in out if l.startswith("Gray items")]
    assert junk == ["Gray items (vendor value),5,250,"], junk
    print("ok test_sections_are_skipped_and_money_rows_carry_copper")


if __name__ == "__main__":
    test_scan_counts_free_slots_and_gray_value()
    test_scan_survives_missing_api_and_broken_results()
    test_cache_ttl_and_invalidation_on_bag_update()
    test_bag_update_still_runs_the_loot_watches()
    test_hud_tooltip_row_only_when_junk_or_low_room()
    test_dashboard_overview_shows_bag_rows()
    test_german_keys_are_present()
    test_csv_field_quoting_follows_rfc_4180()
    test_csv_numbers_are_plain()
    test_csv_build_header_rows_and_raw_values()
    test_export_follows_sort_and_filter_of_the_table()
    test_export_popup_restores_edited_text()
    test_sections_are_skipped_and_money_rows_carry_copper()
    print("all ok")
