# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Login robustness: old SavedVariables from earlier releases and damaged variants must load, run and log out
without a Lua error, the load-time repair must leave real saves untouched, and logging in twice must be stable.

    uv run tests/test_round4_login.py
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from lupa.lua51 import LuaRuntime  # noqa: E402

from test_addon import SERIALIZE, load_addon, new_runtime  # noqa: E402

FIXTURES = os.path.join(HERE, "fixtures")

# One pass over everything a player touches in the first minutes: login, HUD, tooltips, slash commands, every
# dashboard tab, a loot window, money, a reset and logout. fire() does not swallow errors, so any Lua error fails.
EXERCISE = """
fire("PLAYER_ENTERING_WORLD", true, false)
flushTimers()
for _, f in ipairs(tickers) do f() end
local ui = NS.ui
if ui.frame.scripts.OnUpdate then ui.frame.scripts.OnUpdate(ui.frame, 1) end
NS.RefreshHUD()
ui.frame.scripts.OnEnter(ui.frame, true)
for _, cmd in ipairs({"status", "list", "help", "help all", "start"}) do SlashCmdList.GOLDPERHOUR(cmd) end
now = now + 40
if ui.frame.scripts.OnUpdate then ui.frame.scripts.OnUpdate(ui.frame, 1) end
ui.frame.scripts.OnEnter(ui.frame, true)
for _, tab in ipairs({"overview", "rates", "wealth", "loot", "ah", "cashflow", "settings"}) do NS.Stats.Show(tab) end
SlashCmdList.GOLDPERHOUR("tracker"); SlashCmdList.GOLDPERHOUR("tracker"); SlashCmdList.GOLDPERHOUR("tracker")
SlashCmdList.GOLDPERHOUR("lockouts")
SlashCmdList.GOLDPERHOUR("overrides")
SlashCmdList.GOLDPERHOUR("prices")
for _, ev in ipairs({"PLAYER_XP_UPDATE", "UPDATE_FACTION", "HONOR_XP_UPDATE", "ZONE_CHANGED_NEW_AREA",
    "MERCHANT_SHOW", "MERCHANT_CLOSED", "MAIL_SHOW", "MAIL_INBOX_UPDATE", "MAIL_CLOSED", "AUCTION_HOUSE_SHOW",
    "OWNED_AUCTIONS_UPDATE", "AUCTION_HOUSE_CLOSED", "ACCOUNT_MONEY"}) do fire(ev) end
money = money + 1234; fire("PLAYER_MONEY")
loot = { { link = LINK, qty = 2, guid = "Creature-0-1-2-3-4-5" } }
fire("LOOT_READY"); fire("LOOT_OPENED"); fire("LOOT_SLOT_CLEARED", 1); loot = {}; fire("LOOT_CLOSED")
flushTimers()
now = now + 400
for _, f in ipairs(tickers) do f() end
NS.Stats.Show("overview"); NS.Stats.Show("loot")
SlashCmdList.GOLDPERHOUR("reset")
fire("PLAYER_LOGOUT")
"""

LOGIN_ONLY = 'fire("PLAYER_ENTERING_WORLD", true, false); flushTimers(); fire("PLAYER_LOGOUT")'


def fixtures():
    out = {}
    for name in sorted(os.listdir(FIXTURES)):
        if name.endswith(".lua"):
            with open(os.path.join(FIXTURES, name), encoding="utf-8") as fh:
                out[name] = fh.read()
    return out


def session(saved_src, script=EXERCISE):
    lua = new_runtime()
    if saved_src:
        lua.execute(saved_src)
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute(script)
    return lua


def dump(lua):
    return lua.execute(SERIALIZE)("GoldPerHourDB", lua.globals().GoldPerHourDB)


def test_fixtures_exist():
    names = list(fixtures())
    assert len(names) >= 5, names
    for name, src in fixtures().items():
        for literal in ("/home/", "C:\\Users", "@"):
            assert literal not in src, (name, literal)
    print("ok test_fixtures_exist")


def test_old_saves_log_in_and_run():
    for name, src in fixtures().items():
        session(src)
    print("ok test_old_saves_log_in_and_run")


def test_empty_and_non_table_saves():
    for src in ("", "GoldPerHourDB = {}", "GoldPerHourDB = nil", 'GoldPerHourDB = "junk"', "GoldPerHourDB = 42",
                "GoldPerHourDB = true", "GoldPerHourDB = (0/0)"):
        session(src)
    print("ok test_empty_and_non_table_saves")


def test_repair_leaves_real_saves_untouched():
    # A save written by a real release must pass through the load-time repair unchanged: the repair only removes
    # values that no code path could use, never data.
    for name, src in fixtures().items():
        lua = new_runtime()
        lua.globals().NS = load_addon(lua)
        lua.execute(src)  # replaces GoldPerHourDB with the old save, as the client does before ADDON_LOADED
        before = dump(lua)
        lua.execute("NS.RepairSaved(GoldPerHourDB)")
        after = dump(lua)
        assert before == after, name
    print("ok test_repair_leaves_real_saves_untouched")


