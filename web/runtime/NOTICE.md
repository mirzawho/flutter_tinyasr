# TinyASR Web runtime notice

`tinyasr.wasm` is the TinyASR C API 10 runtime at
`39021c5372df3d311c9968583c60331e03ab097b`, built for
`wasm32-unknown-unknown` with Rust/Cargo 1.98.1, rustc commit
`48a229ceaefd4985c50990b14116b6d856af0985`, LLVM 22.1.8, release profile, and
`-C target-feature=+simd128` with source-path remapping. The artifact is
licensed GPL-3.0-or-later. The complete upstream license is included in
`TINYASR-LICENSE.txt` and `LICENSES/GPL-3.0-or-later.txt`.

The adjacent package asset `tinyasr-corresponding-source.zip` contains the
complete TinyASR runtime and Web build source at the pinned revision, both
ordered local patches, the exact Symphonia dependency lockfiles, the lock and
checksum inventory, the build/verification scripts, and applicable license
and notice files. Symphonia and symphonia-opus are MPL-2.0; the full text is in
`LICENSES/MPL-2.0.txt`. It excludes model weights,
training data and unrelated upstream tools. Its `source-manifest.json` binds
the source and patch inventory to this Wasm file's SHA-256. The package-level
`assets.json` also records its size, source archive hash, API version, build
recipe digest, toolchain identity and patch inventory. Flutter consumers can
find these files under `assets/packages/flutter_tinyasr/`.

The wrapper source inventory is in the same archive; the upstream archive
contains the TinyASR runtime/build source needed for this Wasm artifact. To
rebuild, use the exact pinned checkout and follow `native/upstream/README.md`; apply only the listed patch with
`scripts/apply_upstream_patches.py`, then run `scripts/build_web_candidate.sh`
with the recorded toolchain. Consumers do not need Rust or Cargo to use the
package.

TinyASR's unmodified App Store additional permission is supplied separately in
`LICENSES/TinyASR-App-Store-Exception.md`. It does not clear separately
supplied model weights, create a proprietary-use exception, or authorize a
public release of this package.
