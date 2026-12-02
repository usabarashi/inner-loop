import assert from "node:assert/strict";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StreamableHTTPClientTransport } from "@modelcontextprotocol/sdk/client/streamableHttp.js";

const url = process.argv[2];
if (url === undefined) throw new Error("usage: e2e-client.mjs <mcp-url>");
const client = new Client({ name: "e2e-client", version: "0.1.0" });
const transport = new StreamableHTTPClientTransport(new URL(url));
await client.connect(transport);

try {
  const started = await client.callTool({
    name: "start_task",
    arguments: { prompt: "e2e fake pi" },
  });
  if (started.isError) console.error(started.content);
  assert.equal(started.isError, undefined);
  const startContent = started.content[0];
  const { task_id: taskId } = JSON.parse(startContent.text);
  assert.equal(typeof taskId, "string");

  let state;
  for (let attempt = 0; attempt < 100; attempt += 1) {
    const status = await client.callTool({ name: "get_status", arguments: { task_id: taskId } });
    assert.equal(status.isError, undefined);
    const content = status.content[0];
    state = JSON.parse(content.text).state;
    if (["succeeded", "failed", "cancelled", "interrupted"].includes(state)) break;
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  assert.equal(state, "succeeded");
  console.log(`e2e task ${taskId} succeeded`);
} finally {
  await client.close();
  await transport.close();
}
