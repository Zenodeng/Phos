#!/bin/bash
# 编译并运行 Core ML AestheticBase 本机 Apple Silicon (ANE) 盲测评估工具
set -euo pipefail
cd "$(dirname "$0")/.."

SDK="${RF_SDK:-$(xcrun --sdk macosx --show-sdk-path)}"

OUT="$(mktemp -d "${TMPDIR:-/tmp}/phos-aes-eval.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT

swiftc -O -suppress-warnings -D PHOS_TESTING -sdk "$SDK" -target arm64-apple-macosx15.0 \
    -module-cache-path "$OUT/cache" \
    @Scripts/render_sources.rsp \
    Tools/AestheticBaseEval.swift -o "$OUT/aes-eval"

"$OUT/aes-eval" "$@"
