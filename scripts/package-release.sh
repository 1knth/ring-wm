#!/usr/bin/env bash
# Builds a universal ring.app, signs it with a Developer ID, notarizes and staples it, and zips it into dist/.
# Usage: scripts/package-release.sh X.Y[.Z]
#
# DEVELOPER_ID_APPLICATION picks the identity (default: the first Developer ID Application identity in the
# keychain). NOTARYTOOL_PROFILE names a keychain profile made with `xcrun notarytool store-credentials`.
set -euo pipefail
cd "$(dirname "$0")/.."
version="${1:-}"
[[ "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || { echo 'Expected version X.Y[.Z]' >&2; exit 1; }
profile="${NOTARYTOOL_PROFILE:?Set NOTARYTOOL_PROFILE to a notarytool keychain profile}"
identity="${DEVELOPER_ID_APPLICATION:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' | head -1)}"
[[ -n "$identity" ]] || { echo 'No Developer ID Application identity; set DEVELOPER_ID_APPLICATION' >&2; exit 1; }
build="$(( $(git rev-list --count HEAD) + 100 ))"

echo "==> Building and signing ring.app $version ($build) with $identity"
VERSION="$version" BUILD="$build" IDENTITY="$identity" SIGN_FLAGS="--options runtime --timestamp" scripts/bundle.sh
scripts/check-universal.sh build/ring.app
codesign --verify --strict --verbose=1 build/ring.app

mkdir -p dist
rm -f dist/ring.app.zip
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
echo "==> Notarizing with profile $profile"
ditto -c -k --sequesterRsrc --keepParent build/ring.app "$tmp/ring.zip"
xcrun notarytool submit "$tmp/ring.zip" --keychain-profile "$profile" --wait
xcrun stapler staple build/ring.app
spctl --assess --type execute --verbose=1 build/ring.app

ditto -c -k --sequesterRsrc --keepParent build/ring.app dist/ring.app.zip

# Check the archive that ships, not only the bundle it was made from.
ditto -x -k dist/ring.app.zip "$tmp/unpacked"
scripts/check-universal.sh "$tmp/unpacked/ring.app"
echo "==> dist/ring.app.zip ($(du -h dist/ring.app.zip | cut -f1)), version $version build $build"
