#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d "${TMPDIR:-/tmp}/phos-shortcuts-test.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT

python3 Scripts/audit_localization.py
python3 Scripts/generate_localization.py --check
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" "arm64-apple-macosx26.0" "$OUT/ui-capabilities.json"

swiftc $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -O -suppress-warnings \
  -D PHOS_TESTING -D PHOS_APP_TESTING \
  -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
  -module-cache-path "$OUT/module-cache" \
  Sources/Phos/*.swift Tools/ParameterShortcutsTest.swift -o "$OUT/parameter-shortcuts-test"

"$OUT/parameter-shortcuts-test"
