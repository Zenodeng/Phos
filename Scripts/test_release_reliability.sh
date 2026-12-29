#!/bin/bash
# Offline release gate. The disk-full test runs exclusively on our 32 MiB
# disposable HFS+ image. No developer catalog, source photos or defaults.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d /tmp/Phos511Disk.XXXXXX)"
cleanup() {
    if [[ "$mounted" == yes ]]; then
        hdiutil detach "$OUT/mount" || {
            echo "Cannot unmount $OUT/mount. Retaining the test folder." >&2
            return 1
        }
    fi
    rm -rf "$OUT"
}
mounted=no
trap cleanup EXIT
mkdir -p "$OUT/mount" "$OUT/home/Library/Preferences" "$OUT/tmp"
hdiutil create -size 32m -fs HFS+ -volname Phos511QA "$OUT/test.dmg"
hdiutil attach "$OUT/test.dmg" -mountpoint "$OUT/mount" -nobrowse
mounted=yes
touch "$OUT/mount/.disposable-phos-test"
export PHOS_TEST_VOLUME="$OUT/mount" CFFIXED_USER_HOME="$OUT/home" TMPDIR="$OUT/tmp/"
bash Scripts/test_deliverables.sh
