#!/bin/zsh
# Publish a new build, or check and publish a draft from its original commit.
set -euo pipefail
cd "${0:A:h}/.."

fail() {
  print -u2 -- "$1"
  exit 1
}

check_only=false
if [[ "${1:-}" == --check ]]; then
  check_only=true
  shift
fi
tag=${1:-}
if (( $# > 1 )) || [[ $# == 1 && "$tag" != v0.1.<-> ]] || [[ $check_only == true && -z "$tag" ]]; then
  fail "Usage: scripts/release.sh [--check] [v0.1.N]"
fi

repo=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
main=$(gh api "repos/$repo/git/ref/heads/main" --jq .object.sha)
[[ $(git rev-parse --is-shallow-repository) == false ]] || fail "Fetch the full Git history first."
dmg=ScenesRecorder.dmg
if [[ -z "$tag" ]]; then
  [[ $(git rev-parse HEAD) == "$main" && -z $(git status --porcelain) ]] ||
    fail "Start with a clean copy of the latest commit on main."
  scripts/check.sh
  scripts/notarize.sh
  [[ $(git rev-parse HEAD) == "$main" && -z $(git status --porcelain) ]] ||
    fail "The source changed during the build."
  version=$(plutil -extract CFBundleShortVersionString raw build/ScenesRecorder.app/Contents/Info.plist)
  tag="v$version"
  gh release create "$tag" "build/$dmg" "build/$dmg.sha256" --repo "$repo" \
    --draft --target "$main" --title "ScenesRecorder $version" --generate-notes
fi

release=$(gh release view "$tag" --repo "$repo" --json isDraft,isPrerelease,assets,targetCommitish \
  --jq 'select(.isPrerelease | not) |
        select(([.assets[].name] | sort) == ["ScenesRecorder.dmg","ScenesRecorder.dmg.sha256"]) |
        if .isDraft then .targetCommitish else "published" end')
ref=$(gh api "repos/$repo/git/matching-refs/tags/$tag" --jq ".[] | select(.ref == \"refs/tags/$tag\") | .object.sha")
if [[ "$release" == published ]]; then
  [[ $check_only == true ]] || fail "$tag is already published."
  commit=$ref
else
  commit=$release
  [[ -z "$ref" || "$ref" == "$commit" ]] || fail "The tag already points to a different commit."
fi
[[ "$commit" =~ '^[0-9a-f]{40}$' ]] || fail "Expected a commit ID, disk image and checksum."
git merge-base --is-ancestor "$commit" "$main" || fail "Check the release commit and fetch main."
build=$(git rev-list --count "$commit")
[[ "$tag" == "v0.1.$build" ]] || fail "The tag does not match the release commit."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
gh release download "$tag" --repo "$repo" --dir "$work"
cd "$work"
[[ $(shasum -a 256 "$dmg") == "$(<"$dmg.sha256")" ]] || fail "Incorrect disk image checksum."
xcrun stapler validate "$dmg"
spctl --assess --type open --context context:primary-signature --verbose "$dmg"
(
  hdiutil attach -quiet -readonly -nobrowse -mountpoint "$work/image" "$dmg"
  trap 'hdiutil detach -quiet "$work/image"' EXIT
  app="$work/image/ScenesRecorder.app"
  # The installed apps accept an update only with this signature (Updater.swift).
  codesign --verify --strict \
    -R='identifier "dev.opendle.scenesrecorder" and certificate leaf[subject.OU] = "32J9W47SH8"' "$app"
  xcrun stapler validate "$app"
  spctl --assess --type execute --verbose "$app"
  plist="$app/Contents/Info.plist"
  [[ "v$(plutil -extract CFBundleShortVersionString raw "$plist")" == "$tag" &&
     $(plutil -extract CFBundleVersion raw "$plist") == "$build" ]] || fail "Incorrect app version."
)
print -- "Checked $tag at $commit."
if [[ $check_only == false ]]; then
  latest=$(gh release list --repo "$repo" --json isLatest,tagName --jq '.[] | select(.isLatest) | .tagName')
  if [[ "$latest" == v0.1.<-> ]] && (( ${latest##*.} >= build )); then
    fail "The latest release is already $latest."
  fi
  gh release edit "$tag" --repo "$repo" --target "$commit" --draft=false --latest
  [[ $(gh api "repos/$repo/commits/$tag" --jq .sha) == "$commit" ]] || fail "Check the published tag."
fi
