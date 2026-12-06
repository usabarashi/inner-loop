# Deployment and Cloudflare Tunnel

- Status: Draft procedure; host values and Cloudflare account details are unconfirmed
- Date: 2026-12-06
- Scope: M3 deployment to the NixOS server, Cloudflare Tunnel/Access, and Grok Bot OAuth

This procedure assumes the LAN check in [`deploy-lan.md`](./deploy-lan.md) passes. It does not replace that check: the LAN run validates MCP transport, the HTTP API, task launch, and polling without Cloudflare.

## 1. Values to decide

| Item | Proposal | State |
| --- | --- | --- |
| NixOS host | Existing NixOS server | Confirmed by current environment |
| Cloudflare zone | `example.com` | Unconfirmed |
| MCP hostname | `inner-loop-dev.example.com` | Proposal |
| Web UI hostname | `inner-loop-dev-web.example.com` | Proposal; M6 |
| Identity provider | Okta or Google | Unconfirmed |
| Tunnel | New `inner-loop-dev` tunnel | Proposal |
| Tunnel credentials | sops-nix, agenix, or root-only file | Unconfirmed |
| API bind | `127.0.0.1:18080` | Proposal |
| MCP bind | `127.0.0.1:18090` | Proposal |
| Runner | `nspawn` with the container helper | Proposal for real tasks |
| Pi | Real Pi with service-user authentication | Required for M3 acceptance |

Do not expose the API or MCP ports directly to the internet. Cloudflare Tunnel is the only ingress.

## 2. NixOS module integration

The inner-loop flake exposes `nixosModules.default`. Add the flake as an input to the host configuration and import the module. The following is the target shape; replace placeholder paths and hostnames before switching.

```nix
{
  inputs.inner-loop.url = "path:/srv/inner-loop";

  outputs = { self, nixpkgs, inner-loop, ... }: {
    nixosConfigurations.server = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      specialArgs = { inherit inner-loop; };
      modules = [
        ./hardware-configuration.nix
        ./configuration.nix
        inner-loop.nixosModules.default
        {
          services.inner-loop = {
            enable = true;
            package = inner-loop.packages.x86_64-linux.default;
            address = "127.0.0.1";
            port = 18080;
            runner = "nspawn";
            piPath = "/run/current-system/sw/bin/pi";
            workspaceRoot = "/var/lib/inner-loop/workspace";
            logRoot = "/var/lib/inner-loop/logs";
            containerHelper = {
              enable = true;
              rootfs = inner-loop.packages.x86_64-linux.container-rootfs;
            };
            mcp = {
              enable = true;
              package = inner-loop.packages.x86_64-linux.mcp-adapter;
              address = "127.0.0.1";
              port = 18090;
              apiUrl = "http://127.0.0.1:18080";
              allowedHosts = [ "inner-loop-dev.example.com" ];
            };
          };
        }
      ];
    };
  };
}
```

The module requires `services.inner-loop.package` and `services.inner-loop.mcp.package`. The nspawn runner additionally requires an absolute `piPath` and a prepared `containerHelper.rootfs`; see the module assertions.

## 3. Cloudflare Tunnel

Create a development tunnel separate from existing services. The credentials JSON is a secret and must not be placed in the repository or the Nix store.

Example NixOS configuration using a secret-managed credentials file:

```nix
{
  services.cloudflared = {
    enable = true;
    tunnels."inner-loop-dev" = {
      credentialsFile = "/run/secrets/cloudflared-inner-loop.json";
      ingress."inner-loop-dev.example.com" = "http://127.0.0.1:18090";
      default = "http_status:404";
    };
  };
}
```

The exact secret path depends on the selected manager. The tunnel credentials file must exist before `cloudflared-tunnel-inner-loop-dev.service` starts. Do not use `nix` store paths for the credentials.

For a quick manual check, `cloudflared tunnel run --token <token>` can be run outside NixOS, but that is not the deployed configuration and must not be committed.

## 4. Cloudflare Access

1. Create an Access application for `inner-loop-dev.example.com`.
2. Allow only the test user or test group.
3. Connect the chosen identity provider.
4. Confirm that unauthenticated requests are rejected before reaching the MCP adapter.
5. Confirm that an authenticated MCP `initialize` request reaches the adapter.

The MCP endpoint is unauthenticated inside the tunnel. Access is the authentication boundary. Do not add a second ad-hoc token unless it is recorded as a deliberate fallback in ADR-0007.

## 5. Grok Bot OAuth

Prepare the MCP URL and client settings:

```text
https://inner-loop-dev.example.com/mcp
```

Then test:

1. Register or connect the Grok Bot MCP client.
2. Complete the OAuth flow through Cloudflare Access.
3. Call `start_task` with a small prompt.
4. Poll `get_status` until the task reaches a terminal state.

Record the observed result, including failures, in [`adr/0007-cloudflare-mcp-oauth.md`](./adr/0007-cloudflare-mcp-oauth.md). Do not promote a Bearer-token fallback to the production configuration without a decision.

## 6. Real Pi prerequisites

The LAN check uses a fake Pi. For the M3 acceptance run, the API service user needs:

- an absolute `piPath`
- a writable `HOME`
- non-interactive Pi authentication
- the container rootfs containing the same Pi executable, when `runner = "nspawn"`
- a workspace repository that the task may modify

Do not pass secrets into the nspawn container. If the container has restricted egress, the task cannot reach the model API until the egress proxy in M4 exists. For the M3 acceptance run, either use a temporary documented network path or run the API with the local runner and real Pi on a trusted host. Record which path was used.

## 7. Verification

- `nix flake check` on the host configuration.
- `systemctl status inner-loop inner-loop-mcp cloudflared-tunnel-inner-loop-dev`.
- `curl` to the public hostname without Access credentials: rejected.
- Authenticated MCP `initialize`: succeeds.
- `start_task` / `get_status`: terminal result.
- No tunnel token or model credential in the Nix store or container environment.

## Open questions

- Which Cloudflare zone and development hostname?
- New tunnel or an existing one?
- Okta or Google for Access?
- Which secret manager?
- Is the existing host flake the deployment source, or a separate server configuration?
- Real Pi first, or OAuth with fake Pi first?
