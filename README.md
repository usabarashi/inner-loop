# inner-loop

A self-hosted inner loop for coding agents. Personal AI agents send work over MCP; the inner loop runs Pi Coding Agent in a disposable, isolated environment per task on NixOS. The web UI is another client of the same HTTP API.

- `inner-loop` is a provisional repository name.
- Implementation brief: local planning document, not tracked in this repository
- Plan: [`docs/implementation-plan.md`](./docs/implementation-plan.md)
- Decision records: [`docs/adr/`](./docs/adr/)

## Architecture (planned)

```
Personal AI Agent ──MCP over authenticated ingress──> MCP adapter ──> HTTP API
Web UI (Elm) ──private/LAN HTTP──────────────────────────────────────────────^
HTTP API ──> per-task environment (nspawn) ──> Pi Coding Agent
                                             └─ infrastructure-owned egress control
```

- There is one canonical HTTP API. MCP and the web UI are clients; task operations are not implemented twice.
- Starting a task returns immediately. Completion is observed by polling `get_status`.
- Containers are disposable. Conversations, logs, and artifacts are persisted outside.
- Secrets never enter the container. The egress proxy injects credentials per destination (phase d).

## Three development stages

1. **Mac only (phase a)** — run the Haskell HTTP API and the TypeScript MCP adapter as ordinary processes. The isolation layer is replaceable; initially Pi runs directly in a local directory.
2. **NixOS on the Mac (phase b)** — use `linux-builder` or an aarch64 NixOS VM. Verify the NixOS module and nspawn container create/destroy cycle with `nixosTest`.
3. **Deploy to a server (phase c)** — put an authenticated ingress in front of MCP through infrastructure, and connect a public personal AI agent.

## Architecture differences (aarch64 / x86_64)

The client is macOS (aarch64); the server is NixOS and may be x86_64. The flake targets `aarch64-darwin`, `aarch64-linux`, and `x86_64-linux`. The NixOS module must not assume an architecture-specific derivation. Linux packages carry the VM and nspawn tests; the Darwin flake check does not build them.

## Development environment

A Nix flake provides the toolchain. Toolchain selection is a proposal in [`ADR-0003`](./docs/adr/0003-build-toolchain.md).

```sh
nix develop
```

This provides `cabal`, `ghc`, `nodejs_22`, `sqlite`, `tlaplus`, and related tools. The Haskell core is in `backend/`.

```sh
nix develop
cabal update
cabal test all
```

## CI dependencies

GitHub Actions dependencies are pinned in [`.github/workflows/actions.lock`](./.github/workflows/actions.lock). After adding or changing a `uses:` reference, regenerate it from the repository root:

```sh
gh extension install github/gh-actions-lock
gh actions-lock
```

Do not edit the lockfile by hand.

## Local runner

`InnerLoop.Runner` starts one process per task, streams JSONL stdout and stderr into the store, records exit codes, enforces the timeout and concurrency limit, and kills the process group on cancel. Phase (a) uses the host Pi authentication and is limited to trusted local repositories. A repository allowlist selects a checkout; it is not a filesystem sandbox. JSONL logs and per-task Pi session data are written under the configured log root (default `var/inner-loop`); the invocation proposal is in [`ADR-0005`](./docs/adr/0005-pi-invocation.md). Success detection currently uses exit code 0; the final-message check remains unverified.

## NixOS module

`nix/module.nix` provides the phase (b) service definition. It exposes `max_concurrency`, `cpu`, `memory`, `timeout`, `model`, API address/port, workspace/log roots, `databasePath` (default `${home}/state.db`; set it to null for in-memory metadata), `writeRepositories`, and the runner backend. The nspawn runner is available when `services.inner-loop.containerHelper.enable = true`; it starts each task through the root helper and its systemd socket. The backend remains opt-in. The service runs as the dedicated `inner-loop` user with `HOME` defaulting to `/var/lib/inner-loop`; place Pi authentication there, or set `services.inner-loop.home`. The default `piPath = "pi"` requires either an absolute path or a package containing `pi` in `services.inner-loop.extraPackages`. Host-user `~/.pi` is not visible because `ProtectHome` is enabled. A `HOME` setting does not carry an interactive 1Password CLI session; provision non-interactive `op` authentication separately for the service user.

