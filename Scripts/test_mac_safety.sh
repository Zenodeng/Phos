#!/bin/bash
# Run the real editor against disposable fixtures only.
set -euo pipefail
out="${1:-$(mktemp -d "${TMPDIR:-/tmp}/phos-mac-safety.XXXXXX")}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
cd "$(dirname "$0")/.."
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" arm64-apple-macosx15.0 "$out/caps.json"
. ./Scripts/interaction_test_kit.sh
phos_interaction_kit "$out"
swiftc -parse-as-library -I "$out" -L "$out" -lInteractionKit -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
    Tools/MacSafetyRegression.swift -o "$out/safety"
"$out/safety" | tee "$out/safety.log"
swiftc -parse-as-library -I "$out" -L "$out" -lInteractionKit -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
    Tools/MacLibraryRegression.swift -o "$out/library"
"$out/library" | tee "$out/library.log"
