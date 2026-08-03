#!/data/data/com.termux/files/usr/bin/bash
# Live HLS + snapshot.  ONE ffmpeg -> HLS (4s segments, 8-seg window ~32s)
# + MJPEG snapshot (1 fps) fallback for old TV browsers.
# v2 fixes:
#   - hls_time 4 / list_size 8  -> short window, player syncs to live edge
#   - delete_segments+temp_file -> no partial segments published (no corrupt/stuck)
#   - hls_start_number_source epoch -> unique segment names, no stale overwrite
#   - nobuffer/low_delay -> minimum capture->segment latency
# Usage: live.sh [cam]   cam = e34a (default) | qubo

. "$(dirname "$0")/config.sh"

CAM="${1:-e34a}"
case "$CAM" in
  e34a|"")
    SRC="$LIVE_STREAM_URL"; L_DIR="$LIVE_DIR"; LLOG="$LOG_DIR/live.log";;
  qubo)
    [ "$QUBO_ENABLED" = "1" ] || exit 0
    SRC="$QUBO_LIVE_SOURCE"; L_DIR="$QUBO_LIVE_DIR"; LLOG="$LOG_DIR/live_qubo.log";;
  *) echo "unknown cam: $CAM"; exit 1;;
esac

log() { echo "$(date '+%F %T') $*" >> "$LLOG"; }

cleanup_old() {
  find "$L_DIR" -name "seg_*.ts" -mmin +15 -delete 2>/dev/null
  find "$L_DIR" -name "*.tmp" -mmin +1 -delete 2>/dev/null
}

while true; do
  log "live ffmpeg connecting (sub-stream, hls 4s + snapshot)"
  ffmpeg -hide_banner -loglevel warning \
    -rtsp_transport tcp \
    -use_wallclock_as_timestamps 1 \
    -fflags nobuffer -flags low_delay -max_delay 1000000 \
    -i "$SRC" \
    -map 0:v:0 -map 0:a:0? \
    -c:v libx264 -preset veryfast -tune zerolatency -crf 28 \
    -profile:v main -level 3.1 -g 30 -sc_threshold 0 \
    -force_key_frames "expr:gte(t,n_forced*3)" \
    -c:a aac -b:a 32k \
    -f hls -hls_time 3 -hls_list_size 8 \
    -hls_flags delete_segments+temp_file \
    -hls_start_number_source epoch \
    -hls_segment_filename "$L_DIR/seg_%d.ts" \
    "$L_DIR/live.m3u8" \
    -map 0:v:0 \
    -vf "scale=-2:480,fps=1" \
    -c:v mjpeg -q:v 4 \
    -f image2 -update 1 -y "$L_DIR/snapshot.jpg"
  ec=$?
  log "live ffmpeg exited ($ec), reconnecting in 4s"
  cleanup_old
  sleep 4
done
