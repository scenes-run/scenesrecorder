#!/bin/zsh
# Build "build/Studio Recorder.app" and sign it.
#
#   scripts/build-app.sh            release build, signed
#   scripts/build-app.sh --install  also copy it to /Applications and open it
#
# The signature uses a stable identity (Developer ID Application, else Apple
# Development) so that macOS keeps the Screen Recording and Accessibility
# grants across builds. SIGN_IDENTITY overrides the choice.
set -euo pipefail
cd "${0:A:h}/.."
archs=()
if [[ "${1:-}" == "--universal" ]]; then
  archs=(--arch arm64 --arch x86_64)
fi
swift build -c release --product StudioRecorder -Xswiftc -warnings-as-errors "${archs[@]}"
bin=$(swift build -c release --show-bin-path "${archs[@]}")

app="build/Studio Recorder.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/StudioRecorder" "$app/Contents/MacOS/StudioRecorder"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/"

version=$(git describe --tags --always 2>/dev/null || echo 0)
build=$(git rev-list --count HEAD 2>/dev/null || echo 0)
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
  --entitlements Resources/StudioRecorder.entitlements \
  --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
echo "Built $app ($version, signed: ${identity:-ad hoc})"

if [[ "${1:-}" == "--install" ]]; then
  if pgrep -x StudioRecorder >/dev/null; then
    echo "Quit Studio Recorder before you install the app." >&2
    exit 1
  fi
  rm -rf "/Applications/Studio Recorder.app"
  cp -R "$app" /Applications/
  open "/Applications/Studio Recorder.app"
fi
