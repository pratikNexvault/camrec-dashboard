#!/data/data/com.termux/files/usr/bin/bash
# Upload completed recordings to Telegram (free, unlimited), then prune local files.
# Maintains drive.json index used by the web app for archives.
# Usage: sync.sh [cam]   cam = e34a (default) | qubo

. "$(dirname "$0")/config.sh"

CAM="${1:-e34a}"
case "$CAM" in
  e34a|"")
    R_DIR="$RECORD_DIR"; DRIVE_JSON="$LIVE_DIR/drive.json"; SLOG="$LOG_DIR/sync.log";;
  qubo)
    [ "$QUBO_ENABLED" = "1" ] || exit 0
    R_DIR="$QUBO_RECORD_DIR"; DRIVE_JSON="$QUBO_LIVE_DIR/drive.json"; SLOG="$LOG_DIR/sync_qubo.log";;
  *) echo "unknown cam: $CAM"; exit 1;;
esac

log() { echo "$(date '+%F %T') $*" >> "$SLOG"; }
MIN_AGE_MIN=2

# Avoid concurrent runs (cron fires every minute) - lock per camera
exec 9>"$LOG_DIR/sync.$CAM.lock"
flock -n 9 || { echo "$(date '+%F %T') sync already running, skipping" >> "$SLOG"; exit 0; }

if [ -z "$TG_TOKEN" ] || [ "$TG_TOKEN" = "__BOT_TOKEN__" ]; then
  log "Telegram bot token not configured, aborting"
  exit 1
fi

log "== sync start ($CAM) =="

MAX_BYTES=18000000   # Telegram getFile only returns a playable path for files <20MB; keep parts well under
TMP="$R_DIR/.sync_tmp"
rm -rf "$TMP" && mkdir -p "$TMP"

