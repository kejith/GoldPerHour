# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Fixes from the UI review in the game: order and format of money rows, sub button widths, names of unknown NPCs, the
last app command, the opaque HUD tooltip and the radio buttons and separators of the HUD menu.

    uv run tests/test_ui_review.py
"""

import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import load_addon, new_runtime  # noqa: E402


def fresh(seed="", locale="enUS"):
    lua = new_runtime(locale)
    if seed:
        lua.execute(seed)
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false)')
    return lua, ns


def plain(text):
    return re.sub(r"\|c[0-9a-fA-F]{8}|\|r|\|T.*?\|t", "", str(text))


def rows(ns, col=1):
    out = []
    for i in range(1, 25):
        r = ns.statsUi.rows[i]
        if r is None or not r.shown:
            break
        out.append(plain(r.cols[col].text))
    return out


BOOK = """
  local day = NS.Ledger.DayKey()
  GoldPerHourDB.daily[day] = GoldPerHourDB.daily[day] or {}
  GoldPerHourDB.daily[day].cashflow = {
    income = { ah = 500, quest = 9000, vendor = 2000 }, expense = { repair = 100, ahBuy = 70000, trainer = 4000 } }
"""


def test_money_rows_start_with_the_largest_amount():
    lua, ns = fresh()
    lua.execute(BOOK)
    want = ["Quests", "Vendor Sales", "Auction House Sales", "AH Purchases", "Trainer", "Repairs"]
    for tab in ("overview", "cashflow"):
        lua.execute(f"NS.Stats.Show('{tab}')")
        names = [n for n in rows(ns) if n in want]
        assert names == want, (tab, rows(ns))
    print("ok test_money_rows_start_with_the_largest_amount")


def test_ah_cut_is_shown_like_every_other_amount():
    lua, ns = fresh()
    lua.execute("""
      GoldPerHourDB.ledger = { { t = time(), kind = "ah", dir = "in", amount = 608000, cut = 32000, item = "Dreamfoil" } }
      NS.Stats.Show("ah", "sales")
    """)
    assert rows(ns, 4) == ["-" + plain(ns.Money(32000))], rows(ns, 4)
    lua.execute('NS.Stats.Show("ah", "top")')
    assert rows(ns, 4) == [plain(ns.Money(32000))], rows(ns, 4)
    print("ok test_ah_cut_is_shown_like_every_other_amount")


def test_sub_buttons_get_the_width_of_their_label_when_one_does_not_fit():
    lua, ns = fresh(locale="deDE")
    lua.execute("NS.Stats.Show('loot', 'items')")
    lua.execute("""
      BTN = {}
      for i = 1, 7 do
        local b = NS.statsUi.subButtons[i]
        b.SetSize = function(self, w) self.w = w end
        b.label.GetUnboundedStringWidth = function(self) return #self.text * PER_CHAR end
        BTN[i] = b
      end
    """.replace("PER_CHAR", "(PX or 7)"))
    lua.execute("NS.Stats.Show('loot', 'items')")
    widths = [lua.eval(f"BTN[{i}].w") for i in range(1, 8)]
    texts = [lua.eval(f"#BTN[{i}].label.text * 7") for i in range(1, 8)]
    assert all(w >= t + 4 for w, t in zip(widths, texts)) and len(set(widths)) > 1, (widths, texts)
    assert sum(widths) + 6 * 4 <= 820 - 2 * ns.StatsUI.PAD - 4 * 58 - 3 * 4 - 12, widths
    lua.execute("PX = 3; NS.Stats.Show('loot', 'items')")  # everything fits: equal widths
    assert len({lua.eval(f"BTN[{i}].w") for i in range(1, 8)}) == 1
    print("ok test_sub_buttons_get_the_width_of_their_label_when_one_does_not_fit")


def test_unknown_npcs_are_asked_by_id():
    lua, ns = fresh("""
      asked, answers = {}, {}
      C_TooltipInfo = { GetHyperlink = function(link)
        asked[#asked + 1] = link
        local name = answers[link]
        return name and { lines = { { leftText = name } } } or nil
      end }
    """)
    name = lambda: lua.eval('NS.LootTracker.DisplayName({ fb = "npc", npcID = 10424, name = "NPC #10424" })')
    assert name() == "NPC #10424" and lua.eval("asked[1]") == "unit:Creature-0-0-0-0-10424-0000000000"
    assert name() == "NPC #10424" and lua.eval("#asked") == 1, "not again right away"
    lua.execute("now = now + 5; answers[asked[1]] = 'Crimson Gallant'")
    assert name() == "Crimson Gallant" and name() == "Crimson Gallant" and lua.eval("#asked") == 2
    assert lua.eval("GoldPerHourDB.mobNames[10424]") == "Crimson Gallant"
    # A creature the client never names is not asked for ever.
    for _ in range(10):
        lua.execute("now = now + 5")
        assert lua.eval('NS.LootTracker.DisplayName({ fb = "npc", npcID = 7 })') == "NPC #7"
    assert lua.eval("#asked") == 2 + 4
    print("ok test_unknown_npcs_are_asked_by_id")


def test_hud_tooltip_is_opaque_only_while_the_hud_owns_it():
    lua, ns = fresh("""
      hooks, sheets = {}, {}
      GameTooltip.HookScript = function(_, name, fn) hooks[name] = fn end
      local make = GameTooltip.CreateTexture
      GameTooltip.CreateTexture = function(self, ...)
        local t = make(self, ...)
        sheets[#sheets + 1] = t
        return t
      end
    """)
    for _ in range(2):
        lua.execute("NS.ui.frame.scripts.OnEnter(NS.ui.frame)")
        assert lua.eval("#sheets") == 1 and lua.eval("sheets[1].shown") is True
        lua.execute("hooks.OnHide(GameTooltip)")
        assert lua.eval("sheets[1].shown") is False
    lua.execute("NS.ui.frame.scripts.OnEnter(NS.ui.frame); hooks.OnTooltipCleared(GameTooltip)")
    assert lua.eval("sheets[1].shown") is False, "another owner filled the tooltip"
    print("ok test_hud_tooltip_is_opaque_only_while_the_hud_owns_it")


def test_hud_menu_radio_and_separators():
    lua, ns = fresh()
    lua.execute("NS.ui.menu.scripts.OnClick(NS.ui.menu, 'LeftButton')")
    menu = {}
    for i in range(1, 19):
        r = ns.StatsUI.PopupMenu.rows[i]
        if r is None or not r.shown:
            break
        menu[str(r.entry.text)] = r
    gold, xp = menu[ns.L.metricGold], menu[ns.L.metricXp]
    assert gold.ring.shown and gold.dot.shown and xp.ring.shown and not xp.dot.shown
    assert not menu[ns.L.stats].ring.shown and not menu[ns.L.stats].rule.shown
    assert menu[ns.L.hudMenuHeadline].rule.shown and menu[ns.L.tabSettings].rule.shown and not xp.rule.shown
    print("ok test_hud_menu_radio_and_separators")


if __name__ == "__main__":
    test_money_rows_start_with_the_largest_amount()
    test_ah_cut_is_shown_like_every_other_amount()
    test_sub_buttons_get_the_width_of_their_label_when_one_does_not_fit()
    test_unknown_npcs_are_asked_by_id()
    test_hud_tooltip_is_opaque_only_while_the_hud_owns_it()
    test_hud_menu_radio_and_separators()
    print("all ok")
