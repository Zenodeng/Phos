#!/bin/bash
# 材质策略回归测试：编译并运行 Tools/WorkspaceMaterialPolicyTest.swift。
# 该测试依赖 WorkspaceMaterials.swift、WorkspaceEnvironment.swift、WorkspaceTokens.swift
# 与 Theme.swift（rfGold / rfGoldFill / rfGlassTint / rfDynamic）。
# 预期输出：PASS material policy: 12 cases
#
# 用法: bash Scripts/test_material_policy.sh [输出目录]
set -euo pipefail
[[ $# -le 1 ]] || exit 2
OUT="${1:-/tmp/phos-verify/material-policy}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
cd "$(dirname "$0")/.."

. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" arm64-apple-macosx15.0 "$OUT/ui-capabilities.json"

mkdir -p "$OUT/src"
cp Sources/Phos/WorkspaceMaterials.swift \
   Sources/Phos/WorkspaceEnvironment.swift \
   Sources/Phos/WorkspaceTokens.swift \
   Sources/Phos/WorkspaceGlassStyles.swift \
   Sources/Phos/WorkspaceControls.swift \
   Sources/Phos/WorkspaceMotion.swift \
   Sources/Phos/NumericTextParser.swift \
   Sources/Phos/Theme.swift \
   Sources/Phos/ThemeCustomization.swift \
   Sources/Phos/Localization.swift \
   Sources/Phos/LocalizationCatalog.swift \
   Tools/WorkspaceMaterialPolicyTest.swift "$OUT/src/"

swiftc $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -O -suppress-warnings \
  -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
  -module-cache-path "$OUT/module-cache" \
  "$OUT"/src/*.swift -o "$OUT/material-policy-test"

"$OUT/material-policy-test"
