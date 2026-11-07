#!/bin/bash
set -euo pipefail
app_path='/Applications/飞连自动重连.app'
agent_label='local.guoliang.feilian-reconnect'
agent_path="$HOME/Library/LaunchAgents/$agent_label.plist"
user_id="$(id -u)"
if [[ ! -d "$app_path" ]]; then
  printf 'Please install %s first.\n' "$app_path" >&2
  exit 1
fi
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$agent_path" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>local.guoliang.feilian-reconnect</string>
<key>ProgramArguments</key><array>
<string>/usr/bin/open</string><string>-g</string><string>-a</string>
<string>/Applications/飞连自动重连.app</string><string>--args</string><string>--login-start</string>
</array>
<key>RunAtLoad</key><true/>
<key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
PLIST
chmod 600 "$agent_path"
/usr/bin/plutil -lint "$agent_path"
/bin/launchctl bootout "gui/$user_id/$agent_label" 2>/dev/null || true
/bin/launchctl enable "gui/$user_id/$agent_label"
/bin/launchctl bootstrap "gui/$user_id" "$agent_path"
printf 'Login startup enabled for the current user.\n'
