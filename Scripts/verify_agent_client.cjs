// Optional MCP interoperability test. The Python runner passes only synthetic test data.
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const path = require("node:path");
const { Client } = require("@modelcontextprotocol/sdk/client/index.js");
const { StdioClientTransport } = require("@modelcontextprotocol/sdk/client/stdio.js");
const clientModule = require.resolve("@modelcontextprotocol/sdk/client/index.js");
const { version } = JSON.parse(
  readFileSync(path.resolve(path.dirname(clientModule), "../../../package.json"), "utf8"),
);

async function main() {
  const { exe, share, questionRev, phase } = JSON.parse(readFileSync(0, "utf8"));
  const client = new Client({ name: "phos-check", version: "1.0.0" }, { capabilities: {} });
  await client.connect(new StdioClientTransport({ command: exe, args: ["--agent-mcp", "--phos-chat"] }));
  const call = async (name, args = {}, err = false) => {
    const res = await client.callTool({ name, arguments: { shareID: share, ...args } });
    assert.equal(!!res.isError, err, name);
    return err
      ? null
      : name === "phos_chat_reply"
        ? res.content[0].text
        : JSON.parse(res.content[0].text);
  };
  try {
    await client.ping();
    const { tools } = await client.listTools();
    assert.equal(tools.length, 12);
    assert.ok(tools.every((t) => t.inputSchema.required.includes("shareID")));
    if (phase === "external") {
      let chat = await call("phos_chat_read");
      assert.equal(chat.pending, null);
      assert.equal(chat.history.length, 1);
      assert.equal(chat.history[0].assistant, "杉影");
      await call("phos_chat_reply", { chatRevision: questionRev, answer: "重复" }, true);
      let msg = { userText: "测试温度设为 9。", answer: "记住了。", chatRevision: chat.chatRevision };
      assert.match(await call("phos_chat_reply", msg), /Posted to Phos/);
      await call("phos_chat_reply", msg, true);
      console.log(
        JSON.stringify({
          version,
          tools: tools.length,
          phase,
          stale: true,
          duplicateRejected: true,
          externalTurn: true,
        }),
      );
    } else if (phase === "photos") {
      let chat = await call("phos_chat_read");
      assert.equal(chat.photoAccess, true);
      assert.equal(chat.history.length, 2);
      assert.match(chat.pending, /五张/);
      const t = Number(chat.history[1].user.match(/\d+/)[0]);
      assert.equal(t, 9);
      let state = await call("phos_batch_state");
      assert.equal(state.scopeCount, 42);
      assert.equal(state.selectedCount, 42);
      assert.equal(state.previewAllowed, false);
      await call("phos_preview", {}, true);
      // A null filter must not be interpreted as a request for the whole batch.
      for (const [method, args] of [
        ["phos_batch_adjust", { temperature: 4 }],
        ["phos_batch_export", { longEdge: 80 }],
      ]) {
        await call(method, { ...args, batchRevision: state.batchRevision, indices: null }, true);
      }
      assert.equal((await call("phos_batch_state")).batchRevision, state.batchRevision);
      const results = [];
      for (const [tool, args] of [
        ["phos_cull", { limit: 5, markPicked: true }],
        ["phos_batch_adjust", { temperature: t }],
        ["phos_batch_export", { format: "jpg", longEdge: 800 }],
      ]) {
        const prev = state.batchRevision;
        state = await call(tool, { batchRevision: prev, ...args });
        let i = 0;
        while (state.running && i++ < 320) {
          await new Promise((resolve) => setTimeout(resolve, 300));
          state = await call("phos_batch_state");
        }
        assert.equal(state.status, "completed");
        assert.equal(state.operation, tool);
        assert.notEqual(prev, state.batchRevision);
        assert.equal(state.selected.length, 5);
        if (tool === "phos_cull") {
          assert.equal(state.analyzed, 42);
          assert.equal(state.picked, 5);
        }
        if (tool === "phos_batch_adjust") {
          assert.equal(state.changed, 5);
        }
        if (tool === "phos_batch_export") {
          assert.equal(state.exported, 5);
          assert.equal(state.failed, 0);
        }
        const { operation, analyzed, picked, changed, exported, failed, selected } = state;
        results.push({ operation, analyzed, picked, changed, exported, failed, selected });
      }
      assert.match(
        await call("phos_chat_reply", {
          chatRevision: chat.chatRevision,
          answer: chat.history[0].assistant + "，已导出 " + state.exported + " 张。",
        }),
        /Posted to Phos/,
      );
      console.log(
        JSON.stringify({
          version,
          phase,
          previewDenied: true,
          nullSubsetDenied: true,
          temperature: t,
          results,
        }),
      );
    } else throw Error("unexpected test step");
  } finally {
    await client.close();
  }
}
main().catch((error) => {
  console.error(error.name, "JavaScript SDK interoperability failure");
  process.exitCode = 1;
});
