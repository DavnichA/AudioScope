#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
./scripts/build-macos.sh
stage="$(mktemp -d "${TMPDIR:-/tmp}/audioscope-dmg.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
cp -R dist/AudioScope.app "$stage/AudioScope.app"
ln -s /Applications "$stage/Applications"
hdiutil create -volname AudioScope -srcfolder "$stage" -ov -format UDZO dist/AudioScope-0.3.2-macOS-arm64.dmg
/usr/bin/ditto -c -k --sequesterRsrc --keepParent dist/AudioScope.app dist/AudioScope-0.3.2-macOS-arm64.zip
