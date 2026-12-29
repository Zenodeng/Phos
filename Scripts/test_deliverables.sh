#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d "${TMPDIR:-/tmp}/phos-deliverables.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT

python3 Scripts/generate_localization.py --check
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" arm64-apple-macosx15.0 "$OUT/caps.json"

swiftc -whole-module-optimization -Onone -num-threads 3 -suppress-warnings -enable-testing \
    -module-name InteractionKit -emit-library -emit-module -emit-module-path "$OUT/InteractionKit.swiftmodule" \
    -o "$OUT/libInteractionKit.dylib" -D PHOS_TESTING -D PHOS_APP_TESTING \
    $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" Sources/Phos/*.swift

swiftc -parse-as-library -I "$OUT" -L "$OUT" -lInteractionKit -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
    Tools/DeliverablesTest.swift -o "$OUT/deliverables_test"

"$OUT/deliverables_test" | tee "$OUT/deliverables.log"

swiftc -parse-as-library -I "$OUT" -L "$OUT" -lInteractionKit -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
    Tools/ReleaseReliabilityTest.swift -o "$OUT/reliability_test"
"$OUT/reliability_test" | tee "$OUT/reliability.log"
