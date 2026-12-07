# ADR-0007: Cloudflare Access MCP OAuth

- Status: **Proposed (unconfirmed)**
- Date: 2026-12-06
- Source: Implementation brief sections 5.6, 7, and 9 (c); `docs/cloudflare-access-prep.md`
- Deciders: User (on acceptance)

> Whether Grok Bot can authenticate to the MCP endpoint through Cloudflare Access without a separate credential is unconfirmed. This record defines the integration questions and the fallback boundary; it does not select an authentication method.

## Context

The development MCP endpoint will be exposed through a Cloudflare Tunnel and protected by Cloudflare Access. Grok Bot is an external MCP client and must complete whatever OAuth flow Access requires. The final configuration must not expose an unauthenticated task-submission endpoint.

The LAN check in `docs/deploy-lan.md` deliberately uses a source-restricted firewall rather than authentication. That is not sufficient for a public tunnel.

## Options

### 1. Cloudflare Access MCP OAuth

- Access protects the MCP hostname.
- Grok Bot discovers Access OAuth metadata and obtains an access token.
- Access validates the token before forwarding to the adapter.
- No application-level token is introduced.

Open questions:

- Does Access expose the MCP discovery endpoints Grok Bot expects?
- Does Grok Bot support dynamic client registration, or must the client be pre-registered?
- Is a browser or device-code callback available in Grok Bot's environment?
- Does the access token audience match the MCP resource?

### 2. Bearer token fallback

- A static token is configured in Grok Bot and checked at the adapter or a reverse proxy.
- This bypasses the Access identity flow and creates a second credential to rotate.

This is a fallback, not a production decision. It requires explicit user approval and a documented rotation procedure.

### 3. Access service token

- Cloudflare Access service tokens are intended for machine-to-machine access.
- Suitability depends on whether Grok Bot can send the required service-token headers.

## Decision

Undecided. Record the observed Access metadata, Grok Bot behavior, and the chosen path after the integration test.

## Consequences

- If option 1 works, Access remains the only authentication boundary.
- If it does not, the fallback must be documented rather than enabled silently.
- The MCP endpoint must remain unreachable without the chosen authentication, including during the test window.
- Tunnel credentials and any fallback token must stay outside the repository and Nix store.

## References

- `docs/cloudflare-access-prep.md`
- `docs/deploy.md`
- ADR-0002 (HTTP / MCP contract)
