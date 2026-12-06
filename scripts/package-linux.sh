#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
if [ "${SKIP_BUILD:-0}" != 1 ]; then cargo build --release --locked; fi
binary="${APP_BINARY:-target/release/audioscope}"
arch="$(dpkg --print-architecture)"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/DEBIAN" "$stage/usr/bin" "$stage/usr/share/applications" "$stage/usr/share/icons/hicolor/256x256/apps" dist
install -m755 "$binary" "$stage/usr/bin/audioscope"
install -m644 packaging/linux/audioscope.desktop "$stage/usr/share/applications/"
install -m644 assets/AudioScope.iconset/icon_256x256.png "$stage/usr/share/icons/hicolor/256x256/apps/audioscope.png"
cat > "$stage/DEBIAN/control" <<CONTROL
Package: audioscope
Version: 0.3.2
Section: sound
Priority: optional
Architecture: $arch
Maintainer: AudioScope
Depends: libasound2, libgcc-s1, libc6, libgl1, libx11-6, libxkbcommon0, libwayland-client0, libudev1
Recommends: xdg-desktop-portal, xdg-desktop-portal-gtk
Description: Offline audio spectrogram analyser and player
 Native Rust audio analysis, waveform, spectrogram and PNG export.
CONTROL
dpkg-deb --root-owner-group --build "$stage" "dist/AudioScope-0.3.2-Linux-$arch.deb"
tar -czf "dist/AudioScope-0.3.2-Linux-$arch-portable.tar.gz" -C "$(dirname "$binary")" audioscope
