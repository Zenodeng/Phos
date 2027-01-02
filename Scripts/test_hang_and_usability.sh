#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d "${TMPDIR:-/tmp}/phos-hang-usability.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT

python3 Scripts/generate_localization.py --check
python3 Scripts/audit_localization.py
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" arm64-apple-macosx15.0 "$OUT/caps.json"

. ./Scripts/interaction_test_kit.sh
phos_interaction_kit "$OUT" "${PHOS_INTERACTION_TEST_KIT:-}"

swiftc -parse-as-library -I "$OUT" -L "$OUT" -lInteractionKit -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
    Tools/HangAndUsabilityRegressionTest.swift -o "$OUT/hang_usability_test"

"$OUT/hang_usability_test" | tee "$OUT/hang_usability.log"
