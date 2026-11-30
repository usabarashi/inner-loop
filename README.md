# inner-loop

A self-hosted inner loop for coding agents. Grok Bot's outer loop sends work over MCP; the inner loop runs Pi Coding Agent in a disposable, isolated environment per task on NixOS. The web UI is another client of the same HTTP API.

- `inner-loop` is a provisional repository name.
- Implementation brief: [`inner-loop-implementation-prompt.md`](./inner-loop-implementation-prompt.md)
- Plan: [`docs/implementation-plan.md`](./docs/implementation-plan.md)
- Decision records: [`docs/adr/`](./docs/adr/)

## Architecture (planned)

```
Grok Bot ──MCP/Streamable HTTP──┐
                                ├─ Cloudflare Tunnel + Access ─┬─ MCP adapter (TypeScript) ─┐
Web UI (Elm) ──HTTP API─────────┘                               └─ HTTP API (Haskell/Servant) ─┤
                                                                                              │
                                                          per-task environment (nspawn) ←─────┘
                                                          └─ Pi Coding Agent
                                                               └─ egress proxy (auth injection, allowlist)
```

- There is one canonical HTTP API. MCP and the web UI are clients; task operations are not implemented twice.
- Starting a task returns immediately. Completion is observed by polling `get_status`.
- Containers are disposable. Conversations, logs, and artifacts are persisted outside.
- Secrets never enter the container. The egress proxy injects credentials per destination (phase d).

## Three development stages

1. **Mac only (phase a)** — run the Haskell HTTP API and the TypeScript MCP adapter as ordinary processes. The isolation layer is replaceable; initially Pi runs directly in a local directory.
2. **NixOS on the Mac (phase b)** — use `linux-builder` or an aarch64 NixOS VM. Verify the NixOS module and nspawn container create/destroy cycle with `nixosTest`.
3. **Deploy to the server (phase c)** — expose a development hostname behind Cloudflare Tunnel + Access and connect Grok Bot over OAuth.

## Architecture differences (aarch64 / x86_64)

The client is macOS (aarch64); the server is NixOS and may be x86_64. The flake targets `aarch64-darwin`, `aarch64-linux`, and `x86_64-linux`. The NixOS module must not assume an architecture-specific derivation. Cross-build and VM-test guidance will be added in stage 2.

## Development environment

A Nix flake provides the toolchain. Toolchain selection is a proposal in [`ADR-0003`](./docs/adr/0003-build-toolchain.md).

```sh
nix develop
```

This provides `cabal`, `ghc`, `nodejs_22`, `sqlite`, and related tools. Concrete run commands will be added in phase a.

## Open decisions

The source memo leaves several items undecided. Do not settle them unilaterally. Keep drafts in ADRs marked as proposals and wait for the user's confirmation.

- Task state machine (restart behavior, parallel tasks and pi-optchat profiles)
- Completion notification (polling is settled; the notification protocol is not)
- pi-optchat adoption and storage design

See the decision gates in [`docs/implementation-plan.md`](./docs/implementation-plan.md#6-open-decisions-and-gates).
