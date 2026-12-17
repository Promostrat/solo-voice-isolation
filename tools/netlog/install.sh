#!/bin/zsh
# Installs (or, with --remove, removes) the netlog LaunchAgent. Copies the script off the SSD so it runs when unplugged.
set -e
D="$HOME/Library/Application Support/netlog"; A="$HOME/Library/LaunchAgents/au.promostrat.netlog.plist"
launchctl bootout "gui/$(id -u)" "$A" 2>/dev/null || true
if [[ "${1:-}" == --remove ]]; then rm -f "$A"; rm -rf "$D"; echo "netlog removed (logs kept in ~/Library/Logs/netlog)"; exit 0; fi
mkdir -p "$D" "$HOME/Library/Logs/netlog"
cp "${0:A:h}/netlog.sh" "$D/netlog.sh"; chmod +x "$D/netlog.sh"
sed "s|__HOME__|$HOME|g" "${0:A:h}/au.promostrat.netlog.plist" > "$A"
launchctl bootstrap "gui/$(id -u)" "$A"
echo "netlog installed: every 5 min, 06:00-22:59, until $(awk -F'"' '/^STOP_AFTER/{print $2}' "$D/netlog.sh")"
