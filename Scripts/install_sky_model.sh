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
DEST_MODEL="$DEST_ROOT/SkySegmentation.mlmodelc"

phos_install_hf_mlpackage_dir \
    "melmass/skyseg-coreml/resolve/main" \
    "SkySegmentation.mlpackage" \
    "SkySegmentation.mlpackage" \
    "$DEST_MODEL" \
    "5e052e2066110f56df5ba9bad1994bd70a29f9ba8e5f5be9139dd37092a1e6a0" \
    "e7bdf3db8311bcbf234cb5f8588ca35eb56960ceb74b3800f992d548df23e459" \
    "432cc9d7de9c19b9c9ba8309af3f120cfa9df5d273263a6269233cc61f60c869"

echo "已安装 SkySegmentation 模型到: $DEST_MODEL"
echo "磁盘占用: $(du -sh "$DEST_MODEL" | awk '{print $1}')"
