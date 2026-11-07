#!/bin/bash
set -euo pipefail
agent_label='local.guoliang.feilian-reconnect'
agent_path="$HOME/Library/LaunchAgents/$agent_label.plist"
/bin/launchctl bootout "gui/$(id -u)/$agent_label" 2>/dev/null || true
if [[ -f "$agent_path" ]]; then /bin/rm "$agent_path"; fi
printf 'Login startup removed; the current VPN connection is unchanged.\n'
