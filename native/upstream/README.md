# Pinned TinyASR source

The machine-readable source identity is [tinyasr.lock.json](tinyasr.lock.json). It pins `dkaraush/tinyasr` at `39021c5372df3d311c9968583c60331e03ab097b` and records both Git blob IDs and SHA-256 values for the C headers, relevant Rust modules, Cargo manifest, license, upstream README and Web build recipe. The validator reads those blobs from the pinned Git tree, so an untracked or substituted worktree file cannot satisfy the inventory. The lock is not a copy or fork of upstream source; no upstream code or model binaries are vendored here.

## Recover and validate source

Use a clean checkout and the exact immutable revision:

```sh
upstream_dir="$(mktemp -d)/tinyasr"
git clone --no-checkout https://github.com/dkaraush/tinyasr.git "$upstream_dir"
git -C "$upstream_dir" fetch --depth 1 origin 39021c5372df3d311c9968583c60331e03ab097b
git -C "$upstream_dir" checkout --detach 39021c5372df3d311c9968583c60331e03ab097b
python3 scripts/check_upstream_lock.py --source-dir "$upstream_dir"
```

The check requires Python 3.9 or newer, the Git CLI and a clean tracked working tree. Its Cargo manifest reader handles only the simple locked package, library, feature and direct-dependency keys and uses no third-party packages. It checks `HEAD`, `origin`, each source path's pinned tree blob ID and SHA-256, the Cargo package/crate/features, the declared C API version and symbol, and the absence of a tracked `Cargo.lock` at the pinned revision. It rejects unsafe source/patch paths across POSIX and Windows path forms. It does not build or claim any platform artifact.

## Pinned source references

All links below resolve at the immutable revision in the lock:

| Source | Purpose |
| --- | --- |
| [Cargo.toml](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/Cargo.toml) | Crate version, license, crate types, features and direct dependencies. |
| [Cargo license](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/LICENSE) | Upstream GPL-3.0-or-later text. |
| [C API header](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/include/tinyasr.h) | Public C symbols, runtime/model API version and accepted model formats. |
| [TinyLID C API header](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/include/tinylid.h) | TinyLID functions and ownership/API boundary. |
| [Runtime API implementation](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/src/lib.rs) and [C exports](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/src/ffi.rs) | Version implementation and C ABI wrappers. |
| [Model compatibility](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/src/model.rs) and [VAD reader](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/src/onnx.rs) | Model parsing and ONNX/VAD loading paths. |
| [Upstream README](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/README.md) | Upstream model, dataset and third-party license statements. |
| [Web demo build recipe](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/web/build.sh) | Upstream Wasm build variants; not a Flutter compatibility proof. |

Run the offline validator regression tests with:

```sh
python3 scripts/test_upstream_lock.py
```

They use a temporary synthetic Git repository to test valid lock input, API and checksum mismatch, untracked inventory paths, unsafe Windows paths, nested artifact provenance and C API feature requirements. The tests validate the checker; they are not a fresh TinyASR checkout or a runtime test. When a real artifact manifest exists, also pass `--artifact-manifest <path>` to the checker; this verifies its upstream/API identity, build feature names and required provenance fields.

## Runtime and dependency inventory

At the pinned revision, `Cargo.toml` identifies crate `tinyasr` version `0.1.0`, edition 2024, license `GPL-3.0-or-later`, and `license-file = "LICENSE"`; it emits `rlib` and `staticlib`, defaults to `std`, and offers optional `c-api`. Its direct `[dependencies]` table is empty, and there is no tracked `Cargo.lock`. The validator compares the Cargo license-file path to the lock. The C ABI is gated by `c-api`. The public C version query is `tinyasr_version()`; Rust `version()` returns API/model-format version 10. The version comment in `include/tinyasr.h` and the implementation in `src/lib.rs` are checked together. Do not infer Flutter platform compatibility from these crate types or the upstream Web demo.

