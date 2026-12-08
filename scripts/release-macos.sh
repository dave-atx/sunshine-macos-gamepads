#!/usr/bin/env bash
# Build, sign, notarize and (with --publish) release the fork's macOS app as a DMG.
#
#   scripts/release-macos.sh 2026.12.0             build, sign, notarize and staple the DMG; nothing is published
#   scripts/release-macos.sh 2026.12.0 --publish   upload that DMG as GitHub release v2026.12.0-gamepads, named
#                                                  Sunshine-gamepads-arm64.dmg there
#   scripts/release-macos.sh 2026.12.0 --no-notarize   build, sign and check the DMG only (packaging test)
#
# Reuses an already configured build directory (BUILD_DIR, default build/; see "Building from source" in the README)
# and upstream's packaging in cmake/packaging/macos.cmake, which bundles the Homebrew dylibs into the app and signs
# everything with the hardened runtime. Needs:
#   - SUNSHINE_MACOS_SIGN_IDENTITY in the build's CMake cache, or RELEASE_SIGN_IDENTITY: a Developer ID Application
#     certificate (name or SHA-1)
#   - notary credentials stored once with
#       xcrun notarytool store-credentials sunshine-gamepads --apple-id <id> --team-id <team>
#     (NOTARY_PROFILE picks another profile name)
#   - a clean tree on the commit to release, pushed, with SUNSHINE_FORK_VERSION in CMakeLists.txt and a
#     "## [VERSION]" section in CHANGELOG.fork.md (the release notes; it must have a date to publish)
set -euo pipefail

die() { echo "release-macos: $*" >&2; exit 1; }

VERSION="${1:-}"
PUBLISH=0 NOTARIZE=1
[[ "${2:-}" == --publish ]] && PUBLISH=1
[[ "${2:-}" == --no-notarize ]] && NOTARIZE=0
[[ "$VERSION" =~ ^[0-9]{4}\.[0-9]+\.[0-9]+$ ]] || die "usage: $0 YYYY.M.N [--publish | --no-notarize]"

cd "$(dirname "$0")/.."
BUILD_DIR="${BUILD_DIR:-build}"
NOTARY_PROFILE="${NOTARY_PROFILE:-sunshine-gamepads}"
REPO="${RELEASE_REPO:-dave-atx/sunshine-macos-gamepads}"
TAG="v${VERSION}-gamepads"
DMG_NAME="Sunshine-gamepads-${VERSION}-arm64.dmg"
# The release's own copy has no version in its name, so releases/latest/download/$RELEASE_ASSET always gets the
# newest; the release title and tag carry the version.
RELEASE_ASSET="Sunshine-gamepads-arm64.dmg"
APP="$BUILD_DIR/Sunshine.app"

# --- Preflight: everything that can fail before a long build.
[[ -f "$BUILD_DIR/CMakeCache.txt" ]] || die "$BUILD_DIR isn't configured; see Building from source in the README"
[[ -z "$(git status --porcelain --untracked-files=no)" ]] || die "uncommitted changes; commit or stash them first"
grep -q "set(SUNSHINE_FORK_VERSION \"$VERSION\")" CMakeLists.txt || die "CMakeLists.txt's SUNSHINE_FORK_VERSION isn't $VERSION"
heading=$(grep -m1 "^## \[$VERSION\]" CHANGELOG.fork.md) || die "CHANGELOG.fork.md has no \"## [$VERSION]\" section"
DMG="$BUILD_DIR/cpack_artifacts/$DMG_NAME"

# --- Publish the DMG an earlier run built: notes are the CHANGELOG.fork.md section for VERSION.
if [[ $PUBLISH == 1 ]]; then
  [[ "$heading" != *unreleased* ]] || die "CHANGELOG.fork.md still says $VERSION is unreleased; give it a date first"
  [[ -f "$DMG" ]] || die "no $DMG; run $0 $VERSION first"
  [[ "$(cat "$DMG.commit" 2>/dev/null)" == "$(git rev-parse HEAD)" ]] || die "$DMG wasn't built from HEAD"
  xcrun stapler validate -q "$DMG" || die "$DMG has no notarization ticket stapled"
  git fetch -q --no-recurse-submodules "https://github.com/$REPO.git" "$(git rev-parse --abbrev-ref HEAD)"
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse FETCH_HEAD)" ]] || die "HEAD isn't the pushed tip of its branch on $REPO"
  ! gh release view "$TAG" -R "$REPO" >/dev/null 2>&1 || die "release $TAG already exists"
  NOTES="$(mktemp)"
  awk -v h="^## \\\\[$VERSION\\\\]" '$0 ~ h { on = 1; next } on && /^## \[/ { exit } on' CHANGELOG.fork.md >"$NOTES"
  [[ -s "$NOTES" ]] || die "empty release notes from CHANGELOG.fork.md"
  STAGE="$(mktemp -d)"
  cp "$DMG" "$STAGE/$RELEASE_ASSET"
  gh release create "$TAG" "$STAGE/$RELEASE_ASSET" -R "$REPO" --target "$(git rev-parse HEAD)" \
    --title "Sunshine with macOS gamepads $VERSION" --notes-file "$NOTES"
  rm -rf "$NOTES" "$STAGE"
  exit 0
