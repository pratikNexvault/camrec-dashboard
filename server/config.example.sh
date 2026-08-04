#!/data/data/com.termux/files/usr/bin/bash
# CamRec Security - central config (NEW repo: pratikNexvault/camrec-dashboard)

# ---- Camera 1: CP Plus e34a (confirmed working) ----
CAM_IP="192.168.29.111"
RTSP_PORT="5543"
CAM_USER="admin"
CAM_PASS="__CAM_PASS__"
RTSP_PATH="27cc1641ca9fa7e411cb95d3eb733f0a/live/channel0"
RTSP_PATH_SUB="27cc1641ca9fa7e411cb95d3eb733f0a/live/channel1"

# ---- Telegram storage (free, unlimited) ----
TG_TOKEN="__BOT_TOKEN__"
TG_CHAT="__CHAT_ID__"
TG_API="https://api.telegram.org/bot${TG_TOKEN}"

# ---- GitHub: live URL handoff (new repo, main branch) ----
GH_TOKEN="__GH_TOKEN__"
GH_OWNER="pratikNexvault"
GH_REPO="camrec-dashboard"
GH_BRANCH="main"
GH_PATH="live_url.txt"

# ---- storage ----
RETENTION_DAYS=14
# 90s segments keep files ~13MB — under Telegram's 20MB download limit,
# so archive playback via /drive/ proxy always works.
SEGMENT_SECONDS=90
BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RECORD_DIR="$BASE_DIR/record/e34a"
LIVE_DIR="$BASE_DIR/live/e34a"
LOG_DIR="$BASE_DIR/logs"
CACHE_DIR="$BASE_DIR/cache"
WEB_DIR="$BASE_DIR/web"

STREAM_URL="rtsp://${CAM_USER}:${CAM_PASS}@${CAM_IP}:${RTSP_PORT}/${RTSP_PATH}"
LIVE_STREAM_URL="rtsp://${CAM_USER}:${CAM_PASS}@${CAM_IP}:${RTSP_PORT}/${RTSP_PATH_SUB}"

# ---- Camera 2: Qubo Smart Bullet (no RTSP; use the phone screen mirror) ----
QUBO_ENABLED="0"
QUBO_IP=""
QUBO_USER="admin"
QUBO_PASS=""
QUBO_RTSP_PORT="554"
QUBO_RTSP_PATH=""
QUBO_HTTP_URL=""

# Qubo screen mirror: Qubo has no RTSP/web stream. If the Qubo app is open on
# THIS phone (screen ON, foreground), qubo-mirror.sh mirrors the display to
# /qubo/live.m3u8 so the TV dashboard shows it as CAM 2.
QUBO_MIRROR_ENABLED="0"
QUBO_MIRROR_BITRATE="2000000"
QUBO_MIRROR_SEG="5"
QUBO_MIRROR_WINDOW="4"

if [ -n "$QUBO_IP" ] && [ -n "$QUBO_RTSP_PATH" ]; then
  QUBO_SOURCE="rtsp://${QUBO_USER}:${QUBO_PASS}@${QUBO_IP}:${QUBO_RTSP_PORT}/${QUBO_RTSP_PATH}"
else
  QUBO_SOURCE="$QUBO_HTTP_URL"
fi
QUBO_LIVE_SOURCE="$QUBO_SOURCE"

QUBO_RECORD_DIR="$BASE_DIR/record/qubo"
QUBO_LIVE_DIR="$BASE_DIR/live/qubo"

# ---- P2P mode (remote box): camera reached through dh-p2p tunnels ----
# dh-p2p is single-client, so we run TWO tunnels:
#   record tunnel -> 127.0.0.1:P2P_RECORD_PORT (main stream, used by record.sh)
#   live tunnel   -> 127.0.0.1:P2P_LIVE_PORT    (sub stream,  used by live.sh)
# Enable on the AWS box: P2P_ENABLED=1 + P2P_SN=<camera serial>
P2P_ENABLED="0"
P2P_SN=""
P2P_RECORD_PORT="1554"
P2P_LIVE_PORT="1555"
P2P_REMOTE_PORT="554"

mkdir -p "$RECORD_DIR" "$LIVE_DIR" "$QUBO_RECORD_DIR" "$QUBO_LIVE_DIR" "$LOG_DIR" "$CACHE_DIR" "$WEB_DIR"
