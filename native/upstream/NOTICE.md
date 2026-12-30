# TinyASR native runtime notice

Native TinyASR runtime libraries built by this package use TinyASR C API 10
from the pinned revision in `tinyasr.lock.json`, plus its exact ordered local
patches. The runtime and TinyASR-derived patches retain GPL-3.0-or-later terms
and the applicable App Store additional permission. The compressed-audio
decoder pins Symphonia 0.6.1 and symphonia-opus 0.1.3; its dependency versions,
license expressions and checksums are in `rust-dependencies.json`. Its
corresponding-source bundle carries all locked crate archives and the MPL-2.0
text. Full license, third-party and corresponding-source details are in `LICENSING.md`,
`THIRD_PARTY_NOTICES.md`, and the adjacent source bundle's
`source-manifest.json`.

The source manifest records the native artifact SHA-256, target, pinned source
revision, API version, patch inventory, Rust dependency sources, build recipe
and notices. It does not
establish platform support or authorize release distribution. The consuming
application's complete matching source and notices must be included by its
release package.