Patch `0002-compressed-audio-decoder.patch` adds a separate `audio-decode` feature and makes the package's existing `c-api` feature enable it. It pins Symphonia `0.6.1` and `symphonia-opus` `0.1.3`; both native and Web lockfiles are in the patch. The complete 26-crate locked registry dependency inventory, license identifiers, and crate checksums are recorded in [rust-dependencies.json](rust-dependencies.json). Source packaging includes the exact `.crate` archives and verifies each archive against its lock checksum. Symphonia crates are MPL-2.0; the notice also records the IETF RFC excerpts attributed by `symphonia-opus` under TLP 5 section 3.c.

| Component | Pinned evidence | Compatibility / license evidence | Remaining evidence |
| --- | --- | --- | --- |
| Runtime and C API | `Cargo.toml`, `LICENSE`, `include/tinyasr.h`, `src/lib.rs`, `src/ffi.rs` at the locked commit | Upstream declares GPL-3.0-or-later. API/model-format version is 10. Default feature is `std`; C exports require `c-api`. | Flutter packaging, exported dynamic-library shape, toolchain and platform support are not established by this pin. |
| Recognizer | `.tzf` input; the pinned header lists TZF1–TZF7 compatibility. | The pinned upstream README says its model files are GPL-3.0-or-later and says models were trained primarily on YODAS v3 (CC BY 3.0) with per-source attribution. | Each catalog/custom artifact still needs its own revision, hash, format and notice evidence before distribution. |
| VAD | `silero_vad.onnx`; pinned header accepts Silero VAD v5 or v6. | Upstream README attributes Silero VAD to MIT. | The exact model file revision, checksum and accompanying notices must be recorded by the artifact/model task. |
| TinyLID | Included in the same pinned crate; own `include/tinylid.h` API and upstream `.bin` example. | Upstream README describes TinyLID as part of the library/model bundle. Do not treat this statement as a per-file license review. | Exact model revision, checksum, corresponding source and independent license evidence remain required. |
| TinyPar | Optional same-crate `.tpar` model; pinned API describes TPAR4 formatting. | Upstream README's package/model statement is recorded, not generalized into independent asset clearance. | Exact model revision, checksum and notices remain required before distribution. |
| Rust decoder dependencies | The pinned upstream has no direct Cargo dependencies. Patch 0002 adds Symphonia 0.6.1 and symphonia-opus 0.1.3; its two lockfiles pin 26 registry packages in total. | The inventory records each crate's SPDX expression and crates.io checksum. Symphonia and symphonia-opus are MPL-2.0; their complete source archives and license text are included in corresponding-source bundles. | The dependency set applies only when patch 0002 is applied and `c-api` is enabled. Build inputs still require the recorded target toolchain and flags. |

The complete model/asset license decision is still a release gate. No model file is included in this repository. See the [source decision](../../docs/decisions/0002-pinned-upstream-and-artifact-identity.md) and [distribution specification](../../docs/specs/distribution.md).

The maintainer-approved component policy is recorded in [ADR 0004](../../docs/decisions/0004-component-scoped-licensing.md). Original wrapper code is MIT only where project contributors hold the necessary rights; the TinyASR-derived runtime, bindings, patch and model artifacts retain their upstream terms. The App Store permission is a later, exact upstream grant and is preserved separately from the pinned engine commit. The pinned model repository's checkpoint manifest is useful provenance evidence, not proof that every quantized model has a matching original checkpoint. The macOS, Linux and Windows native candidate recipes create a target-specific corresponding-source ZIP next to each library; the final consuming-app package must carry that bundle and its complete matching source under Issues #30 and #6.

## Linux x86_64 candidate

`scripts/build_linux_candidate.sh` is constrained to a native Ubuntu 22.04 x86_64 host with glibc 2.35, Rust/Cargo 1.98.1, GCC 11.4.0 and GNU binutils 2.38. It builds `x86_64-unknown-linux-gnu` with the generic `x86-64` CPU target, links an explicit C API shared object, and refuses another distribution, architecture or toolchain. The recipe validates the locked upstream source and patch, runs the upstream tests, and checks the final ELF machine, all 39 header exports, dynamic dependencies, lack of embedded RPATH/RUNPATH and maximum glibc symbol version. It writes the ignored `native/artifacts/linux-x86_64/libtinyasr.so`, SHA-256 sidecar and target identity JSON. No generated library is committed.

