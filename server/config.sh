#!/usr/bin/env bash
# CamRec config LOADER.
# Bootstraps from config.local.sh (GH_TOKEN), pulls the latest settings from the
# PRIVATE config repo (pratikNexvault/camrec-config) into logs/config.cache.sh
# and sources them. Falls back to cache / config.default.sh when offline.
# Filesystem dirs are always re-derived to point at THIS install.

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---- bootstrap: token used to access the private config repo ----
[ -f "$BASE_DIR/config.local.sh" ] && . "$BASE_DIR/config.local.sh"

# defaults (overridden by config.local.sh if present)
CFG_OWNER="${CFG_OWNER:-pratikNexvault}"
CFG_REPO="${CFG_REPO:-camrec-config}"
CFG_BRANCH="${CFG_BRANCH:-main}"
CFG_FILE="${CFG_FILE:-config.sh}"
CFG_TTL="${CFG_TTL:-30}"

LOG_DIR="${LOG_DIR:-$BASE_DIR/logs}"
CACHE_DIR="${CACHE_DIR:-$BASE_DIR/cache}"
WEB_DIR="${WEB_DIR:-$BASE_DIR/web}"
mkdir -p "$LOG_DIR" "$CACHE_DIR" "$WEB_DIR"

CFG_CACHE="$LOG_DIR/config.cache.sh"
CFG_DEFAULT="$BASE_DIR/config.default.sh"

# ---- pull latest settings from the private repo (throttled by TTL) ----
if [ -n "${GH_TOKEN:-}" ] && [ "$GH_TOKEN" != "__GH_TOKEN__" ]; then
  if [ ! -f "$CFG_CACHE" ] || [ -n "$(find "$CFG_CACHE" -mmin +"$CFG_TTL" 2>/dev/null)" ]; then
    resp=$(timeout 20 curl -sS -H "Authorization: token $GH_TOKEN" \
      "https://api.github.com/repos/$CFG_OWNER/$CFG_REPO/contents/$CFG_FILE?ref=$CFG_BRANCH" 2>/dev/null)
    cnt=$(printf '%s' "$resp" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    print(d.get('content', ''))
except Exception:
    print('')
" 2>/dev/null)
    if [ -n "$cnt" ]; then
      printf '%s' "$cnt" | base64 -d > "$CFG_CACHE.tmp" 2>/dev/null \
        && mv "$CFG_CACHE.tmp" "$CFG_CACHE"
    fi
  fi
fi

# ---- source settings: cache first, bundled default as fallback ----
if [ -f "$CFG_CACHE" ]; then
  . "$CFG_CACHE"
elif [ -f "$CFG_DEFAULT" ]; then
  . "$CFG_DEFAULT"
fi

# ---- local overrides (always point at THIS install) ----
BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RECORD_DIR="$BASE_DIR/record/e34a"
LIVE_DIR="$BASE_DIR/live/e34a"
QUBO_RECORD_DIR="$BASE_DIR/record/qubo"
QUBO_LIVE_DIR="$BASE_DIR/live/qubo"
mkdir -p "$RECORD_DIR" "$LIVE_DIR" "$QUBO_RECORD_DIR" "$QUBO_LIVE_DIR" "$LOG_DIR" "$CACHE_DIR" "$WEB_DIR"

# ---- P2P mode (remote box): camera reached through dh-p2p tunnels ----
# config.local.sh sets P2P_ENABLED=1 + P2P_SN on the AWS box.
# Two tunnels (record=main stream, live=sub stream) because dh-p2p is
# single-client. STREAM_URL/LIVE_STREAM_URL then point at localhost.
P2P_ENABLED="${P2P_ENABLED:-0}"
P2P_SN="${P2P_SN:-}"
P2P_RECORD_PORT="${P2P_RECORD_PORT:-1554}"
P2P_LIVE_PORT="${P2P_LIVE_PORT:-1555}"
P2P_REMOTE_PORT="${P2P_REMOTE_PORT:-554}"
if [ "$P2P_ENABLED" = "1" ] && [ -n "$P2P_SN" ]; then
  CAM_IP="127.0.0.1"
  RTSP_PORT="$P2P_RECORD_PORT"
  STREAM_URL="rtsp://${CAM_USER}:${CAM_PASS}@127.0.0.1:${P2P_RECORD_PORT}/${RTSP_PATH}"
  LIVE_STREAM_URL="rtsp://${CAM_USER}:${CAM_PASS}@127.0.0.1:${P2P_LIVE_PORT}/${RTSP_PATH_SUB}"
fi
