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
DEST_MODEL="$DEST_ROOT/DepthAnythingV2.mlmodelc"

phos_install_hf_mlpackage_dir \
    "apple/coreml-depth-anything-v2-small/resolve/main" \
    "DepthAnythingV2SmallF16.mlpackage" \
    "DepthAnythingV2.mlpackage" \
    "$DEST_MODEL" \
    "2883ae290c48fe916dc5ececac03a7d847fa277165a49ef5652fa1d2b9cb55f7" \
    "44ac97a3efcfd52113183fb2862ff59cd0368e9ec2e30a90a54980dd11407042" \
    "fa60d9b6a155734f59029ebb882fd54e549bfaee3539c1a9cbd2cbbab64a0fed"

echo "已安装 DepthAnythingV2 模型到: $DEST_MODEL"
echo "磁盘占用: $(du -sh "$DEST_MODEL" | awk '{print $1}')"
