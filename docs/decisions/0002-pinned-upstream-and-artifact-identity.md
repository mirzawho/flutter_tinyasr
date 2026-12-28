# ADR 0002: Pin TinyASR source and artifact identity

- **Status:** accepted for local development; not a release or redistribution authorization.
- **Date:** 2026-12-28
- **Requirements:** `NATIVE-001`, `BUILD-001`, `MODEL-001`
- **Issue:** [#15](https://github.com/mirzawho/flutter_tinyasr/issues/15)

## Context

Native bindings, WebAssembly adapters, model validation and artifact distribution need the same inspectable upstream identity. A floating branch or an API version copied from memory could make generated bindings and runtime/model compatibility diverge. The existing public contract already keeps FFI and worker details private and requires verified source and artifact provenance.

## Decision

Use the immutable upstream commit `39021c5372df3d311c9968583c60331e03ab097b` and the file SHA-256 inventory in [`native/upstream/tinyasr.lock.json`](../../native/upstream/tinyasr.lock.json). Validate that a source checkout's Git origin and `HEAD` match, its important source files match the locked checksums, and its manifest/header/runtime agree on the C API version. The pinned API is version 10 and the exported version symbol is `tinyasr_version()`.

Keep upstream source out of this package for this task. There are no local patches, and no model or runtime binaries are checked in. The recovered commit plus the empty patch inventory fully describes source changes at this point. Future patches must be explicit, hashed files with reviewable intent.

The pinned Cargo manifest declares `rlib` and `staticlib`, defaults to `std`, gates C exports on `c-api`, and has no direct Rust dependencies. No Cargo lockfile is tracked at the revision. The upstream Web build script is a demo recipe, not evidence that a Flutter Web or Dart Wasm artifact is packaged or supported.

## Evidence and boundaries

- The pinned C header documents version 10 and accepts recognizer formats TZF1 through TZF7 plus Silero VAD v5/v6. Runtime loading remains authoritative; do not infer that a format-compatible model will load on every target.
- TinyLID is in the same pinned crate with a separate C API header. TinyPar is an optional same-crate TPAR4 formatter. Neither gets a standalone worker/runtime identity merely because it has model bytes.
- The pinned upstream manifest and license file declare GPL-3.0-or-later. The upstream README makes a package/model license claim and attributes Silero VAD to MIT; it also cites YODAS v3 under CC BY 3.0 with per-source attribution. Record those as upstream evidence, not independent clearance of each downloadable model. Each distributed artifact still needs its own revision, content hash, notice and corresponding-source review.
- No OS, architecture, toolchain, Flutter build, browser, inference or device compatibility is claimed by this decision. The first artifact build tasks must establish those facts.

## Artifact identity

The [manifest schema](../../native/upstream/artifact-manifest.schema.json) requires the runtime repository/commit/API, SDK wrapper source identity and digest, build recipe digest, target/triple, toolchain/version, build configuration, artifact SHA-256/size, corresponding-source references and notice references. Native and Wasm artifacts use the same identity fields while keeping their targets and toolchains distinct. A manifest with a different runtime commit or API must fail validation before consumer packaging.

## Consequences

- The lock checker can reject stale source, altered ABI headers, mismatched runtime versions and artifact manifests with actionable errors.
- A clean source checkout and future build workers must use the exact commit; downstream tasks cannot silently pull a newer branch tip.
- Model licensing and per-artifact compatibility remain separate evidence items. This ADR does not authorize public package publication or artifact/model redistribution.

## Upgrade procedure

An upstream upgrade must update the full commit, relevant source checksums and any patch entries in the lock, regenerate private bindings against the new header, review model/API changes and notices, and rerun mismatch, artifact, clean-consumer and platform tests. A pin changes only through a reviewable issue/PR with the resulting evidence; it is never changed by an automatic branch update.
