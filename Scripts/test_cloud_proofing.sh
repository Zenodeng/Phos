#!/bin/bash
# Swift tests are offline and use a private home. Set PHOS_CLOUD_BROWSER=1 and
# NODE_PATH for the end-to-end tests (miniflare 5.20261217.1, playwright-core
# 1.66.1 and local Chrome). No deployment, Keychain access or customer data.
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d "/private/tmp/PhosProofs.XXXXXXXX")"
child=""
cleanup() {
    if [[ -n "$child" ]] && kill -0 "$child" 2>/dev/null; then kill -TERM "$child" || true; wait "$child" || true; fi
    rm -rf "$out"
}
trap cleanup EXIT
mkdir -p "$out"/{tmp,home/Library/{Preferences,Caches,Application\ Support},fixture}
export TMPDIR="$out/tmp/"
python3 Scripts/generate_localization.py --check
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" arm64-apple-macosx15.0 "$out/caps.json"
kit="${PHOS_CLOUD_TEST_KIT:-$out}"
if [[ "$kit" == "$out" ]]; then
    swiftc -whole-module-optimization -Onone -num-threads 3 -suppress-warnings -enable-testing \
        -module-name InteractionKit -emit-library -emit-module -emit-module-path "$out/InteractionKit.swiftmodule" \
        -o "$out/libInteractionKit.dylib" -D PHOS_TESTING -D PHOS_APP_TESTING \
        $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" Sources/Phos/*.swift
fi
swiftc -Onone -parse-as-library -I "$kit" -L "$kit" -lInteractionKit -sdk "$PHOS_BUILD_SDK" \
    -target "$PHOS_BUILD_TARGET" Tools/CloudProofingTest.swift -o "$out/test"
if [[ -n "${PHOS_CLOUD_SANDBOX:-}" ]]; then
    cat "$PHOS_CLOUD_SANDBOX" > "$out/test.sb"
else
    cat > "$out/test.sb" <<'PROFILE'
(version 1)
(allow default)
(deny mach-lookup (global-name "com.apple.cfprefsd.daemon") (global-name "com.apple.cfprefsd.agent"))
(deny network-outbound)
PROFILE
fi
echo '(allow network-outbound (remote ip "localhost:*"))' >> "$out/test.sb"
browser="${PHOS_CLOUD_BROWSER:-0}"
env HOME="$out/home" CFFIXED_USER_HOME="$out/home" PHOS_CLOUD_TEST_OUTPUT="$out/fixture" \
    PHOS_CLOUD_LIVE_LAN="$browser" DYLD_LIBRARY_PATH="$kit" sandbox-exec -f "$out/test.sb" \
    "$out/test" >"$out/swift.log" 2>&1 &
child=$!
if [[ "$browser" == "1" ]]; then
    for ((i=0;i<600;i++)); do
        [[ ! -e "$out/fixture/lan-url.txt" ]] || break
        if ! kill -0 "$child" 2>/dev/null; then cat "$out/swift.log";exit 1;fi
        sleep 0.2
    done
    test -s "$out/fixture/lan-url.txt"
    script="$PWD/Tools/CloudProofingRuntimeTest.cjs"
    (cd "$out"; node "$script" "$out/fixture" --browser)
fi
result=0
wait "$child" || result=$?
child=""
cat "$out/swift.log"
exit "$result"
