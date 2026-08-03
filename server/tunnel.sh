#!/data/data/com.termux/files/usr/bin/bash
# cloudflared quick tunnel -> HLS server. Pushes live_url.txt to the NEW repo
# (pratikNexvault/camrec-dashboard, main branch) via contents API.
# The website reads it back from raw.githubusercontent without any token.

. "$(dirname "$0")/config.sh"

log() { echo "$(date '+%F %T') $*" >> "$LOG_DIR/tunnel.log"; }

TUNNEL_LOG="$LOG_DIR/cloudflared.log"
LAST_URL=""

push_repo() {
  local url="$1" sha resp b64
  b64=$(printf '%s' "$url" | base64 -w0)
  resp=$(timeout 30 curl -sS -H "Authorization: token $GH_TOKEN" \
    "https://api.github.com/repos/$GH_OWNER/$GH_REPO/contents/$GH_PATH?ref=$GH_BRANCH" 2>>"$LOG_DIR/tunnel.log")
  sha=$(printf '%s' "$resp" | python3 -c "import sys,json
try: print(json.load(sys.stdin).get('sha',''))
except Exception: print('')" 2>/dev/null)
  local sha_arg=""
  [ -n "$sha" ] && sha_arg=",\"sha\":\"$sha\""
  timeout 30 curl -sS -X PUT \
    -H "Authorization: token $GH_TOKEN" \
    -H "Accept: application/vnd.github+json" \
    -d "{\"message\":\"update live_url\",\"branch\":\"$GH_BRANCH\",\"content\":\"$b64\"$sha_arg}" \
    "https://api.github.com/repos/$GH_OWNER/$GH_REPO/contents/$GH_PATH" >> "$LOG_DIR/tunnel.log" 2>&1
}

while true; do
  pkill -f "cloudflared tunnel" 2>/dev/null
  log "starting cloudflared tunnel"
  "$(command -v cloudflared)" tunnel --url http://localhost:8090 \
    --no-autoupdate > "$TUNNEL_LOG" 2>&1 &
  CF_PID=$!

  URL=""
  for i in $(seq 1 60); do
    URL=$(grep -oE 'https://[a-z0-9-]+\.trycloudflare\.com' "$TUNNEL_LOG" | head -1)
    [ -n "$URL" ] && break
    sleep 1
  done

  if [ -n "$URL" ] && [ "$URL" != "$LAST_URL" ]; then
    echo "$URL" > "$LOG_DIR/live_url.txt"
    log "tunnel URL: $URL"
    if [ -n "$GH_TOKEN" ] && [ "$GH_TOKEN" != "__GH_TOKEN__" ]; then
      push_repo "$URL"
      log "live_url.txt updated on GitHub"
    fi
    LAST_URL="$URL"
  else
    log "no URL found yet"
  fi

  while kill -0 $CF_PID 2>/dev/null; do
    sleep 10
  done
  log "tunnel died, restarting"
  sleep 5
done
