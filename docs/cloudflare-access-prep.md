# Cloudflare Access / Okta / Google preparation (before phase c)

- Status: Draft procedure
- Date: 2026-11-30
- Scope: Preparation before phase (c) integration
- Related: Implementation brief sections 5.6, 7 (stage 3), 9 (c); `docs/implementation-plan.md` M3

> This document separates what can be prepared before integration from what can only be confirmed by connecting. The OAuth approach (Cloudflare Access MCP support versus a Bearer fallback) is undecided and is not settled here.

## 1. Goal and boundary

- Put the MCP server and web UI behind Cloudflare Tunnel + Access (Okta / Google).
- Use a development hostname separate from existing services for the first exposure.
- Do not build production-equivalent configuration first. Make the test setup easy to disable.
- Code runs inside the home lab, so the public surface is the highest-priority design concern (brief section 5.6).

## 2. Decisions required from the user

| Item | Example | Status |
| --- | --- | --- |
| Cloudflare zone (domain) | `example.com` | Unconfirmed |
| Development hostname (MCP) | `inner-loop-dev.example.com` | Proposal, unconfirmed |
| Development hostname (web UI) | `inner-loop-dev-web.example.com` or a path prefix | Proposal, unconfirmed |
| Identity provider | Okta or Google | Depends on the user's environment. Unconfirmed |
| Test users | The user, plus one if needed | Unconfirmed |
| Access application name | `inner-loop-dev` | Proposal |
| Session duration | Short, for example 8 hours | Proposal, unconfirmed |
| Exposure window | Only during phase (c) verification | Proposal |

- Whether to separate hosts by subdomain or path is undecided. Subdomains are easier if MCP and the web UI need different Access policies; that is the extent of the current analysis.
- The MCP endpoint path (for example `/mcp`) and the web root are decided when the adapter and UI are implemented.

## 3. Preparation steps (draft)

### 3.1 Cloudflare Tunnel

1. Create a development tunnel that does not collide with existing tunnels (for example, `inner-loop-dev`).
2. Never put `cloudflared` credentials (tunnel token or credentials file) in the repository, Nix store, or logs. Store them in a NixOS secret manager (for example sops-nix or agenix) or a host file with restricted permissions. The mechanism is undecided.
3. Point the development hostname's DNS record at the tunnel.
4. Document the NixOS `cloudflared` service configuration in the phase (c) deployment guide (`docs/deploy.md`). This document only decides where values live.

To confirm:

- Whether to share an existing tunnel or create a new one.
- Cloudflare account, zone, and API token permissions.
- How `cloudflared` is updated on the server.

### 3.2 Access applications

1. Create two Access applications (MCP and web UI), or one split by path.
2. Allow only test users at first. Do not grant broad groups.
3. Connect the identity provider (Okta or Google) to Access. Collect the required metadata (issuer, client ID and secret, redirect URIs).
4. Verify redirect targets, allowed origins, and cookie domains.
5. Ensure access logs are available (who connected and when).

To confirm:

- Okta, Google, or both.
- Whether existing Access applications and identity-provider settings can be reused.
- Audit-log retention for the development hostname.
- Any Access constraints on WebSocket or SSE (needed in M6).

### 3.3 Grok Bot MCP client settings

Prepare the settings for Grok Bot to connect over MCP (Streamable HTTP). OAuth compatibility can only be confirmed by connecting.

Prepare in advance:

- The MCP server URL (development hostname plus path).
- The Grok Bot MCP client configuration (connection name, URL, authentication options).
- OAuth client registration details if OAuth is used. Whether Access supports dynamic client registration (DCR) or requires pre-registration is unconfirmed.
- How authentication callbacks work: whether Grok Bot can open a browser or needs a device-code flow.
- A test prompt (for example, "Run one test in this repository").

To confirm during integration:

1. Whether Grok Bot can work with Cloudflare Access's MCP-oriented OAuth without changes.
2. Whether Access returns the expected MCP OAuth metadata (for example, `/.well-known/oauth-protected-resource`).
3. Whether DCR is required and whether pre-registration is possible.
4. Whether the access-token audience or resource indicator matches the MCP server.
5. Refresh-token behavior and long-lived connections during a voice call.
6. Where a Bearer token would be stored and revoked if used. Adoption is undecided.
7. Whether Grok Bot can maintain the MCP Streamable HTTP session (`Mcp-Session-Id`).

- If these fail, do not unilaterally make a fallback (such as Bearer tokens) the production configuration. Record the cause and options in `docs/adr/0007-cloudflare-mcp-oauth.md` (Proposed).

### 3.4 Web UI entry point

- Put the web UI behind the same Access instance, using the same identity provider and policy.
- In phase (c), the web UI itself is not implemented (M6). Prepare the Access application and hostname, and test authentication with a static page.
- Confirm whether post-authentication API calls use cookies or headers.

## 4. Security notes

- Never expose MCP or the API without Access. Do not create the DNS record and defer Access.
- Even a development hostname runs code inside the home lab. Allow only test users.
- Never put secrets (tunnel token, identity-provider client secret, API keys, GitHub token) in the repository, Nix store, container, or logs.
- Do not include internal paths, environment variables, or authorization headers in MCP tool responses.
- Prepare a procedure to disable or delete the development hostname and Access application after verification.
- Whether rate limiting or a WAF is needed is undecided. Configure it in Cloudflare if needed, after discussing it as a potential new requirement.

## 5. Verification checklist (phase c)

- [ ] The development hostname is separate from existing services.
- [ ] The tunnel runs and the endpoint is unreachable without Access.
- [ ] Access policy allows only test users.
- [ ] A browser can reach the web confirmation page (static before M6).
- [ ] Grok Bot can start MCP OAuth.
- [ ] After connecting, Grok Bot can call `start_task`.
- [ ] During a call, a task can be submitted and its result retrieved with `get_status`.
- [ ] Authentication failures (401, 403, redirect) behave as expected.
- [ ] Audit logs record the connection source.
- [ ] The disable procedure has been verified.

## 6. Unconfirmed items

| Item | How to confirm | When |
| --- | --- | --- |
| Access MCP OAuth compatibility | Integration test | Phase (c) |
| Whether DCR is required | Access settings and integration test | Phase (c) |
| Bearer fallback adoption | Integration result plus user decision | Phase (c) |
| Access behavior for SSE and WebSocket | M6 implementation | Phase (f) |
| Identity provider (Okta or Google) | User | Before phase (c) |
| Secret storage (sops-nix, agenix, and so on) | User | Before phase (c) |
| Whether rate limiting or a WAF is needed | User discussion | Phase (c) or later |

## 7. References

- Implementation brief sections 5.6 and 7 (stage 3)
- `docs/implementation-plan.md`, M3
- Current Cloudflare Tunnel and Access documentation (check at implementation time)
