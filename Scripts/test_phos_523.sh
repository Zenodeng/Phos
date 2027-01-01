#!/bin/bash
# The original CC0 files from raw.pixls.us stay outside the repository.
# Each phase edits disposable copies only, never the input photographs.
set -euo pipefail
if (( $# != 1 )); then echo "usage: $0 path-to-six-cc0-raws" >&2; exit 2; fi
RAW="$(cd "$1" && pwd -P)"
cd "$(dirname "$0")/.."
# GitHub displays LICENSE itself. Check the actual appendix as well as the
# project notice and bundle metadata, independently of third-party licenses.
python3 - <<'PY'
from pathlib import Path
import plistlib
line = "Copyright (c) 2026–2027 Zeno"
license_text = Path("LICENSE").read_text()
terms, appendix = license_text.split("END OF TERMS AND CONDITIONS")
assert "Apache License" in terms
assert [s.strip() for s in appendix.splitlines() if s.strip().startswith("Copyright ")] == [line]
for name in ("NOTICE", "README.md", "Releases/5.2.3/notes.md"):
    assert Path(name).read_text().splitlines().count(line) == 1, name
assert plistlib.loads(Path("Info.plist").read_bytes())["NSHumanReadableCopyright"] == "© 2026–2027 Zeno"
print("PASS project copyright in LICENSE, NOTICE, README, release notes and app")
PY
(cd "$RAW" && shasum -a 256 -c -) <<'RAWS'
501666fd94cbc28176e9c03a40c1d8121319df6542bfcbef0ffcfebeb04a32bf  6735.ARW
dc3e2ed22f46fcef778553767e0703bc37cfb043f107afe2d7e6e4dbca34200a  6736.ARW
250784580ea527442c09004417bb0eead484f2bf3ee8f9121a776ac65bb50d0f  2414.ARW
c079345fc93f53a4f0d322f8ddaae505f920c36015f25b58befccaa61db1af31  3582.NEF
81fab349ae9080fd0172583b7fd5ea36806e95ffa434909d2ccc6527dde34ee6  4662.CR3
95b33021160b239ceb1a09d46a1b29cb60cb7dd47581feb126b337c219091754  2783.RAF
RAWS
OUT="$(mktemp -d "${TMPDIR:-/tmp}/Phos523Test.XXXXXXXX")"
OUT="$(cd "$OUT" && pwd -P)"
trap 'rm -rf "$OUT"' EXIT
mkdir -p "$OUT"/{home/Library/{Preferences,Caches,Application\ Support},tmp}
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" arm64-apple-macosx15.0 "$OUT/caps.json"
swiftc -whole-module-optimization -Onone -num-threads 3 -suppress-warnings -enable-testing \
    -module-name InteractionKit -emit-library -emit-module -emit-module-path "$OUT/InteractionKit.swiftmodule" \
    -o "$OUT/libInteractionKit.dylib" -D PHOS_TESTING -D PHOS_APP_TESTING \
    $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" Sources/Phos/*.swift
swiftc -parse-as-library -I "$OUT" -L "$OUT" -lInteractionKit -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
    Tools/Phos523*.swift -o "$OUT/test523"
export HOME="$OUT/home" CFFIXED_USER_HOME="$OUT/home" TMPDIR="$OUT/tmp/"
for phase in records writes limits pairs batch parity; do
    "$OUT/test523" "$OUT/$phase" "$RAW" "$phase" | tee "$OUT/$phase.log"
    grep -Eq "^Phos 5.2.3 $phase complete: [1-9][0-9]* passed, 0 failed" "$OUT/$phase.log"
done
for requirement in F0{1..9} F1{0..6}; do
    grep -q "^PASS: $requirement" "$OUT"/*.log
done
test "$(grep -c 'exported JPEG RGB pixels identical' "$OUT/parity.log")" = 48
bash Scripts/test_color_metric.sh "$OUT/pairs/sources/Frame.jpg" "$OUT/pairs/deliveries/Renamed.jpg"
