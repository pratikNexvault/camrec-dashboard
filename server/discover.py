#!/usr/bin/env python3
"""Fast parallel LAN scanner: find cameras (RTSP/HTTP/MJPEG) on the subnet.

Used by:
  - /api/discover  (dashboard Settings -> "Scan for Camera 2")
  - autodetect.sh  (cron */3 -> auto-configure Qubo when it appears)

Output: JSON to stdout  {"found": [ {ip, port, proto, width, height, codec, user, pass, path, url}, ... ]}
"""
import concurrent.futures
import ipaddress
import json
import os
import socket
import subprocess
import sys
import threading
import time

BASE = os.path.dirname(os.path.abspath(__file__))
CONFIG = os.path.join(BASE, "config.sh")

DEFAULT_SUBNET = "192.168.1.0/24"
CAM_PORT = 5543
SCAN_TIMEOUT = 0.35
FF_TIMEOUT = 5

HTTP_PORTS = [80, 8000, 8080, 8081]
RTSP_PORTS = [554, 8554, 5543]
COMMON_CREDS = [("admin", "admin"), ("admin", ""), ("admin", "12345"), ("admin", "admin123")]
COMMON_PATHS = ["/live/ch00_0", "/live/channel0", "/h264", "/", "/live/main", "/live/sub", "/live/ch0", "/stream"]

_lock = threading.Lock()
_found = []
_seen = set()


def config_value(key):
    try:
        with open(CONFIG) as f:
            for line in f:
                line = line.strip()
                if line.startswith(key + "="):
                    v = line.split("=", 1)[1].strip().strip('"').strip("'")
                    return v
    except OSError:
        pass
    return ""


def probe_rtsp(ip, port, user, passw, path):
    url = "rtsp://{}:{}@{}:{}{}".format(user, passw, ip, port, path)
    cmd = [
        "ffprobe", "-v", "error", "-rtsp_transport", "tcp",
        "-rw_timeout", "3000000",
        "-select_streams", "v:0", "-show_entries",
        "stream=width,height,codec_name", "-of", "json",
        url,
    ]
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=FF_TIMEOUT)
        if r.returncode != 0:
            return None
        d = json.loads(r.stdout or "{}")
        st = (d.get("streams") or [{}])[0]
        return {
            "width": st.get("width"),
            "height": st.get("height"),
            "codec": st.get("codec_name"),
        }
    except Exception:
        return None


def check_rtsp(ip, port):
    for user, passw in COMMON_CREDS:
        for path in COMMON_PATHS:
            info = probe_rtsp(ip, port, user, passw, path)
            if info:
                return {"proto": "rtsp", "user": user, "pass": passw,
                        "path": path, "port": port,
                        "width": info["width"], "height": info["height"],
                        "codec": info["codec"],
                        "url": "rtsp://{}:{}@{}:{}{}".format(user, passw, ip, port, path)}
    return None


def probe_http(ip, port):
    urls = [
        "http://{}:{}/videostream.cgi".format(ip, port),
        "http://{}:{}/video.mjpg".format(ip, port),
        "http://{}:{}/stream.mjpg".format(ip, port),
        "http://{}:{}/video1.mjpg".format(ip, port),
    ]
    for u in urls:
        try:
            cmd = ["ffprobe", "-v", "error", "-rtsp_transport", "tcp",
                   "-rw_timeout", "3000000", "-select_streams", "v:0",
                   "-show_entries", "stream=width,height,codec_name",
                   "-of", "json", u]
            r = subprocess.run(cmd, capture_output=True, text=True, timeout=FF_TIMEOUT)
            if r.returncode == 0:
                d = json.loads(r.stdout or "{}")
                st = (d.get("streams") or [{}])[0]
                if st.get("codec_name") in ("mjpeg", "h264"):
                    return {"proto": "http", "user": "", "pass": "", "path": "/", "port": port,
                            "width": st.get("width"), "height": st.get("height"),
                            "codec": st.get("codec_name"), "url": u}
        except Exception:
            continue
    return None


def scan_host(ip):
    found = []
    # TCP port quick check
    for port in RTSP_PORTS + HTTP_PORTS:
        try:
            with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
                s.settimeout(SCAN_TIMEOUT)
                if s.connect_ex((str(ip), port)) != 0:
                    continue
        except OSError:
            continue
        res = None
        if port in RTSP_PORTS:
            res = check_rtsp(ip, port)
        if not res and port in HTTP_PORTS:
            res = probe_http(ip, port)
        if res:
            res["ip"] = str(ip)
            found.append(res)
            break
    return found


def main():
    subnet = sys.argv[1] if len(sys.argv) > 1 else ""
    if not subnet:
        cam_ip = config_value("CAM_IP")
        try:
            base = ipaddress.ip_address(cam_ip)
            subnet = "{}/24".format(base.network_address if hasattr(base, "network_address") else cam_ip.rsplit(".", 1)[0] + ".0")
        except Exception:
            subnet = DEFAULT_SUBNET
        if "." in subnet and "/" not in subnet:
            subnet = subnet.rsplit(".", 1)[0] + ".0/24"

    hosts = [str(h) for h in ipaddress.ip_network(subnet, strict=False).hosts()]
    start = time.time()
    with concurrent.futures.ThreadPoolExecutor(max_workers=64) as ex:
        for res in ex.map(scan_host, hosts):
            for it in res:
                key = (it["ip"], it["port"])
                with _lock:
                    if key in _seen:
                        continue
                    _seen.add(key)
                    _found.append(it)
    print(json.dumps({"found": _found, "scan_ms": int((time.time() - start) * 1000)}))


if __name__ == "__main__":
    main()
