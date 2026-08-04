#!/usr/bin/env bash
# Auto-recover when the camera feed goes stale. The camera allows ~2 RTSP
# sessions (record + live) and may briefly refuse new connections (403) which
# clears by itself. So we do NOT probe the camera (that makes it worse).
# Recovery = let record/live retry loops reconnect (they do automatically).
# fixurl only: waits, checks freshness again, and alerts ONCE (throttled).

. "$(dirname "$0")/config.sh"

BASE_DIR="$(cd "$(dirname "$0")" && pwd)"
FLOG="$LOG_DIR/fixurl.log"
log() { echo "$(date '+%F %T') $*" >> "$FLOG"; }

exec 9>"$LOG_DIR/fixurl.lock"
flock -n 9 || exit 0

fresh() {
  local dir="$1" glob="$2" sec="$3"
  local latest mtime now
  latest=$(ls -1t "$dir"/$glob 2>/dev/null | head -1)
  [ -n "$latest" ] || return 1
  mtime=$(stat -c %Y "$latest" 2>/dev/null || echo 0)
  now=$(date +%s)
  [ $((now - mtime)) -lt "$sec" ]
}

live_fresh_check() { fresh "$LIVE_DIR" "seg_*.ts" 60; }
rec_fresh_check()  { fresh "$RECORD_DIR" "*.mp4" 180; }

notify() {
  local msg="$1"
  local last_alert=0
  [ -f "$LOG_DIR/fixurl.last" ] && last_alert=$(cat "$LOG_DIR/fixurl.last" 2>/dev/null || echo 0)
  local now=$(date +%s)
  # alert at most once per 60 minutes
  if [ $((now - last_alert)) -lt 3600 ]; then
    log "alert throttled (last alert $((now - last_alert))s ago)"
    return 0
  fi
  echo "$now" > "$LOG_DIR/fixurl.last"
  if [ -n "${TG_TOKEN:-}" ] && [ -n "${TG_CHAT:-}" ]; then
    if timeout 15 curl -sS -X POST "https://api.telegram.org/bot${TG_TOKEN}/sendMessage" \
        -d chat_id="$TG_CHAT" --data-urlencode "text=$msg" >/dev/null 2>&1; then
      log "telegram alert sent"
    else
      log "telegram alert FAILED"
    fi
  else
    log "no telegram config, alert skipped"
  fi
}

log "fixurl: feed stale — waiting for camera to recover (no probing)"

# give record/live retry loops a chance; wait 2 min and re-check
sleep 120

live_fresh="no"; rec_fresh="no"
live_fresh_check && live_fresh="yes"
rec_fresh_check && rec_fresh="yes"

if [ "$live_fresh" = "yes" ] || [ "$rec_fresh" = "yes" ]; then
  log "recovered (live=$live_fresh rec=$rec_fresh) — all good"
  rm -f "$LOG_DIR/verify.fail"
  exit 0
fi

# still stale after 2 min: nudge a reconnect (kills + restarts record/live only)
log "still stale — restarting record/live to nudge reconnect"
"$BASE_DIR/cam.sh" restart-cam1 >/dev/null 2>&1
sleep 120

live_fresh="no"; rec_fresh="no"
live_fresh_check && live_fresh="yes"
rec_fresh_check && rec_fresh="yes"

if [ "$live_fresh" = "yes" ] || [ "$rec_fresh" = "yes" ]; then
  log "recovered after restart (live=$live_fresh rec=$rec_fresh)"
  rm -f "$LOG_DIR/verify.fail"
  exit 0
fi

log "still down after restart — alerting user"
live=$(cat "$LOG_DIR/live_url.txt" 2>/dev/null)
notify "⚠️ CamRec: Camera 1 (CP Plus) feed ~5+ min se band hai. Camera ON + WiFi se connected hai confirm karo — ye khud reconnect ho jata hai, kuch change karne ki zaroorat nahi. Live: $live"
