#!/usr/bin/env bash
# CamRec AWS box setup (Ubuntu / WSL2 on Windows RDP).
# Installs everything, configures auto-start, brings up record+live+tunnel.
# Usage: bash box-setup.sh   (run inside WSL Ubuntu / any Ubuntu)
# Env overrides: INSTALL_DIR (default $HOME/camrec)

set -e

INSTALL_DIR="${INSTALL_DIR:-$HOME/camrec}"
echo "== CamRec box setup -> $INSTALL_DIR =="

echo "== [1/6] installing system packages =="
sudo apt-get update -qq
sudo apt-get install -y -qq ffmpeg python3 python3-pip curl jq cron util-linux procps coreutils net-tools build-essential pkg-config libssl-dev

echo "== [2/6] installing cloudflared =="
if command -v cloudflared >/dev/null 2>&1; then
  echo "cloudflared already installed"
else
  curl -sSL -o /tmp/cloudflared.deb \
    https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64.deb
  sudo dpkg -i /tmp/cloudflared.deb >/dev/null 2>&1 || sudo apt-get install -f -y -qq
  rm -f /tmp/cloudflared.deb
  command -v cloudflared >/dev/null 2>&1 || { echo "cloudflared install FAILED"; exit 1; }
fi

echo "== [3/6] installing Rust/cargo + building dh-p2p =="
if command -v cargo >/dev/null 2>&1; then
  echo "Rust already installed"
else
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
  . "$HOME/.cargo/env"
fi
. "$HOME/.cargo/env"
if [ ! -x "$INSTALL_DIR/dh-p2p/target/release/dh-p2p" ]; then
  echo "Building dh-p2p..."
  mkdir -p "$INSTALL_DIR"
  cd "$INSTALL_DIR"
  if [ ! -d "dh-p2p" ]; then
    git clone https://github.com/hat-wx/dh-p2p.git
  fi
  cd dh-p2p
  cargo build --release
  echo "dh-p2p built at $INSTALL_DIR/dh-p2p/target/release/dh-p2p"
else
  echo "dh-p2p already built"
fi

echo "== [4/6] installing CamRec scripts =="
mkdir -p "$INSTALL_DIR"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$SCRIPT_DIR/httpserver.py" ] && [ "$SCRIPT_DIR" != "$INSTALL_DIR" ]; then
  cp -f "$SCRIPT_DIR"/cam.sh "$SCRIPT_DIR"/supervisor.sh "$SCRIPT_DIR"/record.sh \
        "$SCRIPT_DIR"/live.sh "$SCRIPT_DIR"/sync.sh "$SCRIPT_DIR"/tunnel.sh \
        "$SCRIPT_DIR"/keepalive.sh "$SCRIPT_DIR"/boot.sh "$SCRIPT_DIR"/autodetect.sh \
        "$SCRIPT_DIR"/verify.sh "$SCRIPT_DIR"/fixurl.sh "$SCRIPT_DIR"/qubo-mirror.sh \
        "$SCRIPT_DIR"/push-config.sh "$SCRIPT_DIR"/config.sh \
        "$SCRIPT_DIR"/config.default.sh "$SCRIPT_DIR"/config.example.sh \
        "$SCRIPT_DIR"/httpserver.py "$SCRIPT_DIR"/discover.py "$SCRIPT_DIR"/setconf.py \
        "$INSTALL_DIR/" 2>/dev/null || true
else
  echo "No source scripts found next to this file — expected the server/ folder."
  echo "Clone first:  git clone https://github.com/pratikNexvault/camrec-dashboard"
  echo "then:         cp -r camrec-dashboard/server/* $INSTALL_DIR/"
  exit 1
fi
mkdir -p "$INSTALL_DIR"/{record/e34a,record/qubo,live/e34a,live/qubo,logs/pids,cache/qubo,web}

echo "== [5/6] fixing shebangs + Termux-specific bits for Linux =="
sed -i 's|^#!/data/data/com.termux/files/usr/bin/bash|#!/usr/bin/env bash|' \
  "$INSTALL_DIR"/*.sh 2>/dev/null || true
sed -i 's|setsid crond -f -P >/dev/null 2>&1 &|setsid cron -f \>/dev/null 2>\&1 \&|' \
  "$INSTALL_DIR"/supervisor.sh 2>/dev/null || true
chmod +x "$INSTALL_DIR"/*.sh "$INSTALL_DIR"/*.py

echo "== [6/6] machine bootstrap (GH_TOKEN + P2P) =="
if [ ! -f "$INSTALL_DIR/config.local.sh" ]; then
  cat > "$INSTALL_DIR/config.local.sh" <<'LOCALEOF'
#!/usr/bin/env bash
# CamRec machine bootstrap — the ONLY thing a fresh device needs.
# GH_TOKEN is used to read/write the PRIVATE config repo.
# All camera/telegram settings come from the repo automatically.
GH_TOKEN=__PASTE_YOUR_TOKEN_HERE__
CFG_OWNER="pratikNexvault"
CFG_REPO="camrec-config"
CFG_BRANCH="main"
CFG_FILE="config.sh"
CFG_TTL="30"

# P2P settings for remote box (AWS/WSL) — camera reached via dh-p2p tunnels
# Get these from the Dahua/CP Plus app: Device SN (serial number)
# Enable by setting P2P_ENABLED=1 and P2P_SN=<your_camera_serial>
P2P_ENABLED="1"
P2P_SN="__PASTE_CAMERA_SERIAL_HERE__"
P2P_RECORD_PORT="1554"
P2P_LIVE_PORT="1555"
P2P_REMOTE_PORT="554"
LOCALEOF
  echo "WARNING: edit $INSTALL_DIR/config.local.sh and replace __PASTE_YOUR_TOKEN_HERE__ with the real token."
  echo "WARNING: replace __PASTE_CAMERA_SERIAL_HERE__ with your camera's serial number (from Dahua/CP Plus app)."
fi

echo "== [7/7] crontab (auto-start + keepalive + sync) =="
mkdir -p "$INSTALL_DIR"/logs/pids
CRON_LINES=$(crontab -l 2>/dev/null | grep -v "$INSTALL_DIR" || true)
{
  printf '%s\n' "$CRON_LINES"
  echo "@reboot $INSTALL_DIR/boot.sh >> $INSTALL_DIR/logs/boot.log 2>&1"
  echo "* * * * * $INSTALL_DIR/keepalive.sh"
  echo "* * * * * $INSTALL_DIR/sync.sh e34a"
  echo "*/3 * * * * $INSTALL_DIR/autodetect.sh"
} | crontab -

echo ""
echo "== DONE =="
echo "Next steps:"
echo "  1. Edit $INSTALL_DIR/config.local.sh  -> paste real GH_TOKEN (same as on your phone)"
echo "  2. Edit $INSTALL_DIR/config.local.sh  -> replace __PASTE_CAMERA_SERIAL_HERE__ with camera SN"
echo "  3. Verify camera reachable from here:  timeout 10 ffprobe rtsp://admin:****@<PUBLIC_IP>:5543/<RTSP_PATH>"
echo "  4. Start everything:                   cd $INSTALL_DIR && bash cam.sh start"
echo "  5. Check status:                       bash cam.sh status"
echo ""
echo "Crontab now auto-starts at boot + keeps it alive every minute."
