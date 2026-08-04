#!/usr/bin/env python3
"""CamRec Security - control + media server (port 8090).

Serves the dashboard + live HLS + recordings + Telegram proxies + all APIs
for the new repo (pratikNexvault/camrec-dashboard).

Routes:
  /, /index.html, /styles.css, /app.js, /hls.min.js ...  -> dashboard from web/
  /live.m3u8, /seg_*.ts, /snapshot.jpg                    -> cam1 live HLS
  /qubo/live.m3u8, /qubo/seg_*.ts, /qubo/snapshot.jpg     -> cam2 live HLS
  /record/NAME.mp4, /qubo/record/NAME.mp4                 -> local recordings
  /drive/NAME.mp4,  /qubo/drive/NAME.mp4                  -> Telegram archive proxy (cached)
  /drive.json                                             -> archive index
  /api/status /api/start /api/stop /api/sync /api/logs
  /api/discover /api/cam2 (GET/POST) /api/settings
  /api/list /api/list2
"""
import http.server
import json
import os
import subprocess
import sys
import threading
import time
import urllib.request
import urllib.error

BASE = os.path.dirname(os.path.abspath(__file__))
WEB_DIR = os.path.join(BASE, "web")
LIVE_DIR = os.path.join(BASE, "live", "e34a")
RECORD_DIR = os.path.join(BASE, "record", "e34a")
QUBO_LIVE_DIR = os.path.join(BASE, "live", "qubo")
QUBO_RECORD_DIR = os.path.join(BASE, "record", "qubo")
CACHE_DIR = os.path.join(BASE, "cache")
LOG_DIR = os.path.join(BASE, "logs")
PIDS_DIR = os.path.join(LOG_DIR, "pids")
CONFIG = os.path.join(LOG_DIR, "config.cache.sh")
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8090
CACHE_MAX_MB = 4096

CTYPES = {
    ".m3u8": "application/vnd.apple.mpegurl",
    ".ts": "video/mp2t",
    ".m4s": "video/mp4",
    ".mp4": "video/mp4",
    ".json": "application/json",
    ".txt": "text/plain",
    ".html": "text/html",
    ".css": "text/css",
    ".js": "application/javascript",
    ".jpg": "image/jpeg",
    ".png": "image/png",
    ".ico": "image/x-icon",
    ".svg": "image/svg+xml",
}

_config_cache = {"t": 0, "d": {}}
_config_lock = threading.Lock()
_tg_cache = {"t": 0, "ok": False}


def read_config():
    now = time.time()
    with _config_lock:
        if now - _config_cache["t"] < 1.0:
            return _config_cache["d"]
    d = {}
    try:
        with open(CONFIG) as f:
            for line in f:
                line = line.strip()
                if "=" in line and not line.startswith("#"):
                    k, _, v = line.partition("=")
                    d[k.strip()] = v.strip().strip('"').strip("'")
    except OSError:
        pass
    with _config_lock:
        _config_cache["t"] = now
        _config_cache["d"] = d
    return d


def set_config(key, value):
    value = str(value)
    with _config_lock:
        try:
            with open(CONFIG) as f:
                lines = f.readlines()
        except OSError:
            lines = []
        found = False
        for i, ln in enumerate(lines):
            if ln.startswith(key + "="):
                lines[i] = '{}="{}"\n'.format(key, value.replace("\\", "\\\\").replace('"', '\\"'))
                found = True
                break
        if not found:
            lines.append('{}="{}"\n'.format(key, value.replace("\\", "\\\\").replace('"', '\\"')))
        with open(CONFIG, "w") as f:
            f.writelines(lines)
        _config_cache["t"] = 0


def push_config():
    """Push the cached config back to the private repo (async, best-effort)."""
    script = os.path.join(BASE, "push-config.sh")
    if os.path.isfile(script):
        try:
            subprocess.Popen(["bash", script],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                             start_new_session=True)
        except Exception:
            pass


def qubo_configured(cfg):
    if cfg.get("QUBO_MIRROR_ENABLED") == "1":
        return True
    return cfg.get("QUBO_ENABLED") == "1" and bool(cfg.get("QUBO_IP"))


