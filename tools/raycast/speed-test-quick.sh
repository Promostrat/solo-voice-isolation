#!/bin/zsh
# @raycast.schemaVersion 1
# @raycast.title Speed Test (Quick)
# @raycast.mode compact
# @raycast.icon ⚡️
# @raycast.packageName Network
# @raycast.description 15-second download, upload and ping with Apple's built-in networkQuality (about 300 MB on a fast line).
J=$(networkQuality -c -s -M 15 2>/dev/null) || { echo "Speed test failed: no internet?"; exit 1; }
print -r -- "$J" | /usr/bin/python3 -c '
import json,sys
d=json.load(sys.stdin); g=d.get
m=lambda b: "%.0f" % ((b or 0)/1e6) if (b or 0)>=1e7 else "%.1f" % ((b or 0)/1e6)
ms=lambda r: "%.0f" % (60000/r) if r else "?"
print("↓ %s  ↑ %s Mbps · ping %.0f ms, %s ms while uploading" % (m(g("dl_throughput")), m(g("ul_throughput")), g("base_rtt") or 0, ms(g("ul_responsiveness"))))'
