#!/usr/bin/env bash
# Fail before signing and notarizing if the app binary loses an architecture.
set -euo pipefail
app="${1:?Usage: scripts/check-universal.sh path/to/ring.app}"
binary="$app/Contents/MacOS/ring"
# Verify separately: some Apple lipo versions reject a multi-architecture verification.
lipo "$binary" -verify_arch arm64
lipo "$binary" -verify_arch x86_64
lipo "$app/Contents/MacOS/ring-msg" -verify_arch arm64
lipo "$app/Contents/MacOS/ring-msg" -verify_arch x86_64
