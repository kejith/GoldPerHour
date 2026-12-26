# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Room below two hard limits of the game's Lua 5.1: 200 local variables per function (the main chunk of a file is
one) and 60 upvalues per function. A file above one of them does not load at all.

    uv run tests/test_lua_limits.py

Every file is compiled under Lua 5.1 and the counts are read from the bytecode. A failure means: move a part of the
file to a new one (see HudTooltip.lua or StatsData.lua), or split the function.
"""

import struct

from lupa.lua51 import LuaRuntime

from test_lua51_lint import ROOT, addon_files

MAX_LOCALS, MAX_UPVALUES = 200, 60
FREE_LOCALS, FREE_UPVALUES = 15, 5  # what has to stay free for the next features


class Chunk:
    """Reads the output of string.dump (Lua 5.1); every function becomes {line, upvalues, locals, children}."""

    def __init__(self, data):
        assert data[:5] == b"\x1bLua\x51", data[:5]
        self.order = "<" if data[6] else ">"
        self.size_int, self.size_t, self.size_code, self.size_number = data[7:11]
        self.data, self.pos = data, 12
        self.main = self.function()

    def skip(self, count):
        self.pos += count

    def number(self, size):
        value = struct.unpack_from(self.order + {1: "B", 4: "I", 8: "Q"}[size], self.data, self.pos)[0]
        self.pos += size
        return value

    def int(self):
        return self.number(self.size_int)

    def string(self):
        self.skip(self.number(self.size_t))

    def constant(self):
        kind = self.number(1)  # 0 nil, 1 boolean, 3 number, 4 string
        if kind == 4:
            self.string()
        else:
            self.skip({0: 0, 1: 1, 3: self.size_number}[kind])

    def function(self):
        self.string()  # source name
        line = self.int()
        self.int()  # last line
        upvalues = self.number(1)
        self.skip(3)  # parameters, varargs, stack size
        size = self.int()
        self.skip(size * self.size_code)
        for _ in range(self.int()):
            self.constant()
        children = [self.function() for _ in range(self.int())]
        self.skip(self.int() * self.size_int)  # line numbers
        scopes = []
        for _ in range(self.int()):
            self.string()
            start, end = self.int(), self.int()
            # The locals of the function body end before the final return: count that one too, or the last is missed.
            scopes.append((start, end + 1 if end == size - 1 else end))
        for _ in range(self.int()):
            self.string()  # upvalue names
        # The most locals that are in scope at one time.
        most = max((sum(a <= start < b for a, b in scopes) for start, _ in scopes), default=0)
        return {"line": line, "upvalues": upvalues, "locals": most, "children": children}


def functions(fn):
    yield fn
    for child in fn["children"]:
        yield from functions(child)


def measure(source, name):
    """(locals of the main chunk, locals of the fullest function, upvalues of the fullest function, both with line)"""
    lua = LuaRuntime(encoding="latin-1")
    dump = lua.eval("function(src, name) return string.dump(assert(loadstring(src, name))) end")
    main = Chunk(dump(source.decode("latin-1"), "@" + name).encode("latin-1")).main
    inner = list(functions(main))[1:] or [{"line": 0, "upvalues": 0, "locals": 0}]
    return (
        main["locals"],
        max((f["locals"], f["line"]) for f in inner),
        max((f["upvalues"], f["line"]) for f in inner),
    )


def test_every_file_keeps_a_reserve():
    problems = []
    print(f"{'file':<22} free top-level locals   free upvalues of the fullest function")
    for name in addon_files():
        with open(f"{ROOT}/{name}", "rb") as f:
            top, (most, line), (upvalues, up_line) = measure(f.read(), name)
        print(f"{name:<22} {MAX_LOCALS - top:>21}   {MAX_UPVALUES - upvalues:>13} (line {up_line})")
        if MAX_LOCALS - top < FREE_LOCALS:
            problems.append(f"{name}: {top} of {MAX_LOCALS} top-level locals, keep {FREE_LOCALS} free")
        if MAX_LOCALS - most < FREE_LOCALS:
            problems.append(f"{name}:{line}: {most} of {MAX_LOCALS} locals, keep {FREE_LOCALS} free")
        if MAX_UPVALUES - upvalues < FREE_UPVALUES:
            problems.append(f"{name}:{up_line}: {upvalues} of {MAX_UPVALUES} upvalues, keep {FREE_UPVALUES} free")
    assert not problems, "\n" + "\n".join(problems)
    print("ok test_every_file_keeps_a_reserve")


def test_counts_match_the_compiler():
    names = [f"v{i}" for i in range(MAX_LOCALS)]
    chunk = "\n".join(f"local {n} = 1" for n in names)
    assert measure(chunk.encode(), "a.lua")[0] == MAX_LOCALS
    closure = chunk + "\ndo end\nfunction F() return " + " + ".join(names[:MAX_UPVALUES]) + " end"
    assert measure(closure.encode(), "a.lua")[2] == (MAX_UPVALUES, MAX_LOCALS + 2)
    # Locals of finished blocks do not count.
    blocks = "do local a, b = 1, 2 end\nlocal c = 'x'\ndo local d = 0.5 end"
    assert measure(blocks.encode(), "a.lua")[0] == 2
    for over in (chunk + "\nlocal one = 1", closure.replace(" end", " + v60 end")):
        assert LuaRuntime().eval("function(src) return (loadstring(src)) end")(over) is None
    print("ok test_counts_match_the_compiler")


if __name__ == "__main__":
    test_counts_match_the_compiler()
    test_every_file_keeps_a_reserve()
    print("all ok")
