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
DEST_MODEL="$DEST_ROOT/Denoise.mlmodelc"

phos_install_hf_mlpackage_zip \
    "markhamilton/scunet-coreml/resolve/main/SCUNet.mlpackage.zip" \
    "SCUNet.mlpackage.zip" \
    "$DEST_MODEL" \
    "f60c1b9e2e1e52a08876f7e6acb4848c52373d564531a30c12573b4e73ff24bf"

echo "已安装 SCUNet AI 降噪模型到: $DEST_MODEL"
echo "磁盘占用: $(du -sh "$DEST_MODEL" | awk '{print $1}')"
