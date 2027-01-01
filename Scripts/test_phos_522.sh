#!/bin/bash
# Real WebKit, ImageIO and three fresh processes sharing only a temporary home.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d "${TMPDIR:-/tmp}/Phos522Test.XXXXXXXX")"
OUT="$(cd "$OUT" && pwd -P)"
trap 'rm -rf "$OUT"' EXIT
mkdir -p "$OUT"/{home/Library/{Preferences,Caches,Application\ Support},tmp,test}
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" arm64-apple-macosx15.0 "$OUT/caps.json"
swiftc -whole-module-optimization -Onone -num-threads 3 -suppress-warnings -enable-testing \
    -module-name InteractionKit -emit-library -emit-module -emit-module-path "$OUT/InteractionKit.swiftmodule" \
    -o "$OUT/libInteractionKit.dylib" -D PHOS_TESTING -D PHOS_APP_TESTING \
    $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" Sources/Phos/*.swift
swiftc -parse-as-library -I "$OUT" -L "$OUT" -lInteractionKit -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
    Tools/Phos522Test.swift Tools/Phos522OutputTest.swift -o "$OUT/test522"
export HOME="$OUT/home" CFFIXED_USER_HOME="$OUT/home" TMPDIR="$OUT/tmp/"
for phase in write read output; do
    "$OUT/test522" "$OUT/test" "$phase" | tee "$OUT/$phase.log"
    grep -Eq "^Phos 5.2.2 $phase complete: [1-9][0-9]* passed, 0 failed" "$OUT/$phase.log"
done
for requirement in C0{1..8} E0{1..3}; do
    grep -q "^PASS: $requirement" "$OUT"/{write,read,output}.log
done
