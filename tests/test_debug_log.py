# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for the optional debug log (Debug.lua, SavedVariables GoldPerHourDebugDB) and its reader script.

    uv run tests/test_debug_log.py
"""

import contextlib
import io
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "..", "scripts"))

from test_addon import SERIALIZE, db, load_addon, new_runtime, printed, toc, lua_to_py, values  # noqa: E402
from test_group_loot_scenarios import GLOBAL_STRINGS, PARTY, counts, open_loot, settle, MOB  # noqa: E402

EXTRA_STUBS = """
  errorsSeen = {}
  geterrorhandler = function() return function(msg) errorsSeen[#errorsSeen + 1] = msg end end
  reloads = 0
  ReloadUI = function() reloads = reloads + 1 end
  prof, profStep = 0, 0
  debugprofilestop = function() prof = prof + profStep; return prof end
  GetBuildInfo = function() return "1.15.0", "99999", "Jan 1 2026", 11500 end
"""


def runtime(debug=True, group=False, bag=0, preset=None):
    """The addon with the debug log on (setting saved as on) or off, optionally with a given GoldPerHourDebugDB."""
    lua = new_runtime()
    lua.execute(GLOBAL_STRINGS)
    lua.execute(EXTRA_STUBS)
    lua.execute(
        f"""
      bag = {{ [2770] = {bag}, [9906] = 0 }}
      C_Item = C_Item or {{}}
      C_Item.GetItemCount = function(id) return bag[id] or 0 end
    """
    )
    if debug:
        lua.execute("GoldPerHourDB = { settings = { debugLog = true } }")
    if preset is not None:
        lua.execute(f"GoldPerHourDebugDB = {preset}")
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); SlashCmdList.GOLDPERHOUR("start")')
    if group:
        lua.execute(PARTY)
    return lua


def entries(lua):
    raw = lua_to_py(lua.globals().GoldPerHourDebugDB)
    return values(raw.get("entries")) if isinstance(raw, dict) else []


def text(lua):
    return "\n".join(entries(lua))


def test_off_by_default_records_nothing_and_creates_nothing():
    lua = runtime(debug=False, group=True)
    open_loot(lua, [("EPIC_LINK", 1, MOB)])
    lua.execute("fire('LOOT_ITEM_ROLL_WON', EPIC_LINK, 1); fire('LOOT_SLOT_CLEARED', 1); bag[9906] = 1; fire('BAG_UPDATE_DELAYED'); closeLoot()")
    settle(lua)
    assert lua.eval("GoldPerHourDebugDB") is None
    assert lua.eval("NS.DebugEnabled()") is False
    assert db(lua)["settings"].get("debugLog") in (None, False)
    # The calls cost no allocation while off.
    lua.execute('collectgarbage("collect"); collectgarbage("stop"); before = collectgarbage("count")')
    lua.execute('for i = 1, 20000 do NS.Debug("loot", "item %d x%d %s", i, 2, "x") end; after = collectgarbage("count")')
    grown = lua.eval("after - before")
    lua.execute('collectgarbage("restart")')
    assert grown < 4, f"{grown} KB allocated while the log is off"
    assert lua.eval("GoldPerHourDebugDB") is None
    # An error in a handler propagates as before (no dispatcher wrapper while off).
    lua.execute('GetMoney = function() error("boom") end')
    try:
        lua.execute('fire("PLAYER_MONEY")')
        raised = False
    except Exception:  # noqa: BLE001
        raised = True
    assert raised and lua.eval("#errorsSeen") == 0
    print("ok test_off_by_default_records_nothing_and_creates_nothing")


def test_group_loot_is_logged_and_still_books_once():
    lua = runtime(group=True)
    open_loot(lua, [("EPIC_LINK", 1, MOB)])
    lua.execute(
        """
      fire('LOOT_ITEM_ROLL_WON', EPIC_LINK, 1)
      fire('LOOT_SLOT_CLEARED', 1)
      bag[9906] = 1
      fire('CHAT_MSG_LOOT', mine(EPIC_LINK))
      fire('BAG_UPDATE_DELAYED')
      closeLoot()
    """
    )
    settle(lua)
    assert counts(lua, 9906) == (1, 1), "the dispatcher wrapper must not change the bookkeeping"
    log = text(lua)
    for cat in ("loot", "slot", "bag", "credit", "roll", "chat", "ledger", "session", "pause", "price"):
        assert any(e.split(" ", 4)[3] == cat for e in entries(lua)), f"no {cat} entry:\n{log}"
    assert "item 9906" in log
    assert "Epic BoE Ring" not in log and "Tester" not in log, "item and player names must not be logged"
    assert "|" not in log and "\n" not in "".join(entries(lua))
    # Entry format: "<seq> <time> +<ms> <cat> <message>", sequence strictly increasing.
    seqs = [int(e.split(" ", 1)[0]) for e in entries(lua)]
    assert seqs == sorted(set(seqs)) and seqs[0] == 1
    first = entries(lua)[0].split(" ", 4)
    assert first[1].isdigit() and first[2].startswith("+") and first[3] == "session"
    counters = lua_to_py(lua.globals().GoldPerHourDebugDB)["counters"]
    assert counters["loot"] >= 1 and counters["bag"] >= 1
    print("ok test_group_loot_is_logged_and_still_books_once")


def test_login_header_and_logout_footer():
    lua = runtime()
    head = entries(lua)[0]
    assert "login: addon " in head and "client 1.15.0.99999" in head and "locale enUS" in head, head
    assert "group solo" in head and "settings changed: 1" in head, head
    assert any(" setting " in e and "non-default: debugLog=true" in e for e in entries(lua)), text(lua)
    lua.execute('fire("PLAYER_LOGOUT")')
    foot = [e for e in entries(lua) if "logout:" in e and "memory" in e]
    assert foot and "ledger " in foot[-1] and "KB" in foot[-1], entries(lua)[-3:]
    print("ok test_login_header_and_logout_footer")


def test_session_start_pause_and_resume_have_reasons():
    lua = runtime()
    lua.execute('isAFK = true; fire("PLAYER_FLAGS_CHANGED", "player")')
    lua.execute('isAFK = false; fire("PLAYER_FLAGS_CHANGED", "player")')
    lua.execute('SlashCmdList.GOLDPERHOUR("stop")')
    pauses = [e.split(" ", 4)[4] for e in entries(lua) if e.split(" ", 4)[3] == "pause"]
    joined = " | ".join(pauses)
    for needle in ("resume/start: manual", "pause/stop: afk", "resume/start: afk-resume", "pause/stop: manual"):
        assert needle in joined, (needle, joined)
    print("ok test_session_start_pause_and_resume_have_reasons")


def test_settings_changes_from_the_ui_are_logged():
    lua = runtime()
    lua.execute("GoldPerHourDB.settings.scale = 1.2; NS.ApplyLiveSettings()")
    assert any("scale: 1 -> 1.2 (ui)" in e for e in entries(lua)), text(lua)
    n = len(entries(lua))
    lua.execute("NS.ApplyLiveSettings()")
    assert not any(" setting " in e for e in entries(lua)[n:]), "an unchanged setting is not logged again"
    print("ok test_settings_changes_from_the_ui_are_logged")


def test_app_request_changes_are_logged_with_their_source():
    lua = new_runtime()
    lua.execute(EXTRA_STUBS)
    lua.execute("GoldPerHourDB = { settings = { debugLog = true } }")
    load_addon(lua, request="{ id = 1, settings = { minDropQuality = 4 } }")
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    assert any("minDropQuality: 3 -> 4 (app)" in e for e in entries(lua)), text(lua)
    assert any("app request 1" in e for e in entries(lua))
    print("ok test_app_request_changes_are_logged_with_their_source")


def test_slash_subcommands():
    lua = runtime(debug=False)
    lua.execute('SlashCmdList.GOLDPERHOUR("debug flush")')
    assert lua.eval("reloads") == 0, "nothing to write while the log is off"
    lua.execute('SlashCmdList.GOLDPERHOUR("debug on")')
    assert lua.eval("NS.DebugEnabled()") is True and db(lua)["settings"]["debugLog"] is True
    lua.execute('SlashCmdList.GOLDPERHOUR("debug status")')
    lua.execute('SlashCmdList.GOLDPERHOUR("debug report")')
    lines = " ".join(str(x) for x in printed(lua))
    assert "debug log on" in lines and "entries" in lines, lines
    lua.execute('SlashCmdList.GOLDPERHOUR("debug flush")')
    assert lua.eval("reloads") == 1
    lua.execute('SlashCmdList.GOLDPERHOUR("debug clear")')
    assert len(entries(lua)) == 1 and "log cleared" in entries(lua)[0]
    lua.execute('SlashCmdList.GOLDPERHOUR("debug off")')
    assert lua.eval("NS.DebugEnabled()") is False and db(lua)["settings"]["debugLog"] is False
    before = len(entries(lua))
    lua.execute('NS.Debug("loot", "after off")')
    assert len(entries(lua)) == before
    # The bare command keeps its old meaning: the chat diagnostics toggle.
    lua.execute('SlashCmdList.GOLDPERHOUR("debug")')
    assert any("debug on" == str(x) or str(x).endswith("debug on") for x in printed(lua)), printed(lua)[-3:]
    print("ok test_slash_subcommands")


def test_ring_and_byte_caps():
    lua = runtime()
    lua.execute('for i = 1, 12000 do NS.Debug("loot", "entry %d", i) end')
    st = lua_to_py(lua.eval("NS.DebugStatus()"))
    assert 8000 <= st["entries"] <= 8400 and st["dropped"] > 0, st  # batch trim: at most 400 over until logout
    kept = entries(lua)
    assert kept[-1].endswith("entry 12000") and len(kept) == st["entries"]
    lua.execute('fire("PLAYER_LOGOUT")')
    assert lua_to_py(lua.eval("NS.DebugStatus()"))["entries"] <= 8000, "the saved log is trimmed to its exact size"
    lua.execute('NS.Debug("loot", "after logout trim")')
    lua.execute('NS.DebugClear()')
    lua.execute('local big = string.rep("x", 500); for i = 1, 4000 do NS.Debug("loot", "%s", big) end')
    st = lua_to_py(lua.eval("NS.DebugStatus()"))
    assert st["bytes"] <= st["maxBytes"] == 1116000, st
    assert all(len(e) < 480 for e in entries(lua)), "messages are cut"
    real = sum(len(e) + 1 for e in entries(lua))
    assert real <= 1000000 and real == st["bytes"], (real, st["bytes"])  # no errors stored here
    # Errors count toward the total: 20 of at most 1000 characters.
    raw = lua_to_py(lua.globals().GoldPerHourDebugDB)
    assert len(values(raw["errors"])) == 0
    print("ok test_ring_and_byte_caps")


def test_values_are_safe():
    lua = runtime()
    lua.execute(
        """
      secretValues["hidden-name"] = true
      secretValues[77] = true
      NS.Debug("loot", "s=%s n=%d", "hidden-name", 77)
      NS.Debug("loot", "t=%s f=%s b=%s nil=%s", {}, print, true, nil)
      NS.Debug("loot", "nan=%s inf=%s", 0/0, math.huge)
      NS.Debug("loot", "link %s", "|cffa335ee|Hitem:9906::::::::20:::::|h[Secret Name]|h|r and |Hplayer:Bob|h[Bob]|h")
      NS.Debug("loot", "multi\\nline\\ttext %s %s", "a\\nb", string.rep("y", 1000))
      NS.Debug("loot", "bad format %d %d", "x")
      NS.Debug("bad cat!!", 123)
      NS.Debug(nil, nil)
      NS.Debug("loot", "wrong %d", "text")
    """
    )
    log = text(lua)
    assert "hidden-name" not in log and "<secret>" in log
    assert "<table>" in log and "<function>" in log and "true" in log and "nil" in log
    assert "nan" in log and "inf" in log
    assert "[item:9906]" in log and "Secret Name" not in log and "Bob" not in log
    assert "bad format" in log and "wrong" in log, "a failing format still logs its raw arguments"
    assert all("\n" not in e and "\t" not in e for e in entries(lua))
    assert all(len(e) < 480 for e in entries(lua))
    print("ok test_values_are_safe")


def test_handler_errors_are_logged_and_reach_the_error_handler():
    lua = runtime()
    lua.execute('GetMoney = function() error("boom in handler") end')
    lua.execute('fire("PLAYER_MONEY")')  # must not raise: the error goes to the error handler instead
    assert lua.eval("#errorsSeen") == 1 and "boom in handler" in lua.eval("errorsSeen[1]")
    raw = lua_to_py(lua.globals().GoldPerHourDebugDB)
    assert len(values(raw["errors"])) == 1 and "PLAYER_MONEY" in values(raw["errors"])[0], raw["errors"]
    assert any(e.split(" ", 4)[3] == "err" and "PLAYER_MONEY" in e and "boom in handler" in e for e in entries(lua))
    # Other events keep working after an error.
    lua.execute("GetMoney = function() return money end")
    lua.execute('SlashCmdList.GOLDPERHOUR("stop"); SlashCmdList.GOLDPERHOUR("start")')
    assert lua.eval("#errorsSeen") == 1
    print("ok test_handler_errors_are_logged_and_reach_the_error_handler")


def test_slow_handlers_are_logged_as_perf():
    lua = runtime()
    lua.execute('profStep = 12; fire("PLAYER_STARTED_MOVING"); profStep = 0; fire("PLAYER_REGEN_DISABLED")')
    perf = [e for e in entries(lua) if e.split(" ", 4)[3] == "perf"]
    assert len(perf) == 1 and "PLAYER_STARTED_MOVING took 12.0 ms" in perf[0], perf
    print("ok test_slow_handlers_are_logged_as_perf")


def test_damaged_debug_saved_variable_is_repaired_at_load():
    # Off: a garbage value is dropped and nothing is created.
    for junk in ('"garbage"', "42", "true"):
        lua = runtime(debug=False, preset=junk)
        assert lua.eval("GoldPerHourDebugDB") is None, junk
    # On: wrong types inside are repaired, usable parts survive.
    junk = """{
      seq = "9", dropped = -3, logins = 0/0, entries = { "1 100 +5 loot ok", 7, {}, "x" },
      errors = { 1, "kept", string.rep("e", 5000) }, counters = { loot = "a", err = 3, [5] = 1, neg = -1 },
      session = "nope",
    }"""
    lua = runtime(preset=junk)
    raw = lua_to_py(lua.globals().GoldPerHourDebugDB)
    assert all(isinstance(e, str) for e in values(raw["entries"]))
    assert "1 100 +5 loot ok" in values(raw["entries"])
    assert values(raw["errors"])[0] == "kept" and len(values(raw["errors"])[1]) <= 1500
    assert raw["counters"].get("err") == 3 and "loot" in raw["counters"]  # loot counted by the new entries
    assert "neg" not in raw["counters"] and 5 not in raw["counters"]
    assert isinstance(raw["seq"], int) and raw["seq"] >= 1 and raw["dropped"] == 0
    # Entries is not a table at all.
    lua = runtime(preset='{ entries = "x", errors = 5, counters = false }')
    assert entries(lua) and entries(lua)[0].split(" ", 4)[3] == "session"
    print("ok test_damaged_debug_saved_variable_is_repaired_at_load")


def test_old_log_survives_a_reload_and_keeps_counting():
    lua = runtime()
    lua.execute('NS.Debug("loot", "first life")')
    saved = lua.execute(SERIALIZE)("GoldPerHourDebugDB", lua.globals().GoldPerHourDebugDB)
    lua2 = new_runtime()
    lua2.execute(EXTRA_STUBS)
    lua2.execute("GoldPerHourDB = { settings = { debugLog = true } }")
    lua2.execute(saved)
    load_addon(lua2)
    log = text(lua2)
    assert "first life" in log
    seqs = [int(e.split(" ", 1)[0]) for e in entries(lua2)]
    assert seqs == sorted(set(seqs)) and lua_to_py(lua2.globals().GoldPerHourDebugDB)["logins"] == 2
    print("ok test_old_log_survives_a_reload_and_keeps_counting")


def test_login_with_the_log_off_clears_the_old_log():
    # The log lives in the shared GoldPerHour.lua: while it is off, the stored log goes at the next login.
    lua = runtime(debug=True)
    lua.execute('NS.Debug("loot", "old life")')
    saved = lua.execute(SERIALIZE)("GoldPerHourDebugDB", lua.globals().GoldPerHourDebugDB)
    lua2 = new_runtime()
    lua2.execute(EXTRA_STUBS)
    lua2.execute("GoldPerHourDB = { settings = { debugLog = false } }")
    lua2.execute(saved)
    assert lua2.eval("GoldPerHourDebugDB ~= nil")
    lua2.globals().NS = load_addon(lua2)
    assert lua2.eval("GoldPerHourDebugDB") is None and lua2.eval("NS.DebugEnabled()") is False
    # Turning it off during a session keeps the log until the next login, so a reload still writes it out.
    lua3 = runtime(debug=True)
    lua3.execute('NS.Debug("loot", "kept"); SlashCmdList.GOLDPERHOUR("debug off")')
    assert "kept" in text(lua3)
    print("ok test_login_with_the_log_off_clears_the_old_log")


def test_repeated_errors_collapse_and_are_rate_limited():
    lua = runtime()
    lua.execute('GetMoney = function() error("boom again") end')
    lua.execute('for i = 1, 50 do fire("PLAYER_MONEY") end')
    errs = [e for e in entries(lua) if e.split(" ", 4)[3] == "err"]
    assert len(errs) == 1 and errs[0].endswith("(x50)"), errs
    raw = lua_to_py(lua.globals().GoldPerHourDebugDB)
    assert len(values(raw["errors"])) == 1, "the same error is stored once"
    assert lua.eval("#errorsSeen") == 50, "every error still reaches the error handler"
    # Distinct errors are capped per minute; the rest is counted and summarised.
    lua.execute('for i = 1, 40 do GetMoney = function() error("distinct " .. ' + "i" + ') end; fire("PLAYER_MONEY") end')
    errs = [e for e in entries(lua) if e.split(" ", 4)[3] == "err"]
    assert len(errs) <= 21, len(errs)
    lua.execute("NS.Debug('loot', 'x'); fire('PLAYER_LOGOUT')")
    assert any("more error/perf lines" in e for e in entries(lua)), text(lua)
    assert len(values(lua_to_py(lua.globals().GoldPerHourDebugDB)["errors"])) <= 20
    # Slow handlers collapse the same way.
    lua = runtime()
    lua.execute('profStep = 12; for i = 1, 10 do fire("PLAYER_STARTED_MOVING") end; profStep = 0')
    perf = [e for e in entries(lua) if e.split(" ", 4)[3] == "perf"]
    assert len(perf) == 1 and perf[0].endswith("(x10)"), perf
    print("ok test_repeated_errors_collapse_and_are_rate_limited")


def test_many_changed_settings_are_not_truncated_in_the_header():
    lua = new_runtime()
    lua.execute(EXTRA_STUBS)
    lua.execute(
        "GoldPerHourDB = { settings = { debugLog = true, scale = 1.3, statsScale = 1.2, tooltipItems = 9, "
        "wealthInterval = 3600, minDropQuality = 4, minDropValue = 77, ahMinValue = 12, idlePauseMinutes = 7, "
        "hudCompact = true, hudDarkTheme = true, hudLocked = true, minimapButton = true, announceReset = false, "
        "resumeAfterReload = false, afkAutoPause = false, trackAlways = false, autoStart = true, language = 'de', "
        "priceSource = 'vendor', dropAlertSound = false, dropAlertToast = false, deductAhCut = false } }"
    )
    load_addon(lua)
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    joined = " ".join(e for e in entries(lua) if " setting " in e)
    for key in ("scale=1.3", "tooltipItems=9", "priceSource=vendor", "dropAlertToast=false", "deductAhCut=false"):
        assert key in joined, (key, joined)
    assert all(len(e) < 480 for e in entries(lua))
    print("ok test_many_changed_settings_are_not_truncated_in_the_header")


def test_off_path_call_sites_do_no_work_while_the_log_is_off():
    lua = runtime(debug=False, group=True)
    lua.execute(
        """
      zoneCalls, groupCalls = 0, 0
      local rz, ig = GetRealZoneText, IsInGroup
      GetRealZoneText = function(...) zoneCalls = zoneCalls + 1; return rz and rz(...) or "Zone" end
      IsInGroup = function(...) groupCalls = groupCalls + 1; return ig(...) end
    """
    )
    lua.execute('fire("PLAYER_ENTERING_WORLD", false, false)')
    zone_calls = lua.eval("zoneCalls")
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute("closeLoot()")
    assert zone_calls == 0, "GetRealZoneText is not called for the log while it is off"
    print("ok test_off_path_call_sites_do_no_work_while_the_log_is_off")


def test_settings_page_button_follows_the_language():
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    lua = runtime(debug=True)
    lua.execute("NS.Stats.Show('settings')")
    assert lua.eval("NS.statsUi.settings.debugFlushBtn.label.text") == "Write log now (reload)"
    lua.execute("GoldPerHourDB.settings.language = 'de'; NS.ApplyLanguage()")
    assert lua.eval("NS.statsUi.settings.debugFlushBtn.label.text") == "Log jetzt schreiben (Reload)"
    print("ok test_settings_page_button_follows_the_language")


def test_report_script_does_not_execute_the_log_file():
    import debug_report

    with tempfile.TemporaryDirectory() as tmp:
        for body in (
            "python.builtins.print('ESCAPED')\nGoldPerHourDebugDB = { entries = {} }",
            "local p = python and python.eval and python.eval('1')\nGoldPerHourDebugDB = { entries = {}, p = p }",
            "GoldPerHourDebugDB = { entries = { python and 'has-python' or '1 100 +1 loot clean' } }",
        ):
            path = os.path.join(tmp, "evil.lua")
            with open(path, "w", encoding="utf-8") as fh:
                fh.write(body.replace("\\n", "\n"))
            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                code = debug_report.main(["--file", path, "--json", "--last", "0"])
            assert "ESCAPED" not in out.getvalue() and "ESCAPED" not in err.getvalue(), body
            assert "has-python" not in out.getvalue(), "the python bridge is not visible to the log file"
            if code == 0:
                json.loads(out.getvalue())  # a clean (possibly empty) report
            else:
                assert "error" in err.getvalue()
    print("ok test_report_script_does_not_execute_the_log_file")


def test_toc_lists_the_log_and_its_saved_variable():
    fields, files = toc()
    assert "GoldPerHourDebugDB" in fields["SavedVariables"].replace(" ", "").split(",")
    assert "GoldPerHourDB" in fields["SavedVariables"].replace(" ", "").split(",")
    assert "Debug.lua" in files and files.index("Debug.lua") < files.index("Valuation.lua")
    print("ok test_toc_lists_the_log_and_its_saved_variable")


def test_report_script_reads_a_log_written_by_the_addon():
    import debug_report

    lua = runtime(group=True)
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute("fire('LOOT_SLOT_CLEARED', 1); fire('CHAT_MSG_LOOT', mine(ORE_LINK)); closeLoot()")
    settle(lua)
    lua.execute('GetMoney = function() error("report me") end; fire("PLAYER_MONEY")')
    saved = lua.execute(SERIALIZE)("GoldPerHourDebugDB", lua.globals().GoldPerHourDebugDB)

    def run(*args, env=None):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            code = debug_report.main(list(args))
        return code, out.getvalue()

    with tempfile.TemporaryDirectory() as tmp:
        sv = os.path.join(tmp, "WTF", "Account", "SYNTHETIC", "SavedVariables")
        os.makedirs(sv)
        path = os.path.join(sv, "GoldPerHour.lua")  # the client writes all SavedVariables of an addon into one file
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(saved)
        # Found through WOW_FOREVER_DIR without naming the account.
        old = os.environ.get("WOW_FOREVER_DIR")
        os.environ["WOW_FOREVER_DIR"] = tmp
        try:
            code, out = run("--json", "--last", "0")
        finally:
            if old is None:
                os.environ.pop("WOW_FOREVER_DIR")
            else:
                os.environ["WOW_FOREVER_DIR"] = old
        assert code == 0
        report = json.loads(out)
        assert report["summary"]["entries"] == len(entries(lua)) and report["summary"]["errorCount"] == 1
        assert "addon " in report["lastHeader"] and report["counters"]["loot"] >= 1
        cats = {e["cat"] for e in report["entries"]}
        assert {"loot", "slot", "chat", "err"} <= cats, cats
        # Filters.
        code, out = run("--file", path, "--json", "--cat", "bag,err", "--last", "0")
        assert {e["cat"] for e in json.loads(out)["entries"]} <= {"bag", "err"}
        code, out = run("--file", path, "--json", "--grep", "item 2770", "--last", "0")
        found = json.loads(out)["entries"]
        assert found and all("item 2770" in e["msg"].lower() for e in found)
        code, out = run("--file", path, "--json", "--since", "1s", "--last", "0")
        assert 0 < len(json.loads(out)["entries"]) <= report["summary"]["entries"]
        code, out = run("--file", path, "--last", "5")
        assert "entries (5 shown)" in out and "counters" in out and "report me" in out
        code, out = run("--file", path, "--errors")
        assert "report me" in out and "shown)" not in out
        # Missing and broken files fail cleanly.
        code, _ = run("--file", os.path.join(tmp, "nothing.lua"))
        assert code == 1
        with open(os.path.join(tmp, "bad.lua"), "w") as fh:
            fh.write("GoldPerHourDebugDB = {")
        code, _ = run("--file", os.path.join(tmp, "bad.lua"))
        assert code == 1
    print("ok test_report_script_reads_a_log_written_by_the_addon")


def test_marks_outlive_the_ring_and_tally_reaches_the_footer():
    lua = runtime()
    lua.execute('NS.DebugMark("suspect", "kept %d", 1); NS.DebugTally("gained", 40); NS.DebugTally("gained", 2)')
    lua.execute('for i = 1, 12000 do NS.Debug("loot", "entry %d", i) end')
    assert not any(" suspect kept 1" in e for e in entries(lua)), "the ring rotated the entry away"
    raw = lua_to_py(lua.globals().GoldPerHourDebugDB)
    assert any(" suspect kept 1" in m for m in values(raw["marks"])), raw["marks"]
    assert lua_to_py(lua.eval("NS.DebugStatus()"))["marks"] == 1
    lua.execute('fire("PLAYER_LOGOUT")')
    assert any("totals: gained=42" in e for e in entries(lua)), entries(lua)[-3:]
    raw = lua_to_py(lua.globals().GoldPerHourDebugDB)
    assert raw["session"]["tally"]["gained"] == 42
    lua.execute("for i = 1, 300 do NS.DebugMark('suspect', 'm %d', i) end")
    assert lua_to_py(lua.eval("NS.DebugStatus()"))["marks"] == 200, "marks are capped"
    lua.execute("NS.DebugClear()")
    assert lua_to_py(lua.eval("NS.DebugStatus()"))["marks"] == 0
    print("ok test_marks_outlive_the_ring_and_tally_reaches_the_footer")


def test_late_chat_money_line_is_traced_and_marked():
    # The loot coin is booked from the money change; its chat line comes 1.7 s later, after the 1.5 s claim window.
    lua = runtime()
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute(
        """
      fire('LOOT_SLOT_CLEARED', 1); closeLoot()
      now = now + 0.2; money = money + 499; fire('PLAYER_MONEY')
      now = now + 1.7; fire('CHAT_MSG_MONEY', 'You loot 4 Silver, 99 Copper.')
    """
    )
    log = text(lua)
    assert "queue recentLoot: 499 expired unmatched after 1.700 s (window 1.50 s)" in log, log
    assert "chat money line 499: 1.700 s after the last money change (+499)" in log, log
    assert "queues recentLoot=[499@1.70]" in log, log
    raw = lua_to_py(lua.globals().GoldPerHourDebugDB)
    marks = values(raw["marks"])
    assert len(marks) == 1 and " suspect chat money line 499 booked as [" in marks[0] and "expired 1.700 s old" in marks[0], marks
    tally = raw["session"]["tally"]
    assert tally["moneyGained"] == 499 and tally["lootCoinByChange"] == 499 and tally["lootCoinByChat"] == 499, tally
    print("ok test_late_chat_money_line_is_traced_and_marked")


def test_timely_chat_money_line_is_covered_and_not_marked():
    lua = runtime()
    open_loot(lua, [("ORE_LINK", 1, MOB)])
    lua.execute(
        """
      fire('LOOT_SLOT_CLEARED', 1); closeLoot()
      now = now + 0.2; money = money + 499; fire('PLAYER_MONEY')
      now = now + 0.3; fire('CHAT_MSG_MONEY', 'You loot 4 Silver, 99 Copper.')
    """
    )
    log = text(lua)
    assert "covered by the loot coin its money change booked" in log, log
    raw = lua_to_py(lua.globals().GoldPerHourDebugDB)
    assert not raw["marks"] and raw["session"]["tally"].get("lootCoinByChat") is None
    print("ok test_timely_chat_money_line_is_covered_and_not_marked")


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
