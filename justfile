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
