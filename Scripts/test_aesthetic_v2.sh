#!/bin/bash
# 编译并运行 F4 AestheticBase v2 回归验证（Vision 规则构图 + 语义区局部标量头 + v1 兼容 + Python 脚本校验）
set -euo pipefail
cd "$(dirname "$0")/.."

echo "[A5] Python v2 脚本语法校验"
python3 -m py_compile Scripts/aesthetic_base/model_aesthetic_base.py Scripts/aesthetic_base/export_coreml_aesthetic.py
echo "  [PASS] py_compile model_aesthetic_base.py & export_coreml_aesthetic.py"

SDK="${RF_SDK:-$(xcrun --sdk macosx --show-sdk-path)}"
OUT="$(mktemp -d "${TMPDIR:-/tmp}/phos-aes-v2-test.XXXXXX")"
trap 'rm -rf "$OUT"' EXIT

swiftc -O -suppress-warnings -D PHOS_TESTING -sdk "$SDK" -target arm64-apple-macosx15.0 \
    -module-cache-path "$OUT/cache" \
    Sources/Phos/Models.swift Sources/Phos/Workflow.swift Sources/Phos/Engine.swift \
    Sources/Phos/CLUT.swift Sources/Phos/Performance.swift Sources/Phos/Alignment.swift \
    Sources/Phos/Localization.swift Sources/Phos/LocalizationCatalog.swift \
    Sources/Phos/LensProfiles.swift Sources/Phos/LensProfileEngine.swift \
    Sources/Phos/MetadataIO.swift Sources/Phos/XMPSidecar.swift \
    Sources/Phos/MetalShaders.swift Sources/Phos/MetalEngine.swift \
    Sources/Phos/MaskEngine.swift Sources/Phos/RetouchEngine.swift \
    Sources/Phos/PortraitRetouchKernel.swift \
    Sources/Phos/DepthEngine.swift Sources/Phos/NeuralDenoiseEngine.swift \
    Sources/Phos/GuidedUprightEngine.swift Sources/Phos/PanoramaEngine.swift \
    Sources/Phos/LibRawEngine.swift Sources/Phos/DCPProfileEngine.swift \
    Sources/Phos/SoftProofEngine.swift Sources/Phos/ColorMatchEngine.swift \
    Sources/Phos/AutoTone.swift Sources/Phos/SceneClassifier.swift \
    Sources/Phos/FastCullPreview.swift Sources/Phos/PersonalStyleNeuralTrainer.swift \
    Sources/Phos/PersonalStyleEngine.swift Sources/Phos/NeuralAestheticEngine.swift \
    Tools/AestheticV2Test.swift -o "$OUT/aes-v2-test"

"$OUT/aes-v2-test"
