# TinyASR native runtime notice

Native TinyASR runtime libraries built by this package use TinyASR C API 10
from the pinned revision in `tinyasr.lock.json`, plus the exact local patch
listed there. The runtime and patch retain GPL-3.0-or-later terms and the
applicable App Store additional permission. Full license, third-party and
corresponding-source details are in `LICENSING.md`,
`THIRD_PARTY_NOTICES.md`, and the adjacent source bundle's
`source-manifest.json`.

The source manifest records the native artifact SHA-256, target, pinned source
revision, API version, patch inventory, source recipe and notices. It does not
establish platform support or authorize release distribution. The consuming
application's complete matching source and notices must be included by its
release package.
