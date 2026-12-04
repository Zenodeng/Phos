#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

OUT_JSON="${1:-/tmp/phos-color-science-report.json}"
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/phos-color-bench.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT

SDK="${RF_SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
[[ -d "$SDK" ]] || SDK="$(xcrun --show-sdk-path)"

swiftc -O -suppress-warnings -D PHOS_TESTING -sdk "$SDK" \
    -target arm64-apple-macosx26.0 -module-cache-path "$BUILD_DIR/cache" \
    Sources/Phos/Engine.swift \
    Sources/Phos/Models.swift \
    Sources/Phos/CLUT.swift \
    Sources/Phos/Performance.swift \
    Sources/Phos/Alignment.swift \
    Sources/Phos/Workflow.swift \
    Sources/Phos/Localization.swift \
    Sources/Phos/LocalizationCatalog.swift \
    Sources/Phos/LensProfiles.swift \
    Sources/Phos/LensProfileEngine.swift \
    Sources/Phos/MetadataIO.swift \
    Sources/Phos/XMPSidecar.swift \
    Sources/Phos/MetalShaders.swift \
    Sources/Phos/MetalEngine.swift \
    Sources/Phos/MaskEngine.swift \
    Sources/Phos/RetouchEngine.swift \
    Sources/Phos/DepthEngine.swift \
    Sources/Phos/NeuralDenoiseEngine.swift \
    Sources/Phos/GuidedUprightEngine.swift \
    Sources/Phos/PanoramaEngine.swift \
    Sources/Phos/LibRawEngine.swift \
    Sources/Phos/DCPProfileEngine.swift \
    Sources/Phos/SoftProofEngine.swift \
    Sources/Phos/AutoTone.swift \
    Sources/Phos/SceneClassifier.swift \
    Tools/ColorScienceBenchmark.swift -o "$BUILD_DIR/color_bench"

"$BUILD_DIR/color_bench" "$OUT_JSON"
