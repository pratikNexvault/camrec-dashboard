/* ============================================================
   CAMREC SECURITY — dashboard app
   - auto-discovers the live server (tunnel) URL
   - auto-starts all services on page load (background)
   - auto-rotates URL when the cloudflare tunnel changes
   ============================================================ */
(function () {
  "use strict";

  var RAW_URL = "https://raw.githubusercontent.com/pratikNexvault/camrec-dashboard/main/live_url.txt";
  var POLL_MS = 8000;
  var URL_REFRESH_MS = 20000;
  var SNAP_MS = 2000;

  var base = null;          // current API base (tunnel or same-origin)
  var direct = false;       // true when served straight from the camrec box
  var knownUrl = "";        // last known tunnel url
  var status = null;
  var settings = {};
  var hlsInstances = {};
  var snapTimers = {};
  var stallTimers = {};
  var stallTick = {};
  var camStarted = {};
  var lastAttempt = {};
  var currentView = "live";
  var currentRec = "e34a";
  var currentLog = "record";
  var logTimer = null;
  var statusTimer = null;
  var urlTimer = null;
  var clockTimer = null;

  var $ = function (id) { return document.getElementById(id); };

  var cams = {
    cam1: {
      id: "e34a", name: "CP PLUS", panel: "panel-cam1",
      video: "v1", label: "label-cam1", ts: "ts1", off: "off1",
      url: function () { return base + "/live.m3u8"; },
      snap: function () { return base + "/snapshot.jpg?t=" + Date.now(); },
      configured: function () { return true; }
    },
    cam2: {
      id: "qubo", name: "QUBO", panel: "panel-cam2",
      video: "v2", label: "label-cam2", ts: "ts2", off: "off2",
      url: function () { return base + "/qubo/live.m3u8"; },
      snap: function () { return base + "/qubo/snapshot.jpg?t=" + Date.now(); },
      configured: function () { return !!(status && status.qubo_configured); }
    }
  };

  function toast(msg, type, ms) {
    var t = $("toast");
    t.textContent = msg;
    t.className = "toast show " + (type || "");
    clearTimeout(t._h);
    t._h = setTimeout(function () { t.className = "toast"; }, ms || 3500);
  }

  function el(tag, cls, html) {
    var e = document.createElement(tag);
    if (cls) e.className = cls;
    if (html !== undefined) e.innerHTML = html;
    return e;
  }

  function fmtBytes(n) {
    if (!n) return "0 B";
    var u = ["B", "KB", "MB", "GB"], i = 0;
    while (n >= 1024 && i < u.length - 1) { n /= 1024; i++; }
    return n.toFixed(n >= 100 ? 0 : 1) + " " + u[i];
  }

  function fmtDate(t) {
    var d = new Date(t.replace(" ", "T") + (t.indexOf("T") < 0 ? "" : ""));
    if (isNaN(d)) return t;
    return d.toLocaleString("en-IN", { day: "2-digit", month: "short", hour: "2-digit", minute: "2-digit" });
  }

  /* ---------------- API helpers ---------------- */

  function api(path, opts) {
    if (!base) return Promise.reject("no base");
    var o = opts || {};
    var init = { method: o.method || "GET", cache: "no-store", headers: {} };
    if (o.body) {
      init.headers["Content-Type"] = "application/json";
      init.body = JSON.stringify(o.body);
    }
    return fetch(base + path, init).then(function (r) {
      if (!r.ok) throw new Error("HTTP " + r.status);
      return r.json();
    });
  }

  function detectBase() {
    // 1) served directly from the camrec box?
    return fetch("./api/status", { cache: "no-store" }).then(function (r) {
      if (r.ok) {
        direct = true;
        base = window.location.origin;
        return true;
      }
      throw new Error("not direct");
    }).catch(function () {
      // 2) read the current tunnel URL from GitHub raw
      return fetch(RAW_URL, { cache: "no-store" }).then(function (r) {
        if (!r.ok) throw new Error("raw " + r.status);
        return r.text();
      }).then(function (txt) {
        var m = txt.trim().split(/\s+/)[0];
        if (!/^https?:\/\/\S+/.test(m)) throw new Error("bad url");
        base = m.replace(/\/+$/, "");
        knownUrl = base;
        return true;
      });
    });
  }

  /* ---------------- status / auto-start ---------------- */

  function refreshStatus() {
    if (!base) return Promise.resolve();
    return api("/api/status").then(function (s) {
      status = s;
      renderChips();
      renderCamState();
      if (!direct && s.live_url && s.live_url !== knownUrl) {
        knownUrl = s.live_url;
        onUrlChanged(s.live_url);
      }
      var sv = s.services || {};
      var allUp = sv.record && sv.live && sv.server && sv.tunnel;
      var banner = $("start-banner");
      if (allUp) {
        banner.classList.add("hidden");
      } else {
        banner.classList.remove("hidden");
        $("banner-text").textContent = "Services starting / recovering… (record " +
          (sv.record ? "✓" : "✗") + " · live " + (sv.live ? "✓" : "✗") +
          " · tunnel " + (sv.tunnel ? "✓" : "✗") + ")";
      }
      return s;
    }).catch(function (e) {
      renderChipsOffline();
      return null;
    });
  }

  var starting = false;      // guard: don't spam /api/start
  var startRetries = 0;      // retry count when server is unreachable
  var lastStartAt = 0;       // cooldown: don't re-POST /api/start too often
  var START_COOLDOWN_MS = 20000;

  function allUp(s) {
    var sv = (s && s.services) || {};
    return !!(sv.record && sv.live && sv.server && sv.tunnel);
  }

  // Called on every poll. Keeps trying until every service is up.
  function autoStart() {
    if (!base || starting) return;
    return refreshStatus().then(function (s) {
      if (!s) {
        // Server not reachable yet — it may have been off. Retry, it will
        // succeed once the device serving /api/start is up.
        if (startRetries++ < 6) {
          $("start-banner").classList.remove("hidden");
          $("banner-text").textContent = "Looking for camera server… (retry " + startRetries + "/6)";
          setTimeout(autoStart, 5000);
        } else {
          $("banner-text").textContent = "Camera server offline. Open this page again once it is on.";
          startRetries = 0;
        }
        return;
      }
      startRetries = 0;
      if (allUp(s)) return;
      if (Date.now() - lastStartAt < START_COOLDOWN_MS) return;   // still starting up
      starting = true;
      lastStartAt = Date.now();
      $("start-banner").classList.remove("hidden");
      $("banner-text").textContent = "Auto-starting all services in background…";
      toast("Auto-starting services…", "");
      return api("/api/start", { method: "POST" }).then(function () {
        setTimeout(function () { starting = false; refreshStatus(); }, 5000);
      }).catch(function () {
        starting = false;
        setTimeout(autoStart, 5000);
      });
    });
  }

  /* ---------------- UI chips ---------------- */

  function chip(id, state, txt) {
    var c = $(id);
    c.textContent = txt;
    c.className = "chip " + state;
  }

  function renderChips() {
    if (!status) return;
    var sv = status.services || {};
    chip("chip-rec", sv.record ? "on" : "off", (sv.record ? "● REC" : "○ REC STOPPED"));
    chip("chip-live", sv.live ? "on" : "off", (sv.live ? "● LIVE" : "○ LIVE OFF"));
    chip("chip-tunnel", sv.tunnel ? "on" : "off", (sv.tunnel ? "● TUNNEL" : "○ TUNNEL OFF"));
    var disk = status.disk_free_mb;
    chip("chip-disk", disk > 3000 ? "on" : disk > 800 ? "warn" : "off", "LOCAL DISK " + fmtBytes(disk * 1048576) + " (buffer)");
    var tg = status.telegram_ok ? "on" : "off";
    chip("chip-tg", tg, status.telegram_ok ? "● CLOUD ∞ (" + (status.archive_count || 0) + " clips)" : "○ CLOUD ✗");
  }

  function renderChipsOffline() {
    chip("chip-rec", "off", "● REC ?");
    chip("chip-live", "off", "● LIVE ?");
    chip("chip-tunnel", "off", "○ TUNNEL ?");
  }

  /* ---------------- camera panels ---------------- */

  function camEl(c, id) { return $(c[id]); }

  function destroyCam(cid) {
    if (hlsInstances[cid]) { try { hlsInstances[cid].destroy(); } catch (e) { } hlsInstances[cid] = null; }
    if (snapTimers[cid]) { clearInterval(snapTimers[cid]); snapTimers[cid] = null; }
    if (stallTimers[cid]) { clearInterval(stallTimers[cid]); stallTimers[cid] = null; }
    camStarted[cid] = false;
    var v = $(cams[cid].video);
    v.removeAttribute("src");
    v.load();
    var img = $(cams[cid].panel).querySelector("img.fallback");
    if (img) img.remove();
  }

  function markOnline(cid) {
    var c = cams[cid];
    $(c.panel).classList.add("online");
    var b = $(c.panel).querySelector(".cam-badge");
    b.classList.add("on");
    if (status && ((cid === "cam1" && status.services.record) || (cid === "cam2" && status.services.record_qubo))) {
      $(c.panel).classList.add("rec");
    } else {
      $(c.panel).classList.remove("rec");
    }
  }

  function startSnapshot(cid) {
    var c = cams[cid];
    var panel = $(c.panel);
    if (snapTimers[cid]) return;
    var img = panel.querySelector("img.fallback");
    if (!img) {
      img = document.createElement("img");
      img.className = "fallback";
      img.style.cssText = "position:absolute;inset:0;width:100%;height:100%;object-fit:cover;z-index:1;";
      img.onload = function () { markOnline(cid); };
      panel.insertBefore(img, panel.firstChild);
    }
    var tick = function () { img.src = c.snap(); };
    tick();
    snapTimers[cid] = setInterval(tick, SNAP_MS);
  }

  function setupCam(cid) {
    var c = cams[cid];
    destroyCam(cid);
    var panel = $(c.panel);
    panel.classList.remove("rec");

    if (!c.configured()) {
      $(c.off).classList.remove("hidden");
      $(c.panel).classList.remove("online");
      var badge = $(c.panel).querySelector(".cam-badge");
      badge.classList.remove("on");
      return;
    }
    $(c.off).classList.add("hidden");

    var v = $(c.video);
    v.muted = true;
    v.autoplay = true;
    v.playsInline = true;
    var mb = $(c.panel).querySelector(".cam-mute");
    if (mb) { mb.textContent = "🔇"; mb.classList.remove("sound-on"); }
    c.unmuted = false;

    var started = false;
    var onOk = function () { started = true; camStarted[cid] = true; markOnline(cid); };
    var onFail = function () { if (!started) { camStarted[cid] = false; startSnapshot(cid); } };

    if (window.Hls && window.Hls.isSupported()) {
      var h = new Hls({
        enableWorker: false,
        lowLatencyMode: true,
        liveSyncDurationCount: 1,
        liveMaxLatencyDurationCount: 5,
        liveDurationInfinity: false,
        manifestLoadingMaxRetry: 2,
        levelLoadingMaxRetry: 2,
        fragLoadingMaxRetry: 2,
        fragLoadingMaxRetryTimeout: 8000
      });
      hlsInstances[cid] = h;
      h.loadSource(c.url());
      h.attachMedia(v);
      h.on(Hls.Events.MANIFEST_PARSED, function () {
        try { if (h.liveSyncPosition !== undefined) h.startLoad(h.liveSyncPosition); } catch (e) { }
        v.play().catch(function () { });
        onOk();
      });
      h.on(Hls.Events.ERROR, function (ev, data) {
        if (data && data.fatal) { destroyCam(cid); onFail(); }
      });
    } else if (v.canPlayType && v.canPlayType("application/vnd.apple.mpegurl")) {
      v.src = c.url();
      v.addEventListener("loadedmetadata", onOk, { once: true });
      v.addEventListener("error", onFail, { once: true });
    } else {
      onFail();
    }
    setTimeout(function () { if (!started) onFail(); }, 12000);
    lastAttempt[cid] = Date.now();
    if (!stallTimers[cid]) {
      stallTimers[cid] = setInterval(function () { monitorTick(cid); }, 1000);
    }
  }

  /* Recreate a single camera's HLS player (auto-heal / stall recovery). */
  function reloadCam(cid) {
    destroyCam(cid);
    setupCam(cid);
  }

  /* Watch each cam: if HLS has not started, retry every 20s; if the video is
     frozen for ~4s, force a reload and snap back to the live edge. */
  function monitorTick(cid) {
    var c = cams[cid];
    var v = $(c.video);
    if (!c.configured()) { stallTick[cid] = null; return; }
    if (!camStarted[cid]) {
      if (Date.now() - (lastAttempt[cid] || 0) > 20000) {
        lastAttempt[cid] = Date.now();
        reloadCam(cid);
      }
      return;
    }
    if (!v || v.paused || v.ended || v.seeking) { stallTick[cid] = null; return; }
    var t = v.currentTime;
    var st = stallTick[cid];
    if (!st) { stallTick[cid] = { t: t, n: 0 }; return; }
    if (Math.abs(t - st.t) < 0.05) {
      st.n++;
      if (st.n >= 4) {
        stallTick[cid] = null;
        reloadCam(cid);
      }
    } else {
      stallTick[cid] = { t: t, n: 0 };
    }
  }

  function initVideo() {
    setupCam("cam1");
    setupCam("cam2");
  }

  function onUrlChanged(newUrl) {
    var prev = base;
    base = newUrl;
    toast("Live URL rotated → new tunnel", "ok", 2500);
    initVideo();
    refreshStatus();
  }

  /* ---------------- clock / timestamps ---------------- */

  function two(n) { return n < 10 ? "0" + n : "" + n; }

  function clock() {
    var d = new Date();
    var t = two(d.getHours()) + ":" + two(d.getMinutes()) + ":" + two(d.getSeconds());
    $("clock").textContent = t;
    for (var k in cams) {
      var c = cams[k];
      if ($(c.panel).classList.contains("online")) {
        $(c.ts).textContent = d.toLocaleDateString("en-IN", { day: "2-digit", month: "short", year: "2-digit" }) + " " + t;
      }
    }
  }

  /* ---------------- tabs / views ---------------- */

  function switchView(view) {
    currentView = view;
    var sections = document.querySelectorAll("#views > section");
    sections.forEach(function (s) { s.classList.remove("active"); });
    var target = $("view-" + view);
    if (target) target.classList.add("active");
    document.querySelectorAll("#actionbar .tab-link").forEach(function (b) {
      b.classList.toggle("active", b.getAttribute("data-view") === view);
    });
    if (view === "recordings") loadRecordings();
    if (view === "archives") loadArchives();
    if (view === "logs") startLogPoll();
    else stopLogPoll();
    if (view === "settings") loadSettings();
  }

  /* ---------------- recordings ---------------- */

  function loadRecordings() {
    var list = $("rec-list");
    list.innerHTML = "";
    api("/api/list2").then(function (d) {
      var key = currentRec === "qubo" && d.qubo ? "qubo" : "e34a";
      var items = d[key] ? (d[key].recordings || []) : [];
      if (!items.length) {
        list.appendChild(el("div", "empty", "No local recordings yet. They upload to Telegram automatically."));
        return;
      }
      items.forEach(function (it) {
        var row = el("div", "item");
        row.appendChild(el("span", "ic", "🎞️"));
        var meta = el("div", "meta");
        meta.appendChild(el("div", "name", it.name));
        meta.appendChild(el("div", "sub", fmtBytes(it.size) + " · " + fmtDate(it.time)));
        row.appendChild(meta);
        var play = el("button", "btn small act", "▶");
        play.onclick = function () { openModal(base + "/record/" + encodeURIComponent(it.name), it.name); };
        row.appendChild(play);
        var dl = el("a", "btn small ghost act", "⬇");
        dl.href = base + "/record/" + encodeURIComponent(it.name);
        dl.download = it.name;
        dl.target = "_blank";
        row.appendChild(dl);
        list.appendChild(row);
      });
    }).catch(function () {
      list.appendChild(el("div", "empty", "Server not reachable. Check the live URL."));
    });
  }

  /* ---------------- archives (Telegram) ---------------- */

  function loadArchives() {
    var list = $("arch-list");
    list.innerHTML = "";
    api("/api/list2").then(function (d) {
      var items = (d.e34a && d.e34a.drive) || [];
      var items2 = (d.qubo && d.qubo.drive) || [];
      var all = items.concat(items2).sort(function (a, b) { return b.name.localeCompare(a.name); });
      if (!all.length) {
        list.appendChild(el("div", "empty", "No Telegram archives yet. Recordings upload automatically."));
        return;
      }
      all.forEach(function (it) {
        var row = el("div", "item");
        row.appendChild(el("span", "ic", "☁️"));
        var meta = el("div", "meta");
        meta.appendChild(el("div", "name", it.name));
        meta.appendChild(el("div", "sub", fmtBytes(it.size) + " · " + fmtDate(it.time) + " · from Telegram"));
        row.appendChild(meta);
        var play = el("button", "btn small act", "▶");
        play.onclick = function () { openModal(base + "/drive/" + encodeURIComponent(it.name), it.name); };
        row.appendChild(play);
        list.appendChild(row);
      });
    }).catch(function () {
      list.appendChild(el("div", "empty", "Server not reachable."));
    });
  }

  /* ---------------- logs ---------------- */

  function setLog(name) {
    currentLog = name;
    document.querySelectorAll("#view-logs .btn-row .btn").forEach(function (b) {
      b.classList.toggle("ghost", b.getAttribute("data-log") !== name);
    });
    loadLog();
  }

  function loadLog() {
    var out = $("log-out");
    api("/api/logs?log=" + encodeURIComponent(currentLog)).then(function (d) {
      out.textContent = (d.log || []).join("\n") || "(empty)";
      out.scrollTop = out.scrollHeight;
    }).catch(function () {
      out.textContent = "Server not reachable.";
    });
  }

  function startLogPoll() {
    stopLogPoll();
    logTimer = setInterval(loadLog, 5000);
  }
  function stopLogPoll() { if (logTimer) { clearInterval(logTimer); logTimer = null; } }

  /* ---------------- settings ---------------- */

  function loadSettings() {
    api("/api/settings").then(function (s) {
      $("s-live-url").textContent = s.live_url || "—";
      $("s-repo").textContent = s.repo || "—";
      $("s-cfg-repo").textContent = s.cfg_repo || "—";
      $("tg-chat").textContent = s.telegram_chat || "—";
      $("tg-ok").textContent = s.telegram_ok ? "Connected ✓" : "Not configured ✗";
      $("tg-last").textContent = (status && status.last_sync) || "—";
      var c1 = s.cam1 || {};
      $("c1-ip").value = c1.ip || "";
      $("c1-port").value = c1.port || "5543";
      $("c1-user").value = c1.user || "admin";
      $("c1-pass").value = "";
      $("c1-path").value = c1.path || "";
      $("c1-path-sub").value = c1.path_sub || "";
      return api("/api/cam2");
    }).then(function (c) {
      $("q-enabled").checked = !!c.enabled;
      $("q-name").value = c.name || "QUBO";
      $("q-ip").value = c.ip || "";
      $("q-port").value = c.port || "5543";
      $("q-user").value = c.user || "admin";
      $("q-pass").value = "";
      $("q-path").value = c.path || "";
      $("q-http").value = c.http || "";
      $("q-mirror").checked = !!c.mirror_enabled;
      $("q-mirror-crop").value = c.mirror_crop || "";
      $("q-mirror-scale").value = c.mirror_scale || "480";
      $("q-mirror-status").textContent = c.mirror
        ? "RUNNING ✓ — streaming this phone's screen"
        : (c.mirror_enabled ? "starting…" : "stopped — enable below to start");
      if (c.enabled) {
        $("off2-msg").textContent = "CONFIGURED ✓";
        $("btn-config2").textContent = "⚙ OPEN SETTINGS";
      } else if (c.mirror_enabled) {
        $("off2-msg").textContent = "SCREEN MIRROR ✓";
        $("btn-config2").textContent = "⚙ OPEN SETTINGS";
      } else {
        $("off2-msg").textContent = "NOT CONFIGURED — open Settings";
        $("btn-config2").textContent = "⚙ CONFIGURE";
      }
    }).catch(function () {
      toast("Could not load settings", "err");
    });
  }

  function saveCam1() {
    var body = {
      ip: $("c1-ip").value.trim(),
      port: $("c1-port").value.trim(),
      user: $("c1-user").value.trim(),
      pass: $("c1-pass").value,
      path: $("c1-path").value.trim(),
      path_sub: $("c1-path-sub").value.trim()
    };
    if (!body.ip) { toast("Camera 1 IP chahiye!", "err"); return; }
    api("/api/cam1", { method: "POST", body: body }).then(function (r) {
      toast("Camera 1 saved ✓ " + (r.message || "").slice(0, 60), "ok", 4000);
      $("c1-pass").value = "";
      setTimeout(refreshStatus, 2000);
    }).catch(function (e) {
      toast("Save failed: " + e.message, "err");
    });
  }

  function saveCam2() {
    var body = {
      enabled: $("q-enabled").checked,
      name: $("q-name").value.trim() || "QUBO",
      ip: $("q-ip").value.trim(),
      port: $("q-port").value.trim() || "5543",
      user: $("q-user").value.trim() || "admin",
      pass: $("q-pass").value,
      path: $("q-path").value.trim(),
      http: $("q-http").value.trim(),
      mirror_enabled: $("q-mirror").checked,
      mirror_crop: $("q-mirror-crop").value.trim(),
      mirror_scale: $("q-mirror-scale").value.trim()
    };
    if (body.enabled && !body.ip) { toast("Camera 2 enabled par IP chahiye!", "err"); return; }
    api("/api/cam2", { method: "POST", body: body }).then(function (r) {
      toast("Camera 2 saved ✓ " + (r.message || "").slice(0, 60), "ok", 4000);
      $("q-pass").value = "";
      setTimeout(refreshStatus, 2000);
    }).catch(function (e) {
      toast("Save failed: " + e.message, "err");
    });
  }

  function testCam2() {
    saveCam2();
    toast("Testing Camera 2 stream…", "", 3000);
    setTimeout(function () {
      fetch(base + "/qubo/live.m3u8", { cache: "no-store" }).then(function (r) {
        toast(r.ok ? "Camera 2 stream OK ✓" : "Camera 2 stream not ready yet", r.ok ? "ok" : "warn");
      }).catch(function () { toast("Camera 2 stream not ready yet", "warn"); });
    }, 6000);
  }

  function runDiscover() {
    var out = $("discover-out");
    out.classList.remove("hidden");
    out.innerHTML = "Scanning your LAN for cameras… (up to ~60s)";
    api("/api/discover").then(function (d) {
      var found = d.found || [];
      if (!found.length) {
        out.innerHTML = "<b>No cameras found.</b> Make sure the Qubo is powered ON and connected to the same WiFi. Then retry.";
        return;
      }
      out.innerHTML = "<b>Found " + found.length + " stream(s):</b>";
      found.forEach(function (f) {
        var row = el("div", "d-item");
        row.appendChild(document.createTextNode(f.ip + ":" + f.port + " · " + (f.width || "?") + "x" + (f.height || "?") + " · " + (f.codec || "")));
        var use = el("button", "btn small ghost", "USE");
        use.onclick = function () {
          $("q-enabled").checked = true;
          $("q-ip").value = f.ip;
          $("q-port").value = f.port;
          $("q-user").value = f.user || "admin";
          $("q-pass").value = f.pass || "";
          $("q-path").value = "";
          out.classList.add("hidden");
          toast("Fill the RTSP path if needed, then Save");
        };
        row.appendChild(use);
        out.appendChild(row);
      });
    }).catch(function (e) {
      out.innerHTML = "Discovery failed: " + e.message;
    });
  }

  /* ---------------- modal / fullscreen ---------------- */

  function openModal(src, title) {
    $("m-video").src = src;
    $("modal").classList.remove("hidden");
  }

  function goFullscreen(panel) {
    if (panel.requestFullscreen) panel.requestFullscreen();
    else if (panel.webkitRequestFullscreen) panel.webkitRequestFullscreen();
    else if (panel.mozRequestFullScreen) panel.mozRequestFullScreen();
  }

  /* ---------------- actions ---------------- */

  function bindActions() {
    $("btn-start").onclick = function () {
      toast("Starting all services…", "");
      api("/api/start", { method: "POST" }).then(function () {
        toast("Started ✓ — recovering in a few seconds", "ok");
        setTimeout(refreshStatus, 3000);
      }).catch(function () { toast("Could not reach server", "err"); });
    };
    $("btn-stop").onclick = function () {
      if (!confirm("Stop all services (recording + live)?")) return;
      api("/api/stop", { method: "POST" }).then(function () {
        toast("Services stopped", "");
        setTimeout(refreshStatus, 2000);
      }).catch(function () { toast("Could not reach server", "err"); });
    };
    $("btn-sync").onclick = $("btn-sync2").onclick = function () {
      toast("Uploading recordings to Telegram… (can take a minute)", "", 6000);
      api("/api/sync", { method: "POST" }).then(function (r) {
        toast("Sync done ✓", "ok");
        refreshStatus();
      }).catch(function () { toast("Sync failed", "err"); });
    };
    $("banner-dismiss").onclick = function () { $("start-banner").classList.add("hidden"); };

    document.querySelectorAll("#actionbar .tab-link").forEach(function (b) {
      b.onclick = function () { switchView(b.getAttribute("data-view")); };
    });
    document.querySelectorAll("[data-back]").forEach(function (b) {
      b.onclick = function () { switchView("live"); };
    });
    document.querySelectorAll("[data-full]").forEach(function (b) {
      b.onclick = function (e) {
        e.stopPropagation();
        var panel = $(cams[b.getAttribute("data-full")].panel);
        goFullscreen(panel);
      };
    });
    document.querySelectorAll("[data-mute]").forEach(function (b) {
      b.onclick = function (e) {
        e.stopPropagation();
        var c = cams[b.getAttribute("data-mute")];
        var v = $(c.video);
        if (v.muted) {
          v.muted = false;
          c.unmuted = true;
          b.textContent = "🔊";
          b.classList.add("sound-on");
          try { v.play().catch(function () { }); } catch (err) { }
        } else {
          v.muted = true;
          c.unmuted = false;
          b.textContent = "🔇";
          b.classList.remove("sound-on");
        }
        toast(v.muted ? "Sound muted" : "Sound on", "");
      };
    });
    document.querySelectorAll(".cam-panel video").forEach(function (v) {
      v.addEventListener("click", function (e) {
        e.stopPropagation();
        var panel = v.closest(".cam-panel");
        goFullscreen(panel);
      });
    });
    document.querySelectorAll("[data-refresh]").forEach(function (b) {
      b.onclick = function () {
        var which = b.getAttribute("data-refresh");
        if (which === "recordings") loadRecordings();
        if (which === "archives") loadArchives();
      };
    });
    document.querySelectorAll(".cam-tabs .tab").forEach(function (b) {
      b.onclick = function () {
        currentRec = b.getAttribute("data-rec");
        document.querySelectorAll(".cam-tabs .tab").forEach(function (x) { x.classList.toggle("active", x === b); });
        loadRecordings();
      };
    });
    document.querySelectorAll("[data-log]").forEach(function (b) {
      b.onclick = function () { setLog(b.getAttribute("data-log")); };
    });
    $("btn-config2").onclick = function () { switchView("settings"); };
    $("c1-save").onclick = saveCam1;
    $("q-save").onclick = saveCam2;
    $("q-test").onclick = testCam2;
    $("q-discover").onclick = runDiscover;
    $("btn-copy-url").onclick = function () {
      var t = $("s-live-url").textContent;
      if (navigator.clipboard) navigator.clipboard.writeText(t).then(function () { toast("URL copied ✓", "ok"); });
      else toast("Copy: " + t, "");
    };
    $("modal-close").onclick = function () {
      $("m-video").pause();
      $("m-video").src = "";
      $("modal").classList.add("hidden");
    };
    $("modal").addEventListener("click", function (e) { if (e.target.id === "modal") $("modal-close").click(); });
  }

  /* ---------------- TV chrome auto-hide (mouse only) ---------------- */

  function tvAutoHide() {
    var fine = window.matchMedia && window.matchMedia("(pointer: fine)").matches;
    if (!fine) return;
    var timer;
    var show = function () { document.body.classList.remove("tv-hide"); clearTimeout(timer); timer = setTimeout(function () { document.body.classList.add("tv-hide"); }, 6000); };
    document.addEventListener("mousemove", show);
    document.addEventListener("click", show);
    show();
  }

  /* ---------------- boot ---------------- */

  function boot() {
    bindActions();
    clock();
    clockTimer = setInterval(clock, 1000);

    detectBase().then(function () {
      $("banner-text").textContent = "Connecting to camera server…";
      $("start-banner").classList.remove("hidden");
      initVideo();
      autoStart();
      statusTimer = setInterval(function () { autoStart(); }, POLL_MS);
      urlTimer = setInterval(function () {
        if (!direct) {
          fetch(RAW_URL, { cache: "no-store" }).then(function (r) { return r.text(); }).then(function (txt) {
            var m = txt.trim().split(/\s+/)[0];
            if (/^https?:\/\/\S+/.test(m)) {
              var nu = m.replace(/\/+$/, "");
              if (nu !== knownUrl) { knownUrl = nu; onUrlChanged(nu); }
            }
          }).catch(function () { });
        }
      }, URL_REFRESH_MS);
      refreshStatus();
    }).catch(function () {
      $("start-banner").classList.remove("hidden");
      $("banner-text").textContent = "Cannot find camera server. Open this page again when the server is on, or check Settings.";
      renderChipsOffline();
    });

    tvAutoHide();
  }

  document.addEventListener("DOMContentLoaded", boot);
})();
