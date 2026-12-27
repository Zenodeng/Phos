#!/bin/sh
# Build the ON-SCREEN capture harness (Tools/PhosLiveCapture.swift).
#
# The harness hosts the real production view tree in a real on-screen NSWindow so
# that `screencapture -l <windowID>` returns fully composited pixels: native
# "液态玻璃" (NSGlassEffectView), the Metal photo canvas, real shadows.
#
# Compile flags:
#   PHOS_TESTING     — removes the shipping app's @main so the harness can own it
#   PHOS_APP_TESTING — restores the production view code that PHOS_TESTING hides
#                      (SoftProofBannerView, GuidedUprightOverlay, ...)
#   PHOS_NATIVE_GLASS— enables NSGlassEffectView material
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
cd "$SCRIPT_DIR"

OUT="$SCRIPT_DIR/build/live-cap"
mkdir -p "$OUT"

SDK="${RF_SDK:-/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk}"
if [ ! -d "$SDK" ]; then
    SDK="$(xcrun --show-sdk-path)"
fi
TARGET="arm64-apple-macosx15.0"

swiftc -O \
    -D PHOS_TESTING -D PHOS_APP_TESTING -D PHOS_NATIVE_GLASS \
    -sdk "$SDK" -target "$TARGET" \
    -module-cache-path "$OUT/module-cache" \
    -Xlinker -platform_version -Xlinker macos -Xlinker 15.0 -Xlinker 27.2 \
    Sources/Phos/*.swift Tools/PhosLiveCapture.swift \
    -o "$OUT/phoslive" >"$OUT/compile.log" 2>&1 || {
    cat "$OUT/compile.log" >&2
    exit 1
}

echo "built $OUT/phoslive"
