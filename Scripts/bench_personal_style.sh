#!/bin/bash
# 编译并运行 Phase 2A 个人风格神经引擎真实数据集离线对比基准（MIT-Adobe FiveK + PPR10K）
set -euo pipefail
cd "$(dirname "$0")/.."

SDK="${RF_SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
[[ -d "$SDK" ]] || SDK="$(xcrun --show-sdk-path)"

OUT="$(mktemp -d "${TMPDIR:-/tmp}/phos-style-bench.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT

swiftc -O -suppress-warnings -D PHOS_TESTING -sdk "$SDK" -target arm64-apple-macosx15.0 \
    -module-cache-path "$OUT/cache" \
    @Scripts/render_sources.rsp \
    Tools/PersonalStyleBenchmark.swift -o "$OUT/bench"

"$OUT/bench" "$@"
