# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Tests for the session cash view: income of the running session (vendor and auction sales, quest gold, mail,
trade, other) next to its expenses, ns.SessionCash, the HUD "Cash" metric (bar, headline, tooltip), archived
sessions, the chat report, and the edge cases around loot coin, late group split lines, transfers and trackAlways.

    uv run tests/test_release22.py

Reuses the stubbed WoW API of test_addon.py. All data is synthetic.
"""

import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import load_addon, lua_to_py, mob_loot, new_runtime, printed, values  # noqa: E402


def fresh(locale="enUS", seed=None):
    lua = new_runtime(locale)
    if seed:
        lua.execute(seed)
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.globals().UI = ns.ui
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); flushTimers()')
    return lua, ns


def session(lua):
    return lua_to_py(lua.globals().GoldPerHourDB.session)


def cash(lua, entry="nil"):
    lua.execute(f"cashOut = {{ NS.SessionCash({entry}) }}")
    return values(lua_to_py(lua.globals().cashOut))


def cmd(lua, text):
    lua.execute("printed = {}")
    lua.execute(f'SlashCmdList.GOLDPERHOUR("{text}")')
    return printed(lua)


def plain(text):
    return re.sub(r"\|c[0-9a-fA-F]{8}|\|r|\|T.*?\|t", "", str(text))


def tooltip_of(lua, owner):
    lua.execute(f"""
      ttLines = {{}}
      GameTooltip.AddLine = function(_, t) ttLines[#ttLines + 1] = tostring(t) end
      GameTooltip.AddDoubleLine = function(_, l, r) ttLines[#ttLines + 1] = tostring(l) .. " | " .. tostring(r) end
      {owner}.scripts.OnEnter({owner})
    """)
    return [plain(x) for x in values(lua_to_py(lua.globals().ttLines))]


# A farm session: 3 Peacebloom (950 each) + 500 coin looted, then a vendor sale, an auction payout, quest gold,
# a repair and an AH purchase.
SALES = """
  now = now + 5                                       -- past the loot window's money grace
  fire("MERCHANT_SHOW")
  money = money + 1200; fire("PLAYER_MONEY")          -- vendor sale
  RepairAllItems(false)
  money = money - 300; fire("PLAYER_MONEY")           -- repair
  fire("MERCHANT_CLOSED")
  fire("MAIL_SHOW")
  inbox = { { sender = "Auction House", subject = "Auction successful: Peacebloom", money = 9500,
    invoiceType = "seller", itemName = "Peacebloom", playerName = "BuyerOne",
    bid = 10000, deposit = 0, consignment = 500, count = 10 } }
  TakeInboxMoney(1)
  money = money + 9500; fire("PLAYER_MONEY")          -- auction payout
  fire("MAIL_CLOSED")
  fire("QUEST_TURNED_IN", 42, 0, 2000)
  money = money + 2000; fire("PLAYER_MONEY")          -- quest gold
  fire("AUCTION_HOUSE_SHOW")
  money = money - 700; fire("PLAYER_MONEY")           -- AH purchase
  fire("AUCTION_HOUSE_CLOSED")
  flushTimers()
"""


def farm(lua):
    cmd(lua, "start")
    mob_loot(lua)
    lua.execute(SALES)


def test_session_books_income_by_kind_next_to_expenses():
    lua, _ = fresh()
    farm(lua)
    s = session(lua)
    assert s["income"] == 1200 + 9500 + 2000, s
    assert s["incomeByKind"] == {"vendor": 1200, "ah": 9500, "quest": 2000}, s["incomeByKind"]
    assert s["expenses"] == 1000 and s["expenseByKind"] == {"repair": 300, "ahBuy": 700}, s
    # Loot coin is in the session's coin, never in its income (the ledger books it as "loot" cashflow too).
    d = lua_to_py(lua.globals().GoldPerHourDB)
    assert d["coin"]["loot"] == 500 and d["gold"]["loot"] == 3 * 950 + 500
    assert "loot" not in s["incomeByKind"] and "dungeon" not in s["incomeByKind"]
    net, coin, income, expenses = cash(lua)
    assert (coin, income, expenses) == (500, 12700, 1000) and net == 500 + 12700 - 1000
    # The day's cashflow is unchanged by the session view.
    day = next(iter(d["daily"].values()))
    assert day["cashflow"]["income"]["vendor"] == 1200 and day["cashflow"]["income"]["loot"] == 500
    print("ok test_session_books_income_by_kind_next_to_expenses")


def test_paused_session_books_nothing_and_transfers_stay_out():
    lua, _ = fresh()
    # Paused: a vendor sale is cashflow of the day, not of the session.
    lua.execute('fire("MERCHANT_SHOW"); money = money + 800; fire("PLAYER_MONEY"); fire("MERCHANT_CLOSED")')
    assert (session(lua).get("income") or 0) == 0
    cmd(lua, "start")
    lua.execute("""
      -- Guild bank withdrawal and deposit only move gold.
      fire("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", Enum.PlayerInteractionType.GuildBanker)
      money = money + 5000; fire("PLAYER_MONEY")
      money = money - 2000; fire("PLAYER_MONEY")
      fire("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", Enum.PlayerInteractionType.GuildBanker)
      -- Account bank: neutral as well.
      fire("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", Enum.PlayerInteractionType.AccountBanker)
      money = money - 3000; fire("PLAYER_MONEY")
      fire("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", Enum.PlayerInteractionType.AccountBanker)
      flushTimers()
    """)
    s = session(lua)
    assert (s.get("income") or 0) == 0 and (s.get("expenses") or 0) == 0, s
    # Trade with another player is real income.
    lua.execute('fire("TRADE_SHOW"); money = money + 4000; fire("PLAYER_MONEY"); fire("TRADE_CLOSED"); flushTimers()')
    assert session(lua)["incomeByKind"] == {"trade": 4000}
    print("ok test_paused_session_books_nothing_and_transfers_stay_out")


def test_alt_mail_is_not_income():
    lua, _ = fresh()
    # The alt sends the gold first, so the transfer is in transit when the session collects it.
    lua.execute('fire("PLAYER_LOGOUT"); charName = "Bankalt"; money = 200000; now = now + 60')
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute("""
      fire("PLAYER_ENTERING_WORLD", true, false)
      fire("MAIL_SHOW")
      sendMailMoney = 50000; sendMailPrice = 30
      SendMail("Tester", "Funds", "")
      money = money - 50030; fire("PLAYER_MONEY")
      fire("MAIL_CLOSED"); flushTimers()
    """)
    lua.execute('fire("PLAYER_LOGOUT"); charName = "Tester"; money = 100000; now = now + 60')
    ns = load_addon(lua)
    lua.globals().NS = ns
    lua.execute('fire("PLAYER_ENTERING_WORLD", true, false); flushTimers()')
    cmd(lua, "start")
    lua.execute("""
      fire("MAIL_SHOW")
      inbox = { { sender = "Bankalt", subject = "Funds", money = 50000 } }
      TakeInboxMoney(1)
      money = money + 50000; fire("PLAYER_MONEY")
      inbox = { { sender = "Stranger", subject = "Thanks", money = 700 } }
      TakeInboxMoney(1)
      money = money + 700; fire("PLAYER_MONEY")
      fire("MAIL_CLOSED"); flushTimers()
    """)
    assert session(lua)["incomeByKind"] == {"mail": 700}, session(lua)
    print("ok test_alt_mail_is_not_income")


def test_late_group_split_line_takes_the_income_back():
    for track_always in ("true", "false"):
        lua, _ = fresh()
        lua.execute(f"GoldPerHourDB.settings.trackAlways = {track_always}")
        cmd(lua, "start")
        # In a group the money event can come before the "Your share" line: it is first booked as other income.
        lua.execute("""
          inGroup = true
          money = money + 1250; fire("PLAYER_MONEY")
        """)
        assert session(lua)["income"] == 1250, (track_always, session(lua))
        lua.execute('fire("CHAT_MSG_MONEY", "Your share of the loot is 12 Silver, 50 Copper."); flushTimers()')
        s = session(lua)
        d = lua_to_py(lua.globals().GoldPerHourDB)
        assert s["income"] == 0 and not s.get("incomeByKind"), (track_always, s)
        assert sum(d["coin"].values()) == 1250, (track_always, d["coin"])
        assert cash(lua)[0] == 1250
    print("ok test_late_group_split_line_takes_the_income_back")


def test_expenses_reach_the_session_without_trackalways():
    lua, _ = fresh()
    lua.execute("GoldPerHourDB.settings.trackAlways = false")
    cmd(lua, "start")
    lua.execute("""
      fire("MERCHANT_SHOW"); RepairAllItems(false); money = money - 400; fire("PLAYER_MONEY")
      money = money + 900; fire("PLAYER_MONEY"); fire("MERCHANT_CLOSED"); flushTimers()
    """)
    s = session(lua)
    assert s["expenses"] == 400 and s["income"] == 900, s
    d = lua_to_py(lua.globals().GoldPerHourDB)
    assert not d.get("ledger"), "no day bookings without trackAlways"
    print("ok test_expenses_reach_the_session_without_trackalways")


def test_hud_cash_bar_tooltip_and_click():
    lua, ns = fresh()
    cmd(lua, "start")
    mob_loot(lua)
    lua.execute("now = now + 1795; tick()")  # SALES adds the last 5 seconds
    lua.execute("NS.RefreshHUD()")
    assert "cash" not in values(lua_to_py(ns.ui.visibleMetricBars)), "loot coin alone shows no cash bar"
    lua.execute(SALES)
    lua.execute("NS.RefreshHUD()")
    assert "cash" in values(lua_to_py(ns.ui.visibleMetricBars))
    bar = ns.ui.metricBars.cash
    assert bar.shown and bar.nameText.text == "Cash"
    # +12200 net over half an hour: 24400/h.
    assert plain(bar.amount.text) == "+12200 · 24400/h", bar.amount.text
    lines = tooltip_of(lua, "UI.metricBars.cash")
    joined = " || ".join(lines)
    for want in ("Session (0:30:00) | +12200 · 24400/h", "Looted coins | +500", "Auction House Sales | +9500",
                 "Vendor Sales | +1200", "Quests | +2000", "Expenses | -1000", "not an addition to Gold/h",
                 "Cashflow tab"):
        assert want in joined, (want, lines)
    assert not any("Now " in x for x in lines), "cash has no rolling rate"
    # The main tooltip does not repeat the bar, but has the row while the bar is not on the HUD.
    lines = tooltip_of(lua, "UI.frame")
    assert not any(x.startswith("Cash |") for x in lines), lines
    lua.execute("GoldPerHourDB.settings.showHudCash = false; NS.RefreshHUD()")
    lines = tooltip_of(lua, "UI.frame")
    assert any(x.startswith("Cash | +12200") for x in lines), lines
    lua.execute("GoldPerHourDB.settings.showHudCash = true; NS.RefreshHUD()")
    # The bar opens the Cashflow tab.
    lua.execute('UI.metricBars.cash.scripts.OnMouseUp(UI.metricBars.cash, "LeftButton")')
    assert ns.Stats.ActiveTab() == "cashflow"
    # Toggle off in the display popover.
    lua.execute("""
      NS.HudMenuEntries()[1].onClick()
      UI.filterMenu.metricRows.cash.scripts.OnClick(UI.filterMenu.metricRows.cash)
    """)
    assert lua.globals().GoldPerHourDB.settings.showHudCash is False
    assert "cash" not in values(lua_to_py(ns.ui.visibleMetricBars)) and not bar.shown
    print("ok test_hud_cash_bar_tooltip_and_click")


def test_cash_headline_metric_negative_values_and_persistence():
    lua, ns = fresh()
    cmd(lua, "start")
    lua.execute("""
      fire("MERCHANT_SHOW"); money = money + 100; fire("PLAYER_MONEY")
      RepairAllItems(false); money = money - 3700; fire("PLAYER_MONEY"); fire("MERCHANT_CLOSED")
      now = now + 3600; tick(); flushTimers()
    """)
    # Picked in the HUD menu.
    pick = "for _, e in ipairs(NS.HudMenuEntries()) do if e.text == NS.L.%s then e.onClick() end end"
    lua.execute(pick % "metricCash")
    assert lua.globals().GoldPerHourDB.settings.hudMetric == "cash"
    assert plain(ns.ui.perHour.text) == "-3600" and ns.ui.perHourLabel.text == "Cash/h", ns.ui.perHour.text
    assert "-3600" in plain(ns.ui.session.text)
    assert "cash" not in values(lua_to_py(ns.ui.visibleMetricBars)), "the headline metric has no bar of its own"
    lua.execute(pick % "metricGold")
    assert lua.globals().GoldPerHourDB.settings.hudMetric == "gold"
    # The command and the saved setting survive a reload; a click on the rate opens the Cashflow tab.
    cmd(lua, "metric cash")
    lua.execute('UI.headline.scripts.OnClick(UI.headline, "LeftButton")')
    assert ns.Stats.ActiveTab() == "cashflow"
    lua.execute('fire("PLAYER_LOGOUT")')
    ns = load_addon(lua)
    assert lua.globals().GoldPerHourDB.settings.hudMetric == "cash"
    print("ok test_cash_headline_metric_negative_values_and_persistence")


def test_archive_resume_report_and_dashboard():
    lua, ns = fresh()
    farm(lua)
    lua.execute("now = now + 600; tick()")
    out = cmd(lua, "status")
    assert any(plain(x).startswith("GoldPerHour: Cash: +12200") for x in out), out
    lua.execute('NS.EditSession("current", "Herb run", nil, true, false)')
    cmd(lua, "reset")
    h = values(lua_to_py(lua.globals().GoldPerHourDB.history))[-1]
    assert h["income"] == 12700 and h["incomeByKind"] == {"vendor": 1200, "ah": 9500, "quest": 2000}, h
    assert h["expenses"] == 1000
    assert cash(lua, "GoldPerHourDB.history[#GoldPerHourDB.history]")[0] == 12200
    s = session(lua)
    assert s["income"] == 0 and s["incomeByKind"] == {}, s
    # The chat report names the cash rate of an archived session.
    lua.execute("rl = NS.BuildReportLine(GoldPerHourDB.history[#GoldPerHourDB.history])")
    line = lua.globals().rl
    assert "cash " in line and "/h" in line, line
    # Sessions view, its tooltip and the comparison render with the new fields.
    ns.Stats.Show("loot", "sessions")
    ns.Stats.Show("cashflow")
    # Resume brings the income back.
    lua.execute("ok = NS.ResumeArchivedSession(GoldPerHourDB.history[#GoldPerHourDB.history].id)")
    assert lua.globals().ok
    s = session(lua)
    assert s["income"] == 12700 and s["incomeByKind"]["ah"] == 9500
    print("ok test_archive_resume_report_and_dashboard")


def test_saved_income_survives_repair_and_bad_data_is_dropped():
    seed = """
      GoldPerHourDB = { schemaVersion = 2, settings = {}, gold = {}, coin = {}, items = {}, elapsed = 120,
        session = { income = 900, incomeByKind = { vendor = 900, bogus = "x" }, expenses = 0, expenseByKind = {},
          zones = {}, chars = {}, samples = {} },
        history = { { id = 1, elapsed = 600, gold = { loot = 100 }, coin = { loot = 100 }, income = "broken",
          incomeByKind = { ah = 400 } } } }
    """
    lua, _ = fresh(seed=seed)
    s = session(lua)
    assert s["income"] == 900 and s["incomeByKind"] == {"vendor": 900}, s
    h = values(lua_to_py(lua.globals().GoldPerHourDB.history))[0]
    assert "income" not in h and h["incomeByKind"] == {"ah": 400}, h
    assert cash(lua, "GoldPerHourDB.history[1]")[0] == 100
    print("ok test_saved_income_survives_repair_and_bad_data_is_dropped")


def test_mail_collection_keeps_the_idle_pause_away():
    lua, _ = fresh()
    lua.execute("""
      GoldPerHourDB.settings.afkAutoPause = true
      GoldPerHourDB.settings.idlePauseMinutes = 1
      SlashCmdList.GOLDPERHOUR("start")
      fire("MAIL_SHOW")
    """)
    for _ in range(3):
        lua.execute("""
          now = now + 40
          inbox = { { sender = "Auction House", subject = "Auction successful: Peacebloom", money = 950,
            invoiceType = "seller", itemName = "Peacebloom", playerName = "B", bid = 1000, deposit = 0,
            consignment = 50, count = 1 } }
          TakeInboxMoney(1)
          money = money + 950; fire("PLAYER_MONEY")
          tick()
        """)
    assert lua.globals().NS.ui.state == "running"
    assert session(lua)["incomeByKind"] == {"ah": 2850}
    print("ok test_mail_collection_keeps_the_idle_pause_away")


def test_german_texts_and_settings():
    lua, ns = fresh("deDE")
    en = lua_to_py(load_addon(new_runtime()).L)
    de = lua_to_py(ns.L)
    for k in ("metricCash", "cashCoin", "cashNone", "cashHint", "cashClickHint", "setHudCash", "tipHudCash",
              "chatReportCash"):
        assert k in en and k in de and de[k] != en[k], k
    for text in (en["usage"], de["usage"], en["helpPrices"], de["helpPrices"]):
        assert "metric <gold|xp|honor|rep|cash>" in text, text
    assert "Cash" in en["headlineClickHint"] and "Bargeld" in de["headlineClickHint"]
    ns.Stats.Show("settings")
    readme = open(os.path.join(HERE, "..", "README.md"), encoding="utf-8").read()
    assert "showHudCash" in readme and "Cash" in readme
    print("ok test_german_texts_and_settings")


# ---------------------------------------------------------------------------------------------------------------
# Money attribution fixes found in review
# ---------------------------------------------------------------------------------------------------------------

BANKER = "Enum.PlayerInteractionType.Banker = 8; Enum.PlayerInteractionType.CharacterBanker = 69"


def daily(lua):
    d = lua_to_py(lua.globals().GoldPerHourDB)
    return next(iter(d["daily"].values())) if d.get("daily") else {}


def test_warband_money_at_an_ordinary_banker_is_a_transfer():
    for order in ("account_first", "money_first"):
        lua, _ = fresh(seed=BANKER)
        cmd(lua, "start")
        lua.execute('fire("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", Enum.PlayerInteractionType.Banker)')
        if order == "account_first":
            lua.execute("""
              accountBankMoney = accountBankMoney + 50000; fire("ACCOUNT_MONEY")
              money = money - 50000; fire("PLAYER_MONEY")
            """)
        else:
            lua.execute("""
              money = money - 50000; fire("PLAYER_MONEY")
              accountBankMoney = accountBankMoney + 50000; fire("ACCOUNT_MONEY")
            """)
        # A withdrawal through the character bank frame, and a bank slot purchase that stays an expense.
        lua.execute("""
          fire("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", Enum.PlayerInteractionType.Banker)
          fire("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", Enum.PlayerInteractionType.CharacterBanker)
          money = money + 20000; fire("PLAYER_MONEY")
          accountBankMoney = accountBankMoney - 20000; fire("ACCOUNT_MONEY")
          money = money - 1000; fire("PLAYER_MONEY")           -- bank slot purchase
          now = now + 5; fire("ACCOUNT_MONEY")                   -- unrelated refresh takes nothing back
          fire("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", Enum.PlayerInteractionType.CharacterBanker)
          flushTimers()
        """)
        s = session(lua)
        assert (s.get("income") or 0) == 0, (order, s)
        assert s["expenses"] == 1000 and s["expenseByKind"] == {"other": 1000}, (order, s)
        cf = daily(lua)["cashflow"]
        assert cf["income"] == {} and cf["expense"] == {"other": 1000}, (order, cf)
        ledger = values(lua_to_py(lua.globals().GoldPerHourDB.ledger) or {})
        assert [e["amount"] for e in ledger if e["kind"] == "other"] == [1000], (order, ledger)
    print("ok test_warband_money_at_an_ordinary_banker_is_a_transfer")


def test_several_split_lines_for_one_money_change_count_once():
    lua, _ = fresh()
    cmd(lua, "start")
    lua.execute("""
      inGroup = true; now = now + 10
      money = money + 500; fire("PLAYER_MONEY")
      fire("CHAT_MSG_MONEY", "Your share of the loot is 3 Silver.")
      fire("CHAT_MSG_MONEY", "Your share of the loot is 2 Silver.")
      flushTimers()
    """)
    s = session(lua)
    d = lua_to_py(lua.globals().GoldPerHourDB)
    assert (s.get("income") or 0) == 0 and not s.get("incomeByKind"), s
    assert sum(d["coin"].values()) == 500, d["coin"]
    assert daily(lua)["cashflow"]["income"] == {"loot": 500}
    assert not [e for e in values(lua_to_py(d.get("ledger")) or {}) if e["kind"] == "other"]
    # The next real money change of an equal size is not swallowed by a stale claimed line.
    lua.execute('now = now + 0.3; money = money + 300; fire("PLAYER_MONEY"); flushTimers()')
    assert session(lua)["incomeByKind"] == {"other": 300}
    # Two money changes followed by one line that adds them up.
    lua.execute("""
      now = now + 5
      money = money + 120; fire("PLAYER_MONEY")
      money = money + 80; fire("PLAYER_MONEY")
      fire("CHAT_MSG_MONEY", "Your share of the loot is 2 Silver.")
      flushTimers()
    """)
    d = lua_to_py(lua.globals().GoldPerHourDB)
    assert session(lua)["incomeByKind"] == {"other": 300}, session(lua)
    assert sum(d["coin"].values()) == 700, d["coin"]
    print("ok test_several_split_lines_for_one_money_change_count_once")


def test_money_grace_after_loot_leaves_quest_vendor_and_trade_alone():
    lua, _ = fresh()
    cmd(lua, "start")
    mob_loot(lua, coins=0)
    lua.execute('now = now + 0.5; fire("QUEST_TURNED_IN", 42, 0, 2000); money = money + 2000; fire("PLAYER_MONEY")')
    mob_loot(lua, coins=0)
    lua.execute('now = now + 0.5; fire("MERCHANT_SHOW"); money = money + 3000; fire("PLAYER_MONEY"); fire("MERCHANT_CLOSED")')
    mob_loot(lua, coins=0)
    lua.execute('now = now + 0.5; fire("TRADE_SHOW"); money = money + 700; fire("PLAYER_MONEY"); fire("TRADE_CLOSED")')
    # Plain coin inside the grace window is still loot.
    mob_loot(lua, coins=0)
    lua.execute('now = now + 0.5; money = money + 40; fire("PLAYER_MONEY"); flushTimers()')
    d = lua_to_py(lua.globals().GoldPerHourDB)
    assert sum(d["coin"].values()) == 40, d["coin"]
    assert session(lua)["incomeByKind"] == {"quest": 2000, "vendor": 3000, "trade": 700}, session(lua)
    assert cash(lua) == [5740, 40, 5700, 0]
    print("ok test_money_grace_after_loot_leaves_quest_vendor_and_trade_alone")


def test_reconcile_debug_line_survives_nil_and_boolean_fields():
    lua, _ = fresh()
    cmd(lua, "debug on")
    assert lua.eval("NS.DebugEnabled()")
    lua.execute("ok, res = pcall(NS.Ledger.Reconcile, time() - 86400, time())")
    assert lua.globals().ok is True, lua.globals().res
    print("ok test_reconcile_debug_line_survives_nil_and_boolean_fields")


def test_auction_counters_follow_trackalways():
    lua, _ = fresh()
    lua.execute("GoldPerHourDB.settings.trackAlways = false")
    cmd(lua, "start")
    lua.execute("""
      fire("MAIL_SHOW")
      inbox = { { sender = "Auction House", subject = "Auction successful: Peacebloom", money = 9500,
        invoiceType = "seller", itemName = "Peacebloom", playerName = "BuyerOne",
        bid = 10000, deposit = 0, consignment = 500, count = 10 } }
      TakeInboxMoney(1)
      money = money + 9500; fire("PLAYER_MONEY")
      fire("MAIL_CLOSED")
      fire("AUCTION_HOUSE_SHOW"); money = money - 700; fire("PLAYER_MONEY"); fire("AUCTION_HOUSE_CLOSED")
      flushTimers()
    """)
    ah = daily(lua).get("ah") or {}
    assert all(v == 0 for v in ah.values()), ah
    s = session(lua)
    assert s["incomeByKind"] == {"ah": 9500} and s["expenseByKind"] == {"ahBuy": 700}, s
    assert lua.eval("NS.Ledger.AhNetProfit(time() - 86400, time() + 86400)") is not None
    print("ok test_auction_counters_follow_trackalways")


def test_quest_money_before_the_turn_in_is_booked_once():
    lua, _ = fresh()
    cmd(lua, "start")
    lua.execute("""
      now = now + 10
      money = money + 2000; fire("PLAYER_MONEY")
      fire("QUEST_TURNED_IN", 42, 0, 2000)
      flushTimers()
    """)
    s = session(lua)
    assert s["income"] == 2000 and s["incomeByKind"] == {"quest": 2000}, s
    assert daily(lua)["cashflow"]["income"] == {"quest": 2000}, daily(lua)["cashflow"]
    kinds = [e["kind"] for e in values(lua_to_py(lua.globals().GoldPerHourDB.ledger))]
    assert kinds == ["quest"], kinds
    # The turn-in did not leave a pending quest behind that would swallow the next equal gain.
    lua.execute('now = now + 0.5; money = money + 2000; fire("PLAYER_MONEY"); flushTimers()')
    assert session(lua)["incomeByKind"] == {"quest": 2000, "other": 2000}, session(lua)
    print("ok test_quest_money_before_the_turn_in_is_booked_once")


def test_money_event_before_the_slot_credits_the_corpse_that_dropped_it():
    def run(money_first):
        lua, _ = fresh()
        ev = 'money = money + 50; fire("PLAYER_MONEY")'
        lua.execute(f"""
          W1 = "Creature-0-1-2-3-299-0001"; W2 = "Creature-0-1-2-3-299-0002"; B1 = "Creature-0-1-2-3-113-0003"
          loot = {{
            {{ link = LINK, qty = 2, sources = {{ W1, 1, W2, 1 }} }},
            {{ slotType = 2, text = "50 Copper", sources = {{ B1, 50 }} }},
          }}
          fire("LOOT_READY"); fire("LOOT_OPENED")
          {ev if money_first else ""}
          fire("LOOT_SLOT_CLEARED", 2)
          {"" if money_first else ev}
          fire("LOOT_SLOT_CLEARED", 1)
          loot = {{}}; fire("LOOT_CLOSED"); flushTimers()
        """)
        mobs = lua_to_py(lua.globals().GoldPerHourDB.lootTracker.live.mobs)
        return {k: m.get("coin") for k, m in mobs.items()}

    first, slot_first = run(True), run(False)
    assert first == slot_first == {"mob:299": 0, "mob:113": 50}, (first, slot_first)
    print("ok test_money_event_before_the_slot_credits_the_corpse_that_dropped_it")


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
