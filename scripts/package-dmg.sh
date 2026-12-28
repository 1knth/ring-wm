#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
version="${1:-}"
[[ "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || { echo 'Usage: scripts/package-dmg.sh X.Y[.Z]' >&2; exit 1; }

VERSION="$version" BUILD="$(( $(git rev-list --count HEAD) + 100 ))" scripts/bundle.sh

staging="$(mktemp -d)"; trap 'rm -rf "$staging"' EXIT
mv build/ring.app "$staging/"
cp LICENSE "$staging/LICENSE.txt"
ln -s /Applications "$staging/Applications"
mkdir -p dist
hdiutil create -ov -volname "Ring $version" -srcfolder "$staging" -fs HFS+ -format UDZO "dist/Ring-$version.dmg"
shasum -a 256 "dist/Ring-$version.dmg"
