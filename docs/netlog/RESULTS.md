# Office internet log, 17-18 Dec 2026 (Raycast dictation investigation)

Logger: `tools/netlog/` (1 MB single-connection upload, small download, ping, every 5 min). Raw readings here
(router MAC column removed); originals stay in `~/Library/Logs/netlog/` on the MacBook Pro. All readings are from
the office: logging ended 16:27 on 18 Dec, before the MacBook went home.

| Window (18 Dec) | Readings | 1 MB upload, median (worst) | Ping, median |
|---|---|---|---|
| 06:00-10:00, normal | 47 | 0.21 s (0.61 s) | 19 ms |
| 10:00-14:30, normal, office busy | 52 | 0.27 s (4.36 s) | 32 ms |
| 14:30-15:30, Tailscale and Little Snitch off | 11 | 0.30 s (1.01 s) | 34 ms |
| 15:30-16:30, Tailscale off, Little Snitch on | 12 | 0.25 s (0.36 s) | 22 ms |

17 Dec evening (from 19:39): about 0.2 s per 1 MB, 18 ms ping.

**Finding:** 18 Dec was a healthy day (45/45 dictations streamed by early afternoon, none fell back to upload), and
switching Tailscale and Little Snitch off made no measurable difference. The slow dictations of 16-17 Dec matched an
office-wide upload collapse (a 1.1 MB upload took over a minute; Raycast reported 4-33 s of audio not yet sent at
stop). The router showed the office using under 1 Mbit/s of a ~110 Mbit/s upload on 18 Dec, so nothing local was
filling the line that day; the cause of the bad days (ISP or local) is still open. If dictation slows again after
the January leave: reinstall the logger (`tools/netlog/install.sh`) and match it against Raycast's records.
