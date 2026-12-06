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
client_cidr="${CLIENT_CIDR:-}"
allowed_hosts="${MCP_ALLOWED_HOSTS:-}"

validate_port() {
  case "$1" in
    '' | *[!0-9]*) return 1 ;;
  esac
  [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

if ! validate_port "$api_port"; then
  echo "API_PORT must be an integer between 1 and 65535." >&2
  exit 1
fi
if ! validate_port "$mcp_port"; then
  echo "MCP_PORT must be an integer between 1 and 65535." >&2
  exit 1
fi

services_stopped() {
  for unit in inner-loop-api-lan.service inner-loop-mcp-lan.service; do
    active_state="$(systemctl show -p ActiveState --value "$unit" 2>/dev/null)" || return 1
    case "$active_state" in
      inactive | failed) ;;
      *) return 1 ;;
    esac
  done
  return 0
}

stop_services() {
  for unit in inner-loop-api-lan.service inner-loop-mcp-lan.service; do
    systemctl stop "$unit" 2>/dev/null || true
    systemctl reset-failed "$unit" 2>/dev/null || true
  done
  services_stopped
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

setup_firewall() {
  clear_firewall || return 1
  iptables -N "$chain" || return 1
  iptables -I nixos-fw 1 -j "$chain" || return 1
  if [ -n "$client_cidr" ]; then
    iptables -A "$chain" -s "$client_cidr" -p tcp -m tcp --dport "$mcp_port" -j nixos-fw-accept || return 1
  fi
}

if [ "${1:-}" = "--cleanup" ]; then
  if ! stop_services; then
    echo "refusing to remove firewall rules while an inner-loop LAN unit is not confirmed stopped" >&2
    exit 1
  fi
  clear_direct_rules
  clear_firewall
  rm -rf "$state"
  rm -rf "/var/lib/private/inner-loop-lan"
  echo "Stopped LAN services and removed the installer-owned firewall chain."
  exit 0
fi

api="$(nix eval --raw .#packages.x86_64-linux.default.outPath)"
mcp="$(nix eval --raw .#packages.x86_64-linux.mcp-adapter.outPath)"
pi_path="${PI_PATH:-/opt/inner-loop/bin/pi}"

if [ ! -x "$pi_path" ]; then
  echo "Pi executable not found or not executable: $pi_path" >&2
  echo "Set PI_PATH, or create the fake Pi described in docs/deploy-lan.md." >&2
  exit 1
fi

if ! printf '%s' "$allowed_hosts" | grep -q '[^,[:space:]]'; then
  echo "MCP_ALLOWED_HOSTS must contain at least one valid host for the non-loopback MCP bind." >&2
  echo "Set it to the server hostname or IP used by MCP clients." >&2
  exit 1
fi

# StateDirectory owns this path. A real directory left by an earlier revision
# prevents DynamicUser setup, so remove only that installer-owned leftover.
if [ -d "$state" ] && [ ! -L "$state" ]; then
  rm -rf "$state"
fi

if ! stop_services; then
  echo "refusing to change firewall rules while an inner-loop LAN unit is not confirmed stopped" >&2
  exit 1
fi

# Remove accepted rules written directly to nixos-fw by earlier revisions.
clear_direct_rules

# Install the new firewall state before starting either service. A failure
# here leaves the pre-install services stopped and no replacement listener.
if ! setup_firewall; then
  echo "failed to install the LAN firewall rules" >&2
  clear_firewall
  exit 1
fi
if [ -n "$client_cidr" ]; then
  echo "MCP port restricted to $client_cidr"
else
  echo "MCP port closed at the firewall; set CLIENT_CIDR to allow a trusted client."
fi

start_services() {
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
    "$api/bin/inner-loop-server" || return 1

  systemd-run --unit=inner-loop-mcp-lan \
    --property=Restart=on-failure \
    --property=DynamicUser=yes \
    --property=After=inner-loop-api-lan.service \
    --setenv=INNER_LOOP_API_URL="http://127.0.0.1:$api_port" \
    --setenv=INNER_LOOP_MCP_HOST=0.0.0.0 \
    --setenv=INNER_LOOP_MCP_ALLOWED_HOSTS="$allowed_hosts" \
    --setenv=INNER_LOOP_MCP_PORT="$mcp_port" \
    --setenv=INNER_LOOP_CLIENT_LABEL=lan-mcp \
    "$mcp/bin/inner-loop-mcp-adapter" || return 1

  sleep 2
  for unit in inner-loop-api-lan.service inner-loop-mcp-lan.service; do
    systemctl is-active --quiet "$unit" || return 1
  done
}

if ! start_services; then
  echo "LAN services failed to start; rolling back only after both units stop." >&2
  systemctl status inner-loop-api-lan.service inner-loop-mcp-lan.service --no-pager >&2 || true
  if ! stop_services; then
    echo "refusing to remove firewall rules while an inner-loop LAN unit is not confirmed stopped" >&2
    exit 1
  fi
  clear_firewall
  exit 1
fi

echo "API: http://127.0.0.1:$api_port"
echo "MCP: http://0.0.0.0:$mcp_port/mcp"
echo "Cleanup: bash scripts/install-lan-services.sh --cleanup"
