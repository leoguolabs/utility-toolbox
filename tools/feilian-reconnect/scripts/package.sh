#!/bin/bash
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd)"
tool_dir="$(cd "$script_dir/.." && pwd)"
"$script_dir/build.sh"
stage_dir="$(mktemp -d "${TMPDIR:-/tmp}/feilian-package.XXXXXX")"
trap 'rm -rf "$stage_dir"' EXIT
mkdir -p "$stage_dir/root/Applications" "$tool_dir/dist"
/usr/bin/ditto "$tool_dir/build.noindex/飞连自动重连.app" "$stage_dir/root/Applications/飞连自动重连.app"
/usr/bin/pkgbuild --analyze --root "$stage_dir/root" "$stage_dir/components.plist"
/usr/libexec/PlistBuddy -c 'Set :0:BundleIsRelocatable false' "$stage_dir/components.plist"
version="$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$tool_dir/Resources/Info.plist")"
/usr/bin/pkgbuild --root "$stage_dir/root" --component-plist "$stage_dir/components.plist" --identifier local.guoliang.feilian-reconnect.pkg --version "$version" --install-location / --ownership recommended "$tool_dir/dist/飞连自动重连-$version-AppleSilicon.pkg"
