#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p "$1"
out="$(cd "$1" && pwd -P)"
. ./Scripts/ui_compile_flags.sh
phos_ui_compile_flags "${RF_SDK:-}" arm64-apple-macosx15.0 "$out/ui-capabilities.json"
mkdir -p "$out/objects"
python3 - "$out/objects" <<'PY'
from pathlib import Path
import sys,json
o=Path(sys.argv[1])
mapping={"":{"swift-dependencies":str(o/"main.swiftdeps")}}
for p in list(Path("Sources/Phos").glob("*.swift"))+[Path("Tools/AgentConnectTest.swift"),Path("Tools/AgentWorkflowTest.swift"),Path("Tools/AgentRAWTest.swift")]:
    mapping[str(p)]={"object":str(o/(p.stem+".o")), "swift-dependencies":str(o/(p.stem+".swiftdeps"))}
(o/"files.json").write_text(json.dumps(mapping))
PY
swiftc -j 4 -incremental -enable-batch-mode -output-file-map "$out/objects/files.json" \
  $PHOS_UI_SWIFT_FLAGS $PHOS_UI_LINK_FLAGS -D PHOS_TESTING -D PHOS_APP_TESTING \
  -module-cache-path build/module-cache -sdk "$PHOS_BUILD_SDK" -target "$PHOS_BUILD_TARGET" \
  Sources/Phos/*.swift Tools/AgentConnectTest.swift Tools/AgentWorkflowTest.swift Tools/AgentRAWTest.swift -o "$out/AgentTest" >"$out/compile.log" 2>&1 || {
    grep -A4 'error:' "$out/compile.log" | head -60
    exit 1
  }
if [[ "${PHOS_TEST_COMPILE_ONLY:-0}" == 1 ]]; then exit 0; fi
run="$(mktemp -d "$out"/session.XXXXXX)"
echo "$run"
host="$out/AgentTest"
mcp="${PHOS_MCP_EXECUTABLE:-$host}"
if [[ "${PHOS_WORKFLOW_TEST:-0}" == clients ]]; then
    "${PHOS_MCP_SDK_PYTHON:-python3}" Scripts/verify_agent_clients.py "$mcp" "$host" "$run"
    cat "$run/app.log"
    python3 Scripts/verify_agent_mcp.py "$mcp"
    exit 0
fi
python3 Scripts/verify_agent_mcp.py "$mcp"
if [[ "${PHOS_WORKFLOW_TEST:-0}" == buddy || "${PHOS_WORKFLOW_TEST:-0}" == direct ]]; then
    python3 -u Scripts/verify_workbuddy_mcp.py "$mcp" "$host" "$run" "${PHOS_WORKBUDDY_EDITION:-WorkBuddy}" | tee "$run/mcp.log"
    cat "$run/app.log"
    python3 Scripts/verify_agent_mcp.py "$mcp"
    exit 0
fi
if [[ "${PHOS_WORKFLOW_TEST:-0}" != 0 && "${PHOS_WORKFLOW_TEST:-0}" != scale ]]; then
    export PHOS_AGENT_TEST_ROOM="$run/rooms"
    "$host" "$run" | tee "$run/results.log"
    python3 Scripts/verify_agent_mcp.py "$mcp"
    exit 0
fi
if [[ "${PHOS_AGENT_LIVE:-0}" != 1 && "${PHOS_WORKFLOW_TEST:-0}" != scale ]]; then
    "$host" "$run" | tee "$run/results.log"
    exit 0
fi
"$host" "$run" >"$run/app.log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true' EXIT
until test -f "$run/ready"; do
    if ! kill -0 "$pid" 2>/dev/null; then tail -35 "$run/app.log"; exit 1; fi
    sleep 1
done
mode=--live
if [[ "${PHOS_WORKFLOW_TEST:-0}" == scale ]]; then mode=--batch; fi
python3 -u Scripts/verify_agent_mcp.py "$mcp" "$mode" "$run" | tee "$run/mcp.log"
wait "$pid" || { tail -35 "$run/app.log"; exit 1; }
trap - EXIT
cat "$run/app.log"
python3 Scripts/verify_agent_mcp.py "$mcp"
