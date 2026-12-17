#!/bin/zsh
# @raycast.schemaVersion 1
# @raycast.title Speed Test (Thorough)
# @raycast.mode fullOutput
# @raycast.icon 🛰️
# @raycast.packageName Network
# @raycast.description About a minute: Apple's networkQuality in full, single-connection Cloudflare transfers (how an upload like dictation behaves), ping loss, and Ookla Speedtest if installed.
CF=https://speed.cloudflare.com
mb() { awk -v b="$1" 'BEGIN{v=b*8/1e6; printf (v>=10?"%.0f":"%.1f"), v}'; }
echo "Network: $(route -n get default 2>/dev/null | awk '/interface:/{print $2}') via Cloudflare $(curl -s -m 5 $CF/cdn-cgi/trace | awk -F= '/^colo=/{print $2}')  ·  $(date '+%a %d %b %H:%M')"
echo
echo "1. Ping (20 to 1.1.1.1)"
P=$(ping -c 20 -i 0.3 -t 15 1.1.1.1 2>/dev/null)
print -r -- "$P" | awk -F'/' '/round-trip/{printf "   avg %.0f ms, worst %.0f ms, jitter %.0f ms\n",$5,$6,$7}'
print -r -- "$P" | awk -F', ' '/packet loss/{print "   loss " $3}'
echo
echo "2. Single connection, Cloudflare (how a dictation upload behaves)"
for n in 1 10; do
  r=$(head -c $((n*1000000)) /dev/zero | curl -s -o /dev/null -m 60 -X POST --data-binary @- -w '%{speed_upload} %{time_total}' $CF/__up)
  read -r s t <<< "$r"; echo "   upload $n MB: $(mb $s) Mbps ($(printf %.1f $t) s)"
done
for n in 10 50; do
  r=$(curl -s -o /dev/null -m 60 -w '%{speed_download} %{time_total}' "$CF/__down?bytes=$((n*1000000))")
  read -r s t <<< "$r"; echo "   download $n MB: $(mb $s) Mbps ($(printf %.1f $t) s)"
done
echo
echo "3. Apple networkQuality, full run, upload and download one after the other (many connections: the line's capacity)"
J=$(networkQuality -c -s 2>/dev/null)
print -r -- "$J" | /usr/bin/python3 -c '
import json,sys
d=json.load(sys.stdin); g=lambda k: d.get(k) or 0; ms=lambda r: 60000/r if r else 0
print("   download %.0f Mbps, upload %.1f Mbps, idle ping %.0f ms" % (g("dl_throughput")/1e6, g("ul_throughput")/1e6, g("base_rtt")))
print("   delay while downloading %.0f ms, while uploading %.0f ms (big numbers = a clogged line)" % (ms(g("dl_responsiveness")), ms(g("ul_responsiveness"))))
print("   server %s" % d.get("test_endpoint","?"))' 2>/dev/null || echo "   failed"
echo
if command -v speedtest >/dev/null; then
  echo "4. Ookla Speedtest (nearest server)"
  speedtest -f json 2>/dev/null | /usr/bin/python3 -c '
import json,sys
d=json.load(sys.stdin); bw=lambda x: x["bandwidth"]*8/1e6
print("   download %.0f Mbps, upload %.1f Mbps, ping %.0f ms, server %s" % (bw(d["download"]), bw(d["upload"]), d["ping"]["latency"], d["server"]["name"]))' 2>/dev/null || echo "   failed"
else
  echo "4. Ookla Speedtest: not installed (optional; needs you to accept Ookla's terms once)."
fi
echo
echo "Tools disagree by design: many connections show what the line can carry; one connection shows what a single upload gets."
