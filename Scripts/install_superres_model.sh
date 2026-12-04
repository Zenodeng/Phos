#!/bin/bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=./coreml_install_common.sh
source "$DIR/coreml_install_common.sh"

for arg in "$@"; do
    case "$arg" in
        --mirror|--hf-mirror) PHOS_MIRROR_FLAG="mirror" ;;
        --direct) PHOS_MIRROR_FLAG="direct" ;;
        *)
            echo "用法: $0 [--mirror | --direct]" >&2
            exit 2
            ;;
    esac
done

DEST_ROOT="$HOME/Library/Application Support/Phos/Models"
DEST_MODEL="$DEST_ROOT/SuperRes.mlmodelc"

phos_install_hf_mlpackage_zip \
    "marshiyar/RealESRGAN_x2_CoreML/resolve/main/RealESRGAN_x2plus.mlpackage.zip" \
    "RealESRGAN_x2plus.mlpackage.zip" \
    "$DEST_MODEL" \
    "7fac2574b323b2610d1ee8a606b22cc43b7c349cc89ddce95d1b21fea49ee51f"

echo "已安装 RealESRGAN x2plus 超分模型到: $DEST_MODEL"
echo "磁盘占用: $(du -sh "$DEST_MODEL" | awk '{print $1}')"
