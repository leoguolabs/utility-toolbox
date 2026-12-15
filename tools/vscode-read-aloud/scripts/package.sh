#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
frontier="${1:-../../../../IslaProject/FrontierTechSN}"
starter="personal-film-styles/bytefront-goo/starter"
runtime=build/runtime
mkdir -p "$runtime/$starter/scripts" "$runtime/$starter/profiles" dist
cp ../wps-read-aloud/speech.py "$runtime/"
cp "$frontier/$starter/profiles/en-cedar.json" "$runtime/$starter/profiles/"
cp "$frontier/$starter/scripts/"{realtime_speech,narration_credentials}.py "$runtime/$starter/scripts/"
/usr/bin/swiftc -O ../wps-read-aloud/player.swift -o "$runtime/speech-player"
/usr/bin/python3 -m pip download --disable-pip-version-check --no-deps --only-binary ':all:' \
    --platform any --abi none --implementation py --python-version 39 --dest "$runtime" \
    --require-hashes -r scripts/requirements.txt
npm ci --ignore-scripts --no-fund --no-audit
version=$(node -p "require('./package.json').version")
case "$(uname -m)" in
    arm64) target=darwin-arm64 ;;
    x86_64) target=darwin-x64 ;;
    *) echo "此构建脚本用于 macOS。" >&2; exit 1 ;;
esac
npx --yes --package=@vscode/vsce@4.1.1 vsce package --target "$target" \
    --allow-missing-repository --skip-license --out "dist/vscode-read-aloud-$version-$target.vsix"
