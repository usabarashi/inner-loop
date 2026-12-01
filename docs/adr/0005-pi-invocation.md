# ADR-0005: Pi invocation contract

- Status: **Proposed (unconfirmed)**
- Date: 2026-11-30
- Source: Implementation brief sections 5.1, 5.4, 5.5, and M1-0
- Deciders: User (on acceptance)

> The runner can execute tasks, but the real Pi invocation contract has not been verified against a model. This ADR records the current proposal; it does not settle JSON versus RPC mode, session storage, or success detection.

## Context

Phase (a) needs a local runner that starts Pi per task, streams output, observes completion, and supports cancellation and timeout. The implementation brief fixes the default model and the eventual session-persistence requirement, but not the exact Pi command line or session behavior.

## Confirmed constraints

- The initial inner agent is plain Pi Coding Agent.
- The default model is `opencode-go/deepseek-v4.1-flash`; each task may override it.
- Sessions must survive container disposal so they can be viewed and resumed later.
- Secrets must not be passed to Pi or the commands it starts. The phase (a) host-auth exception remains local and trusted.
- Completion is determined by the runner, not by blocking an MCP call.

## Proposal

- Invoke Pi once per task with `--mode json`, an explicit `--model` (task override or the default), `--`, and the prompt.
- Do not pass `--no-session`. Use Pi's default session storage for now. A per-task session directory and the import/export format are deferred to phase (e).
- Store stdout and stderr as raw JSONL log lines. Parsing Pi events into steps and structured results is deferred until the real event contract is observed in M1-0.
- Rule (decision): success requires exit code 0 and a final assistant message; `agent_settled` alone is not success.
- M1-0 implementation gap: the current runner treats exit code 0 as the success candidate until the final-message event is verified.
- Pass only `PATH`, `HOME`, `LANG`, `LC_ALL`, `LC_CTYPE`, `TZ`, `TMPDIR`, `XDG_CONFIG_HOME`, `XDG_CACHE_HOME`, `XDG_DATA_HOME`, `XDG_STATE_HOME`, `SSL_CERT_FILE`, and `SSL_CERT_DIR` to the task process. Do not inherit the API server's full environment.
- Set UTF-8 on the child's stdout and stderr handles.
- Let the runner own timeout, cancellation, process-group cleanup, and the concurrency limit.
- Assume one runner instance owns a task log root. Recovery and append use the same per-runner log lock; multiple runners sharing one task and root are unsupported until the API enforces task ownership.

## Open questions

1. Is `--mode json` or `--mode rpc` the right integration for cancellation and terminal-state detection?
2. Where should per-task session storage live, and when should it be loaded or exported?
3. What exact output proves success for the target Pi version?
4. Should prompts be passed as arguments, stdin, or a session message?
5. What are the supported Pi versions and their breaking-change policy?

## References

- `docs/adr/0004-github-token-and-resource-defaults.md`
- `backend/src/InnerLoop/Runner.hs`
- Pi CLI and RPC documentation
