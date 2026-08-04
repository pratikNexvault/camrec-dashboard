#!/usr/bin/env bash
# P2P bridge: dh-p2p tunnels from the Dahua/CP Plus Easy4IP cloud to localhost.
# Runs TWO tunnels (dh-p2p is single-client):
#   record tunnel -> 127.0.0.1:P2P_RECORD_PORT  (main stream, used by record.sh)
#   live tunnel   -> 127.0.0.1:P2P_LIVE_PORT    (sub stream,  used by live.sh)
# Auto-restarts any tunnel that crashes. No-op unless P2P_ENABLED=1 + P2P_SN set.

. "$(dirname "$0")/config.sh"

[ "$P2P_ENABLED" = "1" ] || { exit 0; }
[ -n "$P2P_SN" ] || { echo "$(date '+%F %T') P2P_ENABLED=1 but P2P_SN empty" >> "$LOG_DIR/p2p.log"; exit 0; }

P2P_BIN="${P2P_BIN:-$BASE_DIR/dh-p2p/target/release/dh-p2p}"
P2P_LOG="$LOG_DIR/p2p.log"
PIDS_DIR="$LOG_DIR/pids"
mkdir -p "$PIDS_DIR"

log() { echo "$(date '+%F %T') $*" >> "$P2P_LOG"; }

run_tunnel() {
  local name="$1" port="$2"
  if [ -f "$PIDS_DIR/$name.pid" ] && kill -0 "$(cat "$PIDS_DIR/$name.pid")" 2>/dev/null; then
    return 0
  fi
  rm -f "$PIDS_DIR/$name.pid"
  log "starting $name: dh-p2p -p 127.0.0.1:$port:$P2P_REMOTE_PORT $P2P_SN"
  setsid "$P2P_BIN" -p "127.0.0.1:$port:$P2P_REMOTE_PORT" "$P2P_SN" >> "$P2P_LOG" 2>&1 &
  echo $! > "$PIDS_DIR/$name.pid"
}

# dh-p2p binary must exist before we can bridge
if [ ! -x "$P2P_BIN" ]; then
  log "dh-p2p binary missing at $P2P_BIN — run box-setup.sh to build it"
  exit 0
fi

echo $$ > "$PIDS_DIR/p2p_bridge.pid"
trap 'exit 0' TERM INT

while true; do
  run_tunnel p2p_record "$P2P_RECORD_PORT"
  run_tunnel p2p_live "$P2P_LIVE_PORT"
  sleep 10
done
