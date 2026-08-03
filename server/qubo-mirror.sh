#!/data/data/com.termux/files/usr/bin/bash
# Qubo screen mirror: streams THIS phone's display (Qubo app open in the
# foreground) as CAM 2 at /qubo/live.m3u8.
# The Qubo Smart Bullet has no RTSP/web stream, so the Qubo app running on
# this phone IS the feed — the TV dashboard mirrors it.
# NOTE: keep the phone screen ON + unlocked with the Qubo app in the
# foreground, and keep the phone charging.
# Usage: qubo-mirror.sh

. "$(dirname "$0")/config.sh"

DIR="$QUBO_LIVE_DIR"
LOG="$LOG_DIR/mirror.log"
SCREENREC="/system/bin/screenrecord"
BITRATE="${QUBO_MIRROR_BITRATE:-2000000}"
SEG="${QUBO_MIRROR_SEG:-5}"
WIN="${QUBO_MIRROR_WINDOW:-4}"
CROP="${QUBO_MIRROR_CROP:-}"
SCALE="${QUBO_MIRROR_SCALE:-480}"
TMPDIR="$CACHE_DIR/mirror"
WINDOW_FILE="$CACHE_DIR/mirror_window"

mkdir -p "$DIR" "$TMPDIR"

VF="scale=w=$SCALE:h=$SCALE:force_original_aspect_ratio=decrease"
if [ -n "$CROP" ]; then
  VF="crop=$CROP,$VF"
fi

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }

cleanup_old() {
  find "$DIR" -name "chunk_*.ts" -mmin +15 -delete 2>/dev/null
}

fail=0
seq=0
while true; do
  tmp="$TMPDIR/frame.mp4"
  rm -f "$tmp"
  if ! "$SCREENREC" --time-limit "$SEG" --bit-rate "$BITRATE" "$tmp" >/dev/null 2>&1; then
    fail=$((fail+1))
    if [ $fail -eq 1 ] || [ $((fail % 6)) -eq 0 ]; then
      log "screenrecord FAILED (no display?) - wake phone, unlock, keep Qubo app open"
    fi
    sleep 15
    continue
  fi
  fail=0
  sz=$(stat -c %s "$tmp" 2>/dev/null || echo 0)
  if [ "$sz" -lt 20000 ]; then
    log "empty capture (${sz}B) - screen off or locked?"
    rm -f "$tmp"
    sleep 15
    continue
  fi

  chunk="$DIR/chunk_$(printf '%05d' "$seq").ts"
  if ! ffmpeg -y -loglevel error -i "$tmp" -map 0:v:0 \
       -vf "$VF" \
       -c:v libx264 -preset veryfast -tune zerolatency -crf 30 -g 30 -sc_threshold 0 \
       -force_key_frames "expr:gte(t,n_forced*2)" \
       -f mpegts "$chunk" \
       -map 0:v:0 -vf "$VF,fps=1" \
       -c:v mjpeg -q:v 5 -f image2 -update 1 -y "$DIR/snapshot.jpg"; then
    log "ffmpeg chunk encode failed"
    rm -f "$tmp"
    sleep 2
    continue
  fi
  rm -f "$tmp"

  seq=$((seq+1))
  entries=()
  if [ -f "$WINDOW_FILE" ]; then
    mapfile -t entries < "$WINDOW_FILE"
  fi
  entries+=("$(basename "$chunk")")
  while [ "${#entries[@]}" -gt "$WIN" ]; do
    old="${entries[0]}"
    entries=("${entries[@]:1}")
    rm -f "$DIR/$old"
  done
  ms=$((seq - ${#entries[@]}))
  {
    echo "#EXTM3U"
    echo "#EXT-X-VERSION:3"
    echo "#EXT-X-TARGETDURATION:$SEG"
    echo "#EXT-X-MEDIA-SEQUENCE:$ms"
    for c in "${entries[@]}"; do
      echo "#EXTINF:$SEG,"
      echo "$c"
    done
  } > "$DIR/live.m3u8.tmp" && mv "$DIR/live.m3u8.tmp" "$DIR/live.m3u8"
  printf '%s\n' "${entries[@]}" > "$WINDOW_FILE"
  cleanup_old
  sleep 1
done
