# AudioScope

Native Rust audio application using egui, rodio/Symphonia and rustfft.

`cargo run --release` starts AudioScope directly, without Swift or a browser.

`./scripts/build-macos.sh` builds the macOS app bundle.

The same Rust sources target Windows and Linux using `cargo build --release` on the destination platform. Linux needs development packages for ALSA and the window system (for example `libasound2-dev`, `pkg-config`, Wayland/X11 development libraries on Debian/Ubuntu). Windows and Linux builds have not been validated here.

The interface starts in the system language when it is English, Russian or Ukrainian, and defaults to English otherwise. Audio analysis runs in a worker thread. Palette changes reuse calculated spectral magnitudes. PNG waveform exports exclude selections.

## Local installers (no GitHub required)

Version: 0.3.2. See `packaging/README.ru.md` for native and Docker packaging commands.
The icon sources and platform icon files are in `assets/`.
Product metadata is recorded in `packaging/APP-INFO.txt`.

## License

AudioScope's own code is available under the [MIT License](LICENSE).
Dependencies and bundled fonts retain their original licenses. See
[third-party notices](THIRD-PARTY-NOTICES.md).
