#!/bin/zsh
# Run every check before a commit: the Swift build (no warnings), the Swift
# tests, and the bridge lint, types and tests in the studiotools environment.
set -euo pipefail
cd "${0:A:h}/.."
studiotools="${STUDIOTOOLS_PATH:-${PWD:h}/studiotools}"

log=$(mktemp)
swift build -c release 2>&1 | tee "$log" | grep -E "error:|warning:" || true
if grep -qE "(error|warning):" "$log"; then
  echo "Swift build has errors or warnings." >&2
  exit 1
fi
swift test 2>&1 | tail -1

uv run --quiet --project "$studiotools" ruff format --check bridge
uv run --quiet --project "$studiotools" ruff check bridge
uv run --quiet --project "$studiotools" mypy --strict bridge/recorder_bridge.py
uv run --quiet --project "$studiotools" pytest bridge -q
echo "All checks passed."
