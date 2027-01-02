#!/bin/bash
# All users of this helper have exactly the same Swift flags. A release can
# supply the safety suite's fresh build to avoid compiling it four more times.
# Every test executable, test home and set of fixtures is still created afresh.
phos_interaction_fingerprint() {
    swiftc -version
    printf '%s\n' "$PHOS_BUILD_SDK" "$PHOS_BUILD_TARGET" "$PHOS_UI_SWIFT_FLAGS" "$PHOS_UI_LINK_FLAGS"
    shasum -a 256 Scripts/interaction_test_kit.sh Scripts/ui_compile_flags.sh Sources/Phos/*.swift
}

phos_interaction_kit() {
    local out="$1" prior="${2:-}"
    phos_interaction_fingerprint >"$out/interaction.inputs"
    if [[ -n "$prior" ]]; then
        cmp "$prior/interaction.inputs" "$out/interaction.inputs" || return 1
        (cd "$prior" && shasum -a 256 -c interaction.sha256) || return 1
        cp "$prior/InteractionKit.swiftmodule" "$prior/libInteractionKit.dylib" "$out/"
        return
    fi
    swiftc -whole-module-optimization -Onone -num-threads 3 -suppress-warnings -enable-testing \
        -module-name InteractionKit -emit-library -emit-module -emit-module-path "$out/InteractionKit.swiftmodule" \
        -o "$out/libInteractionKit.dylib" -D PHOS_TESTING -D PHOS_APP_TESTING \
        $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" Sources/Phos/*.swift
    phos_interaction_fingerprint | cmp "$out/interaction.inputs" - || return 1
    (cd "$out" && shasum -a 256 InteractionKit.swiftmodule libInteractionKit.dylib >interaction.sha256)
}