# Upload ONE file to Telegram; on success add to drive.json + remove local. Returns 0 on success.
upload_one() {
  local f="$1" name size mtime resp file_id gresp path
  f="$1"; name="$(basename "$f")"; size="$(stat -c %s "$f")"; mtime="$(date -r "$f" '+%Y-%m-%d %H:%M:%S')"
  resp=$(timeout 600 curl -sS -F chat_id="$TG_CHAT" -F document=@"$f" \
    "https://api.telegram.org/bot${TG_TOKEN}/sendDocument" 2>>"$SLOG")
  file_id=$(printf '%s' "$resp" | python3 -c \
    "import sys,json
try:
    d=json.load(sys.stdin)
    r=d.get('result') or {}
    obj=r.get('document') or r.get('video') or {}
    print(obj.get('file_id') or '')
except Exception:
    print('')" 2>/dev/null)
  path=""
  if [ -n "$file_id" ]; then
    for _try in 1 2; do
      gresp=$(timeout 30 curl -sS \
        "https://api.telegram.org/bot${TG_TOKEN}/getFile?file_id=${file_id}" 2>>"$SLOG")
      path=$(printf '%s' "$gresp" | python3 -c \
        "import sys,json
try:
    d=json.load(sys.stdin)
    print((d.get('result') or {}).get('file_path') or '')
except Exception:
    print('')" 2>/dev/null)
      [ -n "$path" ] && break
      sleep 2
    done
  fi
  if [ -z "$path" ]; then
    log "upload FAILED (kept local): $name file_id=${file_id:0:20} gresp=${gresp:0:150} resp=${resp:0:80}"
    return 1
  fi
  python3 - "$name" "$size" "$mtime" "$path" "$DRIVE_JSON" <<'PYEOF'
import json, os, sys
name, size, mtime, path, idx = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
items = []
if os.path.exists(idx):
    try: items = json.load(open(idx))
    except Exception: items = []
items = [it for it in items if it.get('name') != name]
items.insert(0, {"name": name, "size": size, "time": mtime, "path": path})
json.dump(items, open(idx, "w"))
PYEOF
  rm -f "$f"
  log "uploaded+removed: $name"
  return 0
}

# Completed segments (older than 2 min) -> faststart mp4 (moov first, for web playback)
# Large files (>MAX_BYTES) skip remux: they get split below, and parts are written playable.
find "$R_DIR" -maxdepth 1 -name "*.fast.mp4" -mmin +5 -delete 2>/dev/null
for f in "$R_DIR"/*.mp4; do
  [ -f "$f" ] || continue
  if [ "$(find "$f" -mmin +"$MIN_AGE_MIN" 2>/dev/null)" ]; then
    if [ "$(stat -c %s "$f")" -le "$MAX_BYTES" ] && [ "$(head -c 4096 "$f" | grep -c moov)" -eq 0 ]; then
      tmp="${f}.fast.mp4"
      orig_mtime=$(stat -c %Y "$f")
      if ffmpeg -hide_banner -loglevel error -y -i "$f" -c copy -movflags +faststart "$tmp" 2>>"$SLOG"; then
        mv -f "$tmp" "$f"
        touch -d "@$orig_mtime" "$f"
        log "faststart remux: $(basename "$f")"
      else
        rm -f "$tmp"
        # >2min old but unreadable (interrupted write / missing moov) -> delete, retrying is useless
        log "corrupt segment, removing: $(basename "$f")"
        rm -f "$f"
      fi
    fi
  fi
done

# Upload completed recordings (newest first) to Telegram, delete local only after success.
# Files over Telegram's 50MB cap are split into <44MB parts with -c copy (no re-encode).
ls -1t "$R_DIR"/*.mp4 2>/dev/null | while read -r f; do
  [ -f "$f" ] || continue
  name=$(basename "$f")
  [[ "$name" != *.fast.mp4 ]] || continue
  [ -n "$(find "$f" -mmin +"$MIN_AGE_MIN" 2>/dev/null)" ] || continue
  size=$(stat -c %s "$f")

  if [ "$size" -gt "$MAX_BYTES" ]; then
    log "splitting large file: $name ($size bytes)"
    parts=0
    split_ok=1
    for p in "$TMP/${name%.mp4}".part*.mp4; do [ -e "$p" ] && rm -f "$p"; done
    mkdir -p "$TMP"
    # Pick a segment_time so each part stays under ~15MB (Telegram getFile caps file_path at 20MB)
    TARGET_PART=15000000
    dur=$(ffprobe -v error -show_entries format=duration -of default=nw=1:nk=1 "$f" 2>/dev/null)
    segtime=$(awk -v sz="$size" -v d="${dur:-0}" -v t="$TARGET_PART" \
      'BEGIN{ if (d>0) { s=t/(sz/d); if (s<8) s=8; if (s>60) s=60; printf "%.0f", s } else print "25" }')
    if ! ffmpeg -hide_banner -loglevel error -y -i "$f" -c copy -map 0 \
        -f segment -segment_time "$segtime" -reset_timestamps 1 \
        -segment_format_options movflags=+frag_keyframe+empty_moov+default_base_moof \
        "$TMP/${name%.mp4}.part%03d.mp4" 2>>"$SLOG"; then
      log "split FAILED (kept local): $name"
      continue
    fi
    ok=1
    for p in "$TMP/${name%.mp4}".part*.mp4; do
      [ -e "$p" ] || continue
      if [ "$(stat -c %s "$p")" -gt "$MAX_BYTES" ]; then
        log "part too big, splitting again: $(basename "$p") ($(stat -c %s "$p") bytes)"
        sub="${p%.mp4}"
        if ffmpeg -hide_banner -loglevel error -y -i "$p" -c copy -map 0 \
            -f segment -segment_time "$segtime" -reset_timestamps 1 \
            -segment_format_options movflags=+frag_keyframe+empty_moov+default_base_moof \
            "$sub"-%03d.mp4 2>>"$SLOG"; then
          rm -f "$p"
          for q in "$sub"-[0-9]*.mp4; do
            [ -e "$q" ] || continue
            upload_one "$q" || ok=0
            parts=$((parts+1))
          done
          rm -f "$sub"-[0-9]*.mp4
        else
          ok=0
        fi
        continue
      fi
      parts=$((parts+1))
      upload_one "$p" || ok=0
    done
    if [ "$ok" = "1" ] && [ "$parts" -gt 0 ]; then
      rm -f "$f"
      rm -f "$TMP/${name%.mp4}".part*.mp4
      log "large file split+uploaded: $name ($parts parts)"
    else
      log "large file PARTIAL (kept original local): $name"
    fi
    continue
  fi

  upload_one "$f"
done

log "== sync end ($CAM) =="
