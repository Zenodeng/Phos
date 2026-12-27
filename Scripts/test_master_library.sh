#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:?Provide a new output directory}"
fixture="${2:-../官网背景设计/images/demo-scene.jpg}"
test -f "$fixture"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" arm64-apple-macosx15.0 "$out/ui.json"
swiftc -j 5 -Onone $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -D PHOS_TESTING -D PHOS_APP_TESTING \
  -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" Sources/Phos/*.swift Tools/MasterLibraryTest.swift \
  -o "$out/master-test" > "$out/compile.log" 2>&1
"$out/master-test" "$out/photos" "$fixture" Resources/Models/PhotoMasters 2>&1 | tee "$out/result.log"