def telegram_ok():
    cfg = read_config()
    token = cfg.get("TG_TOKEN", "")
    if not token or token == "__BOT_TOKEN__":
        return False
    now = time.time()
    if now - _tg_cache["t"] < 300:
        return _tg_cache["ok"]
    ok = False
    try:
        with urllib.request.urlopen(
                "https://api.telegram.org/bot{}/getMe".format(token), timeout=8) as r:
            ok = json.loads(r.read().decode()).get("ok") is True
    except Exception:
        ok = False
    _tg_cache.update({"t": now, "ok": ok})
    return ok


def live_url():
    try:
        with open(os.path.join(LOG_DIR, "live_url.txt")) as f:
            return f.read().strip()
    except OSError:
        return ""


def build_stream_url(cfg, sub=False):
    try:
        path = cfg.get("RTSP_PATH_SUB" if sub else "RTSP_PATH", "")
        return "rtsp://{}:{}@{}:{}/{}".format(
            cfg.get("CAM_USER", ""), cfg.get("CAM_PASS", ""),
            cfg.get("CAM_IP", ""), cfg.get("RTSP_PORT", ""), path)
    except Exception:
        return ""


def disk_free_mb():
    import shutil
    try:
        return int(shutil.disk_usage(RECORD_DIR).free / (1024 * 1024))
    except OSError:
        return 0


def service_up(name):
    p = os.path.join(PIDS_DIR, name + ".pid")
    try:
        with open(p) as f:
            pid = int(f.read().strip())
        os.kill(pid, 0)
        return True
    except Exception:
        return False


def listing(directory):
    items = []
    try:
        for name in sorted(os.listdir(directory), reverse=True):
            p = os.path.join(directory, name)
            if os.path.isfile(p) and not name.endswith((".tmp", ".part")):
                items.append({
                    "name": name,
                    "size": os.path.getsize(p),
                    "time": time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(os.path.getmtime(p))),
                })
    except OSError:
        pass
    return items


def drive_listing(drive_json):
    try:
        with open(drive_json, "r", encoding="utf-8") as f:
            data = json.load(f)
        out = []
        for it in data:
            name = it.get("name", "")
            if name.endswith(".mp4"):
                out.append({
                    "name": name,
                    "size": it.get("size", 0),
                    "time": (it.get("time", "") or "")[:19].replace("T", " "),
                })
        return out
    except Exception:
        return []


def drive_path_for(drive_json, name):
    try:
        with open(drive_json, "r", encoding="utf-8") as f:
            for it in json.load(f):
                if it.get("name") == name:
                    return it.get("path", "")
    except Exception:
        pass
    return ""


def prune_cache(cache_dir):
    try:
        files = []
        total = 0
        for name in os.listdir(cache_dir):
            p = os.path.join(cache_dir, name)
            if os.path.isfile(p):
                sz = os.path.getsize(p)
                files.append((os.path.getmtime(p), name, sz))
                total += sz
        if total > CACHE_MAX_MB * 1024 * 1024:
            files.sort()
            for _, name, sz in files:
                if total <= CACHE_MAX_MB * 1024 * 1024:
                    break
                try:
                    os.remove(os.path.join(cache_dir, name))
                    total -= sz
                except OSError:
                    pass
    except OSError:
        pass


