#!/usr/bin/env bash
set -euo pipefail

CMD="${1:-deploy}"
DEPLOY_DIR="${DEPLOY_DIR:-$HOME/.local/share/enuma}"
DEPLOY_DB="${DEPLOY_DB:-$DEPLOY_DIR/data/enuma.db}"
LAUNCHD_LABEL="${LAUNCHD_LABEL:-com.enuma.server}"
PLIST_PATH="$HOME/Library/LaunchAgents/$LAUNCHD_LABEL.plist"
GUI_DOMAIN="gui/$(id -u)"
SERVICE_TARGET="$GUI_DOMAIN/$LAUNCHD_LABEL"
SRC_BIN="${SRC_BIN:-./target/release/enuma-server}"
SRC_WEB="${SRC_WEB:-./app/build/web}"
LISTEN_ADDR="${LISTEN_ADDR:-127.0.0.1:8797}"
TAILNET_SERVE="${TAILNET_SERVE:-0}"
SERVE_MARKER="$DEPLOY_DIR/.tailnet-serve-port"
LOG_OUT="$DEPLOY_DIR/logs/server.log"
LOG_ERR="$DEPLOY_DIR/logs/server.err.log"

find_tailscale_bin() {
  local ts_bin
  ts_bin="$(command -v tailscale || true)"
  if [ -z "$ts_bin" ] && [ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ]; then
    ts_bin=/Applications/Tailscale.app/Contents/MacOS/Tailscale
  fi
  printf '%s' "$ts_bin"
}

extract_upstream_addr() {
  local addrs="$1"
  IFS=',' read -r -a addr_arr <<< "$addrs"
  local fallback=""
  for raw in "${addr_arr[@]}"; do
    local a
    a="$(printf '%s' "$raw" | tr -d '[:space:]')"
    [ -z "$a" ] && continue
    if [ -z "$fallback" ]; then
      fallback="$a"
    fi
    case "$a" in
      127.0.0.1:*|\[::1\]:*)
        printf '%s' "$a"
        return 0
        ;;
    esac
  done
  printf '%s' "$fallback"
}

print_serve_url() {
  local ts_bin="$1"
  local serve_port="$2"
  local dns_name=""
  if command -v python3 >/dev/null 2>&1; then
    dns_name="$("$ts_bin" status --json 2>/dev/null | python3 -c 'import json,sys; d=json.load(sys.stdin); print((d.get("Self") or {}).get("DNSName","").rstrip("."))' 2>/dev/null || true)"
  fi
  if [ -n "$dns_name" ]; then
    if [ "$serve_port" = "443" ]; then
      echo "  [HTTPS] https://${dns_name}/"
    else
      echo "  [HTTPS] https://${dns_name}:${serve_port}/"
    fi
  else
    echo "  [HTTPS] Tailscale Serve enabled on HTTPS port ${serve_port} (check: tailscale serve status)"
  fi
}

check_health_all() {
  local addrs="$1"
  local max_tries="${2:-1}"
  local all_ok=1
  IFS=',' read -r -a addr_arr <<< "$addrs"
  for raw in "${addr_arr[@]}"; do
    local a
    a="$(printf '%s' "$raw" | tr -d '[:space:]')"
    [ -z "$a" ] && continue
    local url="http://${a}/api/v1/health"
    local ok=0
    local i
    for ((i = 1; i <= max_tries; i++)); do
      if curl -sf --max-time 2 "$url" >/dev/null 2>&1; then
        ok=1
        break
      fi
      if [ "$i" -lt "$max_tries" ]; then
        sleep 0.4
      fi
    done
    if [ "$ok" -eq 1 ]; then
      echo "  [OK] http://${a}/  (health 200)"
    else
      echo "  [FAIL] http://${a}/  (health check failed)" >&2
      all_ok=0
    fi
  done
  return $((1 - all_ok))
}

read_plist_addr() {
  if [ ! -f "$PLIST_PATH" ]; then
    return 1
  fi
  plutil -extract ProgramArguments.2 raw -o - "$PLIST_PATH" 2>/dev/null || return 1
}

cmd_deploy() {
  export DEPLOY_DIR DEPLOY_DB LAUNCHD_LABEL SRC_BIN SRC_WEB LISTEN_ADDR TAILNET_SERVE
  exec python3 -B "$(dirname "$0")/service.py" deploy
}

