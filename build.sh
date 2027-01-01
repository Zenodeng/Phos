#!/bin/sh
# Phos 一键构建并安装到 /Applications（本机用，走 Command Line Tools）
# 默认安装目标：/Applications/Phos.app（即 Finder / 启动台里双击的那个）
# 想装到别处：APP_PATH=/somewhere/Phos.app ./build.sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
cd "$SCRIPT_DIR"

APP_PATH="${APP_PATH:-/Applications/Phos.app}"
LOCAL_APP="$SCRIPT_DIR/Phos.app"
BIN="$SCRIPT_DIR/build/Phos"
STAGE="$SCRIPT_DIR/build/Phos.app.stage"
MIN_MACOS="15.0"
mkdir -p "$SCRIPT_DIR/build"

BUILD_LOG="$SCRIPT_DIR/build/build.log"
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" "arm64-apple-macosx$MIN_MACOS" "$SCRIPT_DIR/build/ui-capabilities.json"
SDK="$PHOS_BUILD_SDK"
mkdir -p "$SCRIPT_DIR/build/module-cache"
# Keep every batch output alive until the final link, even with a temporary TMPDIR.
compile_phos() (
    objects="$(mktemp -d "$SCRIPT_DIR/build/objects.XXXXXXXX")" || exit 1
    trap '/bin/rm -rf "$objects"' EXIT
    cd "$objects" || exit 1
    set -- "$SCRIPT_DIR"/Sources/Phos/*.swift
    count=$#
    swiftc -O -j 4 -enable-batch-mode -driver-batch-count 8 -module-name Phos \
        $PHOS_UI_SWIFT_FLAGS -sdk "$SDK" -target "$PHOS_BUILD_TARGET" \
        -module-cache-path "$SCRIPT_DIR/build/module-cache" -c "$@" || exit 1
    for source in "$@"; do
        name=${source##*/}
        [ -s "${name%.swift}.o" ] || { echo "缺少编译产物 $name" >&2; exit 1; }
    done
    set -- ./*.o
    [ "$#" -eq "$count" ] || exit 1
    swiftc $PHOS_UI_LINK_FLAGS -Xlinker -dead_strip -sdk "$SDK" -target "$PHOS_BUILD_TARGET" \
        -module-cache-path "$SCRIPT_DIR/build/module-cache" "$@" -o "$BIN"
)
if ! compile_phos >"$BUILD_LOG" 2>&1; then
    cat "$BUILD_LOG" >&2
    exit 1
fi
phos_verify_ui_binary "$BIN" "$SCRIPT_DIR/build/binary-verification.json"
echo "使用 SDK: ${SDK}（编译与链接 ${PHOS_BUILD_SDK_VERSION}）"

if [ "${1:-}" = "--compile-only" ]; then
    exit 0
fi

# 先在暂存目录里组装并签名，再整体替换目标 app。
# 这样即使目标 app 正在运行，也不会因为覆盖运行中的可执行文件（ETXTBSY）而中途失败。
/bin/rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
# 仅去掉包内副本的本地符号，保留 build/Phos 供崩溃分析。必须在签名前执行。
xcrun strip -x -o "$STAGE/Contents/MacOS/Phos" "$BIN"
cp Info.plist "$STAGE/Contents/Info.plist"
cp LICENSE "$STAGE/Contents/Resources/LICENSE.txt"
cp NOTICE "$STAGE/Contents/Resources/NOTICE.txt"
sh Scripts/package_icon.sh "$STAGE/Contents/Resources"

# 运行时资源必须一起进包，否则本地这版会缺东西：
# 没有 LensProfiles → 镜头校正找不到 bundled.xml；没有 Localization → 少了 en.json 兜底。
# 这一步与 Scripts/package_app.sh 保持一致，两边产物才不会出现「本地能用、发布包也能用」之外的差异。
for res in PhotoAIAdapter Localization LensProfiles Models; do
    if [ -d "Resources/$res" ]; then
        /bin/rm -rf "$STAGE/Contents/Resources/$res"
        cp -R "Resources/$res" "$STAGE/Contents/Resources/$res"
    fi
done
mkdir -p "$STAGE/Contents/Resources/PhotoAIRuntime"
cp Scripts/photo_ai_protocol.py Scripts/photo_ai_server.py \
   Tools/OptionalModel/model-manifest.json Tools/OptionalModel/adapter-manifest.json \
   Tools/OptionalModel/install_model.py Tools/OptionalModel/requirements.lock.txt \
   "$STAGE/Contents/Resources/PhotoAIRuntime/"
mkdir -p "$STAGE/Contents/Resources/Scripts"
for s in coreml_install_common.sh install_all_coreml_models.sh \
         install_lama_model.sh install_sky_model.sh install_depth_model.sh \
         install_denoise_model.sh install_superres_model.sh install_libraw.sh; do
    if [ -f "Scripts/$s" ]; then
        cp "Scripts/$s" "$STAGE/Contents/Resources/Scripts/$s"
        chmod +x "$STAGE/Contents/Resources/Scripts/$s"
    fi
done
chmod +x "$STAGE/Contents/MacOS/Phos"
xattr -dr com.apple.quarantine "$STAGE" 2>/dev/null || true
SIGN_LOG="$SCRIPT_DIR/build/codesign.log"
if ! codesign --force --deep --sign - "$STAGE" >"$SIGN_LOG" 2>&1; then
    cat "$SIGN_LOG" >&2
    echo "代码签名失败：$STAGE" >&2
    exit 1
fi
phos_verify_ui_bundle "$STAGE" "$SCRIPT_DIR/build/bundle-verification.json"

install_app() {
    target="$1"
    python3 Scripts/install_local_app.py "$STAGE" "$target" \
        --report "$SCRIPT_DIR/build/install-verification.json"
}

install_app "$APP_PATH"
echo "已构建并安装到 $APP_PATH"

# 默认不再往仓库里留副本。
# 仓库在桌面上，而 LaunchServices 会持续扫描桌面 —— 留在仓库里的 Phos.app
# 会在启动台 / 聚焦里一直显示成一个重复的应用。确实需要时显式打开：
#   KEEP_LOCAL_APP=1 ./build.sh
if [ "${KEEP_LOCAL_APP:-0}" = "1" ] && [ "$APP_PATH" != "$LOCAL_APP" ]; then
    install_app "$LOCAL_APP"
    echo "同步更新项目内副本 $LOCAL_APP（KEEP_LOCAL_APP=1）"
fi
