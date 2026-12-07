import assert from "node:assert/strict";
import test from "node:test";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { ApiError, createApiClient, type ApiClient } from "../src/apiClient.js";
import type { AdapterConfig } from "../src/config.js";
import { createMcpServer } from "../src/mcpServer.js";

const config: AdapterConfig = {
  apiUrl: "http://127.0.0.1:8080",
  apiTimeoutMs: 1000,
  startTimeoutMs: 1000,
  clientLabel: "test-client",
  host: "127.0.0.1",
  port: 8090,
  allowedHosts: [],
  sessionTtlMs: 300000,
  maxSessions: 100,
};

function fakeApi(overrides: Partial<ApiClient> = {}): ApiClient {
  return {
    async startTask(input) {
      return { task_id: `task-${input.prompt.length}` };
    },
    async getStatus(taskId) {
      return { task_id: taskId, state: "running" };
    },
    ...overrides,
  };
}

async function withMcpClient(api: ApiClient, action: (client: Client) => Promise<void>): Promise<void> {
  const [clientTransport, serverTransport] = InMemoryTransport.createLinkedPair();
  const server = createMcpServer(api);
  const client = new Client({ name: "test-client", version: "0.1.0" });
  await server.connect(serverTransport);
  await client.connect(clientTransport);
  try {
    await action(client);
  } finally {
    await client.close();
    await server.close();
  }
}

test("exposes only start_task and get_status", async () => {
  await withMcpClient(fakeApi(), async (client) => {
    const result = await client.listTools();
    assert.deepEqual(
      result.tools.map((tool) => tool.name).sort(),
      ["get_status", "start_task"],
    );
  });
});

test("starts a task and returns its ID", async () => {
  await withMcpClient(fakeApi(), async (client) => {
    const result = await client.callTool({
      name: "start_task",
      arguments: { prompt: "fix tests", model: "test/model" },
    });
    assert.equal(result.isError, undefined);
    const content = result.content as Array<{ type: string; text: string }>;
    const text = content[0];
    assert.equal(text.type, "text");
    assert.deepEqual(JSON.parse(text.text), { task_id: "task-9" });
  });
});

test("rejects invalid tool input", async () => {
  await withMcpClient(fakeApi(), async (client) => {
    const missingPrompt = await client.callTool({ name: "start_task", arguments: {} });
    assert.equal(missingPrompt.isError, true);
    const emptyTaskId = await client.callTool({ name: "get_status", arguments: { task_id: "" } });
    assert.equal(emptyTaskId.isError, true);
  });
});

test("returns MCP tool errors without HTTP details", async () => {
  const api = fakeApi({
    async getStatus() {
      throw new ApiError("task_not_found", "task not found", 404);
    },
  });
  await withMcpClient(api, async (client) => {
    const result = await client.callTool({
      name: "get_status",
      arguments: { task_id: "task-missing" },
    });
    assert.equal(result.isError, true);
    const content = result.content as Array<{ type: string; text: string }>;
    const text = content[0];
    assert.equal(text.type, "text");
    assert.match(text.text, /task_not_found/);
    assert.doesNotMatch(text.text, /404/);
  });
});

test("returns start_task errors without HTTP details", async () => {
  const api = fakeApi({
    async startTask() {
      throw new ApiError("invalid_request", "prompt is invalid", 400);
    },
  });
  await withMcpClient(api, async (client) => {
    const result = await client.callTool({
      name: "start_task",
      arguments: { prompt: "hello" },
    });
    assert.equal(result.isError, true);
    const content = result.content as Array<{ type: string; text: string }>;
    assert.match(content[0].text, /invalid_request/);
    assert.doesNotMatch(content[0].text, /400/);
  });
});

test("sends the client label and maps API errors", async () => {
  const requests: Array<{ url: string; init: RequestInit }> = [];
  const fakeFetch = (async (url: string | URL | Request, init?: RequestInit) => {
    requests.push({ url: String(url), init: init ?? {} });
    return new Response(JSON.stringify({ task_id: "task-1" }), {
      status: 202,
      headers: { "Content-Type": "application/json" },
    });
  }) as typeof fetch;
  const api = createApiClient(config, fakeFetch);
  assert.deepEqual(await api.startTask({ prompt: "hello" }), { task_id: "task-1" });
  assert.equal(requests[0].url, "http://127.0.0.1:8080/v1/tasks");
  assert.equal(new Headers(requests[0].init.headers).get("X-Inner-Loop-Client"), "test-client");
  assert.deepEqual(JSON.parse(String(requests[0].init.body)), { prompt: "hello" });

  const errorFetch = (async () =>
    new Response(JSON.stringify({ error: { code: "task_not_found", message: "task not found" } }), {
      status: 404,
      headers: { "Content-Type": "application/json" },
    })) as typeof fetch;
  const errorApi = createApiClient(config, errorFetch);
  await assert.rejects(errorApi.getStatus("task-missing"), (error: unknown) => {
    assert.ok(error instanceof ApiError);
    assert.equal(error.code, "task_not_found");
    assert.equal(error.status, 404);
    return true;
  });
});

test("maps network failures to a generic API error", async () => {
  const failingFetch = (async () => {
    throw new Error("connection refused");
  }) as typeof fetch;
  const api = createApiClient(config, failingFetch);
  await assert.rejects(api.getStatus("task-1"), (error: unknown) => {
    assert.ok(error instanceof ApiError);
    assert.equal(error.code, "api_unavailable");
    assert.doesNotMatch(error.message, /connection refused/);
    return true;
  });
});
