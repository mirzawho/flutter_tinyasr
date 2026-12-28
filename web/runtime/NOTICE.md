# TinyASR Web runtime notice

The `tinyasr.wasm` runtime is built from TinyASR revision
`39021c5372df3d311c9968583c60331e03ab097b` and is licensed by its upstream
project under GPL-3.0-or-later. The complete upstream license text is included
in `TINYASR-LICENSE.txt`.

The matching source identity, per-file checksums and local patch inventory are
in `native/upstream/tinyasr.lock.json`. The single local source patch is listed
in the package `assets.json`. Obtain that exact upstream revision, apply only
the listed patch with `scripts/apply_upstream_patches.py`, and use
`scripts/build_web_candidate.sh` with Rust/Cargo 1.98.1 to rebuild the Wasm
candidate. The manifest records its SHA-256, byte size and build recipe digest.

This notice records upstream attribution and source identity. It does not
clear any separately supplied model for redistribution or authorize a public
release of this package.
