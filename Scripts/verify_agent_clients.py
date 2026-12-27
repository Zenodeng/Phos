"""Optional MCP SDK interoperability test. Run via PHOS_WORKFLOW_TEST=clients.

Only a fresh, private QA directory is accepted. Neither client receives any
real photo, credentials or access to a third party inference service.
"""

import asyncio
import hashlib
import json
import os
import subprocess
import sys
from importlib.metadata import version
from pathlib import Path

from jsonschema import Draft202012Validator
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

app, host, run = (Path(arg).resolve(strict=True) for arg in sys.argv[1:])
js = Path(__file__).with_name("verify_agent_client.cjs")
lock = Path("/private/tmp") / f"phos-agent-{os.getuid()}" / "session.lock"


def check_socket(expected=""):
    if lock.exists():
        owner = subprocess.run(["lsof", "-t", lock], capture_output=True, text=True, check=False)
        if owner.returncode not in (0, 1) or owner.stdout.strip() != expected:
            raise RuntimeError("Another Phos window is using the local photo connection")
    elif expected:
        raise RuntimeError("The QA workspace is no longer connected")


async def node(phase, **values):
    # A new client for each phase proves the transcript survives a change
    # of process. Context and temporary IDs are only passed over stdin.
    allowed = {"PATH", "NODE_PATH", "HOME", "LANG", "LC_ALL", "TMPDIR", "USER", "LOGNAME"}
    child = await asyncio.create_subprocess_exec(
        "node",
        str(js),
        stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE,
        env={key: value for key, value in os.environ.items() if key in allowed},
    )
    try:
        data = json.dumps(dict(exe=str(app), phase=phase, **values)).encode()
        output, _ = await asyncio.wait_for(child.communicate(data), timeout=150)
        assert child.returncode == 0
        print("PASS JavaScript SDK", phase, flush=True)
        return json.loads(output)
    finally:
        if child.returncode is None:
            child.terminate()
            await child.wait()


async def connect(chat, session, steps):
    info = await session.initialize()
    assert info.serverInfo.name == "phos"
    await session.send_ping()
    tools = (await session.list_tools()).tools
    assert len(tools) == len({tool.name for tool in tools}) == (12 if chat else 10)
    for tool in tools:
        Draft202012Validator.check_schema(tool.inputSchema)
        assert ("shareID" in tool.inputSchema.get("required", [])) == chat
    steps.append(
        {
            "chat": chat,
            "tools": len(tools),
            "protocol": info.protocolVersion,
            "server": info.serverInfo.version,
            "schemaValid": True,
            "ping": True,
        }
    )
    print("PASS Python SDK initialize, ping and validate schemas", len(tools), flush=True)


async def exercise(session, proc, steps):
    async def wait_file(name):
        for _ in range(700):
            if (run / name).exists():
                check_socket(str(proc.pid))
                return
            assert proc.returncode is None, "QA host exited. See app.log"
            await asyncio.sleep(0.1)
        raise TimeoutError("Missing QA signal " + name)

    await wait_file("relay.json")
    grant = json.loads((run / "relay.json").read_text())
    (run / "relay.json").unlink()
    share = grant["shareID"]

    async def call(name, *, deny=False, **args):
        result = await session.call_tool("phos_" + name, {"shareID": share, **args})
        assert bool(result.isError) == deny, name
        if deny:
            return None
        text = result.content[0].text
        assert share not in text and str(run) not in text
        return text if name == "chat_reply" else json.loads(text)

    await call("chat_read", deny=True, shareID=grant["old"])
    await call("batch_state", deny=True)
    snap = await call("chat_read")
    assert not snap["history"] and "杉影" in snap["pending"] and not snap["photoAccess"]
    assert "Posted to Phos" in await call(
        "chat_reply", chatRevision=snap["chatRevision"], answer="杉影"
    )
    steps.append(await node("external", share=share, questionRev=snap["chatRevision"]))
    pending = asyncio.create_task(call("chat_read", waitSeconds=5))
    await asyncio.sleep(0.45)
    assert not pending.done()
    (run / "text.done").touch()
    await wait_file("ready")
    next_turn = await asyncio.wait_for(pending, timeout=8)
    assert "五张" in next_turn["pending"] and "9" in next_turn["history"][-1]["user"]
    assert "已撤回" not in str(next_turn)
    steps.append({"waitForNext": True, "oldIdDenied": True, "textOnlyDeniedBatch": True})
    steps.append(await node("photos", share=share))
    receipt = await call("chat_read")
    assert not receipt["pending"] and receipt["history"][-1]["assistant"] == "杉影，已导出 5 张。"
    (run / "external.done").touch()
    assert await asyncio.wait_for(proc.wait(), timeout=25) == 0
    await call("chat_read", deny=True)
    checks = [
        line for line in (run / "app.log").read_text().splitlines() if line.startswith("PASS ")
    ]
    assert any("42 originals byte-identical" in line for line in checks)
    steps.append({"verified": checks, "revoked": True})
    print("PASS Python SDK saw final receipt, original hashes verified, authorization revoked")


async def main():
    if (
        not __debug__
        or host.name != "AgentTest"
        or host.parent != run.parent
        or not run.name.startswith("session.")
        or any(run.iterdir())
        or run.stat().st_mode & 0o077
    ):
        raise RuntimeError("Expected a new private AgentTest session with assertions enabled.")
    check_socket()

    def digest(path):
        return hashlib.sha256(path.read_bytes()).hexdigest()

    steps = []
    report = {
        "MCP_Python": version("mcp"),
        "host": digest(host),
        "installed": digest(app),
        "steps": steps,
    }
    for chat in (False, True):
        args = ["--agent-mcp"] + (["--phos-chat"] if chat else [])
        params = StdioServerParameters(command=str(app), args=args)
        async with (
            stdio_client(params) as (reader, writer),
            ClientSession(reader, writer) as session,
        ):
            await connect(chat, session, steps)
            if not chat:
                continue
            assert (await session.call_tool("phos_chat_read", {})).isError
            env = dict(
                os.environ, PHOS_WORKFLOW_TEST="buddy", PHOS_AGENT_TEST_ROOM=str(run / "rooms")
            )
            with (run / "app.log").open("w") as log:
                proc = await asyncio.create_subprocess_exec(
                    str(host), str(run), stdout=log, stderr=log, env=env
                )
            try:
                await exercise(session, proc, steps)
            finally:
                if proc.returncode is None:
                    proc.terminate()
                    await asyncio.wait_for(proc.wait(), timeout=10)
                (run / "relay.json").unlink(missing_ok=True)
    assert digest(app) == report["installed"]
    (run / "sdk.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    asyncio.run(main())
