#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:?Provide a new output directory}"
fixture="${2:-../官网背景设计/images/demo-scene.jpg}"
test -f "$fixture"
mkdir -p "$out/PhotoAIRuntime"
out="$(cd "$out" && pwd)"
cp Scripts/photo_ai_protocol.py Scripts/photo_ai_server.py Tools/OptionalModel/model-manifest.json "$out/PhotoAIRuntime/"
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" arm64-apple-macosx15.0 "$out/ui.json"
swiftc -j 5 -Onone $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -D PHOS_TESTING -D PHOS_APP_TESTING \
  -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" Sources/Phos/*.swift Tools/QwenPipelineTest.swift \
  -o "$out/qwen-integration" > "$out/compile.log" 2>&1
"$out/qwen-integration" "$out/photos" "$fixture" 2>&1 | tee "$out/result.log"
