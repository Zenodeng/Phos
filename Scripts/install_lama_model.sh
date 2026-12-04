#!/bin/bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=./coreml_install_common.sh
source "$DIR/coreml_install_common.sh"

VARIANT="512"
for arg in "$@"; do
    case "$arg" in
        --1024) VARIANT="1024" ;;
        --512) VARIANT="512" ;;
        --mirror|--hf-mirror) PHOS_MIRROR_FLAG="mirror" ;;
        --direct) PHOS_MIRROR_FLAG="direct" ;;
        *)
            echo "用法: $0 [--512 | --1024] [--mirror | --direct]" >&2
            exit 2
            ;;
    esac
done

DEST_ROOT="$HOME/Library/Application Support/Phos/Models"
DEST_MODEL="$DEST_ROOT/LaMa.mlmodelc"
DEST_LICENSE="$DEST_ROOT/LaMa-LICENSE.txt"

if [[ "$VARIANT" == "512" ]]; then
    SRC_PKG="lama/LaMa512.mlpackage"
    SHA_MANIFEST="a2576a37183e5a04265456092e18271e165564bd2e6578f6091e404236f3069b"
    SHA_MODEL="a50e4ed35d3588892615046a111d274451ee83d29e854175fc91acc1361ffdd1"
    SHA_WEIGHTS="4db509018e12aec710ab28d8ac1a88812665decf7511e538666590db3e5c88fb"
else
    SRC_PKG="lama/LaMa1024.mlpackage"
    SHA_MANIFEST="a2576a37183e5a04265456092e18271e165564bd2e6578f6091e404236f3069b"
    SHA_MODEL="6a9982664169088e86f419a0f7386befb83b05f86da357eb8ae1614fab4c7de3"
    SHA_WEIGHTS="90a84b283b4de10201c299413c530b5874c38e66cdc884254b0a7eea4bd17938"
fi

phos_install_hf_mlpackage_dir \
    "heypatkay/solume-big-lama-coreml/resolve/main" \
    "$SRC_PKG" \
    "LaMa.mlpackage" \
    "$DEST_MODEL" \
    "$SHA_MANIFEST" \
    "$SHA_MODEL" \
    "$SHA_WEIGHTS" \
    "LICENSE" \
    "$DEST_LICENSE"

echo "已安装 LaMa${VARIANT} 模型到: $DEST_MODEL"
echo "磁盘占用: $(du -sh "$DEST_MODEL" | awk '{print $1}')"
