export interface AdapterConfig {
  apiUrl: string;
  apiTimeoutMs: number;
  clientLabel: string;
  host: string;
  port: number;
  sessionTtlMs: number;
  maxSessions: number;
}

function readInt(name: string, fallback: number, env: NodeJS.ProcessEnv): number {
  const raw = env[name];
  if (raw === undefined || raw.trim() === "") return fallback;
  const value = Number(raw);
  if (!Number.isInteger(value) || value <= 0) {
    throw new Error(`${name} must be a positive integer`);
  }
  return value;
}

function readPort(name: string, fallback: number, env: NodeJS.ProcessEnv): number {
  const value = readInt(name, fallback, env);
  if (value > 65535) {
    throw new Error(`${name} must be between 1 and 65535`);
  }
  return value;
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): AdapterConfig {
  const apiUrl = (env.INNER_LOOP_API_URL ?? "http://127.0.0.1:8080").replace(/\/+$/, "");
  const clientLabel = env.INNER_LOOP_CLIENT_LABEL ?? "mcp-adapter";
  if (clientLabel.length === 0 || [...clientLabel].length > 64 || /\p{Cc}/u.test(clientLabel)) {
    throw new Error("INNER_LOOP_CLIENT_LABEL must be 1-64 characters without control characters");
  }
  return {
    apiUrl,
    apiTimeoutMs: readInt("INNER_LOOP_API_TIMEOUT_MS", 10000, env),
    clientLabel,
    host: env.INNER_LOOP_MCP_HOST ?? "127.0.0.1",
    port: readPort("INNER_LOOP_MCP_PORT", 8090, env),
    sessionTtlMs: readInt("INNER_LOOP_MCP_SESSION_TTL_MS", 300000, env),
    maxSessions: readInt("INNER_LOOP_MCP_MAX_SESSIONS", 100, env),
  };
}
