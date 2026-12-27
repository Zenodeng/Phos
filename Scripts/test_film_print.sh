#!/bin/bash
# 净室物理胶片显影原型 (MetalFilmPrintKernel) 的数值回归与实拍对比测试。
#
# 用法：
#   bash Scripts/test_film_print.sh                              # 运行数值、HDR、DIR、Pre-flash、OKLCH 压缩及耗时测试
#   bash Scripts/test_film_print.sh render-samples <输出目录>    # 生成风景/人像/高光抗过曝对比联系表
set -euo pipefail

cd "$(dirname "$0")/.."

SDK="${RF_SDK:-/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk}"
[[ -d "$SDK" ]] || SDK="$(xcrun --show-sdk-path)"

BUILD="$(mktemp -d "${TMPDIR:-/tmp}/phos-filmprint.XXXXXX")"
trap 'rm -rf "$BUILD"' EXIT

swiftc -O -suppress-warnings -D PHOS_TESTING -sdk "$SDK" \
    -target arm64-apple-macosx15.0 -module-cache-path "$BUILD/cache" \
    @Scripts/render_sources.rsp \
    Tools/FilmPrintLab.swift -o "$BUILD/filmprintlab"

"$BUILD/filmprintlab" "$@"