def run_control(script, args, timeout=25):
    cmd = [script] + args
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        return {"success": r.returncode == 0,
                "message": (r.stdout or r.stderr).strip()[:300],
                "output": r.stdout.strip()[:2000],
                "timestamp": time.strftime("%Y-%m-%d %H:%M:%S")}
    except subprocess.TimeoutExpired:
        return {"success": False, "message": "command timed out",
                "output": "", "timestamp": time.strftime("%Y-%m-%d %H:%M:%S")}
    except Exception as e:
        return {"success": False, "message": "Error: {}".format(e),
                "output": "", "timestamp": time.strftime("%Y-%m-%d %H:%M:%S")}


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass

    def end_headers(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def guess_type(self, path):
        return CTYPES.get(os.path.splitext(path)[1], "application/octet-stream")

    def _safe(self, base, rel):
        full = os.path.realpath(os.path.join(base, rel.lstrip("/")))
        if not full.startswith(os.path.realpath(base)):
            return None
        return full

    def _send_json(self, obj, status=200):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _serve_file(self, base, rel):
        fs = self._safe(base, rel)
        if not fs or not os.path.isfile(fs):
            self.send_error(404)
            return
        if os.path.splitext(fs)[1] == ".mp4":
            self._serve_range(fs, os.path.basename(fs))
            return
        size = os.path.getsize(fs)
        self.send_response(200)
        self.send_header("Content-Type", self.guess_type(fs))
        self.send_header("Content-Length", str(size))
        self.send_header("Accept-Ranges", "bytes")
        self.end_headers()
        try:
            with open(fs, "rb") as f:
                while True:
                    chunk = f.read(65536)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _serve_range(self, fs, name):
        size = os.path.getsize(fs)
        start, end = 0, size - 1
        rng = self.headers.get("Range")
        status = 200
        if rng and rng.startswith("bytes="):
            spec = rng[6:].split(",", 1)[0].strip()
            try:
                if spec.startswith("-"):
                    start = size - int(spec)
                    if start < 0:
                        start = 0
                elif "-" in spec:
                    a, b = spec.split("-", 1)
                    start = int(a) if a else 0
                    if b:
                        end = min(int(b), size - 1)
                if start > end or start >= size:
                    self.send_response(416)
                    self.send_header("Content-Range", "bytes */%d" % size)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                status = 206
            except ValueError:
                pass
        length = end - start + 1
        self.send_response(status)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Content-Length", str(length))
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Disposition", 'inline; filename="%s"' % name)
        if status == 206:
            self.send_header("Content-Range", "bytes %d-%d/%d" % (start, end, size))
        self.end_headers()
        try:
            with open(fs, "rb") as f:
                f.seek(start)
                remaining = length
                while remaining > 0:
                    chunk = f.read(min(65536, remaining))
                    if not chunk:
                        break
                    try:
                        self.wfile.write(chunk)
                    except (BrokenPipeError, ConnectionResetError):
                        break
                    remaining -= len(chunk)
        except OSError:
            pass

    def _proxy_drive(self, rel):
        name = os.path.basename(rel)
        cam_prefix = rel.startswith("/qubo/")
        cfg = read_config()
        if cam_prefix:
            drive_json = os.path.join(QUBO_LIVE_DIR, "drive.json")
            cache_dir = os.path.join(CACHE_DIR, "qubo")
        else:
            drive_json = os.path.join(LIVE_DIR, "drive.json")
            cache_dir = CACHE_DIR
        token = cfg.get("TG_TOKEN", "")
        fp = drive_path_for(drive_json, name)
        if not fp or not token:
            self.send_error(404)
            return
        cache = os.path.join(cache_dir, name)
        if not os.path.isfile(cache) or os.path.getsize(cache) < 1000:
            url = "https://api.telegram.org/file/bot" + token + "/" + fp
            try:
                req = urllib.request.Request(url, headers={"User-Agent": "camrec"})
                with urllib.request.urlopen(req, timeout=120) as resp:
                    tmp = cache + ".part"
                    with open(tmp, "wb") as out:
                        while True:
                            chunk = resp.read(65536)
                            if not chunk:
                                break
                            out.write(chunk)
                    os.replace(tmp, cache)
            except Exception:
                try:
                    os.remove(cache + ".part")
                except OSError:
                    pass
                try:
                    self.send_error(502)
                except Exception:
                    pass
                return
        prune_cache(cache_dir)
        self._serve_range(cache, name)

    # ---------------- API ----------------

    def _api_status(self):
        cfg = read_config()
        sv = {
            "record": service_up("record"),
            "live": service_up("live"),
            "server": service_up("httpserver"),
            "tunnel": service_up("tunnel"),
            "record_qubo": service_up("record_qubo"),
            "live_qubo": service_up("live_qubo"),
            "qubo_mirror": service_up("qubo_mirror"),
        }
        data = {
            "ok": True,
            "services": sv,
            "qubo_configured": qubo_configured(cfg),
            "live_url": live_url(),
            "disk_free_mb": disk_free_mb(),
            "telegram_ok": telegram_ok(),
            "repo": "{}/{}".format(cfg.get("GH_OWNER", ""), cfg.get("GH_REPO", "")),
            "last_sync": "",
            "time": time.strftime("%Y-%m-%d %H:%M:%S"),
        }
        djson = os.path.join(LIVE_DIR, "drive.json")
        archive_count = 0
        if os.path.isfile(djson):
            data["last_sync"] = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(os.path.getmtime(djson)))
            try:
                archive_count = len(json.load(open(djson, encoding="utf-8")))
            except Exception:
                archive_count = 0
        data["archive_count"] = archive_count
        self._send_json(data)

    def _api_start(self):
        res = run_control(os.path.join(BASE, "cam.sh"), ["start"], timeout=40)
        self._send_json(res)

    def _api_stop(self):
        res = run_control(os.path.join(BASE, "cam.sh"), ["stop"], timeout=40)
        self._send_json(res)

    def _api_sync(self):
        cfg = read_config()
        procs = [["bash", os.path.join(BASE, "sync.sh"), "e34a"]]
        if qubo_configured(cfg):
            procs.append(["bash", os.path.join(BASE, "sync.sh"), "qubo"])
        for p in procs:
            subprocess.Popen(p, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                             start_new_session=True)
        self._send_json({"success": True, "message": "Sync started in background"})

    def _api_logs(self):
        name = self.path.split("log=", 1)[1].split("&")[0] if "log=" in self.path else "record"
        whitelist = ["record", "record_qubo", "live", "live_qubo", "tunnel",
                     "sync", "sync_qubo", "keepalive", "autodetect", "cloudflared",
                     "mirror", "verify", "fixurl", "config", "boot"]
        if name not in whitelist:
            self._send_json({"log": []})
            return
        p = os.path.join(LOG_DIR, name + ".log")
        try:
            with open(p, "r", errors="replace") as f:
                lines = f.read().splitlines()[-200:]
        except OSError:
            lines = []
        self._send_json({"log": lines})

    def _api_discover(self):
        try:
            r = subprocess.run(["python3", os.path.join(BASE, "discover.py")],
                               capture_output=True, text=True, timeout=90)
            data = json.loads(r.stdout or "{}")
        except Exception as e:
            data = {"found": [], "error": str(e)}
        self._send_json(data)

    def _api_cam2_get(self):
        cfg = read_config()
        self._send_json({
            "enabled": cfg.get("QUBO_ENABLED") == "1",
            "name": "QUBO",
            "ip": cfg.get("QUBO_IP", ""),
            "port": cfg.get("QUBO_RTSP_PORT", "554"),
            "user": cfg.get("QUBO_USER", "admin"),
            "path": cfg.get("QUBO_RTSP_PATH", ""),
            "http": cfg.get("QUBO_HTTP_URL", ""),
            "mirror_enabled": cfg.get("QUBO_MIRROR_ENABLED") == "1",
            "mirror": service_up("qubo_mirror"),
            "mirror_crop": cfg.get("QUBO_MIRROR_CROP", ""),
            "mirror_scale": cfg.get("QUBO_MIRROR_SCALE", "480"),
        })

    def _api_cam2_post(self):
        try:
            n = int(self.headers.get("Content-Length", 0))
            body = json.loads(self.rfile.read(n).decode() or "{}")
        except Exception:
            body = {}
        enabled = "1" if body.get("enabled") else "0"
        mirror = "1" if body.get("mirror_enabled") else "0"
        set_config("QUBO_ENABLED", enabled)
        set_config("QUBO_MIRROR_ENABLED", mirror)
        set_config("QUBO_MIRROR_CROP", body.get("mirror_crop", "").strip())
        if body.get("mirror_scale"):
            set_config("QUBO_MIRROR_SCALE", str(body.get("mirror_scale")).strip())
        set_config("QUBO_IP", body.get("ip", "").strip())
        set_config("QUBO_USER", body.get("user", "admin"))
        set_config("QUBO_RTSP_PORT", body.get("port", "554"))
        set_config("QUBO_RTSP_PATH", body.get("path", "").strip())
        set_config("QUBO_HTTP_URL", body.get("http", "").strip())
        if body.get("pass"):
            set_config("QUBO_PASS", body.get("pass"))
        # start whichever cam2 mode is active
        if mirror == "1":
            subprocess.Popen(["bash", os.path.join(BASE, "cam.sh"), "start_mirror"],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                             start_new_session=True)
        elif enabled == "1" and body.get("ip"):
            subprocess.Popen(["bash", os.path.join(BASE, "cam.sh"), "start_qubo"],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                             start_new_session=True)
        push_config()
        self._send_json({"success": True, "message": "Camera 2 saved"})


    def _api_cam1_get(self):
        cfg = read_config()
        self._send_json({
            "name": cfg.get("CAM_NAME", "CAM 1"),
            "ip": cfg.get("CAM_IP", ""),
            "port": cfg.get("RTSP_PORT", "5543"),
            "user": cfg.get("CAM_USER", "admin"),
            "path": cfg.get("RTSP_PATH", ""),
            "path_sub": cfg.get("RTSP_PATH_SUB", ""),
            "stream_url": build_stream_url(cfg),
        })

    def _api_cam1_post(self):
        try:
            n = int(self.headers.get("Content-Length", 0))
            body = json.loads(self.rfile.read(n).decode() or "{}")
        except Exception:
            body = {}
        ip = body.get("ip", "").strip()
        path = body.get("path", "").strip()
        if not ip:
            self._send_json({"success": False, "message": "IP chahiye!"})
            return
        if ip and ip != read_config().get("CAM_IP"):
            set_config("CAM_IP", ip)
        if body.get("port", "").strip():
            set_config("RTSP_PORT", body.get("port").strip())
        if body.get("user", "").strip():
            set_config("CAM_USER", body.get("user").strip())
        if body.get("pass"):
            set_config("CAM_PASS", body.get("pass"))
        if path:
            set_config("RTSP_PATH", path)
            if path.endswith("channel0"):
                set_config("RTSP_PATH_SUB", path[:-1] + "1")
            elif path.endswith("channel1"):
                set_config("RTSP_PATH_SUB", path)
        elif body.get("path_sub", "").strip():
            set_config("RTSP_PATH_SUB", body.get("path_sub").strip())
        push_config()
        subprocess.Popen(["bash", os.path.join(BASE, "cam.sh"), "restart-cam1"],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         start_new_session=True)
        self._send_json({"success": True, "message": "Camera 1 saved + synced to repo"})

    def _api_settings(self):
        cfg = read_config()
        self._send_json({
            "live_url": live_url(),
            "repo": "{}/{}".format(cfg.get("GH_OWNER", ""), cfg.get("GH_REPO", "")),
            "cfg_repo": "{}/{}".format(cfg.get("CFG_OWNER", "") or "pratikNexvault",
                                       cfg.get("CFG_REPO", "") or "camrec-config"),
            "telegram_chat": cfg.get("TG_CHAT", ""),
            "telegram_ok": telegram_ok(),
            "cam1": {
                "name": cfg.get("CAM_NAME", "CAM 1"),
                "ip": cfg.get("CAM_IP", ""),
                "port": cfg.get("RTSP_PORT", "5543"),
                "path": cfg.get("RTSP_PATH", ""),
                "path_sub": cfg.get("RTSP_PATH_SUB", ""),
                "stream_url": build_stream_url(cfg),
            },
        })

    def _api_list(self, cam):
        if cam == "qubo":
            data = {"camera": "qubo",
                    "recordings": listing(QUBO_RECORD_DIR),
                    "drive": drive_listing(os.path.join(QUBO_LIVE_DIR, "drive.json"))}
        else:
            data = {"camera": "e34a",
                    "recordings": listing(RECORD_DIR),
                    "drive": drive_listing(os.path.join(LIVE_DIR, "drive.json"))}
        self._send_json(data)

    def _api_list2(self):
        data = {
            "e34a": {"recordings": listing(RECORD_DIR),
                     "drive": drive_listing(os.path.join(LIVE_DIR, "drive.json"))},
            "qubo": {"recordings": listing(QUBO_RECORD_DIR),
                     "drive": drive_listing(os.path.join(QUBO_LIVE_DIR, "drive.json"))},
        }
        self._send_json(data)

    def do_GET(self):
        path = self.path.split("?", 1)[0]

        if path in ("/api/status", "/api/status/"):
            return self._api_status()
        if path in ("/api/start", "/api/start/"):
            return self._api_start()
        if path in ("/api/stop", "/api/stop/"):
            return self._api_stop()
        if path in ("/api/sync", "/api/sync/"):
            return self._api_sync()
        if path in ("/api/list", "/api/list/"):
            return self._api_list("e34a")
        if path in ("/api/list2", "/api/list2/"):
            return self._api_list2()
        if path in ("/api/settings", "/api/settings/"):
            return self._api_settings()
        if path in ("/api/cam2", "/api/cam2/"):
            return self._api_cam2_get()
        if path in ("/api/cam1", "/api/cam1/"):
            return self._api_cam1_get()
        if path in ("/api/discover", "/api/discover/"):
            return self._api_discover()
        if path.startswith("/api/logs"):
            return self._api_logs()

        if path == "/" or path == "/index.html":
            return self._serve_file(WEB_DIR, "index.html")

        if path.startswith("/api/"):
            return self._send_json({"error": "not found"}, 404)

        # static web files
        if not path.startswith(("/live", "/seg_", "/qubo", "/record", "/drive", "/snapshot")):
            fs = self._safe(WEB_DIR, path)
            if fs and os.path.isfile(fs):
                return self._serve_file(WEB_DIR, path)

        if path.startswith("/qubo/"):
            rel = path[len("/qubo"):]
            if rel.startswith("/record/"):
                return self._serve_file(QUBO_RECORD_DIR, rel[len("/record"):])
            if rel.startswith("/drive/"):
                return self._proxy_drive(rel)
            if rel.startswith("/snapshot"):
                return self._serve_file(QUBO_LIVE_DIR, "snapshot.jpg")
            return self._serve_file(QUBO_LIVE_DIR, rel)

        if path.startswith("/record/"):
            return self._serve_file(RECORD_DIR, path[len("/record"):])
        if path.startswith("/drive/"):
            return self._proxy_drive(path)
        if path.startswith("/snapshot"):
            return self._serve_file(LIVE_DIR, "snapshot.jpg")

        return self._serve_file(LIVE_DIR, path)

    def do_HEAD(self):
        path = self.path.split("?", 1)[0]
        if path.startswith("/qubo/"):
            base_dir = QUBO_LIVE_DIR if not path.startswith("/qubo/record/") else QUBO_RECORD_DIR
            rel = path[len("/qubo"):]
        elif path.startswith("/record/"):
            base_dir, rel = RECORD_DIR, path[len("/record"):]
        elif path.startswith("/live/"):
            base_dir, rel = LIVE_DIR, path[len("/live"):]
        else:
            base_dir, rel = WEB_DIR, path.lstrip("/")
        fs = self._safe(base_dir, rel)
        if fs and os.path.isfile(fs):
            self.send_response(200)
            self.send_header("Content-Type", self.guess_type(fs))
            self.send_header("Content-Length", str(os.path.getsize(fs)))
            self.end_headers()
        else:
            self.send_error(404)

    def do_POST(self):
        path = self.path.split("?", 1)[0]
        if path in ("/api/start", "/api/start/"):
            return self._api_start()
        if path in ("/api/stop", "/api/stop/"):
            return self._api_stop()
        if path in ("/api/sync", "/api/sync/"):
            return self._api_sync()
        if path in ("/api/cam2", "/api/cam2/"):
            return self._api_cam2_post()
        if path in ("/api/cam1", "/api/cam1/"):
            return self._api_cam1_post()
        self._send_json({"error": "not found"}, 404)


if __name__ == "__main__":
    for d in (WEB_DIR, LIVE_DIR, RECORD_DIR, QUBO_LIVE_DIR, QUBO_RECORD_DIR,
              CACHE_DIR, os.path.join(CACHE_DIR, "qubo"), LOG_DIR, PIDS_DIR):
        os.makedirs(d, exist_ok=True)
    prune_cache(CACHE_DIR)
    prune_cache(os.path.join(CACHE_DIR, "qubo"))
    srv = http.server.ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    print("camrec server on 0.0.0.0:{} web={}".format(PORT, WEB_DIR), flush=True)
    srv.serve_forever()
