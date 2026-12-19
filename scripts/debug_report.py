# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Reads the GoldPerHour debug log (the global GoldPerHourDebugDB in the SavedVariables file GoldPerHour.lua).

The client writes all SavedVariables of an addon into one file, so the log sits in GoldPerHour.lua next to the
GoldPerHourDB of the addon. The addon writes it only on /reload or logout (`/gph debug flush` reloads for you).

    uv run scripts/debug_report.py                       # header, counters, errors, the last 60 entries
    uv run scripts/debug_report.py --errors              # only the errors, with tracebacks
    uv run scripts/debug_report.py --cat loot,bag --since 30m --grep 2770
    uv run scripts/debug_report.py --json --last 500     # machine-readable
    uv run scripts/debug_report.py --file path/to/GoldPerHour.lua

The file is found through WOW_FOREVER_DIR (default: the WSL path of the Windows install) as
WTF/Account/*/SavedVariables/GoldPerHour.lua; the newest match wins. The file is treated as untrusted input (it may\ncome from a bug report): it is read in a Lua state without the Python bridge and without system libraries.
"""

import argparse
import glob
import json
import os
import re
import sys
import time

DEFAULT_DIR = "/mnt/c/Program Files (x86)/World of Warcraft/_forever_"
ENTRY = re.compile(r"^(\d+) (\d+) \+(\d+) (\w+) ?(.*)$", re.S)
UNITS = {"s": 1, "m": 60, "h": 3600, "d": 86400}


def find_file(explicit=None):
    if explicit:
        return explicit
    base = os.environ.get("WOW_FOREVER_DIR") or DEFAULT_DIR
    matches = glob.glob(os.path.join(base, "WTF", "Account", "*", "SavedVariables", "GoldPerHour.lua"))
    if not matches:
        raise FileNotFoundError(
            f"no GoldPerHour.lua below {base} (is the debug log on, and did you /reload or log out since?)"
        )
    return max(matches, key=os.path.getmtime)


def lua_table(value):
    """Plain Python structure from a lupa table (lists for 1..n arrays, dicts otherwise)."""
    if not hasattr(value, "items"):
        return value
    keys = list(value.keys())
    if keys and all(isinstance(k, (int, float)) for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
        return [lua_table(value[i]) for i in range(1, len(keys) + 1)]
    return {k: lua_table(v) for k, v in value.items()}


def load_db(path):
    from lupa import LuaRuntime

    with open(path, encoding="utf-8", errors="replace") as fh:
        source = fh.read()
    # A log file may come from anyone: no python.eval, no python.builtins, no system libraries.
    lua = LuaRuntime(register_eval=False, register_builtins=False, unpack_returned_tuples=True)
    lua.execute("python = nil")
    lua.execute("os, io, debug, require, package, dofile, loadfile, loadstring, load = nil")
    lua.execute(source)
    raw = lua.globals().GoldPerHourDebugDB
    if raw is None:
        raise ValueError("the file holds no GoldPerHourDebugDB (the debug log was off, or not written yet)")
    return lua_table(raw)


def parse_entry(line):
    m = ENTRY.match(line) if isinstance(line, str) else None
    if not m:
        return None
    seq, epoch, ms, cat, msg = m.groups()
    return {"seq": int(seq), "time": int(epoch), "ms": int(ms), "cat": cat, "msg": msg}


def parse_duration(text):
    m = re.fullmatch(r"(\d+)\s*([smhd]?)", text.strip())
    if not m:
        raise argparse.ArgumentTypeError(f"not a duration: {text!r} (use 90s, 30m, 2h, 1d)")
    return int(m.group(1)) * UNITS[m.group(2) or "m"]


def select(entries, cats=None, grep=None, since=None):
    out = entries
    if cats:
        out = [e for e in out if e["cat"] in cats]
    if grep:
        rx = re.compile(grep, re.I)
        out = [e for e in out if rx.search(e["msg"])]
    if since is not None and entries:
        cutoff = entries[-1]["time"] - since
        out = [e for e in out if e["time"] >= cutoff]
    return out


def fmt_time(epoch):
    return time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(epoch))


def fmt_entry(e):
    return f"{e['seq']:>6} {fmt_time(e['time'])} +{e['ms'] / 1000:8.1f}s {e['cat']:<8} {e['msg']}"


def build(db, args):
    entries = [e for e in (parse_entry(x) for x in (db.get("entries") or [])) if e]
    chosen = select(entries, set(args.cat.split(",")) if args.cat else None, args.grep, args.since)
    if args.last and args.last > 0:
        chosen = chosen[-args.last :]
    headers = [e for e in entries if e["cat"] == "session" and ": addon " in e["msg"] and ", client " in e["msg"]]
    return {
        "summary": {
            "entries": len(entries),
            "first": fmt_time(entries[0]["time"]) if entries else None,
            "last": fmt_time(entries[-1]["time"]) if entries else None,
            "dropped": db.get("dropped", 0),
            "logins": db.get("logins", 0),
            "errorCount": len(db.get("errors") or []),
        },
        "lastHeader": headers[-1]["msg"] if headers else None,
        "counters": db.get("counters") or {},
        "sessionCounters": (db.get("session") or {}).get("counters") or {},
        "errors": list(db.get("errors") or []),
        "marks": list(db.get("marks") or []),
        "totals": (db.get("session") or {}).get("tally") or {},
        "entries": chosen,
    }


def print_report(report, only_errors):
    s = report["summary"]
    print(f"{s['entries']} entries ({s['first']} .. {s['last']} UTC), {s['dropped']} dropped, {s['errorCount']} errors")
    if report["lastHeader"]:
        print("header:", report["lastHeader"])
    cats = sorted(report["counters"])
    if cats and not only_errors:
        print("counters (total / this session):")
        print("  " + ", ".join(f"{c} {report['counters'][c]}/{report['sessionCounters'].get(c, 0)}" for c in cats))
    if report["errors"]:
        print(f"errors ({len(report['errors'])}):")
        for text in report["errors"]:
            print("  " + text.replace("\n", "\n    "))
    if report["totals"] and not only_errors:
        print("totals (this login): " + ", ".join(f"{k}={v}" for k, v in sorted(report["totals"].items())))
    if report["marks"]:
        print(f"marks ({len(report['marks'])}):")
        for text in report["marks"]:
            print("  " + text)
    if only_errors:
        return
    print(f"entries ({len(report['entries'])} shown):")
    for e in report["entries"]:
        print(fmt_entry(e))


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--file", help="path of GoldPerHour.lua (default: found through WOW_FOREVER_DIR)")
    ap.add_argument("--cat", help="comma-separated categories, e.g. loot,bag,err")
    ap.add_argument("--grep", help="regular expression the message must match (case-insensitive)")
    ap.add_argument("--since", type=parse_duration, help="only entries this close to the newest one: 90s, 30m, 2h, 1d")
    ap.add_argument("--last", type=int, default=60, help="show the last N matching entries (0 = all, default 60)")
    ap.add_argument("--errors", action="store_true", help="only print the errors")
    ap.add_argument("--json", action="store_true", help="print JSON instead of text")
    args = ap.parse_args(argv)
    try:
        path = find_file(args.file)
        db = load_db(path)
    except (OSError, ValueError, FileNotFoundError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    except Exception as exc:  # a damaged file raises a LuaError
        print(f"error: cannot read the log: {exc}", file=sys.stderr)
        return 1
    report = build(db, args)
    if args.json:
        json.dump(report, sys.stdout, indent=1)
        print()
    else:
        print_report(report, args.errors)
    return 0


if __name__ == "__main__":
    sys.exit(main())
