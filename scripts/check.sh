#!/bin/zsh
# On macOS, check the app and the core. Elsewhere, check the portable core.
set -euo pipefail
cd "${0:A:h}/.."

swift build -c release -Xswiftc -warnings-as-errors
swift test -Xswiftc -warnings-as-errors
