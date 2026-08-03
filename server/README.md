# CamRec Server (background box)

Full backend that powers the dashboard. It runs wherever the "always-on box"
lives (Termux phone / container / VPS). The static dashboard auto-triggers it
through the tunnel: open the site -> it calls `/api/start` -> services come up.

## Components
| File | Purpose |
|------|---------|
| `config.sh` | copy from `config.example.sh`, fill credentials |
| `httpserver.py` | control + media server on `:8090` (all `/api/*`, HLS, recordings, Telegram proxy) |
| `live.sh` | live HLS (3s segments, temp_file, short window = truly live edge) |
| `record.sh` | continuous recording -> 4-min mp4 segments |
| `sync.sh` | upload recordings to Telegram, keep `drive.json` index |
| `tunnel.sh` | cloudflared quick tunnel + push URL to `live_url.txt` on main |
| `supervisor.sh` | watchdog daemon: restarts any dead service |
| `cam.sh` | control: start / stop / status / sync / log |
| `boot.sh` | run at boot (@reboot cron) -> starts everything |
| `keepalive.sh` | every-minute cron -> supervisor stays alive + wake-lock |
| `autodetect.sh` | every-3-min cron -> auto-configure Qubo when it appears |
| `discover.py` | fast parallel LAN camera scanner |
| `setconf.py` | set a key=value in config.sh |
| `setup.sh` | one-time installer (copy dashboard into `web/`) |

## Deploy
```bash
bash setup.sh          # installs deps, copies dashboard into web/
bash cam.sh start      # supervisor brings up record/live/server/tunnel
crontab: * * * * * keepalive.sh ; * * * * * sync.sh e34a ; */3 * * * * autodetect.sh ; @reboot boot.sh
```

## Live-view tuning (the important part)
- `hls_time 3`, `hls_list_size 8`, `hls_flags delete_segments+temp_file`
- `hls_start_number_source epoch` -> unique segment names, no stale/old footage
- player snaps to live edge (`liveSyncDurationCount: 1`) + stall monitor
