#!/data/data/com.termux/files/usr/bin/bash
# Autodetect: run every 3 minutes from cron. When the Qubo camera appears on
# the LAN, configure it as Camera 2 and start its services automatically.

. "$(dirname "$0")/config.sh"

BASE_DIR="$(dirname "$0")"
ALOG="$LOG_DIR/autodetect.log"
log() { echo "$(date '+%F %T') $*" >> "$ALOG"; }

exec 9>"$LOG_DIR/autodetect.lock"
flock -n 9 || exit 0

# Already configured and running -> nothing to do
if [ "$QUBO_ENABLED" = "1" ] && [ -n "$QUBO_IP" ]; then
  exit 0
fi

# Skip if camera 1 is not reachable (box off-LAN, camera 2 can't be either)
if ! timeout 3 bash -c "echo > /dev/tcp/$CAM_IP/$RTSP_PORT" 2>/dev/null; then
  exit 0
fi

SCAN=$(timeout 120 python3 "$BASE_DIR/discover.py" 2>/dev/null) || SCAN=""
FOUND=$(printf '%s' "$SCAN" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin or '{}')
except Exception:
    d = {}
out = []
for f in d.get('found', []):
    if f.get('ip') != '$CAM_IP':
        out.append(f)
print(json.dumps(out))
" 2>/dev/null)

if [ -z "$FOUND" ] || [ "$FOUND" = "[]" ]; then
  exit 0
fi

# Pick the first non-CP camera found
printf '%s' "$FOUND" | python3 -c "
import sys, json, subprocess, os
fs = json.load(sys.stdin)
f = fs[0]
ip = f.get('ip', '')
port = f.get('port', 554)
path = f.get('path', '')
proto = f.get('proto', 'rtsp')
user = f.get('user', 'admin')
passw = f.get('pass', '')
base = os.path.dirname(os.path.abspath('$BASE_DIR/setconf.py'))
def sc(k, v):
    subprocess.run(['python3', os.path.join(base, 'setconf.py'), k, str(v)], check=False)
sc('QUBO_ENABLED', '1')
sc('QUBO_IP', ip)
sc('QUBO_USER', user)
sc('QUBO_PASS', passw)
if proto == 'http':
    sc('QUBO_RTSP_PORT', '554')
    sc('QUBO_RTSP_PATH', '')
    sc('QUBO_HTTP_URL', f.get('url', 'http://%s:%s/' % (ip, port)))
else:
    sc('QUBO_RTSP_PORT', str(port))
    sc('QUBO_RTSP_PATH', path)
    sc('QUBO_HTTP_URL', '')
print('Qubo configured: %s:%s proto=%s path=%s' % (ip, port, proto, path))
" >> "$ALOG" 2>&1

# Start qubo services
if [ "$QUBO_ENABLED" = "1" ] && [ -n "$QUBO_IP" ]; then
  "$BASE_DIR/cam.sh" start_qubo >> "$ALOG" 2>&1
  log "autodetect: configured + started Qubo services"
fi
