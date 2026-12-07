# ADR-0007: Remote MCP authentication boundary

- Status: **Proposed (unconfirmed)**
- Date: 2026-12-07
- Source: Implementation brief sections 5.6, 7, and 9 (c)
- Deciders: User (on acceptance)

> The authentication method for a publicly reachable MCP endpoint is undecided. This record defines the boundary between the application and infrastructure ingress; it does not select an identity provider or fallback credential.

## Context

The MCP adapter has no application-level authentication. It can bind to loopback or a trusted LAN, but a public endpoint requires authentication in front of it. The ingress implementation, DNS, certificates, and identity-provider integration belong to infrastructure.

The application must not expose an unauthenticated task-submission endpoint merely because an ingress is expected to exist. A direct connection that bypasses the ingress must fail.

## Options

### 1. Ingress OAuth / OIDC

- Infrastructure terminates TLS and authenticates the external client.
- The client obtains an access token through the ingress identity flow.
- Only authenticated requests reach the MCP adapter.
- No application-level token is introduced.

Open questions:

- Does the client support the ingress OAuth discovery and callback flow?
- Is dynamic client registration required or is pre-registration possible?
- Is a browser, device-code, or machine-to-machine callback available?
- Does the token audience match the MCP resource?

### 2. Static bearer token

- A token is configured in the client and checked at the ingress or adapter.
- This creates a credential to rotate and must not be enabled silently.
- It bypasses the identity flow and is a fallback, not a production decision.

### 3. Service token

- Infrastructure issues a machine-to-machine credential.
- Suitability depends on whether the client can send the required headers.

## Decision

Undecided. The infrastructure owner records the ingress capabilities and the client-observed authentication behavior. The application keeps the MCP endpoint unauthenticated only when direct public reachability is blocked by the ingress.

## Consequences

- The ingress is the authentication boundary; the application does not infer identity from a self-declared client label.
- A fallback token requires explicit approval and a rotation procedure.
- The MCP endpoint must remain unreachable without the chosen authentication.
- Ingress credentials and fallback tokens stay outside the repository and Nix store.
- The application may be tested on a trusted LAN with an unauthenticated endpoint, but that path is not a public deployment.

## References

- `docs/deploy.md`
- ADR-0002 (HTTP / MCP contract)
