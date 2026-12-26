#!/usr/bin/env bash
# Builds build/ring.app and signs it.
# Usage: scripts/bundle.sh [--debug]
#
# IDENTITY picks the signing identity. With a stable identity ("Apple Development: ...", "Developer ID
# Application: ..." or a self-signed code-signing certificate) the Accessibility grant survives rebuilds. The
# default is the certificate named "Ring Local Signing" when the keychain has one, and ad hoc ("-") otherwise:
# macOS then ties the grant to this exact build, so Accessibility has to be granted again after every rebuild.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.0}"
BUILD="${BUILD:-1}"
LOCAL_IDENTITY="Ring Local Signing"
if [[ -z "${IDENTITY:-}" ]]; then
  IDENTITY=-
  [[ "$(security find-identity -p codesigning 2>/dev/null)" == *"\"$LOCAL_IDENTITY\""* ]] && IDENTITY="$LOCAL_IDENTITY"
fi
SIGN_FLAGS="${SIGN_FLAGS:-}"  # release packaging adds --options runtime --timestamp
CONFIG=release
[[ "${1:-}" == "--debug" ]] && CONFIG=debug

ARCHS=("$(uname -m)")
[[ "$CONFIG" == release && "${UNIVERSAL:-1}" == 1 ]] && ARCHS=(arm64 x86_64)
RING_BINARIES=()
RING_MSG_BINARIES=()
for arch in "${ARCHS[@]}"; do
  BUILD_FLAGS=(-c "$CONFIG" --triple "$arch-apple-macosx15.0")
  swift build "${BUILD_FLAGS[@]}" --product ring
  # ring-msg is `ring msg` as a small program of its own, for scripts and bars.
  swift build "${BUILD_FLAGS[@]}" --product ring-msg
  BIN="$(swift build "${BUILD_FLAGS[@]}" --show-bin-path)"
  RING_BINARIES+=("$BIN/ring")
  RING_MSG_BINARIES+=("$BIN/ring-msg")
done

APP=build/ring.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "${RING_BINARIES[@]}" -output "$APP/Contents/MacOS/ring"
lipo -create "${RING_MSG_BINARIES[@]}" -output "$APP/Contents/MacOS/ring-msg"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp skills/ring/SKILL.md "$APP/Contents/Resources/SKILL.md"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$BUILD" "$APP/Contents/Info.plist"

# The app icon: Resources/Ring.icon (Icon Composer) compiled into Assets.car and an icns fallback.
ICON_OUT="$(mktemp -d)"
if xcrun actool "$PWD/Resources/Ring.icon" --compile "$ICON_OUT" --platform macosx --minimum-deployment-target 15.0 \
     --app-icon Ring --include-all-app-icons --output-partial-info-plist "$ICON_OUT/partial.plist" >/dev/null 2>&1 \
   && [[ -f "$ICON_OUT/Assets.car" && -f "$ICON_OUT/Ring.icns" ]]; then
  cp "$ICON_OUT/Assets.car" "$ICON_OUT/Ring.icns" "$APP/Contents/Resources/"
  plutil -replace CFBundleIconFile -string Ring "$APP/Contents/Info.plist"
  plutil -replace CFBundleIconName -string Ring "$APP/Contents/Info.plist"
elif [[ -f Resources/Ring.icns ]]; then
  cp Resources/Ring.icns "$APP/Contents/Resources/"
  plutil -replace CFBundleIconFile -string Ring "$APP/Contents/Info.plist"
else
  echo 'actool did not compile Resources/Ring.icon; building without an icon' >&2
fi
rm -rf "$ICON_OUT"

if [[ "$CONFIG" == release && "${UNIVERSAL:-1}" == 1 ]]; then
  scripts/check-universal.sh "$APP"
fi

# shellcheck disable=SC2086
codesign --force $SIGN_FLAGS --sign "$IDENTITY" "$APP/Contents/MacOS/ring-msg"
# shellcheck disable=SC2086
codesign --force $SIGN_FLAGS --sign "$IDENTITY" "$APP"
echo "built $APP ($CONFIG, $VERSION build $BUILD, signed with ${IDENTITY/#-/ad hoc})"
