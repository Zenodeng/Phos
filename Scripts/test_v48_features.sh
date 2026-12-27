#!/bin/bash
# 验证 Guided Upright、全景拼接、Adobe DCP / LibRaw、ColorSync 软打样与 XMP 蒙版双向读写。
set -euo pipefail
cd "$(dirname "$0")/.."

SDK="${RF_SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
[[ -d "$SDK" ]] || SDK="$(xcrun --show-sdk-path)"

OUT="$(mktemp -d "${TMPDIR:-/tmp}/phos-v48-test.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT

swiftc -O -D PHOS_TESTING -sdk "$SDK" -target arm64-apple-macosx15.0 \
    -module-cache-path "$OUT/module-cache" \
    @Scripts/render_sources.rsp \
    Tools/V48FeaturesTest.swift -o "$OUT/test"

"$OUT/test"
