#!/data/data/com.termux/files/usr/bin/bash
# One-time setup / repair: installs deps, links everything, copies dashboard
# into web/, sets up cron. Run: bash setup.sh
# (Optional) BRANCH/REPO env override for the website source.

set -e
BASE_DIR="$(cd "$(dirname "$0")" && pwd)"

echo "== camrec setup =="
mkdir -p "$BASE_DIR"/{record/e34a,record/qubo,live/e34a,live/qubo,logs/pids,cache/qubo,web}

chmod +x "$BASE_DIR"/*.sh "$BASE_DIR"/*.py 2>/dev/null || true

# Copy website from the git clone if present (dev flow), else fetch from GitHub
WEBSRC="${WEBSRC:-$HOME/camrec-dashboard}"
if [ -d "$WEBSRC" ]; then
  echo "copying dashboard from $WEBSRC -> web/"
  cp -f "$WEBSRC"/index.html "$WEBSRC"/styles.css "$WEBSRC"/app.js "$WEBSRC"/hls.min.js \
    "$WEBSRC"/.nojekyll "$WEBSRC"/live_url.txt "$BASE_DIR/web/" 2>/dev/null || true
else
  echo "fetching dashboard from GitHub Pages source..."
  curl -sL -o "$BASE_DIR/web/index.html" \
    https://raw.githubusercontent.com/pratikNexvault/camrec-dashboard/main/index.html
  curl -sL -o "$BASE_DIR/web/styles.css" \
    https://raw.githubusercontent.com/pratikNexvault/camrec-dashboard/main/styles.css
  curl -sL -o "$BASE_DIR/web/app.js" \
    https://raw.githubusercontent.com/pratikNexvault/camrec-dashboard/main/app.js
  curl -sL -o "$BASE_DIR/web/hls.min.js" \
    https://raw.githubusercontent.com/pratikNexvault/camrec-dashboard/main/hls.min.js
fi

echo "== done. Start with:  $BASE_DIR/cam.sh start  (status: cam.sh status) =="