The Flutter code-assets hook accepts that file only for Linux x86_64. It checks the checksum, little-endian ELF64 machine identity, TinyASR revision, API 10 and glibc baseline before registering the same `tinyasr` asset ID used on native platforms. A missing, corrupt or wrong-architecture candidate fails the Linux consumer build with an actionable error. The package does not search the current directory or `LD_LIBRARY_PATH`; Flutter bundles the shared library with the application.

Hosted workflow run [52426000234](https://github.com/mirzawho/flutter_tinyasr/actions/runs/52426000234) passed the candidate build, full 49-test Flutter suite, real Linux inference/lifecycle smoke and relocated read-only clean consumer. The observed `DT_NEEDED` libraries were `libm.so.6`, `libgcc_s.so.1` and `libc.so.6`, with the standard x86_64 dynamic loader; the greatest required GLIBC symbol was `GLIBC_2.34`. This evidence qualifies only the recorded Ubuntu 22.04 x86_64 environment; it does not claim another Linux distribution or architecture. See the [full evidence](../../docs/testing.md).

## Windows x86_64 candidate

Hosted workflow run [52445192132](https://github.com/mirzawho/flutter_tinyasr/actions/runs/52445192132) passed on Windows Server 2022 Datacenter build 20348 x86_64 with Rust/Cargo 1.98.1, Visual Studio 17.14.37930.15, MSVC 14.44.35207 and Windows SDK 10.0.26100.0. The recorded candidate SHA-256 was `5d86196fc29d8caa108ab7efec769859855f4e1a3105c2babf28c97b9c6a0131`; its 39-symbol export list predates Issue #7's compressed-audio export. The fresh pinned checkout verified API 10, 17 source checksums and the then-current patch; upstream tests passed 33 tests and 2 doctests. The complete Flutter suite passed 49 tests, and the Cargo-free relocated clean consumer passed file/asset inference, cancellation, repeated model lifecycle, read-only bundle execution, a synthetic per-user model-cache install/read/remove, missing-runtime and invalid-candidate checks. This is historical evidence for the earlier artifact; the Issue #7 candidate requires a new Windows build and decoder export check. It does not establish a Windows client minimum or ARM64 support. See the [full evidence](../../docs/testing.md).

## Custom model compatibility

The upstream header lists supported model formats, but file extensions alone are not compatibility proof. The runtime validates model bytes and metadata during load. A caller-supplied recognizer still needs a compatible `.tzf` format and its required VAD; arbitrary ONNX/PyTorch recognizers are outside this upstream contract. Native and Web artifacts must each match the recorded runtime/API identity, while target-specific linkage, toolchain and browser/native behavior are qualified separately. A failed runtime load remains an explicit incompatibility error.

## Local patch policy

The lock records two ordered local patches under `native/upstream/patches/`. Patch 0001 moves the MMLA output-column offset after the panel start so the pinned upstream debug test does not underflow an unsigned offset; it preserves `(row - r0) * stride + column - c0`. Patch 0002 adds the bounded Symphonia decoder and its pinned Cargo dependencies. Both paths and SHA-256 values are part of `tinyasr.lock.json`; `scripts/apply_upstream_patches.py` validates the clean pinned checkout and each patch hash, checks `git apply --check`, then applies them in order. Native and Web candidate recipes run upstream unit/doc tests after applying them, then reverse them in reverse order so the recovered source checkout is clean. Do not change a patch without updating its hash and review evidence.

## Artifact identity and build boundary

The [artifact manifest schema](artifact-manifest.schema.json) defines identity for both native and WebAssembly consumers: TinyASR repository/commit/API; Flutter wrapper source commit and digest; build recipe path/digest; target and target triple; toolchain/version; profile/features/flags; artifact path, size and SHA-256; corresponding-source archives with per-file hashes; and notice references. Runtime build features must include `c-api` and must exist in the pinned feature inventory. Native libraries target Android, iOS, macOS, Windows or Linux; Wasm modules target Web. Each `correspondingSource` entry pins a repository, full commit, the path and SHA-256 of the containing source archive, and a non-empty `files` list with the SHA-256 of each exact source file. The archive entries identify the files inside the source archive, not local runner paths. There must be entries for both the declared TinyASR revision and wrapper revision. TinyASR uses SHA-1 object IDs; this repository uses SHA-256 object IDs, so a full source commit may contain 40 or 64 lowercase hexadecimal characters according to its repository's object format. The wrapper digest is computed by sorting those wrapper file records by UTF-8 bytes of the repository-relative path, then concatenating each path's UTF-8 bytes, one NUL byte, the lowercase 64-byte ASCII file SHA-256, and one LF byte. `wrapper.sourceSha256` is the SHA-256 of that complete byte stream. Repository URLs must not contain credentials, query strings or fragments. A manifest records identity evidence; it does not claim that a build or runtime check passed.

`scripts/package_runtime_candidate.py` combines a built runtime and its verified corresponding-source archive into a candidate ZIP. The ZIP carries the exact runtime file, manifest, complete source ZIP, matching license/notice files, and `SHA256SUMS.txt`; the adjacent `.sha256` covers that complete ZIP. Its verifier rechecks the manifest against `tinyasr.lock.json`, the artifact and source archive hashes, every upstream and wrapper source file, and every notice reference. Use a distinct artifact ID for each target/build attempt. The candidate ZIP and outer GitHub Actions artifact have different checksums: the manifest identifies the runtime, the sidecar identifies the candidate ZIP, and Actions records a digest for the uploaded workflow artifact.

The workflow uses uniquely named actions/upload-artifact v4 outputs per target, run ID and attempt. These workflow artifacts are immutable and expire after 30 days; they are CI candidates, not a durable release archive or publication. A retry creates a new named artifact. A release must select and verify the exact successful target candidates by manifest and checksum; it must not silently rebuild or mix unrelated run outputs.

The pinned default Cargo crate types are `rlib` and `staticlib`, not a guaranteed shared-library ABI. `web/build.sh` contains upstream demo Wasm builds, including SIMD and multi-thread variants; it does not prove Flutter Web/Dart Wasm compatibility or asset packaging. `scripts/build_web_candidate.sh` validates a clean pinned checkout, requires Rust/Cargo 1.98.1, fetches and verifies locked crate sources, runs host unit/doc tests, builds the single-thread `wasm32-unknown-unknown` SIMD128 C API wrapper, writes an ignored artifact and checksum sidecar, and restores the local patches. It does not claim a scalar fallback, relaxed SIMD, shared-memory threads or consumer packaging. `scripts/test_web_runtime_smoke.sh` exercises the candidate and private worker in Chrome. Platform tasks must select and validate linkage, toolchains and consumer behavior explicitly. Consuming Flutter applications must not need Rust or Cargo.

## Upgrade procedure

1. Open a bounded change against `NATIVE-001`, `BUILD-001` or `MODEL-001`; inspect upstream changelog, source, headers, features, model formats and notices at a proposed full commit.
2. Compare the C API and runtime/model-format version. Review ownership/lifetime changes, model/VAD/TinyLID/TinyPar compatibility, license evidence and build/link changes before updating the pin.
3. Regenerate private bindings from the new pinned header in the binding task. Do not hand-edit generated output or silently change the Dart API.
4. Update the lock commit and source SHA-256 values; record every local patch; update artifact-manifest schema/compatibility only when actual inputs require it.
5. Run the lock checker on a fresh exact checkout, lock regression tests, native and Web artifact builds, mismatch checks, clean-consumer checks and relevant runtime/platform tests. Update the catalog only with verified model identities.
6. Merge the reviewed source pin only with its recorded evidence. Keep publication and redistribution behind the separate license, corresponding-source and release gates.
