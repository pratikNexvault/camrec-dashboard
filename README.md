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

