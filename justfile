# Task runner for GoldPerHour. Run `just --list` to see all recipes.

set shell := ["bash", "-euo", "pipefail", "-c"]

game := env("WOW_FOREVER_DIR", "/mnt/c/Program Files (x86)/World of Warcraft/_forever_")

# List all available recipes
default:
    @just --list

# Fast iteration check (seconds): all Lua-simulation tests
check-fast:
    for t in tests/test_*.py; do echo "==> $t"; uv run "$t"; done

# Full check, what CI runs: tests, formatting, privacy-relevant package layout
check: check-fast
    stylua --check .
    python3 tests/check_changelog.py

# Format all Lua files
fmt:
    stylua .

# Read the debug log the addon wrote (turn it on with /gph debug on, then /reload): e.g. just debug-report --errors
debug-report *args:
    uv run scripts/debug_report.py {{args}}

# The releases waiting on beta: one leaves per day (.github/workflows/release-train.yml)
stack:
    git fetch -q origin
    python3 scripts/release_train.py status

# Put beta back on top of main after a direct push to main, and update it on GitHub
stack-rebase:
    git fetch -q origin
    python3 scripts/release_train.py rebase --push

# Renew the banner and the pictures of the CurseForge page (needs build/gameart)
store:
    uv run scripts/store_images.py
    @# The WowUp Hub shows the screenshots of this folder.
    @rm -rf .previews && mkdir .previews && cp docs/store/[0-9]*.jpg .previews/

# What has to be updated by hand on CurseForge since the last release
store-status:
    @uv run scripts/store_images.py --check
    @last=$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null || true); \
    if [ -z "$last" ]; then echo "no release yet: upload everything in docs/store and paste docs/curseforge-description.md"; \
    else echo "since $last:"; git diff --name-status "$last" -- docs/store docs/curseforge-description.md; fi

# Files the desktop app writes there are kept; the stubs only fill in when they are missing
# Copy the addon into the game folder (WOW_FOREVER_DIR overrides the place); then /reload in the game
install:
    test -d "{{game}}/Interface/AddOns"
    rsync -rt --delete --include='/GoldPerHour.toc' --exclude='/AppRequest.lua' --include='/Bindings.xml' --include='/*.lua' --exclude='*' ./ "{{game}}/Interface/AddOns/GoldPerHour/"
    rsync -t --ignore-existing AppRequest.lua "{{game}}/Interface/AddOns/GoldPerHour/"
