#!/bin/zsh
# Build "build/ScenesRecorder.app" and sign it.
#
#   scripts/build-app.sh            release build, signed
#   scripts/build-app.sh --install  also copy it to /Applications and open it
#
# The signature uses a stable identity (Developer ID Application, else Apple
# Development) so that macOS keeps the Screen Recording and Accessibility
# grants across builds. SIGN_IDENTITY overrides the choice. BUILD overrides
# the build number, to check the update of an old version.
set -euo pipefail
cd "${0:A:h}/.."
archs=()
if [[ "${1:-}" == "--universal" ]]; then
  archs=(--arch arm64 --arch x86_64)
fi
swift build -c release --product ScenesRecorder -Xswiftc -warnings-as-errors "${archs[@]}"
bin=$(swift build -c release --show-bin-path "${archs[@]}")

app="build/ScenesRecorder.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# Debug entries hold the source paths of this Mac.
strip -S -o "$app/Contents/MacOS/ScenesRecorder" "$bin/ScenesRecorder"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/"

version=$(git describe --tags --always 2>/dev/null || echo 0)
build=${BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 0)}
sed -e "s|__VERSION__|0.1.${build}|" -e "s|__BUILD__|${build}|" \
  Resources/Info.plist > "$app/Contents/Info.plist"

identity="${SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
  identity=$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')
fi
if [[ -z "$identity" ]]; then
  identity=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')
fi
timestamp=--timestamp=none
if [[ "$identity" == "Developer ID Application:"* ]]; then
  timestamp=--timestamp
fi
codesign --force --options runtime "$timestamp" \
  --entitlements Resources/ScenesRecorder.entitlements \
  --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
echo "Built $app ($version, signed: ${identity:-ad hoc})"

if [[ "${1:-}" == "--install" ]]; then
  if pgrep -x ScenesRecorder >/dev/null; then
    echo "Quit ScenesRecorder before you install the app." >&2
    exit 1
  fi
  rm -rf "/Applications/ScenesRecorder.app"
  cp -R "$app" /Applications/
  open "/Applications/ScenesRecorder.app"
fi
