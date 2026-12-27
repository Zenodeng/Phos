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
    @Scripts/render_sources.rsp \
    Tools/ColorScienceBenchmark.swift -o "$BUILD_DIR/color_bench"

"$BUILD_DIR/color_bench" "$OUT_JSON"