cmd_routes() {
  if [ "$TAILNET_SERVE" = "1" ] || [ "$TAILNET_SERVE" = "true" ]; then
    local ts_bin upstream_addr serve_port
    ts_bin="$(find_tailscale_bin)"
    if [ -z "$ts_bin" ]; then
      echo "Error: tailscale CLI not found for TAILNET_SERVE=1" >&2
      exit 1
    fi
    upstream_addr="$(extract_upstream_addr "$LISTEN_ADDR")"
    serve_port="${upstream_addr##*:}"
    if [ -z "$upstream_addr" ] || [ -z "$serve_port" ]; then
      echo "Error: could not determine upstream/port from LISTEN_ADDR=$LISTEN_ADDR" >&2
      exit 1
    fi
    echo "Configuring Tailscale Serve HTTPS on port $serve_port -> http://$upstream_addr"
    "$ts_bin" serve --bg --yes --https="$serve_port" "http://$upstream_addr"
    printf '%s\n' "$serve_port" > "$SERVE_MARKER"
    print_serve_url "$ts_bin" "$serve_port"
  elif [ -f "$SERVE_MARKER" ]; then
    local prev_port ts_bin
    prev_port="$(tr -d '[:space:]' < "$SERVE_MARKER")"
    ts_bin="$(find_tailscale_bin)"
    if [ -n "$ts_bin" ] && [ -n "$prev_port" ]; then
      "$ts_bin" serve --https="$prev_port" off >/dev/null 2>&1 || true
      echo "Disabled previous Tailscale Serve HTTPS on port $prev_port"
    fi
    rm -f "$SERVE_MARKER"
  fi
}

cmd_status() {
  echo "LaunchAgent: $LAUNCHD_LABEL ($PLIST_PATH)"
  if launchctl print "$SERVICE_TARGET" 2>/dev/null | grep -E "state =|pid =|last exit code ="; then
    :
  else
    echo "  state = not loaded"
  fi
  local addrs
  if addrs="$(read_plist_addr)"; then
    echo "Configured addresses: $addrs"
    check_health_all "$addrs" 1 || true
  else
    echo "Plist not found or missing -addr."
  fi
  if [ -f "$SERVE_MARKER" ]; then
    local serve_port ts_bin
    serve_port="$(tr -d '[:space:]' < "$SERVE_MARKER")"
    ts_bin="$(find_tailscale_bin)"
    if [ -n "$ts_bin" ] && [ -n "$serve_port" ]; then
      print_serve_url "$ts_bin" "$serve_port"
    else
      echo "  [HTTPS] Tailscale Serve marker present (port ${serve_port:-unknown})"
    fi
  fi
}

cmd_logs() {
  echo "=== stdout: $LOG_OUT ==="
  if [ -f "$LOG_OUT" ]; then
    tail -n 60 "$LOG_OUT"
  else
    echo "(no stdout log yet)"
  fi
  echo ""
  echo "=== stderr: $LOG_ERR ==="
  if [ -f "$LOG_ERR" ]; then
    tail -n 60 "$LOG_ERR"
  else
    echo "(no stderr log yet)"
  fi
}

cmd_stop() {
  if [ -f "$SERVE_MARKER" ]; then
    local serve_port ts_bin
    serve_port="$(tr -d '[:space:]' < "$SERVE_MARKER")"
    ts_bin="$(find_tailscale_bin)"
    if [ -n "$ts_bin" ] && [ -n "$serve_port" ]; then
      "$ts_bin" serve --https="$serve_port" off >/dev/null 2>&1 || true
      echo "Disabled Tailscale Serve HTTPS on port $serve_port"
    fi
    rm -f "$SERVE_MARKER"
  fi
  if launchctl bootout "$SERVICE_TARGET" 2>/dev/null; then
    echo "Stopped LaunchAgent: $LAUNCHD_LABEL"
  else
    echo "LaunchAgent $LAUNCHD_LABEL was not running."
  fi
}

case "$CMD" in
  deploy) cmd_deploy ;;
  routes) cmd_routes ;;
  status) cmd_status ;;
  logs)   cmd_logs ;;
  stop)   cmd_stop ;;
  *)
    echo "Usage: $0 {deploy|status|logs|stop}" >&2
    exit 1
    ;;
esac
