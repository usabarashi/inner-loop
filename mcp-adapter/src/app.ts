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
      try {
        await existing.handleRequest(request, response, request.body);
      } catch {
        failTransportResponse(response);
      }
      return;
    }
    if (sessionId !== undefined || !isInitializeRequest(request.body)) {
      response.status(400).json({ error: "invalid_mcp_session" });
      return;
    }

    const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: randomUUID });
    const server = createMcpServer(api);
    transport.onclose = () => {
      if (transport.sessionId !== undefined) transports.delete(transport.sessionId);
    };
    try {
      await server.connect(transport);
      await transport.handleRequest(request, response, request.body);
      if (transport.sessionId !== undefined) transports.set(transport.sessionId, transport);
    } catch {
      try {
        failTransportResponse(response);
      } finally {
        try {
          await server.close();
        } catch {
          // Preserve the original failure while still responding.
        }
      }
    }
  });

  app.get("/mcp", async (request, response) => {
    const sessionId = sessionIdOf(request);
    const transport = sessionId === undefined ? undefined : transports.get(sessionId);
    if (transport === undefined) {
      response.status(400).json({ error: "invalid_mcp_session" });
      return;
    }
    try {
      await transport.handleRequest(request, response);
    } catch {
      failTransportResponse(response);
    }
  });

  app.delete("/mcp", async (request, response) => {
    const sessionId = sessionIdOf(request);
    const transport = sessionId === undefined ? undefined : transports.get(sessionId);
    if (transport === undefined) {
      response.status(400).json({ error: "invalid_mcp_session" });
      return;
    }
    try {
      await transport.handleRequest(request, response);
    } catch {
      failTransportResponse(response);
    }
  });

  return app;
}

export function failTransportResponse(response: { headersSent: boolean; writableEnded: boolean; destroyed: boolean; status: (code: number) => { json: (body: unknown) => void }; destroy: () => void }): void {
  if (response.writableEnded || response.destroyed) return;
  if (response.headersSent) {
    response.destroy();
  } else {
    response.status(500).json({ error: "mcp_request_failed" });
  }
}
