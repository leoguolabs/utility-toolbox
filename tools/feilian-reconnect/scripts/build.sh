#!/bin/bash
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd)"
tool_dir="$(cd "$script_dir/.." && pwd)"
app_path="$tool_dir/build.noindex/飞连自动重连.app"
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
cp "$tool_dir/Resources/Info.plist" "$app_path/Contents/Info.plist"
cp "$tool_dir/Resources/AppIcon.icns" "$app_path/Contents/Resources/AppIcon.icns"
xcrun swiftc -O -swift-version 5 -target arm64-apple-macos13.0 "$tool_dir/src/FeilianReconnect.swift" -o "$app_path/Contents/MacOS/FeilianReconnect"
/usr/bin/codesign --force --sign - --identifier local.guoliang.feilian-reconnect "$app_path"
/usr/bin/codesign --verify --strict "$app_path"
"$app_path/Contents/MacOS/FeilianReconnect" --self-test
printf 'Built: %s\n' "$app_path"
