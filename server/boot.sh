#!/data/data/com.termux/files/usr/bin/bash
# Boot: run once at phone/container boot (@reboot cron).
# Starts the supervisor daemon which brings up all services.

. "$(dirname "$0")/config.sh"

log() { echo "$(date '+%F %T') $*" >> "$LOG_DIR/boot.log"; }

# Keep Android from killing the camera stack while screen is off
command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock 2>/dev/null

# Wake-lock for the whole Termux session so ffmpeg/cloudflared keep running
command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock 2>/dev/null

PIDS_DIR="$LOG_DIR/pids"
mkdir -p "$PIDS_DIR"

if [ -f "$PIDS_DIR/supervisor.pid" ] && kill -0 "$(cat "$PIDS_DIR/supervisor.pid")" 2>/dev/null; then
  log "supervisor already running, skipping"
  exit 0
fi

log "starting supervisor + services"
"$(dirname "$0")/cam.sh" start >> "$LOG_DIR/boot.log" 2>&1
sleep 2
"$(dirname "$0")/supervisor.sh" ensure-once 2>/dev/null || true
log "boot complete"
