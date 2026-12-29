#!/bin/zsh
# Make the pictures of the README again, with the demo project in
# Sources/ScenesRecorderCore/Demo.swift. Run it from a terminal that has
# Screen Recording access, and do not use the Mac for 30 seconds.
set -euo pipefail
cd "${0:A:h}/.."
swift build -c release --product ScenesRecorder -Xswiftc -warnings-as-errors
sandbox=$(mktemp -d)
trap 'rm -rf "$sandbox"' EXIT
mkdir -p docs/screenshots
SCENESRECORDER_SANDBOX="$sandbox" "$(swift build -c release --show-bin-path)/ScenesRecorder" \
  --screenshots "$PWD/docs/screenshots"
