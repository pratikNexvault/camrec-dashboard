#!/data/data/com.termux/files/usr/bin/bash
# Supervisor daemon: watch all camrec services, restart any that die.
# Usage: supervisor.sh [interval_seconds]    (default 10)
#        supervisor.sh ensure-once          (start missing services, don't loop)

. "$(dirname "$0")/config.sh"

PIDS_DIR="$LOG_DIR/pids"
mkdir -p "$PIDS_DIR"
BASE_DIR="$(dirname "$0")"
INTERVAL="${1:-10}"

is_running() { [ -f "$PIDS_DIR/$1.pid" ] && kill -0 "$(cat "$PIDS_DIR/$1.pid")" 2>/dev/null; }

kill_group() {
  local pid=$1
  kill -TERM -- -"$pid" 2>/dev/null || kill "$pid" 2>/dev/null
  sleep 1
  kill -KILL -- -"$pid" 2>/dev/null
}

ensure() {
  local name=$1; shift
  if is_running "$name"; then return; fi
  rm -f "$PIDS_DIR/$name.pid"
  setsid "$@" >/dev/null 2>&1 &
  echo $! > "$PIDS_DIR/$name.pid"
  echo "$(date '+%F %T') restarted $name (pid $!)" >> "$LOG_DIR/keepalive.log"
}

ensure_qubo() {
  if [ "$QUBO_ENABLED" = "1" ] && [ -n "$QUBO_IP" ]; then
    ensure record_qubo "$BASE_DIR/record.sh" qubo
    ensure live_qubo "$BASE_DIR/live.sh" qubo
  else
    for n in record_qubo live_qubo; do
      if is_running "$n"; then
        kill_group "$(cat "$PIDS_DIR/$n.pid")"
        rm -f "$PIDS_DIR/$n.pid"
        echo "$(date '+%F %T') stopped $n (qubo disabled)" >> "$LOG_DIR/keepalive.log"
      fi
    done
  fi
}

if [ "$1" = "ensure-once" ]; then
  ensure record "$BASE_DIR/record.sh"
  ensure live "$BASE_DIR/live.sh"
  ensure httpserver "python3" "$BASE_DIR/httpserver.py"
  ensure tunnel "$BASE_DIR/tunnel.sh"
  ensure_qubo
  exit 0
fi

echo $$ > "$PIDS_DIR/supervisor.pid"
trap 'exit 0' TERM INT

while true; do
  ensure record "$BASE_DIR/record.sh"
  ensure live "$BASE_DIR/live.sh"
  ensure httpserver "python3" "$BASE_DIR/httpserver.py"
  ensure tunnel "$BASE_DIR/tunnel.sh"
  ensure_qubo
  sleep "$INTERVAL"
done
