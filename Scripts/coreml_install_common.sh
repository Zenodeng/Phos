#!/bin/bash
# Phos Core ML 模型安装共用工具（支持 HF_ENDPOINT / --mirror / 自动切换国内镜像 + 免 Xcode 编译）。

PHOS_MIRROR_FLAG=""
PHOS_ACTIVE_HF_ENDPOINT=""
PHOS_COMMON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_PHOS_TMP_DIRS=()

_phos_cleanup_all() {
    if [[ ${#_PHOS_TMP_DIRS[@]} -gt 0 ]]; then
        local d
        for d in "${_PHOS_TMP_DIRS[@]}"; do
            [[ -n "$d" ]] && rm -rf "$d"
        done
    fi
}
trap _phos_cleanup_all EXIT

phos_detect_cn_region() {
    local loc=""
    loc="$(defaults read -g AppleLocale 2>/dev/null || true)"
    case "$loc" in
        *_CN*|zh-Hans*) return 0 ;;
    esac
    case "${TZ:-}:${LANG:-}" in
        *Shanghai*|*Chongqing*|*zh_CN*) return 0 ;;
    esac
    return 1
}

phos_build_hf_endpoints() {
    local primary fallback
    if [[ "$PHOS_MIRROR_FLAG" == "mirror" ]]; then
        primary="https://hf-mirror.com"
        fallback="https://huggingface.co"
    elif [[ "$PHOS_MIRROR_FLAG" == "direct" ]]; then
        primary="https://huggingface.co"
        fallback="https://hf-mirror.com"
    elif [[ -n "${HF_ENDPOINT:-}" ]]; then
        primary="${HF_ENDPOINT%/}"
        if [[ "$primary" == "https://hf-mirror.com" ]]; then
            fallback="https://huggingface.co"
        else
            fallback="https://hf-mirror.com"
        fi
    elif phos_detect_cn_region; then
        primary="https://hf-mirror.com"
        fallback="https://huggingface.co"
    else
        primary="https://huggingface.co"
        fallback="https://hf-mirror.com"
    fi

    if [[ -n "$PHOS_ACTIVE_HF_ENDPOINT" ]]; then
        if [[ "$PHOS_ACTIVE_HF_ENDPOINT" == "$primary" ]]; then
            echo "$primary"
            echo "$fallback"
        else
            echo "$PHOS_ACTIVE_HF_ENDPOINT"
            echo "$primary"
        fi
    else
        echo "$primary"
        echo "$fallback"
    fi
}

phos_verify_sha256() {
    local file="$1"
    local expected_sha="$2"
    if [[ -z "$expected_sha" ]]; then
        return 0
    fi
    local actual_sha
    actual_sha="$(shasum -a 256 "$file" | awk '{print $1}')"
    if [[ "$actual_sha" != "$expected_sha" ]]; then
        echo "SHA-256 校验失败: $file" >&2
        echo "  期望: $expected_sha" >&2
        echo "  实际: $actual_sha" >&2
        return 1
    fi
    echo "  SHA-256 校验通过: $actual_sha"
    return 0
}

phos_download_hf_and_verify() {
    local repo_subpath="$1"   # 例如 heypatkay/solume-big-lama-coreml/resolve/main/LICENSE
    local dest="$2"
    local expected_sha="${3:-}"
    local endpoints=()
    while IFS= read -r ep; do
        [[ -n "$ep" ]] && endpoints+=("$ep")
    done < <(phos_build_hf_endpoints)

    local ep url
    for ep in "${endpoints[@]}"; do
        url="${ep%/}/${repo_subpath#/}"
        echo "下载: $url"
        rm -f "$dest"
        if curl -fL --connect-timeout 8 --retry 2 --retry-delay 1 --progress-bar "$url" -o "$dest"; then
            if phos_verify_sha256 "$dest" "$expected_sha"; then
                PHOS_ACTIVE_HF_ENDPOINT="$ep"
                return 0
            fi
        fi
        echo "  当前源下载或校验失败，尝试切换备用源..." >&2
    done

    echo "所有下载源均失败: $repo_subpath" >&2
    return 1
}

phos_find_binary() {
    local cand
    for cand in \
        "${PHOS_APP_BIN:-}" \
        "$PHOS_COMMON_DIR/../../MacOS/Phos" \
        "/Applications/Phos.app/Contents/MacOS/Phos" \
        "$HOME/Applications/Phos.app/Contents/MacOS/Phos" \
        "$PHOS_COMMON_DIR/../Phos.app/Contents/MacOS/Phos" \
        "$PHOS_COMMON_DIR/../build/Phos"
    do
        if [[ -n "$cand" && -x "$cand" ]]; then
            echo "$cand"
            return 0
        fi
    done
    return 1
}

phos_compile_mlpackage() {
    local pkg_dir="$1"
    local out_dir="$2"
    local modelc_name="$3"   # 例如 LaMa.mlmodelc
    local target_out="$out_dir/$modelc_name"

    mkdir -p "$out_dir"
    if xcrun --find coremlcompiler >/dev/null 2>&1; then
        echo "正在使用 coremlcompiler 编译 $(basename "$pkg_dir") ..."
        xcrun coremlcompiler compile "$pkg_dir" "$out_dir"
        return 0
    fi

    local phos_bin=""
    if phos_bin="$(phos_find_binary)"; then
        echo "未检测到 Xcode，改用 Phos 内置 Core ML 编译器编译 $(basename "$pkg_dir") ..."
        "$phos_bin" --compile-coreml "$pkg_dir" "$target_out"
        return 0
    fi

    if command -v swift >/dev/null 2>&1; then
        echo "未检测到 Xcode，改用系统 Swift CoreML 编译 $(basename "$pkg_dir") ..."
        swift - "$pkg_dir" "$target_out" <<'SWIFT'
import Foundation
import CoreML
let args = CommandLine.arguments
let src = URL(fileURLWithPath: args[1])
let dst = URL(fileURLWithPath: args[2])
let compiled = try MLModel.compileModel(at: src)
let fm = FileManager.default
if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
try fm.moveItem(at: compiled, to: dst)
SWIFT
        return 0
    fi

    echo "未找到 Xcode coremlcompiler、Phos 主程序或 Swift 工具链，无法编译 Core ML 模型。" >&2
    echo "建议直接在 Phos → 端侧模型中心 点击「下载安装」，或先把 Phos.app 放入「应用程序」后再运行本脚本。" >&2
    return 1
}

phos_install_compiled_model() {
    local compiled_candidate="$1"
    local dest_model="$2"
    local dest_root
    dest_root="$(dirname "$dest_model")"
    local base_name
    base_name="$(basename "$dest_model")"

    if [[ ! -d "$compiled_candidate" ]]; then
        echo "编译输出缺失: $compiled_candidate" >&2
        return 1
    fi

    mkdir -p "$dest_root"
    local stage_dest="$dest_root/.${base_name}.staging.$$"
    local backup_old="$dest_root/.${base_name}.old.$$"
    rm -rf "$stage_dest" "$backup_old"
    cp -R "$compiled_candidate" "$stage_dest"

    if [[ -e "$dest_model" ]]; then
        mv "$dest_model" "$backup_old"
    fi
    if ! mv "$stage_dest" "$dest_model"; then
        if [[ -e "$backup_old" && ! -e "$dest_model" ]]; then
            mv "$backup_old" "$dest_model"
        fi
        rm -rf "$stage_dest"
        return 1
    fi
    rm -rf "$backup_old"
}

phos_install_hf_mlpackage_dir() {
    local repo_prefix="$1"   # e.g. melmass/skyseg-coreml/resolve/main
    local src_pkg="$2"       # e.g. SkySegmentation.mlpackage
    local pkg_local_name="$3" # e.g. SkySegmentation.mlpackage
    local dest_model="$4"
    local sha_manifest="$5"
    local sha_model="$6"
    local sha_weights="$7"
    local license_subpath="${8:-}"
    local dest_license="${9:-}"

    local tmp_dir
    tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/phos-coreml-install.XXXXXX")"
    _PHOS_TMP_DIRS+=("$tmp_dir")

    local pkg_dir="$tmp_dir/$pkg_local_name"
    local out_dir="$tmp_dir/compiled"
    mkdir -p "$pkg_dir/Data/com.apple.CoreML/weights" "$out_dir"

    if [[ -n "$license_subpath" && -n "$dest_license" ]]; then
        phos_download_hf_and_verify "$repo_prefix/$license_subpath" "$tmp_dir/LICENSE" ""
    fi
    phos_download_hf_and_verify "$repo_prefix/$src_pkg/Manifest.json" "$pkg_dir/Manifest.json" "$sha_manifest"
    phos_download_hf_and_verify "$repo_prefix/$src_pkg/Data/com.apple.CoreML/model.mlmodel" "$pkg_dir/Data/com.apple.CoreML/model.mlmodel" "$sha_model"
    phos_download_hf_and_verify "$repo_prefix/$src_pkg/Data/com.apple.CoreML/weights/weight.bin" "$pkg_dir/Data/com.apple.CoreML/weights/weight.bin" "$sha_weights"

    local modelc_name
    modelc_name="$(basename "$dest_model")"
    phos_compile_mlpackage "$pkg_dir" "$out_dir" "$modelc_name"

    local compiled_candidate="$out_dir/$modelc_name"
    if [[ ! -d "$compiled_candidate" ]]; then
        compiled_candidate="$(find "$out_dir" -maxdepth 2 -name "*.mlmodelc" | head -n 1)"
    fi
    phos_install_compiled_model "$compiled_candidate" "$dest_model"

    if [[ -n "$dest_license" && -f "$tmp_dir/LICENSE" ]]; then
        cp "$tmp_dir/LICENSE" "$dest_license"
    fi
}

phos_install_hf_mlpackage_zip() {
    local repo_subpath="$1"  # e.g. markhamilton/scunet-coreml/resolve/main/SCUNet.mlpackage.zip
    local zip_name="$2"
    local dest_model="$3"
    local sha_zip="$4"

    local tmp_dir
    tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/phos-coreml-zip.XXXXXX")"
    _PHOS_TMP_DIRS+=("$tmp_dir")

    mkdir -p "$tmp_dir/unzip" "$tmp_dir/compiled"
    local zip_path="$tmp_dir/$zip_name"
    phos_download_hf_and_verify "$repo_subpath" "$zip_path" "$sha_zip"

    unzip -q "$zip_path" -d "$tmp_dir/unzip"
    local pkg_dir
    pkg_dir="$(find "$tmp_dir/unzip" -maxdepth 3 -name "*.mlpackage" ! -path "*__MACOSX*" ! -name "._*" | head -n 1)"
    if [[ -z "$pkg_dir" || ! -d "$pkg_dir" ]]; then
        echo "解压后未找到 .mlpackage" >&2
        return 1
    fi

    local modelc_name
    modelc_name="$(basename "$dest_model")"
    phos_compile_mlpackage "$pkg_dir" "$tmp_dir/compiled" "$modelc_name"

    local compiled_candidate="$tmp_dir/compiled/$modelc_name"
    if [[ ! -d "$compiled_candidate" ]]; then
        compiled_candidate="$(find "$tmp_dir/compiled" -maxdepth 2 -name "*.mlmodelc" | head -n 1)"
    fi
    phos_install_compiled_model "$compiled_candidate" "$dest_model"
}
