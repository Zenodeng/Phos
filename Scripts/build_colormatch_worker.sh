#!/bin/bash
# 编译无头 ColorMatch 参数反解 Worker 至 build/phos-colormatch-worker
set -euo pipefail
cd "$(dirname "$0")/.."

SDK="${RF_SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
[[ -d "$SDK" ]] || SDK="$(xcrun --show-sdk-path)"

mkdir -p build
swiftc -O -D PHOS_TESTING -sdk "$SDK" -target arm64-apple-macosx15.0 \
    @Scripts/render_sources.rsp \
    Tools/ColorMatchDataWorker.swift -o build/phos-colormatch-worker

echo "✓ 已编译无头反解 Worker：$(pwd)/build/phos-colormatch-worker"
