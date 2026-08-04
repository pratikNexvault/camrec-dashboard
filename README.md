# CAMREC SECURITY — Live Monitoring

Professional CCTV monitoring dashboard for 2 cameras (CP Plus + Qubo), served as a static site.

## How it works
- **Open the site** → it auto-discovers the live server (cloudflare tunnel) from `live_url.txt` and **auto-starts recording + live streaming in the background**. No terminal / Termux / VPS commands needed.
- Recordings upload to your **Telegram channel automatically**.
- Tunnel URL **rotates automatically** — the site re-reads `live_url.txt` every 20s and reconnects.

## Hosting
- **GitHub Pages**: https://pratikNexvault.github.io/camrec-dashboard/
- **Vercel**: import this repo → static site (vercel.json included).

## Files
| File | Purpose |
|------|---------|
| `index.html` | Dashboard (TV split view) |
| `styles.css` | Light, CP Plus-inspired theme |
| `app.js` | Auto-start, URL rotation, controls, live-edge sync + stall monitor |
| `hls.min.js` | HLS playback (no CDN dependency) |
| `live_url.txt` | Updated automatically by the server's tunnel |
| `server/` | The background box backend (see `server/README.md`) |

## Fixes in v2.1 (live view)
- Live is truly live: 3s segments, short 8-seg playlist, `temp_file` (no corrupt segments)
- Player snaps to the live edge + auto-reloads on stall (no more 2-min jump-back / stuck)
- Back buttons added to every sub-view for TV navigation

## Configuration (v2.2)
Camera / Telegram / recording settings live in the **PRIVATE** repo
`pratikNexvault/camrec-config` — never in this public repo, because it
contains camera credentials. This public repo only holds the web app +
`live_url.txt` (the non-secret tunnel URL, updated automatically).

On the device:
- `config.local.sh` = machine bootstrap (GitHub token + repo/branch). Keep
  it `chmod 600`.
- `config.sh` (loader) pulls the latest config from the private repo every
  30 min, falls back to the cached copy offline.
- Change settings via the dashboard: **Settings → CAM 01 → Save** (saves +
  pushes to the private repo + restarts that camera), or edit `config.sh`
  directly in the private repo — every device auto-pulls it.

### Token safety
Never embed the GitHub token inside a git remote URL
(`https://user:TOKEN@github.com/...`) — it gets written to `.git/config`
and can leak. Use the credential store instead:

```sh
git config --global credential.helper store
echo "https://<user>:<TOKEN>@github.com" > ~/.git-credentials
chmod 600 ~/.git-credentials
git remote set-url origin https://github.com/<user>/<repo>.git
```

