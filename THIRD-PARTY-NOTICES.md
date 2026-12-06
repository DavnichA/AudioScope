# Third-party notices

The MIT license in this repository covers AudioScope's own code. Rust
dependencies and embedded fonts are distributed under their respective licenses.
The release asset `AudioScope-0.3.2-licenses.zip` contains the dependency
inventory, upstream notices included in crate distributions, and font notices.

## Symphonia

AudioScope 0.3.2 uses Symphonia 0.5.5 and its associated crates under the
[Mozilla Public License 2.0](https://www.mozilla.org/MPL/2.0/). AudioScope uses
the upstream crate sources without modifications. The matching source archives
are linked per crate in the release license archive. The exact dependency
versions and checksums are recorded in [Cargo.lock](Cargo.lock).

## Embedded fonts

AudioScope uses the fonts distributed in
[epaint_default_fonts 0.31.1](https://github.com/emilk/egui/tree/0.31.1/crates/epaint_default_fonts/fonts).
These include Ubuntu Light (Ubuntu Font Licence 1.0), Noto Emoji (SIL OFL 1.1),
Hack Regular (see the upstream Hack notice), and Emoji Icon Font (MIT).
Their original license texts accompany the release.
