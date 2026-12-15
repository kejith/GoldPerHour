"""Fails when the .toc version has no filled section in CHANGELOG.md.

    python3 tests/check_changelog.py
"""

import glob
import os
import re
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")


def main():
    tocs = glob.glob(os.path.join(ROOT, "*.toc"))
    if not tocs:
        sys.exit("no .toc found")
    with open(tocs[0], encoding="utf-8") as f:
        version = re.search(r"^## Version:\s*(\S+)", f.read(), re.M).group(1)
    with open(os.path.join(ROOT, "CHANGELOG.md"), encoding="utf-8") as f:
        text = f.read()
    match = re.search(rf"^## \[{re.escape(version)}\][^\n]*\n(.*?)(?=^## \[|\Z)", text, re.M | re.S)
    if not match or not match.group(1).strip():
        sys.exit(f"CHANGELOG.md has no entries for version {version}")
    print(f"changelog ok for {version}")


if __name__ == "__main__":
    main()
