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

# Completed segments (older than 2 min) -> faststart mp4 (moov first, for web playback)
for f in "$R_DIR"/*.mp4; do
  [ -f "$f" ] || continue
  if [ "$(find "$f" -mmin +"$MIN_AGE_MIN" 2>/dev/null)" ]; then
    if [ "$(head -c 4096 "$f" | grep -c moov)" -eq 0 ]; then
      tmp="${f}.fast.mp4"
      orig_mtime=$(stat -c %Y "$f")
      if ffmpeg -hide_banner -loglevel error -y -i "$f" -c copy -movflags +faststart "$tmp" 2>>"$SLOG"; then
        mv -f "$tmp" "$f"
        touch -d "@$orig_mtime" "$f"
        log "faststart remux: $(basename "$f")"
      else
        rm -f "$tmp"
      fi
    fi
  fi
done

# Upload completed recordings (newest first) to Telegram, delete local only after success
ls -1t "$R_DIR"/*.mp4 2>/dev/null | while read -r f; do
  [ -f "$f" ] || continue
  [ -n "$(find "$f" -mmin +"$MIN_AGE_MIN" 2>/dev/null)" ] || continue
  name=$(basename "$f")
  size=$(stat -c %s "$f")
  [ "$size" -gt 45000000 ] && log "SKIP over 45MB (cloud Bot API 50MB limit): $name" && continue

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
    gresp=$(timeout 30 curl -sS \
      "https://api.telegram.org/bot${TG_TOKEN}/getFile?file_id=${file_id}" 2>>"$SLOG")
    path=$(printf '%s' "$gresp" | python3 -c \
      "import sys,json
try:
    d=json.load(sys.stdin)
    print((d.get('result') or {}).get('file_path') or '')
except Exception:
    print('')" 2>/dev/null)
  fi

  if [ -n "$path" ]; then
    mtime=$(date -r "$f" '+%Y-%m-%d %H:%M:%S')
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
  else
    log "upload FAILED (kept local): $name resp=${resp:0:120}"
  fi
done

log "== sync end ($CAM) =="
