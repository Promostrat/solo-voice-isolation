#!/bin/zsh
# netlog: one light internet check, run every 5 minutes by launchd (au.promostrat.netlog).
# Measures what a cloud dictation feels: time to upload 1 MB (about 30 s of Raycast's 16 kHz WAV),
# a 5 MB download, and ping delay/loss. Appends one CSV row per run to ~/Library/Logs/netlog/<date>.csv.
# Uses Cloudflare's public speed-test endpoints; sends only zero bytes, nothing personal.
# Quiet hours and an end date keep it from running forever; delete the LaunchAgent to stop early.
setopt NO_UNSET PIPE_FAIL
STOP_AFTER="2026-12-25"          # last day it runs is the day before this
STOP_AT="2026-12-18T16:30"       # ends sooner: Caleb ended logging at 16:30 on 18 Dec (office on leave)
QUIET_FROM=23 QUIET_TO=6         # no tests 23:00-05:59
UP_BYTES=1000000 DOWN_BYTES=5000000 MAXT=60
LOGDIR="$HOME/Library/Logs/netlog"

[[ "$(date +%F)" < "$STOP_AFTER" ]] || exit 0
[[ "$(date +%FT%H:%M)" < "$STOP_AT" ]] || exit 0
H=$((10#$(date +%H)))
(( H >= QUIET_FROM || H < QUIET_TO )) && [[ "${1:-}" != "--now" ]] && exit 0
mkdir -p "$LOGDIR"
CSV="$LOGDIR/$(date +%F).csv"
[[ -s "$CSV" ]] || echo "time,iface,gateway,gateway_mac,colo,tailscale,little_snitch,ping_avg_ms,ping_max_ms,ping_loss_pct,up_kbps,up_secs,up_bytes,up_ok,down_kbps,down_secs,down_ok" > "$CSV"

T=$(date +%FT%T)
IFACE=$(route -n get default 2>/dev/null | awk '/interface:/{print $2}')
GW=$(route -n get default 2>/dev/null | awk '/gateway:/{print $2}')
GWMAC=$([[ -n "$GW" ]] && arp -n "$GW" 2>/dev/null | awk '{print $4}' | head -1)
COLO=$(curl -s --max-time 5 https://speed.cloudflare.com/cdn-cgi/trace | awk -F= '/^colo=/{print $2}')
TS=$(/Applications/Tailscale.app/Contents/MacOS/Tailscale status --json 2>/dev/null | /usr/bin/python3 -c 'import json,sys;print(json.load(sys.stdin).get("BackendState",""))' 2>/dev/null)
LS=$(pgrep -q -f at.obdev.littlesnitch.daemon && echo running || echo off)

P=$(ping -c 10 -i 0.5 -t 15 1.1.1.1 2>/dev/null)
LOSS=$(print -r -- "$P" | awk -F', ' '/packet loss/{sub(/% packet loss/,"",$3); print $3}')
read -r PAVG PMAX <<< "$(print -r -- "$P" | awk -F'/' '/round-trip/{print $5, $6}')"

# Upload: 1 MB of zeros, single stream like a dictation upload. Exit 28 = timed out; partial speed still recorded.
U=$(head -c $UP_BYTES /dev/zero | curl -s -o /dev/null --max-time $MAXT -X POST --data-binary @- \
      -w '%{speed_upload} %{time_total} %{size_upload} %{http_code}' https://speed.cloudflare.com/__up); UC=$?
read -r US UT UB UH <<< "$U"
D=$(curl -s -o /dev/null --max-time $MAXT -w '%{speed_download} %{time_total} %{http_code}' \
      "https://speed.cloudflare.com/__down?bytes=$DOWN_BYTES"); DC=$?
read -r DS DT DH <<< "$D"
kbps() { awk -v b="${1:-0}" 'BEGIN{printf "%.0f", b*8/1000}'; }
UOK=$([[ $UC == 0 && "${UH:-}" == 200 ]] && echo yes || echo "no($UC)")
DOK=$([[ $DC == 0 && "${DH:-}" == 200 ]] && echo yes || echo "no($DC)")
echo "$T,$IFACE,$GW,$GWMAC,$COLO,$TS,$LS,${PAVG:-},${PMAX:-},${LOSS:-100},$(kbps "${US:-0}"),${UT:-},${UB:-0},$UOK,$(kbps "${DS:-0}"),${DT:-},$DOK" >> "$CSV"
