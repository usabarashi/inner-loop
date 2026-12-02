# ADR-0006: Container launch method

- Status: **Proposed (unconfirmed)**
- Date: 2026-12-02
- Source: Implementation brief sections 5.3, 8.2, and phase (b)
- Deciders: User (on acceptance)

> The container launch method is undecided. This ADR defines the comparison and the temporary seam for phase (b); it does not select `nixos-container` or a prebuilt `systemd-nspawn` template.

## Context

Phase (b) replaces the local process runner with an nspawn container per task while keeping the HTTP API and runner contract stable. The container must mount one trusted task repository, start Pi, expose logs, report Pi's exit, stop on cancellation or timeout, and be removed after the task. The module and tests must work on the Mac-hosted aarch64 VM and on the eventual x86_64 server. The flake evaluated by `nixos-container create --flake` is the managed inner-loop configuration; the task repository is a separate bind mount, not the flake input.

The two candidates have different operational shapes:

- `nixos-container create --flake` asks NixOS to evaluate the managed inner-loop flake configuration and create a managed container per task; the task repository is only a workspace bind mount.
- A predefined container template started with `systemd-nspawn` uses a prepared root filesystem and runtime mount/network setup.

## Confirmed constraints

- Use a NixOS Container (nspawn) as the default isolation environment. Do not introduce microvm.nix in the initial implementation.
- The managed inner-loop flake must build for aarch64 and x86_64.
- Bind-mount the task repository into the container.
- Do not pass secrets into the container. Credential injection belongs to the egress proxy in phase (d).
- Container creation and destruction must be covered by an automated VM test where the environment permits.
- The launch method is a proposal until the user confirms it.

## Proposal

### 1. Keep the backend seam

Implement a `ContainerBackend` interface with operations for create, start, wait for Pi exit with its exit status, stop, destroy, and log collection. The HTTP API and task state machine must not depend on which method is selected. The wait operation returns Pi's exit status or terminating signal. The runner combines that result with its own recorded stop reason (cancellation or timeout) to decide the task result; cancellation and timeout must not be inferred from the wait result alone.

### 2. Comparison criteria

Collect the following in the spike before selecting a method:

| Criterion | What to measure |
| --- | --- |
| Cold start | Time from request to Pi process start, including flake evaluation if any |
| Warm start | Same, with all inputs cached |
| Reproducibility | Whether the container configuration is derived from the locked flake |
| Cleanup | Cost and reliability of removing mounts, network state, and root filesystem |
| Mount handling | Bind-mount behavior for the workspace and log directory |
| Networking | Fit for `privateNetwork` and the future egress proxy |
| Testability | Ability to create and destroy a container inside `nixosTest` without host side effects |
| Architecture | Behavior on aarch64 and x86_64, including cross-evaluation |

Do not record invented measurements. The spike records commands, environment, and observed results.

### 3. Temporary implementation rule

Until the spike and user decision finish, implement one backend behind the interface and mark it temporary in code and documentation. Do not make it the default production configuration. The local runner remains the phase (a) path.

### 4. Module boundary

The NixOS module owns configuration, service wiring, and the container backend choice. It must not embed secrets. The runner receives only the container identity, the wait operation and exit result, stop/destroy operations, and log handles through the existing seams.

## Alternatives

- Run Pi directly in a local directory for phase (b). This does not meet the isolation goal and is only the phase (a) path.
- Use one shared long-lived container for multiple tasks. Simpler startup, but weak isolation and cleanup; not suitable for untrusted repositories.
- Use a VM per task instead of a container. Stronger isolation, but outside the brief's default and too slow for the phase.

## Consequences

- The selection affects startup latency, cleanup complexity, and the `nixosTest` design.
- A backend seam adds a small abstraction cost but prevents the HTTP and persistence layers from depending on NixOS-specific behavior.
- The egress proxy and `privateNetwork` design depend on the selected networking model; deferring the selection keeps those details open.

## Open questions

1. Is per-task `nixos-container create --flake` fast enough with a warm Nix store?
2. Can a prebuilt `systemd-nspawn` template bind-mount the workspace and enforce `privateNetwork` without host-side races?
3. How should container IDs be persisted and reconciled after a host restart?
4. How are container logs collected when the container is removed immediately?
5. Which method is testable on the Mac-hosted aarch64 VM and on x86_64?

## References

- `docs/implementation-plan.md`
- `docs/adr/0004-github-token-and-resource-defaults.md`
- `docs/adr/0005-pi-invocation.md`
