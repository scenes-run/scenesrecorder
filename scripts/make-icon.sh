#!/bin/zsh
# Draw Resources/AppIcon.icns from scripts/make-icon.swift.
set -euo pipefail
cd "${0:A:h}/.."
work=$(mktemp -d)
mkdir "$work/AppIcon.iconset"
swift scripts/make-icon.swift "$work/AppIcon.iconset"
iconutil -c icns "$work/AppIcon.iconset" -o Resources/AppIcon.icns
rm -rf "$work"