The managed container system closure is built from the flake with the fake Pi used by the VM test:

```sh
nix build .#packages.x86_64-linux.container-system
```

This is a NixOS system closure rather than the task rootfs. `container-rootfs` assembles the minimal task rootfs; the Linux `api-nspawn-test`, `api-nspawn-failure-test`, and `helper-test` packages exercise container creation, execution, failure reporting, and destruction.

The container system closure and module VM test are built by the self-hosted `nixos-test` CI job:

```sh
nix build .#packages.x86_64-linux.nixos-test
```

All CI jobs use the self-hosted Linux runner. The VM test requires KVM. The Haskell, MCP, and VM jobs therefore run serially on that runner. `mcp` and `test` run for `main` pushes, same-repository pull requests, and manual dispatches on `main`; fork pull requests are skipped. A new pull-request update cancels the previous run for that PR. `nixos-test` runs on pushes to `main`, manual dispatches on `main`, and same-repository pull requests carrying the `linux-test` label. Fork pull requests skip every self-hosted job. The workflow conditions are not access control: a `pull_request` workflow can be changed by the pull request, so the self-hosted runner group must restrict access to trusted workflows and refs. If that restriction cannot be enforced, remove this repository's access to the self-hosted runner before making it public. Run PR validation on GitHub-hosted runners.

## HTTP API

Start the phase (a) API on loopback:

```sh
INNER_LOOP_WORKSPACE=/path/to/workspace cabal run inner-loop-server
```

`INNER_LOOP_WORKSPACE` is required. `INNER_LOOP_HOST` selects the bind address (default `127.0.0.1`), and `INNER_LOOP_PORT` overrides the default port `8080`. `INNER_LOOP_PI_PATH` selects the Pi executable (default `pi`), and `INNER_LOOP_LOG_ROOT` selects the JSONL log root and Pi session root (default `var/inner-loop`). `INNER_LOOP_MODEL` overrides the default model. `INNER_LOOP_MAX_CONCURRENCY` is 1-64 and `INNER_LOOP_TIMEOUT_SECONDS` is 1-86400 seconds. `INNER_LOOP_ALLOWED_HOSTS` adds comma-separated `host:port` values to the loopback Host allowlist; it is not authentication. `INNER_LOOP_WRITE_REPOSITORIES` is a JSON object mapping repository IDs to HTTPS clone URLs. `INNER_LOOP_REPOSITORY_CLONE=1` enables host-side checkout; the NixOS module sets it only for the local runner. `INNER_LOOP_DATABASE` selects a SQLite metadata file; without it, task metadata remains in memory.

- `GET /healthz`
- `POST /v1/tasks` with `prompt`, optional `repository` ID, `research_repository`, `model`, and `resources`
- `GET /v1/tasks/{task_id}`
- `POST /v1/tasks/{task_id}/cancel`
- `POST /v1/tasks/{task_id}/resume`
- `GET /v1/tasks/{task_id}/logs?since=<cursor>&limit=<n>`
- `GET /v1/sessions?limit=<n>&cursor=<task_id>`
- `GET /v1/sessions/{session_id}`

