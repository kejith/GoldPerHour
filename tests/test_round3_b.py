# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Round 3 (data layer): chat-handler cost guards and Ledger report edge cases.

    uv run tests/test_round3_b.py
"""

import os
import sys
import time as pytime

os.environ["TZ"] = "UTC"
pytime.tzset()

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import new_runtime, load_addon  # noqa: E402

COUNT = """
  counts = { gsub = 0, match = 0, find = 0 }
  for _, name in ipairs({ "gsub", "match", "find" }) do
    local orig = string[name]
    string[name] = function(...)
      counts[name] = counts[name] + 1
      return orig(...)
    end
  end
  function resetCounts() counts.gsub, counts.match, counts.find = 0, 0, 0 end
"""


def started():
    lua = new_runtime()
    ns = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua, ns


def measure(lua, expr, n=200):
    lua.execute(COUNT) if not lua.eval("counts") else None
    lua.execute(expr)  # warm-up: patterns are built on first use
    lua.execute("resetCounts()")
    lua.execute(f"for _ = 1, {n} do {expr} end")
    return {k: int(lua.eval(f"counts.{k}")) / n for k in ("gsub", "match", "find")}


def test_format_patterns_are_built_once():
    lua, ns = started()
    lua.execute("function fmtProbe() return ns_probe.FormatToPattern('Reputation with %s increased by %d.') end")
    lua.globals().ns_probe = ns
    a = lua.eval("ns_probe.FormatToPattern('Reputation with %s increased by %d.')")
    b = lua.eval("ns_probe.FormatToPattern('Reputation with %s increased by %d.', true)")
    assert a.startswith("^") and a.endswith("$") and not b.startswith("^"), (a, b)
    per = measure(lua, "fmtProbe()")
    assert per["gsub"] == 0, per
    # Unusable input keeps returning nil.
    assert lua.eval("ns_probe.FormatToPattern(nil)") is None and lua.eval("ns_probe.FormatToPattern('')") is None
    # The cache stays bounded and still answers correctly after being flushed.
    lua.execute("for i = 1, 200 do ns_probe.FormatToPattern('Format ' .. i .. ' %s') end")
    assert lua.eval("ns_probe.FormatToPattern('Reputation with %s increased by %d.')") == a
    print("ok test_format_patterns_are_built_once")


def test_chat_parsers_do_little_work_for_unrelated_lines():
    lua, ns = started()
    lua.globals().ns_probe = ns
    rep = measure(lua, "ns_probe.Metrics.ParseRepText('You gain some other message.')")
    honor = measure(lua, "ns_probe.Metrics.ParseHonorText('You gain some other message.')")
    explore = measure(lua, "ns_probe.Metrics.ExploreAmount('Some other system message.')")
    # Before the pattern cache every call rebuilt up to five patterns with five gsubs each.
    assert rep["gsub"] == 0, rep
    assert honor["gsub"] == 0, honor
    assert explore["gsub"] == 0 and explore["match"] == 0, explore
    print("ok test_chat_parsers_do_little_work_for_unrelated_lines", rep, honor, explore)


def test_parsers_still_parse_matching_lines():
    lua, ns = started()
    lua.globals().ns_probe = ns
    name, delta = lua.eval("ns_probe.Metrics.ParseRepText('Reputation with Stormwind increased by 1,250.')")
    assert (name, delta) == ("Stormwind", 1250), (name, delta)
    name, delta = lua.eval("ns_probe.Metrics.ParseRepText('Reputation with Orgrimmar decreased by 40.')")
    assert (name, delta) == ("Orgrimmar", -40), (name, delta)
    amt, hk = lua.eval("ns_probe.Metrics.ParseHonorText('You have been awarded 25 honor points.')")
    assert (amt, hk) == (25, False), (amt, hk)
    # Escapes and thousands separators are still stripped.
    name, delta = lua.eval("ns_probe.Metrics.ParseRepText('|cff00ff00Reputation with Ironforge increased by 12,345.|r')")
    assert (name, delta) == ("Ironforge", 12345), (name, delta)
    amt = lua.eval("ns_probe.Metrics.ExploreAmount('Discovered Elwynn Forest: 120 experience gained')")
    assert amt == 120, amt
    print("ok test_parsers_still_parse_matching_lines")


# The shared stub's time() ignores its table argument; the reports need real day arithmetic.
REAL_TIME = "function time(t) if t then return os.time(t) end return 1763400000 + now end"


def reports_runtime():
    lua = new_runtime()
    lua.execute(REAL_TIME)
    ns = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua, ns


def test_reports_survive_damaged_saved_entries():
    # Saved data written by older versions or edited by hand: entries without a usable timestamp are dropped on
    # load, so the reports (which compare by `t`) cannot raise on them.
    lua = new_runtime()
    lua.execute(REAL_TIME)
    lua.execute(
        """
      local t = 1763400000
      GoldPerHourDB = {
        ledger = {
          { kind = "other", dir = "in", amount = 100, note = "x" },
          { t = "soon", kind = "ah", dir = "in", gross = 10, cut = 1 },
          "junk",
          { t = t - 10, kind = "ah", dir = "in", item = "Linen", gross = 20, cut = 1, count = 2 },
          { t = t - 5, kind = "other", dir = "out" },
        },
        runs = {}, drops = {},
        daily = { [date("%Y-%m-%d", t)] = { cashflow = { income = { loot = 50 }, expense = {} }, ah = {} } },
      }
    """
    )
    ns = load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    assert lua.eval("#GoldPerHourDB.ledger") == 2, lua.eval("#GoldPerHourDB.ledger")
    t = lua.eval("time()")
    r = ns.Ledger.Reconcile(0, t)
    assert r["income"] == 50 and r["net"] == 50, dict(r)
    assert dict(r["otherNotes"]["expense"]) == {"unknown": 0}, dict(r["otherNotes"]["expense"])
    a = ns.Ledger.AhNetProfit(0, t)
    assert len(a["items"]) == 1 and a["items"][1]["qty"] == 2 and a["items"][1]["net"] == 19, dict(a["items"][1])
    print("ok test_reports_survive_damaged_saved_entries")


def test_reports_with_odd_windows():
    lua, ns = reports_runtime()
    t = lua.eval("time()")
    r = ns.Ledger.Reconcile(None, None)
    assert r["days"] == 0 and r["income"] == 0, dict(r)
    a = ns.Ledger.AhNetProfit(None, None)
    assert len(a["days"]) == 0 and a["total"]["net"] == 0
    # A window that ends before it starts, and one entirely in the future, collapse instead of raising.
    ns.Ledger.Reconcile(t, t - 86400)
    ns.Ledger.AhNetProfit(t + 86400, t + 2 * 86400)
    ns.Ledger.Reconcile(-5, 10)
    print("ok test_reports_with_odd_windows")

def test_readme_lists_every_setting():
    import re

    root = os.path.dirname(HERE)
    readme = open(os.path.join(root, "README.md"), encoding="utf-8").read()
    src = open(os.path.join(root, "GoldPerHour.lua"), encoding="utf-8").read()
    block = src[src.index("local DEFAULTS") :]
    block = block[: block.index("\n}\n")]
    keys = re.findall(r"^\s{4}(\w+)\s*=", block, re.M)
    assert len(keys) > 20, keys
    missing = [k for k in keys if k not in readme and not (k.startswith("showHud") and "`showHud*`" in readme)]
    assert not missing, f"settings missing from the README schema section: {missing}"
    print("ok test_readme_lists_every_setting")



def test_numeric_string_timestamps_are_coerced_and_drops_are_guarded():
    lua = new_runtime()
    lua.execute(REAL_TIME)
    lua.execute(
        """
      GoldPerHourDB = {
        ledger = { { t = "1763400000", amount = 5 }, { amount = 3 }, "junk", { t = 1763400100, amount = 7 } },
        drops = { { t = "1763400000" }, { t = {} }, 5, { t = 1763400200 } },
        runs = {}, daily = {},
      }
    """
    )
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    assert lua.eval("#GoldPerHourDB.ledger") == 2 and lua.eval("GoldPerHourDB.ledger[1].t") == 1763400000
    assert lua.eval("#GoldPerHourDB.drops") == 2
    for i in (1, 2):
        assert lua.eval(f"type(GoldPerHourDB.drops[{i}].t)") == "number"
    print("ok test_numeric_string_timestamps_are_coerced_and_drops_are_guarded")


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
