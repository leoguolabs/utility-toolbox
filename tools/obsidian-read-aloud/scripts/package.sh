#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "$(uname -s)" != Darwin ]]; then
    echo "请在 macOS 上构建这个插件。" >&2
    exit 1
fi

frontier=${1:-../../../../IslaProject/FrontierTechSN}
starter=personal-film-styles/bytefront-goo/starter
stage=$(mktemp -d "${TMPDIR:-/tmp}/leo-read-aloud.XXXXXX")
trap 'rm -rf "$stage"' EXIT
plugin="$stage/leo-read-aloud"
runtime="$plugin/build/runtime"
mkdir -p "$runtime/$starter/"{scripts,profiles} dist

cp manifest.json styles.css ../vscode-read-aloud/worker.py "$plugin/"
cp ../wps-read-aloud/speech.py "$runtime/"
cp "$frontier/$starter/profiles/en-cedar.json" "$runtime/$starter/profiles/"
cp "$frontier/$starter/scripts/"{realtime_speech,narration_credentials}.py "$runtime/$starter/scripts/"
/usr/bin/swiftc -O ../wps-read-aloud/player.swift -o "$runtime/speech-player"
/usr/bin/python3 -m pip download --disable-pip-version-check --no-deps --only-binary ':all:' \
    --platform any --abi none --implementation py --python-version 39 --dest "$runtime" \
    --require-hashes -r ../vscode-read-aloud/scripts/requirements.txt
node scripts/bundle.mjs "$plugin/main.js"

version=$(node -p "require('./manifest.json').version")
archive="$PWD/dist/leo-read-aloud-$version-darwin-$(uname -m).zip"
(cd "$stage" && /usr/bin/zip -qr "plugin.zip" leo-read-aloud)
/usr/bin/ditto "$plugin" dist/leo-read-aloud
mv "$stage/plugin.zip" "$archive"
printf '%s\n' "$archive"
