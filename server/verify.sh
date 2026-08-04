#!/usr/bin/env bash
# RTSP health check WITHOUT connecting to the camera (it only allows ~2 RTSP
# sessions: record + live). We watch the local HLS output instead:
#   - live.m3u8 / seg_*.ts freshness  -> is the live stream producing segments?
#   - record dir recent mp4           -> is recording progressing?
# After 3 consecutive stale checks -> run fixurl.sh (waits, then alerts once).

. "$(dirname "$0")/config.sh"

BASE_DIR="$(cd "$(dirname "$0")" && pwd)"
VLOG="$LOG_DIR/verify.log"
log() { echo "$(date '+%F %T') $*" >> "$VLOG"; }

exec 9>"$LOG_DIR/verify.lock"
flock -n 9 || exit 0

FRESH_SEC=60
REC_FRESH_SEC=180
now=$(date +%s)

latest_seg=$(ls -1t "$LIVE_DIR"/seg_*.ts 2>/dev/null | head -1)
stale=1
if [ -n "$latest_seg" ]; then
  mtime=$(stat -c %Y "$latest_seg" 2>/dev/null || echo 0)
  [ $((now - mtime)) -lt "$FRESH_SEC" ] && stale=0
fi

latest_rec=$(ls -1t "$RECORD_DIR"/*.mp4 2>/dev/null | head -1)
rec_stale=1
if [ -n "$latest_rec" ]; then
  mtime=$(stat -c %Y "$latest_rec" 2>/dev/null || echo 0)
  [ $((now - mtime)) -lt "$REC_FRESH_SEC" ] && rec_stale=0
fi

if [ "$stale" = "0" ] || [ "$rec_stale" = "0" ]; then
  rm -f "$LOG_DIR/verify.fail"
  [ "$stale" = "0" ] && log "OK live fresh ($(basename "$latest_seg"))"
  exit 0
fi

n=0; [ -f "$LOG_DIR/verify.fail" ] && n=$(cat "$LOG_DIR/verify.fail" 2>/dev/null)
n=$((n+1)); echo "$n" > "$LOG_DIR/verify.fail"
log "STALE ($n) live_last=$(basename "$latest_seg" 2>/dev/null) rec_last=$(basename "$latest_rec" 2>/dev/null)"
if [ "$n" -ge 3 ]; then
  rm -f "$LOG_DIR/verify.fail"
  log "3 consecutive stale checks -> fixurl"
  "$BASE_DIR/fixurl.sh" >> "$VLOG" 2>&1
fi