def test_login_twice_is_stable():
    for name, src in fixtures().items():
        first = dump(session(src, LOGIN_ONLY))
        second = dump(session(first, LOGIN_ONLY))
        third = dump(session(second, LOGIN_ONLY))
        assert first == second == third, name
    print("ok test_login_twice_is_stable")


def test_wrong_typed_top_level_fields():
    src = fixtures()["sv_v0.15.0.lua"]
    probe = LuaRuntime()
    probe.execute(src)
    keys = list(probe.eval("function() local t = {} for k in pairs(GoldPerHourDB) do t[#t+1] = k end return t end")().values())
    junk = ('"junk"', "12345", "-5", "(0/0)", "(1/0)", "true", "{}", "{ {}, {} }", "nil")
    runs = 0
    for key in keys:
        for value in junk:
            session(src + f'\nGoldPerHourDB["{key}"] = {value}\n')
            runs += 1
    assert runs >= 9 * 10, runs
    print(f"ok test_wrong_typed_top_level_fields ({runs} logins)")


def test_wrong_typed_nested_fields():
    # One level down: every key of every table section, replaced by junk.
    src = fixtures()["sv_v0.10.2.lua"]
    probe = LuaRuntime()
    probe.execute(src)
    paths = [
        [str(k) for k in p.values()]
        for p in probe.eval(
            """function()
              local out = {}
              for k, v in pairs(GoldPerHourDB) do
                if type(v) == "table" then
                  local n = 0
                  for k2 in pairs(v) do
                    n = n + 1
                    if n <= 6 and type(k2) == "string" then out[#out + 1] = {k, k2} end
                  end
                end
              end
              return out end"""
        )().values()
    ]
    junk = ('"junk"', "-5", "(0/0)", "true", "{}", "{ {}, {} }", "nil")
    runs = 0
    for path in paths:
        target = "GoldPerHourDB" + "".join(f'["{k}"]' for k in path)
        for value in junk:
            session(src + f"\n{target} = {value}\n")
            runs += 1
    assert runs > 100, runs
    print(f"ok test_wrong_typed_nested_fields ({runs} logins)")


def test_bad_settings_values():
    src = fixtures()["sv_v0.15.0.lua"]
    cases = [
        'scale = -5', 'scale = 0', 'scale = 1e9', 'scale = (0/0)', 'scale = "big"', 'scale = {}',
        'statsScale = 0', 'statsScale = 99', 'statsScale = "x"', 'tooltipItems = 0', 'tooltipItems = 1e6',
        'tooltipItems = -3', 'idlePauseMinutes = -1', 'wealthInterval = 0', 'wealthInterval = 1e12',
        'minDropQuality = 99', 'minDropValue = -1', 'ahMinValue = (1/0)', 'autoStart = "yes"', 'autoStart = 1',
        'priceSource = 12', 'priceSource = {}', 'language = 5', 'language = "xx"',
    ]
    for case in cases:
        lua = session(src + f'\nGoldPerHourDB.settings = GoldPerHourDB.settings or {{}}\nGoldPerHourDB.settings.{case}\n')
        scale = lua.eval("GoldPerHourDB.settings.scale")
        assert scale is None or 0.5 <= scale <= 2, (case, scale)
        stats_scale = lua.eval("GoldPerHourDB.settings.statsScale")
        assert stats_scale is None or 0.8 <= stats_scale <= 1.4, (case, stats_scale)
    print("ok test_bad_settings_values")


def test_numeric_string_ledger_time_is_still_coerced():
    # The repair must not delete ledger rows whose time was saved as a numeric string; the ledger reader coerces it.
    src = fixtures()["sv_v0.15.0.lua"]
    lua = new_runtime()
    lua.execute(src)
    lua.execute(
        'GoldPerHourDB.ledger = GoldPerHourDB.ledger or {}\n'
        'GoldPerHourDB.ledger[#GoldPerHourDB.ledger + 1] = { t = "1000", copper = 500, kind = "loot" }'
    )
    before = lua.eval("#GoldPerHourDB.ledger")
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute(EXERCISE.split("NS.Stats.Show(\"overview\"); NS.Stats.Show(\"loot\")")[0])
    after = lua.eval("#GoldPerHourDB.ledger")
    assert after >= before, (before, after)
    print("ok test_numeric_string_ledger_time_is_still_coerced")


def test_huge_arrays_are_bounded_or_survived():
    src = fixtures()["sv_v0.15.0.lua"]
    session(
        src
        + "\nGoldPerHourDB.ledger = {}\nfor i = 1, 5000 do GoldPerHourDB.ledger[i] = { t = i, copper = 1, kind = 'loot' } end\n"
        + "GoldPerHourDB.runs = {}\nfor i = 1, 2000 do GoldPerHourDB.runs[i] = { t = i } end\n"
    )
    print("ok test_huge_arrays_are_bounded_or_survived")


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
