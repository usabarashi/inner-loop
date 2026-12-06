#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

if [ "$(id -u)" -ne 0 ]; then
  echo "run as root" >&2
  exit 1
fi

state=/var/lib/inner-loop-lan
chain=INNER_LOOP_LAN
api_port="${API_PORT:-18080}"
mcp_port="${MCP_PORT:-18090}"

stop_services() {
  systemctl stop inner-loop-api-lan.service inner-loop-mcp-lan.service 2>/dev/null || true
  systemctl reset-failed inner-loop-api-lan.service inner-loop-mcp-lan.service 2>/dev/null || true
}

clear_firewall() {
  iptables -D nixos-fw -j "$chain" 2>/dev/null || true
  iptables -F "$chain" 2>/dev/null || true
  iptables -X "$chain" 2>/dev/null || true
}

clear_direct_rules() {
  while IFS= read -r rule; do
    [ -n "$rule" ] || continue
    # shellcheck disable=SC2086
    iptables -D nixos-fw ${rule#-A nixos-fw }
  done < <(iptables -S nixos-fw | grep -F -- "--dport $mcp_port -j nixos-fw-accept" || true)
}

if [ "${1:-}" = "--cleanup" ]; then
  stop_services
  clear_direct_rules
  clear_firewall
  rm -f "$state"
  rm -rf "/var/lib/private/inner-loop-lan"
  echo "Stopped LAN services and removed the installer-owned firewall chain."
  exit 0
fi

api="$(nix eval --raw .#packages.x86_64-linux.default.outPath)"
mcp="$(nix eval --raw .#packages.x86_64-linux.mcp-adapter.outPath)"
pi_path="${PI_PATH:-/opt/inner-loop/bin/pi}"
client_cidr="${CLIENT_CIDR:-}"

if [ ! -x "$pi_path" ]; then
  echo "Pi executable not found or not executable: $pi_path" >&2
  echo "Set PI_PATH, or create the fake Pi described in docs/deploy-lan.md." >&2
  exit 1
fi

# StateDirectory owns this path. A real directory left by an earlier revision
# prevents DynamicUser setup, so remove only that installer-owned leftover.
if [ -d "$state" ] && [ ! -L "$state" ]; then
  rm -rf "$state"
fi
stop_services


# Remove accepted rules written directly to nixos-fw by earlier revisions.
clear_direct_rules

systemd-run --unit=inner-loop-api-lan \
  --property=Restart=on-failure \
  --property=DynamicUser=yes \
  --property=StateDirectory=inner-loop-lan \
  --property=WorkingDirectory="$state" \
  --property=ExecStartPre="$(command -v mkdir) -p $state/workspace $state/logs" \
  --setenv=HOME="$state" \
  --setenv=INNER_LOOP_HOST=127.0.0.1 \
  --setenv=INNER_LOOP_PORT="$api_port" \
  --setenv=INNER_LOOP_WORKSPACE="$state/workspace" \
  --setenv=INNER_LOOP_LOG_ROOT="$state/logs" \
  --setenv=INNER_LOOP_PI_PATH="$pi_path" \
  --setenv=INNER_LOOP_MODEL=test/model \
  --setenv=INNER_LOOP_MAX_CONCURRENCY=1 \
  --setenv=INNER_LOOP_TIMEOUT_SECONDS=60 \
  "$api/bin/inner-loop-server"

systemd-run --unit=inner-loop-mcp-lan \
  --property=Restart=on-failure \
  --property=DynamicUser=yes \
  --property=After=inner-loop-api-lan.service \
  --setenv=INNER_LOOP_API_URL="http://127.0.0.1:$api_port" \
  --setenv=INNER_LOOP_MCP_HOST=0.0.0.0 \
  --setenv=INNER_LOOP_MCP_PORT="$mcp_port" \
  --setenv=INNER_LOOP_CLIENT_LABEL=lan-mcp \
  "$mcp/bin/inner-loop-mcp-adapter"

# Keep installer-owned rules in a dedicated chain so reinstall flushes exactly
# the previous sources and cleanup removes only this chain.
clear_firewall
iptables -N "$chain"
iptables -I nixos-fw 1 -j "$chain"
if [ -n "$client_cidr" ]; then
  iptables -A "$chain" -s "$client_cidr" -p tcp -m tcp --dport "$mcp_port" -j nixos-fw-accept
  echo "MCP port restricted to $client_cidr"
else
  echo "MCP port closed at the firewall; set CLIENT_CIDR to allow a trusted client."
fi

sleep 2
systemctl is-active inner-loop-api-lan.service inner-loop-mcp-lan.service
echo "API: http://127.0.0.1:$api_port"
echo "MCP: http://0.0.0.0:$mcp_port/mcp"
echo "Cleanup: bash scripts/install-lan-services.sh --cleanup"
