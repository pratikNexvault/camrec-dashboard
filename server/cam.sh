#!/data/data/com.termux/files/usr/bin/bash
# Control script: start / stop / status / sync / log  (+ qubo support)
# Usage: ./cam.sh {start|stop|restart|status|sync [cam]|log|start_qubo|stop_qubo}

. "$(dirname "$0")/config.sh"

PIDS_DIR="$LOG_DIR/pids"
mkdir -p "$PIDS_DIR"

is_running() { [ -f "$PIDS_DIR/$1.pid" ] && kill -0 "$(cat "$PIDS_DIR/$1.pid")" 2>/dev/null; }

start_svc() {
  local name=$1; shift
  if is_running "$name"; then echo "$name already running (pid $(cat "$PIDS_DIR/$name.pid"))"; return 0; fi
  setsid "$@" >/dev/null 2>&1 &
  echo $! > "$PIDS_DIR/$name.pid"
  echo "$name started (pid $!)"
}

stop_svc() {
  local name=$1
  if is_running "$name"; then
    local pid
    pid=$(cat "$PIDS_DIR/$name.pid")
    kill -TERM -- -"$pid" 2>/dev/null || kill "$pid" 2>/dev/null
    sleep 1
    kill -KILL -- -"$pid" 2>/dev/null
    rm -f "$PIDS_DIR/$name.pid"
    echo "$name stopped"
  else
    rm -f "$PIDS_DIR/$name.pid"
    echo "$name: not running"
  fi
}

start_supervisor() {
  if is_running supervisor; then echo "supervisor already running (pid $(cat "$PIDS_DIR/supervisor.pid"))"; return 0; fi
  setsid "$(dirname "$0")/supervisor.sh" >/dev/null 2>&1 &
  echo $! > "$PIDS_DIR/supervisor.pid"
  echo "supervisor started (pid $!)"
}

qubo_ready() { [ "$QUBO_ENABLED" = "1" ] && [ -n "$QUBO_IP" ]; }

p2p_ready() { [ "$P2P_ENABLED" = "1" ] && [ -n "$P2P_SN" ]; }

case "$1" in
  start)
    start_supervisor
    sleep 1
    "$(dirname "$0")/supervisor.sh" ensure-once 2>/dev/null || true
    ;;
  stop)
    stop_svc supervisor
    stop_svc record_qubo
    stop_svc live_qubo
    stop_svc record
    stop_svc live
    stop_svc tunnel
    stop_svc p2p_bridge
    pkill -f "httpserver.py" 2>/dev/null
    rm -f "$PIDS_DIR/httpserver.pid"
    echo "all stopped"
    ;;
  restart)
    "$(dirname "$0")/cam.sh" stop
    sleep 2
    "$(dirname "$0")/cam.sh" start
    ;;
  start_p2p)
    if p2p_ready; then
      start_svc p2p_bridge "$(dirname "$0")/p2p-bridge.sh"
    else
      echo "P2P not configured; set P2P_ENABLED=1 and P2P_SN first"
    fi
    ;;
  stop_p2p)
    stop_svc p2p_bridge
    ;;
  start_qubo)
    if qubo_ready; then
      start_svc record_qubo "$(dirname "$0")/record.sh" qubo
      start_svc live_qubo "$(dirname "$0")/live.sh" qubo
    else
      echo "Qubo not configured; set QUBO_ENABLED=1 and QUBO_IP first"
    fi
    ;;
  stop_qubo)
    stop_svc record_qubo
    stop_svc live_qubo
    ;;
  status)
    for n in supervisor record live httpserver tunnel p2p_bridge record_qubo live_qubo; do
      if is_running "$n"; then echo "$n: RUNNING"; else echo "$n: STOPPED"; fi
    done
    echo "--- live segments (e34a):"
    ls -1 "$LIVE_DIR" 2>/dev/null | head -5
    echo "--- live m3u8:"
    ls -la "$LIVE_DIR/live.m3u8" 2>/dev/null | awk '{print $5, $NF}'
    echo "--- live URL:"
    cat "$LOG_DIR/live_url.txt" 2>/dev/null || echo "(none yet)"
    echo "--- archives on Telegram (e34a count):"
    [ -f "$LIVE_DIR/drive.json" ] && python3 -c "import json;print(len(json.load(open('$LIVE_DIR/drive.json'))))" 2>/dev/null || echo 0
    ;;
  sync)
    exec "$(dirname "$0")/sync.sh" "$2"
    ;;
  log)
    tail -30 "$LOG_DIR/record.log" 2>/dev/null
    echo "---- live log ----"
    tail -15 "$LOG_DIR/live.log" 2>/dev/null
    echo "---- tunnel log ----"
    tail -15 "$LOG_DIR/tunnel.log" 2>/dev/null
    ;;
  *)
    echo "Usage: $0 {start|stop|restart|status|sync [cam]|log|start_qubo|stop_qubo|start_p2p|stop_p2p}"
    ;;
esac
