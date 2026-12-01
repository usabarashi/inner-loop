import { randomUUID } from "node:crypto";
import type { Express } from "express";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";
import { createMcpExpressApp } from "@modelcontextprotocol/sdk/server/express.js";
import { isInitializeRequest } from "@modelcontextprotocol/sdk/types.js";
import type { ApiClient } from "./apiClient.js";
import type { AdapterConfig } from "./config.js";
import { createMcpServer } from "./mcpServer.js";

function sessionIdOf(request: { headers: Record<string, string | string[] | undefined> }): string | undefined {
  const value = request.headers["mcp-session-id"];
  return Array.isArray(value) ? value[0] : value;
}

export function createAdapterApp(config: AdapterConfig, api: ApiClient): Express {
  const app = createMcpExpressApp({ host: config.host });
  const transports = new Map<string, StreamableHTTPServerTransport>();

  app.get("/healthz", (_request, response) => {
    response.json({ status: "ok" });
  });

  app.post("/mcp", async (request, response) => {
    const sessionId = sessionIdOf(request);
    const existing = sessionId === undefined ? undefined : transports.get(sessionId);
    if (existing !== undefined) {
      await existing.handleRequest(request, response, request.body);
      return;
    }
    if (sessionId !== undefined || !isInitializeRequest(request.body)) {
      response.status(400).json({ error: "invalid_mcp_session" });
      return;
    }

    const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: randomUUID });
    transport.onclose = () => {
      if (transport.sessionId !== undefined) transports.delete(transport.sessionId);
    };
    const server = createMcpServer(api);
    await server.connect(transport);
    try {
      await transport.handleRequest(request, response, request.body);
      if (transport.sessionId !== undefined) transports.set(transport.sessionId, transport);
    } catch {
      await transport.close();
      await server.close();
      if (!response.headersSent) response.status(500).json({ error: "mcp_request_failed" });
    }
  });

  app.get("/mcp", async (request, response) => {
    const sessionId = sessionIdOf(request);
    const transport = sessionId === undefined ? undefined : transports.get(sessionId);
    if (transport === undefined) {
      response.status(400).json({ error: "invalid_mcp_session" });
      return;
    }
    await transport.handleRequest(request, response);
  });

  app.delete("/mcp", async (request, response) => {
    const sessionId = sessionIdOf(request);
    const transport = sessionId === undefined ? undefined : transports.get(sessionId);
    if (transport === undefined) {
      response.status(400).json({ error: "invalid_mcp_session" });
      return;
    }
    await transport.handleRequest(request, response);
  });

  return app;
}
