# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Static check of the addon files for idioms the game's Lua 5.1 does not have.

    uv run tests/test_lua51_lint.py

Strings and comments are blanked out first, so only code is scanned. Every file must also compile under a real
Lua 5.1 and the whole suite runs on lupa.lua51 (see tests/test_addon.py).
"""

import glob
import os
import re
import sys

from lupa.lua51 import LuaRuntime

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")

# (pattern on code without strings and comments, explanation)
FORBIDDEN = [
    (r"\bgoto\b|::\w+::", "goto/labels do not exist in Lua 5.1"),
    (r"//", "integer division // is Lua 5.3+: use math.floor(a / b)"),
    (r"<<|>>", "shift operators are Lua 5.3+ (use the bit library of the client or arithmetic)"),
    (r"(?<![&])&(?![&])|~(?!=)", "bitwise & and ~ are Lua 5.3+"),
    (r"\btable\.unpack\b", "table.unpack is Lua 5.2+: the game provides the global unpack"),
    (r"\btable\.(move|pack)\b", "table.move/table.pack are Lua 5.2+/5.3+"),
    (r"\bmath\.(type|tointeger|ult)\b", "math.type/tointeger/ult are Lua 5.3+"),
    (r"\b(utf8|bit32)\.", "utf8/bit32 libraries do not exist in the game's Lua"),
    (r"\bstring\.(pack|unpack|packsize)\b", "string.pack/unpack are Lua 5.3+"),
    (r"<(const|close)>", "attributes <const>/<close> are Lua 5.4"),
    (r"\b_ENV\b", "_ENV is Lua 5.2+: use setfenv/getfenv"),
    (r"\brawlen\b", "rawlen is Lua 5.2+"),
    (r"\bload\s*\(\s*[\"'\w]", "load(string) is Lua 5.2+: 5.1 load takes a function, use loadstring"),
]
# Escapes that only exist from Lua 5.2 on, checked inside the raw string literals.
BAD_ESCAPES = re.compile(r"\\(x[0-9a-fA-F]{2}|z|u\{)")


def blank(src):
    """Replaces comments and string contents by spaces (keeps line numbers), returns (code, raw_strings)."""
    out, strings, i, n = [], [], 0, len(src)
    while i < n:
        c = src[i]
        if src.startswith("--", i):
            m = re.match(r"--\[(=*)\[", src[i:])
            if m:
                close = "]" + m.group(1) + "]"
                j = src.find(close, i)
                j = n if j < 0 else j + len(close)
            else:
                j = src.find("\n", i)
                j = n if j < 0 else j
            out.append(re.sub(r"[^\n]", " ", src[i:j]))
            i = j
        elif c in "\"'":
            j = i + 1
            while j < n and src[j] != c:
                j += 2 if src[j] == "\\" else 1
            strings.append((src.count("\n", 0, i) + 1, src[i + 1 : j]))
            out.append(c + re.sub(r"[^\n]", " ", src[i + 1 : j]) + c)
            i = j + 1
        elif c == "[" and re.match(r"\[=*\[", src[i:]):
            eq = re.match(r"\[(=*)\[", src[i:]).group(1)
            close = "]" + eq + "]"
            j = src.find(close, i)
            j = n if j < 0 else j + len(close)
            out.append(re.sub(r"[^\n]", " ", src[i:j]))
            i = j
        else:
            out.append(c)
            i += 1
    return "".join(out), strings


def addon_files():
    return sorted(os.path.basename(p) for p in glob.glob(os.path.join(ROOT, "*.lua")))


def test_no_lua54_idioms():
    problems = []
    for name in addon_files():
        with open(os.path.join(ROOT, name), encoding="utf-8") as f:
            src = f.read()
        code, strings = blank(src)
        for pattern, why in FORBIDDEN:
            for m in re.finditer(pattern, code):
                line = code.count("\n", 0, m.start()) + 1
                problems.append(f"{name}:{line}: {why}")
        for line, text in strings:
            if BAD_ESCAPES.search(text):
                problems.append(f"{name}:{line}: string escape \\x, \\z or \\u{{}} is Lua 5.2+")
    assert not problems, "\n" + "\n".join(problems)
    print("ok test_no_lua54_idioms")


def test_files_compile_under_lua51():
    lua = LuaRuntime(register_eval=False)
    assert lua.eval("_VERSION") == "Lua 5.1"
    check = lua.eval("function(src, name) local f, err = loadstring(src, name) return err end")
    for name in addon_files():
        with open(os.path.join(ROOT, name), encoding="utf-8") as f:
            err = check(f.read(), name)
        assert err is None, f"{name} does not compile under Lua 5.1: {err}"
    print("ok test_files_compile_under_lua51")


def test_checker_finds_what_it_claims():
    code, _ = blank('local a = 7 // 2 -- 8 // 3\nlocal s = "x // y"\ngoto done')
    hits = [why for pattern, why in FORBIDDEN if re.search(pattern, code)]
    assert any("integer division" in h for h in hits) and any("goto" in h for h in hits), hits
    assert code.count("//") == 1, code
    print("ok test_checker_finds_what_it_claims")


if __name__ == "__main__":
    test_checker_finds_what_it_claims()
    test_no_lua54_idioms()
    test_files_compile_under_lua51()
