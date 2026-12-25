# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""The languages besides English and German: complete texts, language choice and chat lines of those clients.

    uv run tests/test_languages.py
"""

import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_addon import load_addon, lua_to_py, new_runtime  # noqa: E402

CLIENTS = {"esES": "es", "esMX": "es", "frFR": "fr", "ruRU": "ru", "ptBR": "pt"}
# Every format specifier the addon uses, "%%" included. No space flag: "5% de" in running text is not one.
SPECIFIER = re.compile(r"%(?:%|[-+#0]*\d*(?:\.\d+)?[sdif])")


def texts(client, setup=""):
    lua = new_runtime(client)
    if setup:
        lua.execute(setup)
    ns = load_addon(lua)
    return lua, ns, lua_to_py(ns.L)


def test_every_language_is_complete():
    english = texts("enUS")[2]
    for client in CLIENTS:
        translated = texts(client)[2]
        assert translated.keys() == english.keys(), (client, set(english) ^ set(translated))
        for key, text in english.items():
            assert SPECIFIER.findall(translated[key]) == SPECIFIER.findall(text), (client, key, translated[key])
        same = sum(translated[key] == text for key, text in english.items())
        assert same < len(english) / 5, f"{client}: {same} texts are still English"
    assert texts("esMX")[2] == texts("esES")[2]
    print("ok test_every_language_is_complete")


def test_language_setting():
    by_client = {choice: texts(client)[2]["perHour"] for client, choice in CLIENTS.items()}
    for choice, per_hour in by_client.items():
        lua, ns, shown = texts("enUS", 'GoldPerHourDB = { settings = { language = "%s" } }' % choice)
        assert shown["perHour"] == per_hour, (choice, shown["perHour"])
        assert shown["lang" + choice.capitalize()] != shown["langAuto"]
    print("ok test_language_setting")


def test_key_binding_names():
    english = texts("enUS")[0].globals().BINDING_NAME_GOLDPERHOUR_TOGGLE_HUD
    for client in CLIENTS:
        name = texts(client)[0].globals().BINDING_NAME_GOLDPERHOUR_TOGGLE_HUD
        assert name and name != english, (client, name)
    print("ok test_key_binding_names")


def test_money_lines_with_plural_escapes():
    setup = """
      GOLD_AMOUNT = "%d |4золотая:золотые:золотых;"
      SILVER_AMOUNT = "%d |4серебряная:серебряные:серебряных;"
      COPPER_AMOUNT = "%d |4медная монета:медные монеты:медных монет;"
    """
    _, ns, _ = texts("ruRU", setup)
    parse = ns.Ledger.ParseMoneyText
    for line in (
        "Ваша добыча: 1 золотая, 2 серебряные, 5 медных монет.",
        "Ваша добыча: 1 |4золотая:золотые:золотых;, 2 |4серебряная:серебряные:серебряных;, "
        "5 |4медная монета:медные монеты:медных монет;.",
    ):
        assert parse(line) == 10205, (line, parse(line))
    print("ok test_money_lines_with_plural_escapes")


def test_honor_reputation_and_exploration_lines():
    setup = """
      COMBATLOG_HONORAWARD = "Вы получили %d |4очко чести:очка чести:очков чести;."
      ERR_ZONE_EXPLORED_XP = "Открыта новая территория: %s. Получено %d |4очко:очка:очков; опыта."
      FACTION_STANDING_INCREASED = "Réputation auprès |2 %s augmentée de %d points."
    """
    _, ns, _ = texts("frFR", setup)
    assert ns.Metrics.ParseHonorText("Вы получили 21 очко чести.")[0] == 21
    assert ns.Metrics.ExploreAmount("Открыта новая территория: Степи. Получено 45 очков опыта.") == 45
    for line, faction in (
        ("Réputation auprès de Hurlevent augmentée de 25 points.", "Hurlevent"),
        ("Réputation auprès d'Orgrimmar augmentée de 25 points.", "Orgrimmar"),
    ):
        assert tuple(ns.Metrics.ParseRepText(line)) == (faction, 25), ns.Metrics.ParseRepText(line)
    print("ok test_honor_reputation_and_exploration_lines")


if __name__ == "__main__":
    test_every_language_is_complete()
    test_language_setting()
    test_key_binding_names()
    test_money_lines_with_plural_escapes()
    test_honor_reputation_and_exploration_lines()
    print("all ok")
