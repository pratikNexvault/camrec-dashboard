#!/data/data/com.termux/files/usr/bin/bash
# Continuous recording: camera main stream -> mp4 segments (H264 720p + AAC)
# Usage: record.sh [cam]   cam = e34a (default) | qubo

. "$(dirname "$0")/config.sh"

CAM="${1:-e34a}"
case "$CAM" in
  e34a|"")
    SRC="$STREAM_URL"; R_DIR="$RECORD_DIR"; RLOG="$LOG_DIR/record.log"; HOST="$CAM_IP:$RTSP_PORT";;
  qubo)
    [ "$QUBO_ENABLED" = "1" ] || exit 0
    SRC="$QUBO_SOURCE"; R_DIR="$QUBO_RECORD_DIR"; RLOG="$LOG_DIR/record_qubo.log"; HOST="$QUBO_IP";;
  *) echo "unknown cam: $CAM"; exit 1;;
esac

log() { echo "$(date '+%F %T') $*" >> "$RLOG"; }

MIN_FREE_MB=3000

while true; do
  free_mb=$(df -Pm "$R_DIR" | awk 'NR==2{print $4}')
  if [ -n "$free_mb" ] && [ "$free_mb" -lt "$MIN_FREE_MB" ]; then
    log "low disk ($free_mb MB), deleting oldest local segments"
    ls -1t "$R_DIR"/*.mp4 2>/dev/null | tail -n +10 | xargs -r rm -f
  fi

  log "ffmpeg connecting: $HOST"
  ffmpeg -hide_banner -loglevel warning \
    -rtsp_transport tcp \
    -use_wallclock_as_timestamps 1 \
    -i "$SRC" \
    -map 0:v -map 0:a? \
    -vf "scale=-2:720" \
    -c:v libx264 -preset veryfast -crf 18 -b:v 4000k -maxrate 6000k -bufsize 8000k \
    -x264-params keyint=50:min-keyint=50 \
    -c:a aac -b:a 64k \
    -f segment -segment_time "$SEGMENT_SECONDS" \
    -segment_format mp4 -reset_timestamps 1 \
    -movflags +faststart \
    -strftime 1 "$R_DIR/%Y%m%d_%H%M%S.mp4"
  ec=$?
  log "ffmpeg exited ($ec), reconnecting in 5s"
  sleep 5
done
