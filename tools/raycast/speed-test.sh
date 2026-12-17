#!/bin/zsh
# @raycast.schemaVersion 1
# @raycast.title Speed Test
# @raycast.mode compact
# @raycast.icon ⚡️
# @raycast.packageName Network
# @raycast.argument1 { "type": "dropdown", "placeholder": "Quick", "optional": true, "data": [{"title": "Quick (1 run, ~25 s)", "value": "quick"}, {"title": "Thorough (3 runs averaged, ~1 min)", "value": "thorough"}] }
# @raycast.description Ookla Speedtest. Quick is one run; Thorough is the same test three times, averaged with the range. Same Adelaide server each time so results compare.
SERVER=15135   # Aussie Broadband, Adelaide; falls back to Ookla's pick if it's unavailable
ST=/opt/homebrew/bin/speedtest
[[ -x $ST ]] || { echo "Ookla speedtest isn't installed (brew install teamookla/speedtest/speedtest)"; exit 1; }
RUNS=1; [[ "${1:-}" == thorough ]] && RUNS=3
OUT=""
for i in $(seq $RUNS); do
  J=$($ST --accept-license --accept-gdpr -f json -s $SERVER 2>/dev/null) || J=$($ST --accept-license --accept-gdpr -f json 2>/dev/null) || continue
  OUT+="$J"$'\n'
done
[[ -n "$OUT" ]] || { echo "Speed test failed: no internet, or Ookla unreachable"; exit 1; }
print -r -- "$OUT" | /usr/bin/python3 -c '
import json,sys
R=[json.loads(l) for l in sys.stdin if l.strip()]
bw=lambda r,k: r[k]["bandwidth"]*8/1e6
f=lambda v: "%.0f" % v if v>=10 else "%.1f" % v
def show(k):
    v=[bw(r,k) for r in R]; a=sum(v)/len(v)
    return f(a) + (" (%s-%s)" % (f(min(v)), f(max(v))) if len(v)>1 else "")
avg=lambda g: sum(g(r) for r in R)/len(R)
ping=avg(lambda r: r["ping"]["latency"]); upl=avg(lambda r: r["upload"]["latency"]["iqm"])
loss=[r.get("packetLoss") for r in R if r.get("packetLoss") is not None]
tail=" · loss %.1f%%" % (sum(loss)/len(loss)) if loss and sum(loss)>0 else ""
runs=" · %d runs" % len(R) if len(R)>1 else ""
print("↓ %s  ↑ %s Mbps · ping %.0f ms, %.0f ms uploading%s%s" % (show("download"), show("upload"), ping, upl, tail, runs))'
