import assert from "node:assert/strict";
import type { AddressInfo } from "node:net";
import test from "node:test";
import { createApiClient } from "../src/apiClient.js";
import { createAdapterApp } from "../src/app.js";
import type { AdapterConfig } from "../src/config.js";

test("removes expired MCP sessions", async () => {
  const config: AdapterConfig = {
    apiUrl: "http://127.0.0.1:8080",
    apiTimeoutMs: 1000,
    clientLabel: "session-test",
    host: "127.0.0.1",
    port: 8090,
    sessionTtlMs: 50,
    maxSessions: 1,
  };
  const api = createApiClient(config, (async () => new Response("{}")) as typeof fetch);
  const app = createAdapterApp(config, api);
  const server = app.listen(0, "127.0.0.1");
  await new Promise<void>((resolve) => server.once("listening", resolve));
  const url = `http://127.0.0.1:${(server.address() as AddressInfo).port}/mcp`;
  const headers = {
    "Content-Type": "application/json",
    Accept: "application/json, text/event-stream",
  };

  try {
    const initialized = await fetch(url, {
      method: "POST",
      headers,
      body: JSON.stringify({
        jsonrpc: "2.0",
        id: 1,
        method: "initialize",
        params: {
          protocolVersion: "2025-03-26",
          capabilities: {},
          clientInfo: { name: "session-test", version: "0.1.0" },
        },
      }),
    });
    assert.equal(initialized.status, 200);
    const sessionId = initialized.headers.get("mcp-session-id");
    assert.ok(sessionId);
    await initialized.text();

    const overLimit = await fetch(url, {
      method: "POST",
      headers,
      body: JSON.stringify({
        jsonrpc: "2.0",
        id: 2,
        method: "initialize",
        params: {
          protocolVersion: "2025-03-26",
          capabilities: {},
          clientInfo: { name: "second", version: "0.1.0" },
        },
      }),
    });
    assert.equal(overLimit.status, 503);
    await overLimit.text();

    await new Promise((resolve) => setTimeout(resolve, 120));
    const expired = await fetch(url, {
      method: "POST",
      headers: { ...headers, "mcp-session-id": sessionId },
      body: JSON.stringify({ jsonrpc: "2.0", id: 2, method: "tools/list", params: {} }),
    });
    assert.equal(expired.status, 400);
  } finally {
    await new Promise<void>((resolve, reject) => server.close((error) => (error ? reject(error) : resolve())));
  }
});
