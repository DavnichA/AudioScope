#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
cargo build --release --locked
APP="$(pwd)/dist/AudioScope.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp target/release/audioscope "$APP/Contents/MacOS/AudioScope"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>AudioScope</string>
<key>CFBundleDisplayName</key><string>AudioScope</string>
<key>CFBundleIdentifier</key><string>app.audioscope.desktop</string>
<key>CFBundleVersion</key><string>5</string>
<key>CFBundleShortVersionString</key><string>0.3.2</string>
<key>CFBundleIconFile</key><string>AudioScope</string>
<key>NSHumanReadableCopyright</key><string>AudioScope</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleExecutable</key><string>AudioScope</string>
<key>LSUIElement</key><false/>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
cp assets/AudioScope.icns "$APP/Contents/Resources/AudioScope.icns"
codesign --force --deep --sign - "$APP"
printf 'Created %s\n' "$APP"
