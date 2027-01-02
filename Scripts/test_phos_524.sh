#!/bin/bash
# The licensed source images remain local. Supply a directory with the exact
# 924 files in Tools/Fixtures/Phos524/hashes.json. Only copied inputs are edited.
set -euo pipefail
if (( $# < 1 || $# > 2 )); then
    echo "usage: $0 input-directory [new-report-directory]" >&2
    exit 2
fi
raw="$(cd "$1" && pwd -P)"
if (( $# == 2 )); then
    mkdir "$2"
    report="$(cd "$2" && pwd -P)"
else
    report="$(mktemp -d /private/tmp/Phos524Report.XXXXXXXX)"
fi
cd "$(dirname "$0")/.."
fixtures="$PWD/Tools/Fixtures/Phos524"
out="$(mktemp -d /private/tmp/Phos524.XXXXXXXX)"
staging="$(mktemp -d /private/tmp/Phos524Fixtures.XXXXXXXX)"
attached=0
cleanup() {
    if (( attached )); then hdiutil detach "$out/mount" || return 1; fi
    if [[ "$staging" == /private/tmp/Phos524Fixtures.* ]]; then rm -rf "$staging"; fi
    if [[ "$out" == /private/tmp/Phos524.* && ! -e "$out/mount/.isolated-style-store" ]]; then
        rm -rf "$out"
    fi
}
trap cleanup EXIT
mkdir -p "$out"/{mount,tmp,home/Library/{Preferences,Caches,Application\ Support}}
verify() {
    python3 - "$fixtures" "$raw" "$staging" "$1" <<'PY'
from pathlib import Path
import hashlib, json, shutil, sys
fixtures, raw, staging = map(Path, sys.argv[1:4])
hashes = json.loads((fixtures/'hashes.json').read_text())
pairs = json.loads((fixtures/'manifest.json').read_text())
assert len(hashes) == 924 and len(pairs) == 866
assert set(hashes) == {row[key] for key in ('original','target') for row in pairs}
for name, digest in hashes.items():
    assert Path(name).name == name and name not in ('', '.', '..')
    p = raw/name
    assert p.is_file() and hashlib.sha256(p.read_bytes()).hexdigest() == digest, name
    if sys.argv[4] == 'prepare':
        shutil.copyfile(p, staging/name)
if sys.argv[4] == 'prepare':
    (staging/'manifest.json').write_bytes((fixtures/'manifest.json').read_bytes())
print('PASS', sys.argv[4], '924 fixture hashes and 866 labeled pairs')
PY
}
verify prepare
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" arm64-apple-macosx15.0 "$report/caps.json"
kit="${PHOS_524_TEST_KIT:-$out}"
if [[ "$kit" == "$out" ]]; then
    swiftc -whole-module-optimization -Onone -num-threads 3 -suppress-warnings -enable-testing \
        -module-name InteractionKit -emit-library -emit-module -emit-module-path "$kit/InteractionKit.swiftmodule" \
        -o "$kit/libInteractionKit.dylib" -D PHOS_TESTING -D PHOS_APP_TESTING \
        $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" Sources/Phos/*.swift
fi
common=(-Onone -parse-as-library -I "$kit" -L "$kit" -lInteractionKit -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET")
swiftc "${common[@]}" Tools/Phos524*.swift -o "$out/regression"
swiftc "${common[@]}" Tools/StylePairMatrixTest.swift -o "$out/matrix"
swiftc "${common[@]}" Tools/StyleArchiveRaceTest.swift -o "$out/race"
swiftc "${common[@]}" Tools/StyleCollectionMatrixTest.swift -o "$out/collection"
model="$PWD/Resources/Models/AestheticBase.mlmodelc"
isolate=()
if [[ -n "${PHOS_524_SANDBOX:-}" ]]; then isolate=(sandbox-exec -f "$PHOS_524_SANDBOX"); fi
runCase() {
    local phase="$1"
    HOME="$out/home" CFFIXED_USER_HOME="$out/home" TMPDIR="$out/tmp/" \
        ${isolate[@]+"${isolate[@]}"} "$out/regression" "$out" "$staging" "$phase" "$model" 2>&1 | tee "$report/$phase.log"
    grep -q "^PASS phase $phase pid " "$report/$phase.log"
    if test -d "$out/evidence"; then cp -R "$out/evidence" "$report/"; fi
}
for phase in pair-write pair-read workflow auto100-write auto100-read auto45-write auto45-read \
        auto-manual45-write auto-manual45-read auto-rule-write auto-rule-read \
        multi-write multi-read multi-guards multi-pairs multi-race multi-scale multi-limit; do runCase "$phase"; done
hdiutil create -size 32m -fs HFS+ -volname Phos524Scratch "$out/scratch.dmg"
hdiutil attach "$out/scratch.dmg" -nobrowse -mountpoint "$out/mount"
attached=1
touch "$out/mount/.isolated-style-store"
PHOS_SCRATCH_MOUNT="$out/mount" runCase store
hdiutil detach "$out/mount"
attached=0
python3 Scripts/test_phos_524_races.py "$out" "$report"
HOME="$out/home" CFFIXED_USER_HOME="$out/home" TMPDIR="$out/tmp/" \
    ${isolate[@]+"${isolate[@]}"} "$out/matrix" "$staging" "$out/matrix.json" | tee "$report/matrix.log"
cp "$out/matrix.json" "$report/matrix.json"
grep -q '^PASS R06 ' "$report/matrix.log"
HOME="$out/home" CFFIXED_USER_HOME="$out/home" TMPDIR="$out/tmp/" \
    ${isolate[@]+"${isolate[@]}"} "$out/collection" "$staging" "$out/candidates" | tee "$report/candidates.log"
cp "$out/candidates/candidates.json" "$report/candidates.json"
grep -q '^PASS M02 ' "$report/candidates.log"
verify after
python3 - "$report/evidence" <<'PY'
from pathlib import Path
import json,sys
p = Path(sys.argv[1])
for group,n in [('R01-',12),('R02-',1),('R03-',1),('R04-',1),('R05-',28),('R07-window-',30),('R07-volume-',30)]:
    rows=[json.loads(f.read_text()) for f in p.glob(group+'*.json')]
    assert len(rows)==n,(group,len(rows))
    if group in ('R01-', 'R05-'):
        assert all(r['writer']!=r['reader'] for r in rows)
    print('PASS',group,n)
for name in ['M03-pairs', 'M04-series', 'M05-archive', 'M07-cancel', 'M08-capacity', 'M10-offline']:
    assert json.loads((p/(name+'.json')).read_text())
print('PASS multi-photo learning, recovery and offline replay')
PY
echo "PASS Phos 5.2.4 R01–R07 $report"
