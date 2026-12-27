#!/bin/bash
# Swift test driver for the macOS-only library, cache, export and edit paths.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d "${TMPDIR:-/tmp}/PhosMacCore.XXXXXXXX")"
OUT="$(cd "$OUT" && pwd -P)"
printf 'Mac core regression artifacts: %s\n' "$OUT"
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" "arm64-apple-macosx15.0" "$OUT/ui-capabilities.json"
# Give the batch compiler and linker the same explicit object paths.
# Keep the two phases serial and use only this run's object directory.
sources=("$PWD"/Sources/Phos/*.swift "$PWD/Tools/MacCoreOptimizationTest.swift")
mkdir "$OUT/objects"
(
    cd "$OUT/objects"
    swiftc $PHOS_UI_SWIFT_FLAGS -O -j 4 -enable-batch-mode -driver-batch-count 8 \
        -D PHOS_TESTING -D PHOS_APP_TESTING -parse-as-library -module-name PhosMacCore \
        -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" -module-cache-path "$OUT/module-cache" \
        -c "${sources[@]}"
    objects=(./*.o)
    test "${#objects[@]}" -eq "${#sources[@]}"
    swiftc $PHOS_UI_LINK_FLAGS -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
        -module-cache-path "$OUT/module-cache" "${objects[@]}" -o "$OUT/mac-core"
)
phos_verify_ui_binary "$OUT/mac-core" "$OUT/mac-core-build-verification.json"
# Route default caches and preferences (including the legacy index migration)
# to this run's disposable directory, even on a developer machine with a catalog.
mkdir -p "$OUT/home/Library/Caches" "$OUT/home/Library/Preferences" "$OUT/tmp"
CFFIXED_USER_HOME="$OUT/home" TMPDIR="$OUT/tmp/" "$OUT/mac-core" | tee "$OUT/results.log"
