#!/data/data/com.termux/files/usr/bin/bash
# Keepalive: run every minute from cron. Ensures the supervisor daemon is up
# (it in turn restarts any dead service). Also holds the Android wake lock.

. "$(dirname "$0")/config.sh"

PIDS_DIR="$LOG_DIR/pids"
mkdir -p "$PIDS_DIR"

command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock 2>/dev/null

if [ -f "$PIDS_DIR/supervisor.pid" ] && kill -0 "$(cat "$PIDS_DIR/supervisor.pid")" 2>/dev/null; then
  exit 0
fi

rm -f "$PIDS_DIR/supervisor.pid"
setsid "$(dirname "$0")/supervisor.sh" >/dev/null 2>&1 &
echo $! > "$PIDS_DIR/supervisor.pid"
echo "$(date '+%F %T') supervisor restarted (pid $!)" >> "$LOG_DIR/keepalive.log"
sleep 1
"$(dirname "$0")/supervisor.sh" ensure-once 2>/dev/null || true
