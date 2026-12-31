#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$ROOT"
OUT="${1:-$(mktemp -d "${TMPDIR:-/tmp}/phos-520.XXXXXX")}"
mkdir -p "$OUT/module-cache"
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" "arm64-apple-macosx15.0" "$OUT/ui-capabilities.json"

swiftc -O -D PHOS_TESTING -D PHOS_APP_TESTING \
  $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS \
  -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
  -module-cache-path "$OUT/module-cache" \
  Sources/Phos/*.swift Tools/Phos520Test.swift \
  -o "$OUT/Phos520Test" >"$OUT/compile.log" 2>&1 || {
    cat "$OUT/compile.log" >&2
    exit 1
}

phos_verify_ui_binary "$OUT/Phos520Test" "$OUT/binary-verification.json"
# The external editor and browser tests use the app's real preference keys.
PROFILE="$(mktemp -d "$OUT/profile.XXXXXX")"
PROFILE="$(cd "$PROFILE" && pwd)"
trap 'rm -rf "$PROFILE"' EXIT
mkdir -p "$PROFILE/Library/Preferences" "$PROFILE/Library/Caches" "$PROFILE/tmp"
HOME="$PROFILE" CFFIXED_USER_HOME="$PROFILE" TMPDIR="$PROFILE/tmp/" "$OUT/Phos520Test"