fi

# Rebuilding re-signs the app in place, which can kill a Sunshine running from it.
pgrep -qf "$(cd "$BUILD_DIR" && pwd)/Sunshine.app/" && die "Sunshine is running from $APP; stop it first (gs down)"
IDENTITY="${RELEASE_SIGN_IDENTITY:-$(sed -n 's/^SUNSHINE_MACOS_SIGN_IDENTITY:STRING=//p' "$BUILD_DIR/CMakeCache.txt")}"
[[ -n "$IDENTITY" ]] || die "no signing identity: set RELEASE_SIGN_IDENTITY or SUNSHINE_MACOS_SIGN_IDENTITY"
# Checks capture output before matching: with pipefail, grep -q exiting early fails the pipeline.
identities="$(security find-identity -v -p codesigning)"
grep -F "$IDENTITY" <<<"$identities" | grep "Developer ID Application" >/dev/null ||
  die "$IDENTITY isn't a valid Developer ID Application identity (notarization needs one)"
[[ $NOTARIZE == 0 ]] || xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 ||
  die "no notary credentials in keychain profile $NOTARY_PROFILE; run: xcrun notarytool store-credentials $NOTARY_PROFILE"

# --- Build with the release version. BUILD_VERSION and BRANCH make cmake/prep/build_version.cmake use VERSION as is;
# COMMIT is the hash Sunshine logs next to it.
BUILD_VERSION="$VERSION" BRANCH="$(git rev-parse --abbrev-ref HEAD)" COMMIT="$(git rev-parse --short HEAD)" cmake "$BUILD_DIR" \
  -DAPPLE_CODESIGN_IDENTITY="$IDENTITY" \
  -DSUNSHINE_PUBLISHER_NAME="dave-atx/sunshine-macos-gamepads" \
  -DSUNSHINE_PUBLISHER_WEBSITE="https://github.com/$REPO" \
  -DSUNSHINE_PUBLISHER_ISSUE_URL="https://github.com/$REPO/issues" >/dev/null
# The first build after a reconfigure sometimes stops while regenerating; a second run finishes it.
cmake --build "$BUILD_DIR" || cmake --build "$BUILD_DIR"

# --- Package. cpack runs upstream's install step: fixup_bundle, then codesign with --options=runtime.
rm -rf "$BUILD_DIR/cpack_artifacts"
# hdiutil now and then fails with "Resource busy" (upstream's CI retries once too).
SHOULD_SIGN=true cpack -G DragNDrop --config "$BUILD_DIR/CPackConfig.cmake" ||
  SHOULD_SIGN=true cpack -G DragNDrop --config "$BUILD_DIR/CPackConfig.cmake"
mv "$BUILD_DIR/cpack_artifacts/Sunshine.dmg" "$DMG"
codesign --sign "$IDENTITY" --timestamp "$DMG"

# --- Check the app inside the DMG before sending it to Apple.
MNT="$(mktemp -d)"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MNT" "$DMG"
trap 'hdiutil detach -quiet "$MNT" 2>/dev/null || true' EXIT
A="$MNT/Sunshine.app"
codesign --verify --deep --strict "$A" || die "the app's signature doesn't verify"
[[ "$(codesign -dv "$A" 2>&1)" == *"flags="*"(runtime)"* ]] || die "the app isn't signed with the hardened runtime"
[[ "$(plutil -extract CFBundleShortVersionString raw "$A/Contents/Info.plist")" == "$VERSION" ]] ||
  die "the app's version isn't $VERSION"
for f in "$A/Contents/MacOS/Sunshine" "$A"/Contents/Frameworks/*.dylib; do
  links="$(otool -L "$f")"
  [[ "$links" != *"/opt/homebrew/"* && "$links" != *"/usr/local/"* ]] ||
    die "$(basename "$f") still links libraries outside the bundle"
done
hdiutil detach -quiet "$MNT"; trap - EXIT
if [[ $NOTARIZE == 0 ]]; then
  cmake "$BUILD_DIR" >/dev/null
  echo "release-macos: $DMG built and signed, not notarized (--no-notarize)"
  exit 0
fi

# --- Notarize and staple.
out=$(xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait --timeout 30m)
echo "$out"
grep -q "status: Accepted" <<<"$out" || die "notarization wasn't accepted (xcrun notarytool log <id> --keychain-profile $NOTARY_PROFILE)"
xcrun stapler staple "$DMG"
spctl --assess --type open --context context:primary-signature -v "$DMG"
shasum -a 256 "$DMG"

# Back to the dev version for the next local build.
cmake "$BUILD_DIR" >/dev/null

git rev-parse HEAD >"$DMG.commit"
echo "release-macos: $DMG is ready. Install it and stream with it, then publish with: $0 $VERSION --publish"
