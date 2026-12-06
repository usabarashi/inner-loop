import { randomUUID } from "node:crypto";
import type { Express } from "express";
import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";
import { createMcpExpressApp } from "@modelcontextprotocol/sdk/server/express.js";
import { isInitializeRequest } from "@modelcontextprotocol/sdk/types.js";
import type { ApiClient } from "./apiClient.js";
import type { AdapterConfig } from "./config.js";
import { createMcpServer } from "./mcpServer.js";

interface Session {
  transport: StreamableHTTPServerTransport;
  server: McpServer;
  lastSeen: number;
}

function sessionIdOf(request: { headers: Record<string, string | string[] | undefined> }): string | undefined {
  const value = request.headers["mcp-session-id"];
  return Array.isArray(value) ? value[0] : value;
}

export function createAdapterApp(config: AdapterConfig, api: ApiClient): Express {
  const app = createMcpExpressApp({
    host: config.host,
    ...(config.allowedHosts.length > 0 ? { allowedHosts: config.allowedHosts } : {}),
  });
  const sessions = new Map<string, Session>();
  let pendingSessions = 0;

  const cleanupExpiredSessions = (): void => {
    const cutoff = Date.now() - config.sessionTtlMs;
    for (const [id, session] of sessions) {
      if (session.lastSeen < cutoff) {
        sessions.delete(id);
        void session.server.close().catch(() => undefined);
      }
    }
  };
  const cleanupTimer = setInterval(cleanupExpiredSessions, Math.min(config.sessionTtlMs, 60000));
  cleanupTimer.unref();
  app.locals.closeSessions = async (): Promise<void> => {
    clearInterval(cleanupTimer);
    const active = [...sessions.values()];
    sessions.clear();
    await Promise.all(active.map((session) => session.server.close().catch(() => undefined)));
  };

  function touch(session: Session): void {
    session.lastSeen = Date.now();
  }

  app.get("/healthz", (_request, response) => {
    response.json({ status: "ok" });
  });

  app.post("/mcp", async (request, response) => {
    cleanupExpiredSessions();
    const sessionId = sessionIdOf(request);
    const existing = sessionId === undefined ? undefined : sessions.get(sessionId);
    if (existing !== undefined) {
      touch(existing);
      try {
        await existing.transport.handleRequest(request, response, request.body);
      } catch {
        failTransportResponse(response);
      }
      return;
    }
    if (sessionId !== undefined || !isInitializeRequest(request.body)) {
      response.status(400).json({ error: "invalid_mcp_session" });
      return;
    }
    if (sessions.size + pendingSessions >= config.maxSessions) {
      response.status(503).json({ error: "session_limit_reached" });
      return;
    }

    const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: randomUUID });
    const server = createMcpServer(api);
    pendingSessions += 1;
    transport.onclose = () => {
      if (transport.sessionId !== undefined) sessions.delete(transport.sessionId);
    };
    try {
      await server.connect(transport);
      await transport.handleRequest(request, response, request.body);
      if (transport.sessionId !== undefined) {
        sessions.set(transport.sessionId, { transport, server, lastSeen: Date.now() });
      }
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
    } finally {
      pendingSessions -= 1;
    }
  });

  app.get("/mcp", async (request, response) => {
    cleanupExpiredSessions();
    const sessionId = sessionIdOf(request);
    const session = sessionId === undefined ? undefined : sessions.get(sessionId);
    if (session === undefined) {
      response.status(400).json({ error: "invalid_mcp_session" });
      return;
    }
    touch(session);
    try {
      await session.transport.handleRequest(request, response);
    } catch {
      failTransportResponse(response);
    }
  });

  app.delete("/mcp", async (request, response) => {
    cleanupExpiredSessions();
    const sessionId = sessionIdOf(request);
    const session = sessionId === undefined ? undefined : sessions.get(sessionId);
    if (session === undefined) {
      response.status(400).json({ error: "invalid_mcp_session" });
      return;
    }
    touch(session);
    try {
      await session.transport.handleRequest(request, response);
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

export async function closeAdapterSessions(app: Express): Promise<void> {
  const close = app.locals.closeSessions as (() => Promise<void>) | undefined;
  if (close !== undefined) await close();
}