A session is one task across all of its attempts, so `session_id` equals `task_id` (ADR-0012). Sessions are read-only views over task metadata: `list_sessions` returns task summaries newest first with `next_cursor` null at the end, and `get_session` returns the task specification, attempt summaries, changed files, and a log cursor. The summary `repository` field is the allowlist ID. The task-ID cursor and repository representation are provisional choices within the proposed ADR-0002 response shape. When `INNER_LOOP_DATABASE` is set, task and attempt metadata is stored in SQLite and terminal tasks survive an API restart. Their JSONL logs remain the log store and are loaded at startup. A per-task pending journal is kept in `<database>.journal`; startup replays it before loading tasks, completing an interrupted metadata write or removing a queued insert that never reached launch. After replay, startup marks persisted attempts in `starting`, `running`, or `cancelling` as `interrupted` and does not relaunch them automatically (ADR-0013). Queued attempts without a `resume_launch` marker remain queued and are not dispatched after restart; cancel them explicitly. A queued attempt carrying the internal `resume_launch` marker is reconciled fence-first after replay: a confirmed unclaimed fence fails it with `startup_error`, while a claimed, started, or unconfirmed outcome is retained for manual reconciliation and is not relaunched. A surviving old environment is not probed or stopped. Without `INNER_LOOP_DATABASE`, tasks and attempts remain in memory and are lost on restart. The SQLite file must be owned by one API process; concurrent API processes on the same database are not supported. Explicit resume is implemented for local and nspawn runners: `POST /v1/tasks/{task_id}/resume` appends a new `queued` attempt, reuses the task workspace, and continues the task Pi session with a fixed continuation prompt. The local runner stores Pi sessions under `<INNER_LOOP_LOG_ROOT>/pi-sessions/<task_id>`; a task whose session directory has no Pi session header matching the task ID and canonical workspace, or whose workspace is missing, returns `409` instead of starting fresh. Tasks created before session persistence have no matching session and therefore return `409 resume_session_missing`. The nspawn runner retains the workspace and session under the helper root, requires exactly one matching session before a durable claim, and starts the next generation only after the claim; a missing or ambiguous session is a conflict. Resume is refused while a runner still owns the task, and is refused when the API runs as root because root can bypass the read-only session directory. Resume of an `interrupted` task is refused with `409 resume_interrupted_unverified`; an empty runner registry does not prove that an old Pi process and session writer are gone. Automatic resume is not implemented. `POST /v1/tasks` returns `202 Accepted` with a task ID. Request bodies are limited to 256 KiB, prompts to 128 KiB, and `limit` on the logs endpoint to 1-1000. Log responses always include a string `next_cursor`; the memory store retains only the newest 10,000 entries, and log response bodies are capped at 1 MiB. A queued task cancellation returns `200` and `cancelled`; a live cancellation returns `202` and `cancelling`. Tasks without a repository run in `INNER_LOOP_WORKSPACE`. An allowlisted `repository` ID is cloned into a per-task directory before Pi starts. `research_repository` is reserved for read-only public-repository research and is rejected by the local runner until the nspawn and egress path exists. Application errors use the JSON `ErrorResponse` body; malformed JSON and invalid query or header values rejected by Servant use Servant's default error body. SIGINT and SIGTERM cancel all tasks before shutdown.

## Web UI (development)

The web UI under `web/` is a development-only task creator, session list, and task inspector. The page loads recent sessions from `GET /v1/sessions`, can load the next page, and selecting a summary shows its current state, attempt history, changed files, and log cursor from `GET /v1/sessions/{task_id}`. The page can create a task from a prompt with an optional repository allowlist ID and model; resource overrides are not exposed and the server defaults apply. It can load logs on demand from `GET /v1/tasks/{task_id}/logs`; log updates are manual. It can cancel a queued, starting, or running task, and resume a terminal non-interrupted task, each after a separate confirmation. Creation, cancellation, and resume are the only mutating requests; creation is development-only, and resume supports both local and nspawn runners. Startup reconciliation fences pending nspawn resume attempts before failing or retaining them. The page does not stream logs.

```sh
nix develop
cd web
./build.sh
node dev-server.mjs
```

Open `http://127.0.0.1:8081/`. The development server proxies validated `GET /api/v1/sessions` list queries, `GET /api/v1/sessions/{task_id}`, and `GET /api/v1/tasks/{task_id}/logs`, plus a JSON `POST /api/v1/tasks` and exact bodyless `POST /api/v1/tasks/{task_id}/cancel` and `POST /api/v1/tasks/{task_id}/resume` requests that require a same-origin `Origin`, to `INNER_LOOP_API_URL` (default `http://127.0.0.1:8080`) and serves the Elm bundle. It accepts only a loopback bind, rejects non-loopback Host authorities, and has no authentication; do not expose it through ingress. Production hosting and the remaining screens are deferred (ADR-0014). Tests run with `cd web && elm-test && node --test dev-server.test.mjs`.

