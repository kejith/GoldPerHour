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
