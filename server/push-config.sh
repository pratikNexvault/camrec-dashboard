#!/usr/bin/env bash
# Push the local (cached) settings back to the PRIVATE config repo
# (pratikNexvault/camrec-config). Any device editing config updates it for all.
# Usage: push-config.sh                # push logs/config.cache.sh
#        push-config.sh <file>         # push a specific file (config.json etc.)

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$BASE_DIR/config.local.sh" ] && . "$BASE_DIR/config.local.sh"

CFG_OWNER="${CFG_OWNER:-pratikNexvault}"
CFG_REPO="${CFG_REPO:-camrec-config}"
CFG_BRANCH="${CFG_BRANCH:-main}"
CFG_FILE="${CFG_FILE:-config.sh}"

SRC="${1:-$BASE_DIR/logs/config.cache.sh}"
LOG="$BASE_DIR/logs/config.log"
mkdir -p "$BASE_DIR/logs"

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }

[ -f "$SRC" ] || { log "no config to push ($SRC)"; exit 1; }
[ -n "${GH_TOKEN:-}" ] && [ "$GH_TOKEN" != "__GH_TOKEN__" ] || { log "no GH_TOKEN - cannot push"; exit 1; }

b64=$(base64 -w0 < "$SRC")
resp=$(timeout 30 curl -sS -H "Authorization: token $GH_TOKEN" \
  "https://api.github.com/repos/$CFG_OWNER/$CFG_REPO/contents/$CFG_FILE?ref=$CFG_BRANCH" 2>>"$LOG")
sha=$(printf '%s' "$resp" | python3 -c "import sys,json
try: print(json.load(sys.stdin).get('sha',''))
except Exception: print('')" 2>/dev/null)
sha_arg=""
[ -n "$sha" ] && sha_arg=",\"sha\":\"$sha\""

code=$(timeout 30 curl -sS -o /dev/null -w "%{http_code}" -X PUT \
  -H "Authorization: token $GH_TOKEN" \
  -H "Accept: application/vnd.github+json" \
  -d "{\"message\":\"update config\",\"branch\":\"$CFG_BRANCH\",\"content\":\"$b64\"$sha_arg}" \
  "https://api.github.com/repos/$CFG_OWNER/$CFG_REPO/contents/$CFG_FILE" 2>>"$LOG")

if [ "$code" = "200" ] || [ "$code" = "201" ]; then
  log "pushed config.sh -> $CFG_OWNER/$CFG_REPO ($code)"
  exit 0
else
  log "push FAILED ($code)"
  exit 1
fi
