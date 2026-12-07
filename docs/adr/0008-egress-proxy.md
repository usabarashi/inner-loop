# ADR-0008: Egress proxy and credential injection

- Status: **Proposed (unconfirmed)**
- Date: 2026-12-07
- Source: Implementation brief sections 5.4, 5.6, 8.2, and 9 (d); M4
- Deciders: User (on acceptance)

> The proxy implementation and HTTPS credential-injection method are undecided. This ADR compares the viable designs and defines the tests they must satisfy. It does not select a product or authorize a production deployment.

## Context

Task containers are disposable and must not receive model API keys, GitHub tokens, or other credentials. The eventual egress path must allow only approved destinations, inject credentials at the proxy, and make direct egress from the container fail even when proxy environment variables are set.

M4 follows the nspawn backend. Containers currently use `privateNetwork`; the helper owns the fixed nspawn profile. The proxy must fit that profile without letting a task request override mounts, network settings, environment, or command arguments.

The initial destinations are the LLM API and GitHub. Their concrete hosts, ports, and required API paths are not yet fixed; the implementation must keep them configurable and treat the initial list as a proposal.

## Confirmed constraints

- No proxy-held or upstream credential may exist in the container, its environment, its filesystem, or task-visible logs.
- Only permitted destinations are reachable.
- The proxy supplies upstream authentication.
- Enforcement is network-level: a direct connection that bypasses the proxy must fail.
- The container must not get host credentials merely because it can reach the proxy.
- Tests must run in `nixosTest` and must not depend on real LLM or GitHub credentials.

## Options

### 1. Envoy with TLS termination

Envoy must terminate TLS inside the CONNECT tunnel, present a host certificate signed by the proxy CA, validate the upstream certificate, and inject an authorization header on the decrypted HTTP request. Merely allowing CONNECT is not sufficient: it forwards an opaque TLS stream and cannot inspect or modify headers. Whether the available Envoy build and configuration support CONNECT termination plus request-header mutation in one deployment is unverified; if they do not, this configuration would not meet the injection requirement.

- Strengths: static configuration, mature allowlist and TLS controls, straightforward NixOS service wiring, low per-request overhead.
- Costs: a proxy CA must be installed in every client trust store; clients that pin certificates cannot be supported; header injection policies are per-host and per-path; configuration changes require a reload.
- Risks: a client that ignores the proxy CA fails; an over-broad allowlist or SNI rule can expose unintended hosts.

### 2. mitmproxy addon

mitmproxy terminates TLS with its CA and uses a Python addon for hostname filtering and credential injection.

- Strengths: flexible host/path policy, quick iteration, readable addon logic.
- Costs: Python runtime and addon become part of the trusted proxy surface; memory and restart behavior are less predictable; production hardening is additional work.
- Risks: addon bugs can leak credentials or allow unintended hosts; certificate installation is still required.

### 3. Proxy-specific HTTPS path without TLS interception

The client addresses the proxy directly over HTTPS (or a dedicated local API), and the proxy originates the upstream HTTPS request. No client-side CA is needed for that path.

- Strengths: avoids installing a CA that can impersonate upstream hosts. The client still has to trust the certificate of the proxy endpoint it connects to.
- Costs: requires clients and tools to understand the proxy-specific endpoint; Pi, npm, git, and arbitrary task tools generally expect ordinary HTTPS or `HTTP_PROXY`; not a general transparent solution.
- Risks: it can cover only explicitly supported integrations, so enforcement must still block all other egress.

### 4. Transparent interception

nftables redirects container traffic to the proxy instead of relying on proxy environment variables.

- Strengths: clients cannot opt out by ignoring proxy settings; direct connections can be dropped.
- Costs: requires a network namespace, veth pair, routing, DNS handling, and careful rule ordering; makes the nspawn profile and tests more complex.
- Risks: misrouting DNS or the proxy's own upstream connection can create loops or bypasses; debugging is harder.

The explicit-proxy and transparent designs are not mutually exclusive. A proxy-specific path can coexist with transparent enforcement for clients that cannot be configured.

## Evaluation criteria

1. Can it inject credentials without placing them in the container?
2. Can it deny every host not on the allowlist, including IP-literal and redirect cases?
3. Does direct egress fail when the client ignores proxy environment variables?
4. Does it work with Pi, Node/npm, git, and ordinary command-line HTTP clients?
5. Can the container trust the proxy CA without trusting unrelated interception?
6. Can NixOS configure it with secrets outside the Nix store?
7. Can `nixosTest` prove allow, deny, bypass failure, and header injection without real credentials?
8. What is the restart, memory, and failure behavior when the proxy is unavailable?
9. How are upstream certificate validation and proxy CA rotation handled?

## Required tests (proposal)

- An allowed HTTPS destination succeeds through the proxy.
- The proxy adds the expected authentication header; the upstream test server records it.
- A connection that actually bypasses the proxy fails. Omitting proxy settings is not proof of bypass when transparent interception is in use.
- An unlisted destination is rejected even when addressed by IP.
- A redirect to an unlisted host is rejected.
- No proxy-held or upstream credential exists in the container filesystem, environment, or task-visible logs.
- Removing the proxy makes the allowed destination unreachable.
- The proxy does not forward its own credentials to an unlisted host.
- An approved API path on a host receives the synthetic credential, while an out-of-scope path on the same host does not.
- A task cannot establish a direct upstream connection by ignoring or overriding proxy settings; a task also cannot mount over the proxy CA.

## Provisional direction

No selection. Envoy is the leading candidate for a static, low-overhead forward proxy with TLS termination, while mitmproxy is the leading candidate for rapid policy iteration. The proxy-specific path should be retained only if a required client cannot use the MITM path. Transparent interception should be added only where explicit proxy settings are insufficient, because it substantially increases the network and test surface.

## Open questions

1. Is TLS termination with a proxy CA acceptable for the required clients?
2. Can the initial LLM and GitHub clients use an explicit HTTPS proxy, or is transparent redirection required?
3. Which concrete hosts and paths belong in the initial allowlist?
4. Where are proxy credentials stored and rotated?
5. Does the proxy run per host, per task network namespace, or as a shared service?
6. Are WebSocket or streaming responses required by the LLM API?
7. What is the fallback if a client pins certificates or ignores proxy settings?
8. Which proxy CA trust mechanism is acceptable inside the task rootfs?

## Consequences

- A MITM proxy adds a CA and certificate-trust configuration to every task image.
- A proxy-specific path limits which tools can use the proxy and must not be presented as general egress control.
- Transparent interception makes the network model and tests more complex and is required only when clients that ignore proxy settings must still traverse the proxy. Blocking direct connections while allowing only the proxy can satisfy the bypass requirement without interception.
- The allowlist, credential store, and CA rotation become operational dependencies before M4 completion.

## References

- `docs/implementation-plan.md`, M4 and G3
- ADR-0004 (GitHub token and resource defaults)
- ADR-0006 (container launch method and `privateNetwork`)
