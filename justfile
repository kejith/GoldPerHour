# Task runner for GoldPerHour. Run `just --list` to see all recipes.

set shell := ["bash", "-euo", "pipefail", "-c"]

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

# Renew the banner and the pictures of the CurseForge page (needs build/gameart)
store:
    uv run scripts/store_images.py

# What has to be updated by hand on CurseForge since the last release
store-status:
    @uv run scripts/store_images.py --check
    @last=$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null || true); \
    if [ -z "$last" ]; then echo "no release yet: upload everything in docs/store and paste docs/curseforge-description.md"; \
    else echo "since $last:"; git diff --name-status "$last" -- docs/store docs/curseforge-description.md; fi
