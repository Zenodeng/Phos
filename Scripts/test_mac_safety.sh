#!/bin/bash
# Run the real editor against disposable fixtures only.
set -euo pipefail
out="${1:-$(mktemp -d "${TMPDIR:-/tmp}/phos-mac-safety.XXXXXX")}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
cd "$(dirname "$0")/.."
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" arm64-apple-macosx26.0 "$out/caps.json"
swiftc -whole-module-optimization -Onone -num-threads 3 -suppress-warnings -enable-testing \
    -module-name InteractionKit -emit-library -emit-module -emit-module-path "$out/InteractionKit.swiftmodule" \
    -o "$out/libInteractionKit.dylib" -D PHOS_TESTING -D PHOS_APP_TESTING \
    $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" Sources/Phos/*.swift
swiftc -parse-as-library -I "$out" -L "$out" -lInteractionKit -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
    Tools/MacSafetyRegression.swift -o "$out/safety"
"$out/safety" | tee "$out/safety.log"
swiftc -parse-as-library -I "$out" -L "$out" -lInteractionKit -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
    Tools/MacLibraryRegression.swift -o "$out/library"
"$out/library" | tee "$out/library.log"
