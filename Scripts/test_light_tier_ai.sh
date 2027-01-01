#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d "${TMPDIR:-/tmp}/phos-light-ai.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT

python3 Scripts/generate_localization.py --check
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" arm64-apple-macosx15.0 "$OUT/caps.json"

swiftc -whole-module-optimization -Onone -num-threads 3 -suppress-warnings -enable-testing \
    -module-name InteractionKit -emit-library -emit-module -emit-module-path "$OUT/InteractionKit.swiftmodule" \
    -o "$OUT/libInteractionKit.dylib" -D PHOS_TESTING -D PHOS_APP_TESTING \
    $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" Sources/Phos/*.swift

swiftc -parse-as-library -I "$OUT" -L "$OUT" -lInteractionKit -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
    Tools/LightTierAITest.swift -o "$OUT/light_tier_ai_test"

"$OUT/light_tier_ai_test" "$@"

# Exercise destructive lifecycle operations only in a fresh, isolated home.
swiftc -parse-as-library -I "$OUT" -L "$OUT" -lInteractionKit -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
    Tools/LocalModelImportTest.swift -o "$OUT/local_import_test"
ROOT="$(mktemp -d "$OUT/phos-model-import.XXXXXX")"
mkdir -p "$ROOT"/home/Library/{Preferences,Caches,"Application Support"} "$ROOT/tmp"
MODELS="${PHOS_OPTIONAL_MODEL_SOURCE:-$HOME/Library/Application Support/Phos/Models}"
HOME="$ROOT/home" CFFIXED_USER_HOME="$ROOT/home" TMPDIR="$ROOT/tmp/" \
    "$OUT/local_import_test" "$ROOT" "$MODELS"
