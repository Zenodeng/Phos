#!/bin/bash
# Run with a folder containing the unmodified CC0 2414.ARW and 6735.ARW
# samples for the full release gate. No downloads or user library access.
set -euo pipefail
if (( $# > 1 )); then echo "usage: $0 [cc0-raw-directory]" >&2; exit 2; fi
args=()
if (( $# == 1 )); then
    RAW=$(cd "$1" && pwd)
    test -s "$RAW/2414.ARW" && test -s "$RAW/6735.ARW" || exit 2
    args=("$RAW")
elif [[ "${PHOS_RELEASE_GATE:-0}" == 1 ]]; then
    echo "A release run requires the two Sony fixtures" >&2
    exit 2
fi
cd "$(dirname "$0")/.."
OUT="$(mktemp -d "${TMPDIR:-/tmp}/Phos521Test.XXXXXXXX")"
OUT="$(cd "$OUT" && pwd)"
trap 'rm -rf "$OUT"' EXIT
mkdir -p "$OUT"/{home/Library/{Preferences,Caches,Application\ Support},tmp,test}
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" arm64-apple-macosx15.0 "$OUT/caps.json"
swiftc -whole-module-optimization -Onone -num-threads 3 -suppress-warnings -enable-testing \
    -module-name InteractionKit -emit-library -emit-module -emit-module-path "$OUT/InteractionKit.swiftmodule" \
    -o "$OUT/libInteractionKit.dylib" -D PHOS_TESTING -D PHOS_APP_TESTING -D PHOS_521_TEST \
    $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" Sources/Phos/*.swift
swiftc -parse-as-library -I "$OUT" -L "$OUT" -lInteractionKit -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
    Tools/Phos521Test.swift -o "$OUT/test521"
export HOME="$OUT/home" CFFIXED_USER_HOME="$OUT/home" TMPDIR="$OUT/tmp/"
"$OUT/test521" "$OUT/test" ${args[@]+"${args[@]}"} | tee "$OUT/test521.log"
if (( $# == 1 )); then
    grep -q '^PASS: S03 new session preview' "$OUT/test521.log"
    ! grep -q '^SKIP:' "$OUT/test521.log"
fi
