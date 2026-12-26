# /// script
# requires-python = ">=3.11"
# dependencies = ["lupa>=2.0"]
# ///
"""Every text of the catalogs is used somewhere: a key that no code reads has to go from all languages.

    uv run tests/test_locale_keys.py

That every language has the same keys is checked in tests/test_languages.py.
"""

import glob
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from test_languages import texts  # noqa: E402
from test_lua51_lint import blank  # noqa: E402

ROOT = os.path.join(HERE, "..")
CATALOG = re.compile(r"Locales?(_\w+)?\.lua")
FIELD = re.compile(r"\.\s*([A-Za-z_]\w*)")
# Keys the code puts together: the literal part as it stands in the code -> the keys it can produce.
COMPUTED = {
    "scat_": r"scat_\w+",
    "priceKind_": r"priceKind_\w+",
    "reportPeriod_": r"reportPeriod_\w+",
    "reportPrev_": r"reportPrev_\w+",
    "todDay": r"todDay\d+",
    "q": r"q\d",
    "lang": r"lang(Auto|En|De|Es|Fr|Ru|Pt)",
}
# Read by nothing in the addon: the language tests tell the languages apart with it.
KEPT = {"perHour"}
LOOKUP = re.compile(r'\bL\["(\w*)" \.\.')


def sources():
    for path in sorted(glob.glob(os.path.join(ROOT, "*.lua"))):
        if not CATALOG.fullmatch(os.path.basename(path)):
            with open(path, encoding="utf-8") as f:
                yield os.path.basename(path), f.read()


def unused(keys, files):
    """The keys that are neither a field (L.key) nor a string ("key") nor one of the COMPUTED ones."""
    words, prefixes = set(), set()
    for _, src in files:
        code, strings = blank(src)
        words.update(FIELD.findall(code))
        words.update(text for _, text in strings)
        prefixes.update(LOOKUP.findall(src))
    unknown = prefixes - COMPUTED.keys()
    assert not unknown, f"new computed keys, add them to COMPUTED: {sorted(unknown)}"
    patterns = [re.compile(COMPUTED[p]) for p in prefixes]

    def is_used(key):
        # The settings page finds the help of the label "setScale" as "tipScale".
        if key.startswith("tip") and "set" + key[3:] in keys and "set" + key[3:] in words:
            return True
        return key in words or any(p.fullmatch(key) for p in patterns)

    return sorted(k for k in keys if not is_used(k))


def test_no_unused_texts():
    left = unused(set(texts("enUS")[2]) - KEPT, list(sources()))
    assert not left, f"texts no code uses, remove them from all languages: {left}"
    print("ok test_no_unused_texts")


def test_checker_finds_what_it_claims():
    keys = {"title", "start", "setScale", "tipScale", "tipGone", "q3", "quit", "old"}
    code = 'local a, b = L.title, L["q" .. n] -- L.old\nAddRow("setScale", "start")'
    assert unused(keys, [("a.lua", code)]) == ["old", "quit", "tipGone"]
    print("ok test_checker_finds_what_it_claims")


if __name__ == "__main__":
    test_checker_finds_what_it_claims()
    test_no_unused_texts()
    print("all ok")
