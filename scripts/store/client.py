"""The addon in a client with a real layout: the game API of the tests, the widgets of layout.lua."""
import os
import pathlib
import sys
import time

import paint

# The addon turns dates into times: the same everywhere, so the pictures are too.
os.environ["TZ"] = "UTC"
time.tzset()

ROOT = paint.ROOT
sys.path.insert(0, str(ROOT / "tests"))
from test_addon import load_addon, new_runtime  # noqa: E402


class Client:
    def __init__(self, locale="enUS", setup=""):
        self.lua = lua = new_runtime(locale)
        host = lua.table_from({
            "measure": lambda t, f, s: sum(w for *_, w in paint.flow(t, f, s, 1e9)[0]),
            "wrap": self.wrap,
            "lines": lambda t, f, s, limit: len(paint.flow(t, f, s, limit)),
        })
        load = lua.eval("function(src, host) return assert((loadstring or load)(src, '@layout.lua'))(host) end")
        self.sim = load((pathlib.Path(__file__).parent / "layout.lua").read_text(encoding="utf-8"), host)
        if setup:
            lua.execute(setup)
        self.login()

    def login(self):
        """A fresh UI, as after a login or /reload; SavedVariables stay."""
        self.lua.execute("if UIParent.children then UIParent.children = { GameTooltip } end")
        self.ns = load_addon(self.lua)
        self.lua.globals().NS = self.ns

    @staticmethod
    def wrap(text, name, size, limit):
        return max(sum(w for *_, w in line) for line in paint.flow(text, name, size, limit))

    def run(self, code):
        return self.lua.execute(code)

    def render(self, base):
        """Paints the interface over a picture of 1366 x 768 units."""
        for item in self.sim.Draw().values():
            paint.paint(base, item)
        return base