## MCP adapter

The phase (a) MCP adapter is a thin Node.js 22 + TypeScript layer under `mcp-adapter/`. It exposes `start_task`, `get_status`, `resume_task`, `list_sessions`, and `get_session` over Streamable HTTP.

```sh
cd mcp-adapter
npm ci
npm test
npm run build
INNER_LOOP_API_URL=http://127.0.0.1:8080 npm start
```

The adapter listens on `http://127.0.0.1:8090/mcp` by default. Configure it with:

- `INNER_LOOP_API_URL` (default `http://127.0.0.1:8080`)
- `INNER_LOOP_MCP_HOST` / `INNER_LOOP_MCP_PORT`
- `INNER_LOOP_CLIENT_LABEL` (sent as `X-Inner-Loop-Client`)
- `INNER_LOOP_API_TIMEOUT_MS`
- `INNER_LOOP_START_TIMEOUT_MS` (default `180000`; `start_task` may wait for checkout)
- `INNER_LOOP_MCP_SESSION_TTL_MS` (default `300000`)
- `INNER_LOOP_MCP_MAX_SESSIONS` (default `100`)
- `INNER_LOOP_MCP_ALLOWED_HOSTS` (required for non-loopback binds; comma-separated Host header values, ports are ignored)

Use `http://127.0.0.1:8090/mcp` as the MCP Inspector Streamable HTTP URL. The adapter holds no task state or secrets. The end-to-end manual procedure is in [`docs/phase-a-smoke.md`](./docs/phase-a-smoke.md). Binding `INNER_LOOP_MCP_HOST` to a non-loopback address exposes unauthenticated task submission; put authentication or network restrictions in front of it.

The flake packages the adapter as `.#packages.<system>.mcp-adapter`. The NixOS module can run it with `services.inner-loop.mcp.enable = true` and `services.inner-loop.mcp.package`; `services.inner-loop.mcp.address` and `.port` select the MCP bind. For the interim LAN check before public ingress, including generated systemd units and a remote client test, see [`docs/deploy-lan.md`](./docs/deploy-lan.md). The LAN path exposes an unauthenticated MCP endpoint and must remain on a trusted network.

## Model checking

`specs/TaskStateMachine.tla` models attempt states, cancellation, resume, and host-restart reconciliation. `specs/RepositoryStartup.tla` models checkout admission, startup registration, runner ownership transfer, and shutdown; its invariants require one cleanup owner, bounded slot accounting, and no surviving startup after shutdown. TLC runs from the devShell.

```sh
scripts/check-tla.sh
scripts/check-tla.sh specs/TaskStateMachine.small.cfg
scripts/check-tla-traces.sh
scripts/check-tla-mutations.sh
scripts/check-repository-startup-tla.sh
scripts/check-repository-startup-mutations.sh
nix flake check
```

The default configuration uses two tasks and three attempts. The small configuration uses one task and two attempts for quick iteration. The trace replay script dumps the small state graph, converts labeled action edges into JSONL, and replays them through the Haskell store and transition API; unsupported action edges are an error. The mutation script injects a direct queued-to-interrupted transition and a terminal rewrite, and verifies that TLC rejects both. `nix flake check` runs the Haskell test suite and TLA+ checks, and `.github/workflows/ci.yml` runs the Haskell tests, trace replay, startup model, and mutation checks.

## Open decisions

The source memo leaves several items undecided. Do not settle them unilaterally. Keep drafts in ADRs marked as proposals and wait for the user's confirmation.

- Task state machine (restart behavior, parallel tasks and pi-optchat profiles)
- Completion notification (polling is settled; the notification protocol is not)
- pi-optchat adoption and storage design

See the decision gates in [`docs/implementation-plan.md`](./docs/implementation-plan.md#6-open-decisions-and-gates).
