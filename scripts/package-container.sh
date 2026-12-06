#!/bin/sh
set -eu
cd /work
cargo build --release --locked
mkdir -p dist
SKIP_BUILD=1 APP_BINARY=/build/target/release/audioscope ./scripts/package-linux.sh
cargo build --release --locked --target x86_64-pc-windows-gnu
makensis -DAPP_BINARY=/build/target/x86_64-pc-windows-gnu/release/audioscope.exe packaging/windows/installer.nsi
zip -j dist/AudioScope-0.3.2-Windows-x64-portable.zip /build/target/x86_64-pc-windows-gnu/release/audioscope.exe
