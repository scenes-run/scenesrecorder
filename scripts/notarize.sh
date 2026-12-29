#!/bin/zsh
# Make the universal app and disk image for a GitHub release.
set -euo pipefail
cd "${0:A:h}/.."
: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to the name of a notarytool keychain profile.}"
if [[ "${SIGN_IDENTITY:-}" != "Developer ID Application:"* ]]; then
  echo "Set SIGN_IDENTITY to the full Developer ID Application certificate name." >&2
  exit 1
fi
if [[ -n "$(git status --porcelain --untracked-files=no)" ]]; then
  echo "Commit your changes first: the commit count gives the version." >&2
  exit 1
fi

scripts/build-app.sh --universal
app="build/ScenesRecorder.app"
dmg=build/StudioRecorder.dmg
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for arch in arm64 x86_64; do
  lipo "$app/Contents/MacOS/ScenesRecorder" -verify_arch "$arch"
done
ditto -c -k --keepParent "$app" "$work/app.zip"
xcrun notarytool submit "$work/app.zip" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose "$app"

mkdir "$work/image"
ditto "$app" "$work/image/ScenesRecorder.app"
ln -s /Applications "$work/image/Applications"
# The window size and the icon places, saved by Finder.
cp Resources/DiskImage.DS_Store "$work/image/.DS_Store"
hdiutil create -ov -fs HFS+ -format UDZO -volname "ScenesRecorder" -srcfolder "$work/image" "$dmg"
codesign --force --timestamp --sign "$SIGN_IDENTITY" "$dmg"
xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
codesign --verify --strict "$dmg"
spctl --assess --type open --context context:primary-signature --verbose "$dmg"
(cd build && shasum -a 256 StudioRecorder.dmg | tee StudioRecorder.dmg.sha256)
