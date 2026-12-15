# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for release 0.21.0: the bag space warning (ns.Bags.CheckWarn, setting bagWarnSlots), the character
comparison (ns.CharCompare.Build and the Overview "Characters" view) and /gph report (ns.Report).

    uv run tests/test_release21.py

Reuses the stubbed WoW API of test_addon.py. All data is synthetic.
"""

import calendar
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import load_addon, lua_to_py, new_runtime, printed  # noqa: E402

BAGS = """
  bagCalls = 0
  playedSounds = {}
  PlaySound = function(kit, ch) playedSounds[#playedSounds + 1] = kit end
  local function link(id) return "|cff9d9d9d|Hitem:" .. id .. "::::::::20:::::|h[Junk]|h|r" end
  -- One 10 slot bag; fill(n) leaves n slots free (the used ones are white items, junk() adds gray stacks).
  bagData = { [0] = { size = 10, family = 0, items = {} } }
  function fill(free, junkStacks)
    local items = {}
    for i = 1, 10 - free do
      if i <= (junkStacks or 0) then
        items[i] = { itemID = 9901, quality = 0, stack = 3 }
      else
        items[i] = { itemID = 2447, quality = 1, stack = 1 }
      end
    end
    bagData[0].items = items
  end
  C_Container = {
    GetContainerNumSlots = function(b) return bagData[b] and bagData[b].size or 0 end,
    GetContainerNumFreeSlots = function(b)
      bagCalls = bagCalls + 1
      local d = bagData[b]
      if not d then return 0, 0 end
      local used = 0
      for _ in pairs(d.items) do used = used + 1 end
      return d.size - used, d.family
    end,
    GetContainerItemInfo = function(b, s)
      local it = bagData[b] and bagData[b].items[s]
      if not it then return nil end
      return { itemID = it.itemID, quality = it.quality, stackCount = it.stack, hyperlink = link(it.itemID) }
    end,
  }
"""


def fresh(seed=None, locale="enUS", request=None):
    lua = new_runtime(locale)
    if seed:
        lua.execute(seed)
    ns = load_addon(lua, request)
    lua.globals().NS = ns
    lua.execute("printed = {}")
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    lua.execute(BAGS)
    return lua, ns


def cmd(lua, text):
    lua.execute("printed = {}")
    lua.execute(f'SlashCmdList.GOLDPERHOUR("{text}")')
    return printed(lua)


def plain(text):
    """Chat line without colour codes and the addon prefix. The stubbed ns.Money prints plain copper numbers."""
    return re.sub(r"\|c[0-9a-fA-F]{8}|\|r|\|T.*?\|t", "", str(text)).replace("GoldPerHour: ", "", 1)


def bag_event(lua, free, junk=0):
    """Sets the bags to `free` free slots and fires the bag event; returns the chat lines it printed."""
    lua.execute(f"fill({free}, {junk}); printed = {{}}")
    lua.execute('fire("BAG_UPDATE_DELAYED")')
    return [plain(x) for x in printed(lua) if "Bags" in plain(x) or "bag" in plain(x).lower()]


# --------------------------------------------------------------------------------------------------------------
# A: bag space warning
# --------------------------------------------------------------------------------------------------------------
def test_off_for_existing_saves_on_for_new_installs_and_does_nothing_when_off():
    lua, ns = fresh("GoldPerHourDB = { elapsed = 1, settings = {} }")
    assert ns.Setting("bagWarnSlots") == 0
    lua.execute("fill(9); bagCalls = 0")
    assert lua.eval("NS.Bags.CheckWarn()") is False
    lines = bag_event(lua, 1)
    lines += bag_event(lua, 0)
    assert lines == [], lines
    assert lua.eval("NS.Bags.CheckWarn()") is False
    assert lua.globals().playedSounds is not None and len(lua_to_py(lua.globals().playedSounds)) == 0
    lua2, ns2 = fresh()  # an empty save is a new install
    assert ns2.Setting("bagWarnSlots") == 3
    assert lua_to_py(ns2.SETTING_RANGES)["bagWarnSlots"] == [0, 30]
    assert lua_to_py(ns2.Bags.WARN_CHOICES) == [0, 2, 3, 5, 10]
    print("ok test_off_for_existing_saves_on_for_new_installs_and_does_nothing_when_off")


def test_off_costs_no_container_calls():
    lua, ns = fresh("GoldPerHourDB = { elapsed = 1, settings = {} }")
    lua.execute("fill(2); bagCalls = 0")
    for _ in range(5):
        lua.execute("NS.Bags.CheckWarn()")
    assert lua.globals().bagCalls == 0
    print("ok test_off_costs_no_container_calls")


def test_edge_trigger_warns_once_and_plays_the_alert_sound():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.settings.bagWarnSlots = 3; now = now + 100")
    # The first check only records the state (no warning at login with nearly full bags).
    assert bag_event(lua, 8) == []
    assert bag_event(lua, 5) == []
    assert bag_event(lua, 4) == []
    lines = bag_event(lua, 3)
    assert lines == ["Bags almost full: 3 free slots"], lines
    assert len(lua_to_py(lua.globals().playedSounds)) == 1
    # Lower still: the edge is spent, no second line however often the bags change.
    lua.execute("now = now + 5")
    assert bag_event(lua, 2) == [] and bag_event(lua, 1) == [] and bag_event(lua, 0) == []
    assert len(lua_to_py(lua.globals().playedSounds)) == 1
    print("ok test_edge_trigger_warns_once_and_plays_the_alert_sound")


def test_sound_follows_the_existing_sound_setting():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.settings.bagWarnSlots = 3; GoldPerHourDB.settings.dropAlertSound = false; now = now + 100")
    bag_event(lua, 8)
    assert len(bag_event(lua, 3)) == 1
    assert len(lua_to_py(lua.globals().playedSounds)) == 0
    print("ok test_sound_follows_the_existing_sound_setting")


def test_first_check_with_low_bags_is_silent_and_waits_for_a_rise():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.settings.bagWarnSlots = 3; now = now + 100")
    assert bag_event(lua, 1) == []  # first state: low, only recorded
    assert bag_event(lua, 0) == []
    lua.execute("now = now + 100")
    assert bag_event(lua, 5) == []  # re-armed by the rise
    assert len(bag_event(lua, 2)) == 1
    print("ok test_first_check_with_low_bags_is_silent_and_waits_for_a_rise")


def test_rearm_needs_free_slots_above_threshold_plus_one():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.settings.bagWarnSlots = 3; now = now + 100")
    bag_event(lua, 8)
    assert len(bag_event(lua, 3)) == 1
    lua.execute("now = now + 100")
    # 4 is above the threshold but not above threshold + 1: flapping around the edge stays quiet.
    assert bag_event(lua, 4) == [] and bag_event(lua, 3) == [] and bag_event(lua, 4) == [] and bag_event(lua, 2) == []
    assert bag_event(lua, 5) == []  # now above threshold + 1: armed again
    lines = bag_event(lua, 3)
    assert lines == ["Bags almost full: 3 free slots"], lines
    print("ok test_rearm_needs_free_slots_above_threshold_plus_one")


def test_rate_limit_once_per_60_seconds_and_late_report_while_still_low():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.settings.bagWarnSlots = 3; now = now + 100")
    bag_event(lua, 8)
    assert len(bag_event(lua, 3)) == 1
    # Bags empty out and fill again within a minute: the second edge is suppressed.
    lua.execute("now = now + 10")
    assert bag_event(lua, 8) == []
    lua.execute("now = now + 10")
    assert bag_event(lua, 2) == []
    # The next bag event after the cooldown, bags still low, reports it (the edge was not consumed).
    lua.execute("now = now + 45")  # 65 s after the first line
    assert bag_event(lua, 2) == ["Bags almost full: 2 free slots"]
    print("ok test_rate_limit_once_per_60_seconds_and_late_report_while_still_low")


def test_rate_limit_boundary():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.settings.bagWarnSlots = 3; now = now + 100")
    bag_event(lua, 8)
    assert len(bag_event(lua, 3)) == 1
    lua.execute("now = now + 20")
    bag_event(lua, 8)
    lua.execute("now = now + 20")
    assert bag_event(lua, 2) == []  # 40 s after the first line: suppressed, still armed
    lua.execute("now = now + 19")
    assert bag_event(lua, 2) == []  # 59 s: still inside the cooldown
    lua.execute("now = now + 1")
    lines = bag_event(lua, 2)  # 60 s: allowed
    assert lines == ["Bags almost full: 2 free slots"], lines
    lua.execute("now = now + 1")
    assert bag_event(lua, 1) == []  # and only once
    print("ok test_rate_limit_boundary")


def test_vendor_visit_rearms_at_once():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.settings.bagWarnSlots = 3; now = now + 100")
    bag_event(lua, 8)
    assert len(bag_event(lua, 2)) == 1
    lua.execute("now = now + 100")
    # Selling one stack frees only one slot (3 -> not above the threshold), then the merchant closes with 4 free.
    assert bag_event(lua, 3) == []
    assert bag_event(lua, 4) == []
    lua.execute('fire("MERCHANT_CLOSED")')
    lua.execute("now = now + 100")
    assert len(bag_event(lua, 3)) == 1
    # Closing the merchant with the bags still low neither warns nor re-arms.
    lua.execute("now = now + 100; fill(2); printed = {}")
    lua.execute('fire("MERCHANT_CLOSED")')
    assert [x for x in printed(lua) if "Bags" in x] == []
    lua.execute("now = now + 100")
    assert bag_event(lua, 1) == []
    print("ok test_vendor_visit_rearms_at_once")


def test_gray_value_text_and_wording():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.settings.bagWarnSlots = 3; now = now + 100")
    bag_event(lua, 8)
    # Three gray stacks of 3 at 50 copper: 450 copper.
    lines = bag_event(lua, 2, 3)
    assert lines == ["Bags almost full: 2 free slots, gray items worth 450"], lines
    lua.execute("now = now + 100")
    bag_event(lua, 8)
    assert bag_event(lua, 1, 0) == ["Bags almost full: 1 free slot"]
    lua.execute("now = now + 100")
    bag_event(lua, 8)
    assert bag_event(lua, 0, 1) == ["Bags full: no free slots, gray items worth 150"]
    text = plain(lua.eval("NS.Bags.WarnText(2, 32000)"))
    assert text == "Bags almost full: 2 free slots, gray items worth 32000", text
    print("ok test_gray_value_text_and_wording")


def test_german_text():
    lua, ns = fresh(locale="deDE")
    assert plain(lua.eval("NS.Bags.WarnText(2, 32000)")) == "Taschen fast voll: noch 2 freie Plätze, graue Items im Wert von 32000"
    assert plain(lua.eval("NS.Bags.WarnText(1, 0)")) == "Taschen fast voll: noch 1 freier Platz"
    assert plain(lua.eval("NS.Bags.WarnText(0, 0)")) == "Taschen voll: keine freien Plätze"
    print("ok test_german_text")


def test_survives_missing_or_broken_bag_api():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.settings.bagWarnSlots = 3")
    lua.execute("C_Container = nil")
    assert lua.eval("NS.Bags.CheckWarn()") is False
    lua.execute('fire("BAG_UPDATE_DELAYED")')
    lua.execute(BAGS)
    lua.execute("C_Container.GetContainerNumFreeSlots = function() error('boom') end")
    assert lua.eval("NS.Bags.CheckWarn()") is False
    lua.execute("C_Container.GetContainerNumFreeSlots = function() return 'x', 0 end")
    assert lua.eval("NS.Bags.CheckWarn()") is False
    # Bags that are not loaded yet (no slots) do not record a baseline: the first real check does.
    lua.execute(BAGS)
    lua.execute("bagData[0].size = 0")
    assert lua.eval("NS.Bags.CheckWarn()") is False
    lua.execute("bagData[0].size = 10; fill(1); now = now + 100")
    assert bag_event(lua, 1) == []  # first real check: recorded, silent
    # A failing print inside the warning must not break the event handler (the check is pcall-protected).
    lua.execute("fill(8); fire('BAG_UPDATE_DELAYED'); now = now + 100; NS.Print = function() error('boom') end; fill(2)")
    lua.execute('fire("BAG_UPDATE_DELAYED")')
    print("ok test_survives_missing_or_broken_bag_api")


def test_bag_event_still_runs_the_loot_watches_and_invalidates():
    lua, ns = fresh()
    lua.execute("GoldPerHourDB.settings.bagWarnSlots = 3")
    lua.execute("watched = 0; local orig = NS.ProcessBagWatches; NS.ProcessBagWatches = function() watched = watched + 1 end")
    lua.execute('fire("BAG_UPDATE_DELAYED")')
    assert lua.globals().watched == 1
    print("ok test_bag_event_still_runs_the_loot_watches_and_invalidates")


def test_setting_clamps_defaults_and_settings_page():
    lua, ns = fresh("GoldPerHourDB = { elapsed = 1, settings = { bagWarnSlots = 5e9 } }")
    assert ns.Setting("bagWarnSlots") == 30
    lua, ns = fresh("GoldPerHourDB = { elapsed = 1, settings = { bagWarnSlots = 'x' } }")
    assert ns.Setting("bagWarnSlots") == 0
    lua, ns = fresh("GoldPerHourDB = { elapsed = 1, settings = { bagWarnSlots = -3 } }")
    assert ns.Setting("bagWarnSlots") == 0
    lua, ns = fresh(request="{ id = 5, settings = { bagWarnSlots = 2.7 } }")
    assert ns.Setting("bagWarnSlots") == 2
    lua, ns = fresh(request="{ id = 5, settings = { bagWarnSlots = 999 } }")
    assert ns.Setting("bagWarnSlots") == 30
    lua, ns = fresh(request="{ id = 5, settings = { bagWarnSlots = -4 } }")
    assert ns.Setting("bagWarnSlots") == 0
    lua, ns = fresh(request="{ id = 5, settings = { bagWarnSlots = 'many' } }")
    assert ns.Setting("bagWarnSlots") == 3  # a wrong type is ignored: the new-install value stays
    lua.globals().SlashCmdList.GOLDPERHOUR("settings")  # the page builds with the new cycler
    en = lua_to_py(ns.L)
    assert en["setBagWarn"] == "Bag space warning" and en["optBagSlots"] == "at %d free"
    print("ok test_setting_clamps_defaults_and_settings_page")


# --------------------------------------------------------------------------------------------------------------
# B: character comparison
# --------------------------------------------------------------------------------------------------------------
CHARS = """
  DAYS = {}
  function day(back) return date("%Y-%m-%d", time() - back * 86400) end
  INPUT = {
    wealth = {
      ["Alpha-Realm"] = { name = "Alpha", realm = "Realm", class = "MAGE", money = 500000 },
      ["Beta-Realm"] = { name = "Beta", realm = "Realm", class = "ROGUE", money = 90000 },
    },
    global = {
      ["Alpha-Realm"] = { elapsed = 7200, gold = { loot = 100000, herb = 44000 } },   -- 144000 / 2 h = 72000/h
      ["Beta-Realm"] = { elapsed = 30, gold = { loot = 900 } },                      -- too little time for a rate
      ["Gamma-Other"] = { elapsed = 3600, gold = { loot = 400000 } },                -- no wealth entry: 400000/h
      ["Ghost-Realm"] = { elapsed = 0, gold = {} },                                  -- created by a lookup, empty
    },
    daily = {
      [day(0)] = { chars = { ["Alpha-Realm"] = 30000, ["Beta-Realm"] = 1000 } },
      [day(3)] = { chars = { ["Alpha-Realm"] = 20000, ["Gamma-Other"] = 5000 } },
      [day(20)] = { chars = { ["Alpha-Realm"] = 7000, ["Beta-Realm"] = 3000 } },
    },
  }
"""


def start_chars():
    lua, ns = fresh()
    lua.execute(CHARS)
    return lua, ns


def rows_of(lua):
    return {r["key"]: r for r in lua_to_py(lua.eval("CMP.rows"))}


def build_chars(lua, opts="{}"):
    lua.execute(f"CMP = NS.CharCompare.Build(INPUT, {opts})")
    return lua_to_py(lua.globals().CMP)


def test_compare_rows_totals_and_period_filter():
    lua, ns = start_chars()
    res = build_chars(lua, "{ current = 'Beta-Realm' }")
    rows = rows_of(lua)
    assert res["count"] == 3 and res["ok"] is True, res["count"]
    assert set(rows) == {"Alpha-Realm", "Beta-Realm", "Gamma-Other"}  # the empty tracker entry is no character
    a, b, g = rows["Alpha-Realm"], rows["Beta-Realm"], rows["Gamma-Other"]
    assert a["loot"] == 57000 and b["loot"] == 4000 and g["loot"] == 5000, (a, b, g)  # all saved days
    assert a["money"] == 500000 and g["money"] == 0 and g["name"] == "Gamma" and g["realm"] == "Other"
    assert a["elapsed"] == 7200 and a["gold"] == 144000 and abs(a["gph"] - 72000) < 1e-9
    assert b.get("gph") is None, b  # 30 s of tracked time: no rate
    assert abs(g["gph"] - 400000) < 1e-9 and a["class"] == "MAGE"
    assert b["current"] is True and a["current"] is False
    assert res["loot"] == 66000 and res["money"] == 590000 and res["elapsed"] == 10830
    assert res["best"] == "Gamma-Other"  # best gph with enough time; Beta has too little to count
    # Rows come sorted by loot, then by wallet.
    assert [r["key"] for r in lua_to_py(lua.eval("CMP.rows"))] == ["Alpha-Realm", "Gamma-Other", "Beta-Realm"]
    # The period filter only moves the loot column: the first day of the period is inclusive.
    res = build_chars(lua, "{ fromDay = day(3) }")
    rows = rows_of(lua)
    assert rows["Alpha-Realm"]["loot"] == 50000 and rows["Beta-Realm"]["loot"] == 1000 and rows["Gamma-Other"]["loot"] == 5000
    res = build_chars(lua, "{ fromDay = day(0) }")
    rows = rows_of(lua)
    assert rows["Alpha-Realm"]["loot"] == 30000 and rows["Gamma-Other"]["loot"] == 0
    assert rows["Alpha-Realm"]["elapsed"] == 7200  # time and gold/h are totals, whatever the period
    print("ok test_compare_rows_totals_and_period_filter")


def test_compare_empty_state_and_best_rule():
    lua, ns = start_chars()
    lua.execute("INPUT.wealth['Beta-Realm'] = nil; INPUT.global['Gamma-Other'] = nil; INPUT.global['Beta-Realm'] = nil")
    res = build_chars(lua)
    assert res["count"] == 1 and res["ok"] is False
    # A character below 10 minutes of tracked time is never the best, however high its rate.
    lua.execute("INPUT.global['Gamma-Other'] = { elapsed = 599, gold = { loot = 999999 } }")
    res = build_chars(lua)
    assert res["count"] == 2 and res["ok"] is True and res["best"] == "Alpha-Realm"
    assert abs(rows_of(lua)["Gamma-Other"]["gph"] - 999999 / 599 * 3600) < 1e-6  # the rate is shown, only the mark is withheld
    print("ok test_compare_empty_state_and_best_rule")


def test_compare_survives_bad_data_and_custom_elapsed():
    lua, ns = start_chars()
    res = lua_to_py(lua.eval("NS.CharCompare.Build(nil, nil)"))
    assert res["count"] == 0 and res["ok"] is False
    lua.execute("""
      INPUT.wealth['Bad-Realm'] = { name = 5, money = 'lots' }
      INPUT.wealth['Nan-Realm'] = { money = 0/0, name = 'Nan' }
      INPUT.global['Worse-Realm'] = { elapsed = 'x', gold = 'y' }
      INPUT.daily['junk'] = 5
      INPUT.daily[day(1)] = { chars = { ['Alpha-Realm'] = 'many', ['Beta-Realm'] = -5, ['Gamma-Other'] = 1/0 } }
      INPUT.daily[day(2)] = { chars = 'x' }
    """)
    res = build_chars(lua)
    assert res["count"] >= 3
    rows = rows_of(lua)
    assert rows["Alpha-Realm"]["loot"] == 57000, rows["Alpha-Realm"]  # junk adds nothing
    assert rows["Nan-Realm"]["money"] == 0
    # An injected elapsed function (the live tracker adds the running part) replaces the saved value.
    build_chars(lua, "{ elapsed = function(key, g) return key == 'Alpha-Realm' and 3600 or g.elapsed end }")
    rows = rows_of(lua)
    assert rows["Alpha-Realm"]["elapsed"] == 3600 and abs(rows["Alpha-Realm"]["gph"] - 144000) < 1e-9
    print("ok test_compare_survives_bad_data_and_custom_elapsed")


def test_dashboard_characters_view_rows_csv_toggle_and_empty_state():
    lua, ns = fresh()
    lua.execute("""
      local d = GoldPerHourDB
      local today = date("%Y-%m-%d", time())
      d.wealth.chars = {
        ["Alpha-Realm"] = { name = "Alpha", realm = "Realm", class = "MAGE", money = 500000, history = {} },
        ["Beta-Realm"] = { name = "Beta", realm = "Realm", class = "ROGUE", money = 90000, history = {} },
      }
      d.global.chars = {
        ["Alpha-Realm"] = { elapsed = 7200, gold = { loot = 144000 } },
        ["Beta-Realm"] = { elapsed = 1200, gold = { loot = 12000 } },
      }
      d.daily[today] = { loot = { loot = { v = 31000 } }, chars = { ["Alpha-Realm"] = 30000, ["Beta-Realm"] = 1000 } }
    """)
    lua.execute("NS.Stats.Show('overview')")
    hdr = [str(ns.statsUi.headers[c].fs.text) for c in range(1, 5)]
    assert hdr[0] == "Source", hdr
    btn = ns.statsUi.runsBar.aggBtn
    assert ns.statsUi.runsBar.shown is True and str(btn.label.text) == "Characters"
    btn.scripts.OnClick(btn)
    hdr = [str(ns.statsUi.headers[c].fs.text) for c in range(1, 6)]
    assert hdr == ["Character", "Gold", "Loot", "Total time", "Total gold/h"], hdr
    assert str(btn.label.text) == "Sources"

    def cells(i):
        r = ns.statsUi.rows[i]
        return [plain(r.cols[c].text) if r.cols[c] is not None else "" for c in range(1, 6)]

    first, second = cells(1), cells(2)
    assert first[0].startswith("Alpha") and second[0].startswith("Beta"), (first, second)
    assert first[3] == "2h 00m" or "2h" in first[3], first
    assert first[4].strip() == "72000", first  # 144000 copper in 2 hours
    assert str(ns.statsUi.kpis[1].value.text) == "2"
    assert "Beta" in plain(ns.statsUi.kpis[2].value.text) or "Alpha" in plain(ns.statsUi.kpis[2].value.text)
    csv = str(ns.Stats.ExportCurrentCSV()).split("\n")
    assert csv[0] == "Character,Gold,Loot,Total time,Total gold/h", csv[0]
    assert csv[1].startswith("Alpha - Realm,500000,30000,7200,72000"), csv[1]
    assert csv[2].startswith("Beta - Realm,90000,1000,1200,36000"), csv[2]
    # Back to the sources view.
    btn.scripts.OnClick(btn)
    hdr = [str(ns.statsUi.headers[c].fs.text) for c in range(1, 5)]
    assert hdr[0] == "Source" and str(btn.label.text) == "Characters", hdr
    print("ok test_dashboard_characters_view_rows_csv_toggle_and_empty_state")


def test_dashboard_characters_view_with_one_character_shows_a_hint():
    lua, ns = fresh()
    lua.execute("NS.Stats.Show('overview')")
    btn = ns.statsUi.runsBar.aggBtn
    btn.scripts.OnClick(btn)
    assert "Only one character" in str(ns.statsUi.rows[1].cols[1].text), ns.statsUi.rows[1].cols[1].text
    assert not ns.statsUi.rows[2].shown
    # The switch back brings the normal Overview and other tabs are unaffected by the bottom bar.
    btn.scripts.OnClick(btn)
    lua.execute("NS.Stats.Show('wealth')")
    assert ns.statsUi.runsBar.shown is False
    print("ok test_dashboard_characters_view_with_one_character_shows_a_hint")


# --------------------------------------------------------------------------------------------------------------
# C: /gph report
# --------------------------------------------------------------------------------------------------------------
REPORT = """
  DAY = 86400
  -- A fake clock: zone offset in hours from UTC; formats %Y-%m-%d and %H:%M:%S only.
  function zoneDate(off)
    return function(fmt, ts) return os.date("!" .. fmt, ts + off * 3600) end
  end
  NOW = @NOW@ -- 2026-12-15 12:00:00 UTC
  function D(back) return os.date("!%Y-%m-%d", NOW - back * DAY) end
  function mk(gold, hours) return { loot = { loot = { v = gold }, herb = { v = 0 } }, activeTime = hours * 3600 } end
  DAYS = {
    [D(0)] = mk(20000, 1),                    -- today
    [D(1)] = mk(50000, 2),
    [D(3)] = mk(100000, 2),                   -- best day of the week
    [D(6)] = mk(30000, 1),                    -- last day of the current week
    [D(7)] = mk(60000, 3),                    -- previous week
    [D(9)] = mk(40000, 1),
    [D(13)] = mk(20000, 2),                   -- last day of the previous week
    [D(14)] = mk(500000, 5),                  -- older than both
  }
"""


def start_report(locale="enUS"):
    lua, ns = fresh(locale=locale)
    lua.execute(REPORT.replace("@NOW@", str(calendar.timegm((2026, 12, 15, 12, 0, 0)))))
    return lua, ns


def report(lua, period="week", opts="{ now = NOW, date = zoneDate(0) }"):
    lua.execute(f"REP = NS.Report.Build(DAYS, {period!r}, {opts})")
    return lua_to_py(lua.globals().REP)


def test_report_week_sums_best_day_and_comparison():
    lua, ns = start_report()
    r = report(lua)
    cur, prev = r["current"], r["previous"]
    assert cur["gold"] == 200000 and cur["active"] == 6 * 3600 and cur["activeDays"] == 4, cur
    assert cur["bestDay"] == lua.eval("D(3)") and cur["bestGold"] == 100000
    assert abs(cur["gph"] - 200000 / 6) < 1e-9
    assert prev["gold"] == 120000 and prev["active"] == 6 * 3600 and prev["activeDays"] == 3, prev
    assert r["goldChange"] == 67 and r["gphChange"] == 67  # (200000-120000)/120000 = 66.7 %
    assert r["days"] == 7 and r["period"] == "week"
    print("ok test_report_week_sums_best_day_and_comparison")


def test_report_day_and_month_boundaries():
    lua, ns = start_report()
    r = report(lua, "day")
    assert r["current"]["gold"] == 20000 and r["previous"]["gold"] == 50000 and r["goldChange"] == -60
    assert r["gphChange"] == -20  # 20000/h against 25000/h
    r = report(lua, "month")
    assert r["current"]["gold"] == 820000 and r["previous"]["gold"] == 0 and r.get("goldChange") is None
    assert r["days"] == 30
    # Month: the previous period starts 59 days back; the day 30 back is outside the current one.
    lua.execute("DAYS[D(29)] = mk(1, 0); DAYS[D(30)] = mk(2, 0); DAYS[D(59)] = mk(4, 0); DAYS[D(60)] = mk(8, 0)")
    r = report(lua, "month")
    assert r["current"]["gold"] == 820001 and r["previous"]["gold"] == 6, (r["current"], r["previous"])
    print("ok test_report_day_and_month_boundaries")


def test_report_follows_the_injected_clock_and_timezone():
    lua, ns = start_report()
    # 12:00 UTC is already the next day at UTC+13: "today" shifts by a day, and so does the whole week.
    r = report(lua, "day", "{ now = NOW, date = zoneDate(0) }")
    assert r["current"]["gold"] == 20000 and r["previous"]["gold"] == 50000
    r = report(lua, "day", "{ now = NOW, date = zoneDate(13) }")  # 01:00 on the 16th there
    assert r["current"]["gold"] == 0 and r["previous"]["gold"] == 20000, r  # the 15th is "yesterday"
    r = report(lua, "day", "{ now = NOW, date = zoneDate(-14) }")  # 22:00 on the 14th there
    assert r["current"]["gold"] == 50000 and r["previous"]["gold"] == 0, r
    r = report(lua, "week", "{ now = NOW, date = zoneDate(-14) }")  # the week then is the 8th to the 14th
    assert r["current"]["gold"] == 240000 and r["current"]["bestDay"] == "2026-12-12", r["current"]
    # Late evening in a time zone behind UTC: the step back from local noon never skips or repeats a date.
    keys = set()
    for back in range(0, 40):
        lua.execute(f"K = os.date('!%Y-%m-%d', NOW - {back} * DAY)")
        keys.add(str(lua.globals().K))
    assert len(keys) == 40
    # Default clock: the game's own date() and time() (stubbed as UTC).
    lua.execute("DAYS2 = { [date('%Y-%m-%d', time())] = mk(7000, 1) }")
    lua.execute("REP2 = NS.Report.Build(DAYS2, 'week')")
    assert lua.eval("REP2.current.gold") == 7000 and lua.eval("REP2.period") == "week"
    print("ok test_report_follows_the_injected_clock_and_timezone")


def test_report_ignores_future_days_ties_and_bad_data():
    lua, ns = start_report()
    lua.execute("DAYS[D(-2)] = mk(999999, 9); DAYS['junk'] = 5; DAYS[5] = mk(5, 5); DAYS[D(2)] = { loot = 'x', activeTime = 'y' }")
    r = report(lua)
    assert r["current"]["gold"] == 200000, r["current"]  # the day in the future and the junk entries count for nothing
    lua.execute("DAYS[D(4)] = mk(100000, 1)")  # ties the best day: the earlier date wins
    r = report(lua)
    assert r["current"]["bestDay"] == lua.eval("D(4)") and r["current"]["bestGold"] == 100000
    r = lua_to_py(lua.eval("NS.Report.Build(nil, 'bogus', nil)"))
    assert r["period"] == "week" and r["current"]["gold"] == 0
    # Little time (under a minute) gives no rate and no rate change.
    lua.execute("DAYS = { [D(0)] = { loot = { loot = { v = 500 } }, activeTime = 30 } }")
    r = report(lua, "day")
    assert r["current"].get("gph") is None and r.get("gphChange") is None
    assert lua.eval("NS.Report.Change(5, 0)") is None and lua.eval("NS.Report.Change(150, 100)") == 50
    print("ok test_report_ignores_future_days_ties_and_bad_data")


def test_report_parse_and_hours_format():
    lua, ns = start_report()
    parse = lambda a: lua.eval(f"NS.Report.ParsePeriod({a!r})")
    assert parse("") == "week" and parse(None) == "week" and parse("  Week ") == "week"
    assert parse("day") == "day" and parse("today") == "day" and parse("MONTH") == "month"
    assert parse("year") is None and parse("week 2") is None
    assert lua.eval("NS.Report.Hours(0)") == "0m" and lua.eval("NS.Report.Hours(2700)") == "45m"
    assert lua.eval("NS.Report.Hours(3600 * 12 + 300)") == "12h 05m" and lua.eval("NS.Report.Hours(0/0)") == "0m"
    print("ok test_report_parse_and_hours_format")


def test_report_command_prints_lines_in_english_and_german():
    lua, ns = start_report()
    # The command uses the real clock; rebuild DAYS around the stubbed time().
    lua.execute("""
      local function key(back) return date("%Y-%m-%d", time() - back * 86400) end
      DAYS = {
        [key(0)] = { loot = { loot = { v = 32000 } }, activeTime = 3600 },
        [key(2)] = { loot = { loot = { v = 100000 } }, activeTime = 7200 },
        [key(8)] = { loot = { loot = { v = 60000 } }, activeTime = 7200 },
      }
      NS.db.daily = DAYS
    """)
    best = lua.eval('date("%Y-%m-%d", time() - 2 * 86400)')
    out = [plain(x) for x in cmd(lua, "report")]
    assert out == [
        "Report for the last 7 days: 132000 in 3h 00m, 44000/h",
        f"Best day {best}: 100000 · 2 of 7 days active",
        "Before (the 7 days before): 60000 in 2h 00m, 30000/h | gold +120%, gold/h +47%",
    ], out
    assert cmd(lua, "report") == cmd(lua, "report week")  # week is the default
    out = [plain(x) for x in cmd(lua, "report day")]
    assert out == ["Report for today: 32000 in 1h 00m, 32000/h", "Before (yesterday): no data"], out
    out = [plain(x) for x in cmd(lua, "report month")]
    assert out[0] == "Report for the last 30 days: 192000 in 5h 00m, 38400/h", out
    assert out[1] == f"Best day {best}: 100000 · 3 of 30 days active" and out[2] == "Before (the 30 days before): no data", out
    out = [plain(x) for x in cmd(lua, "report year")]
    assert out == ["Usage: /gph report [day|week|month]"], out
    lua.execute("NS.db.daily = {}")
    out = [plain(x) for x in cmd(lua, "report")]
    assert len(out) == 1 and "No gold recorded for the last 7 days." in out[0], out
    lua2, ns2 = start_report("deDE")
    lua2.execute("""
      NS.db.daily = { [date("%Y-%m-%d", time())] = { loot = { loot = { v = 32000 } }, activeTime = 3600 } }
    """)
    out = [plain(x) for x in cmd(lua2, "report week")]
    assert out[0] == "Bericht für die letzten 7 Tage: 32000 in 1h 00m, 32000/h", out
    today = lua2.eval('date("%Y-%m-%d", time())')
    assert out[1] == f"Bester Tag {today}: 32000 · 1 von 7 Tagen aktiv" and out[2] == "Davor (die 7 Tage davor): keine Daten", out
    out = [plain(x) for x in cmd(lua2, "report foo")]
    assert "Aufruf: /gph report" in out[0]
    print("ok test_report_command_prints_lines_in_english_and_german")


def test_help_texts_and_toc_and_locale_parity():
    lua, ns = fresh()
    toc = open(os.path.join(HERE, "..", "GoldPerHour.toc"), encoding="utf-8").read().splitlines()
    for f in ("Report.lua", "CharCompare.lua"):
        assert f in toc, f
    pkg = open(os.path.join(HERE, "..", ".pkgmeta"), encoding="utf-8").read()
    assert "Report.lua" not in pkg and "CharCompare.lua" not in pkg
    en = lua_to_py(ns.L)
    de_lua = new_runtime("deDE")
    de = lua_to_py(load_addon(de_lua).L)
    keys = [k for k in en if k.startswith(("reportP", "reportM", "reportB", "reportA", "reportN", "reportU", "cmpChar", "cmpView", "bagWarn", "optBagSlots"))]
    keys += ["setBagWarn", "tipBagWarn"]
    assert len(keys) >= 28, keys
    for k in keys:
        assert k in de and de[k] != en[k] or k in ("cmpCharLoot", "cmpCharsKpi"), k
    for text in (en["usage"], en["helpSession"], de["usage"], de["helpSession"]):
        assert "report [day|week|month]" in text, text
    readme = open(os.path.join(HERE, "..", "README.md"), encoding="utf-8").read()
    assert "/gph report" in readme and "bagWarnSlots" in readme and "CharCompare" in readme
    print("ok test_help_texts_and_toc_and_locale_parity")


if __name__ == "__main__":
    fails = 0
    for name, fn in sorted(globals().items()):
        if name.startswith("test_") and callable(fn):
            try:
                fn()
            except Exception:  # noqa: BLE001
                fails += 1
                import traceback

                print("FAIL", name)
                traceback.print_exc()
    print("all ok" if not fails else f"failures: {fails}")
    sys.exit(1 if fails else 0)
