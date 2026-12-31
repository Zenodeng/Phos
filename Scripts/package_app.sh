#!/bin/sh
# 把源码编译并打成 .app。
# 用 swiftc 直接编译（不依赖 SwiftPM），兼容只有 Command Line Tools 的机器。
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
cd "$SCRIPT_DIR/.."

APP_NAME="Phos"
MIN_MACOS="15.0"
mkdir -p build

. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" "arm64-apple-macosx$MIN_MACOS" "build/ui-capabilities.json"
SDK="$PHOS_BUILD_SDK"
python3 Scripts/generate_localization.py
mkdir -p build/module-cache
swiftc -O $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -sdk "$SDK" -target "$PHOS_BUILD_TARGET" \
    -module-cache-path "build/module-cache" \
    Sources/Phos/*.swift -o "build/$APP_NAME"
phos_verify_ui_binary "build/$APP_NAME" "build/binary-verification.json"
echo "使用 SDK: ${SDK}（编译与链接 ${PHOS_BUILD_SDK_VERSION}）"

APP="$APP_NAME.app"
if [ -e "$APP" ]; then
    /bin/rm -rf "$APP"
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# 与 build.sh 一致，仅精简待签名副本，保留完整的构建产物。
xcrun strip -x -o "$APP/Contents/MacOS/$APP_NAME" "build/$APP_NAME"
cp Info.plist "$APP/Contents/Info.plist"
cp -R Resources/PhotoAIAdapter "$APP/Contents/Resources/PhotoAIAdapter"
cp -R Resources/Localization "$APP/Contents/Resources/Localization"
cp -R Resources/LensProfiles "$APP/Contents/Resources/LensProfiles"
if [ -d "Resources/Models" ]; then
    cp -R Resources/Models "$APP/Contents/Resources/Models"
fi
mkdir -p "$APP/Contents/Resources/PhotoAIRuntime"
cp Scripts/photo_ai_protocol.py Scripts/photo_ai_server.py \
   Tools/OptionalModel/model-manifest.json Tools/OptionalModel/adapter-manifest.json \
   Tools/OptionalModel/install_model.py Tools/OptionalModel/requirements.lock.txt \
   "$APP/Contents/Resources/PhotoAIRuntime/"
mkdir -p "$APP/Contents/Resources/Scripts"
for s in coreml_install_common.sh install_all_coreml_models.sh \
         install_lama_model.sh install_sky_model.sh install_depth_model.sh \
         install_denoise_model.sh install_superres_model.sh install_libraw.sh; do
    cp "Scripts/$s" "$APP/Contents/Resources/Scripts/$s"
    chmod +x "$APP/Contents/Resources/Scripts/$s"
done
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp NOTICE "$APP/Contents/Resources/NOTICE.txt"
sh Scripts/package_icon.sh "$APP/Contents/Resources"
chmod +x "$APP/Contents/MacOS/$APP_NAME"

# 免费 ad-hoc 签名（- = 本地签名、不公证）。
# 不写 entitlements，避免 App Sandbox 破坏照片文件夹和旁车写入。
if ! codesign --force --deep --sign - "$APP"; then
    echo "代码签名失败：$APP" >&2
    exit 1
fi
phos_verify_ui_bundle "$APP" "build/bundle-verification.json"
echo "打包完成: $APP"
