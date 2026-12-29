#!/bin/zsh
# Make the universal app and disk image for a GitHub release.
set -euo pipefail
cd "${0:A:h}/.."
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to the name of a notarytool keychain profile.}"
if [[ "${SIGN_IDENTITY:-}" != "Developer ID Application:"* ]]; then
  echo "Set SIGN_IDENTITY to the full Developer ID Application certificate name." >&2
  exit 1
fi

scripts/build-app.sh --universal
app="build/Studio Recorder.app"
dmg=build/StudioRecorder.dmg
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
lipo -verify_arch arm64 x86_64 "$app/Contents/MacOS/StudioRecorder"
ditto -c -k --keepParent "$app" "$work/app.zip"
xcrun notarytool submit "$work/app.zip" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose "$app"

mkdir "$work/image"
ditto "$app" "$work/image/Studio Recorder.app"
ln -s /Applications "$work/image/Applications"
hdiutil create -ov -format UDZO -volname "Studio Recorder" -srcfolder "$work/image" "$dmg"
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$dmg"
xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
codesign --verify --strict "$dmg"
spctl --assess --type open --context context:primary-signature --verbose "$dmg"
shasum -a 256 "$dmg"
