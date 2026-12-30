# Platform and distribution specification

**Status:** cross-platform architecture and release contract. Local macOS arm64, Android arm64-v8a/x86_64, Linux Ubuntu 22.04 x86_64 and Windows Server 2022 x86_64 candidate/consumer proofs are recorded. Android ARM64 inference passed on one Android 16/API 36 emulator with 4 KiB pages. The Web candidate has pinned package assets and local Chrome clean-consumer evidence at root and subpath. Release permission, Android physical/x86_64/16 KiB runtime, Windows client minimum/ARM64, other browsers and remaining platform minimums are unverified.

**Specification version:** 1.0 (design contract).

## Requirements and issues

| Requirement | Issues | Scenarios |
| --- | --- | --- |
| PLAT-001, NATIVE-001, BUILD-001 | #1, #15–#17, #22–#25, #30, #31, #6 | PLAT-01 through PLAT-10. |
| WEB-001, WEB-002, WEB-003 | #11, #18, #21, #30, #31 | PLAT-06 through PLAT-12. |
| QA-001, DOC-001, RELEASE-001 | #31, #33, #6 | PLAT-09 through PLAT-14 and PLAT-16. |
| EXAMPLE-001 | #29 | PLAT-15. |

## Platform evidence matrix

Each row describes required scope, not achieved support. Evidence is recorded by platform, architecture, toolchain and exact artifact/commit.

| Platform | Target | Build | Runtime/inference | Emulator/simulator | Browser | Physical device | Minimum versions / architectures |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Android | First release | Flutter 3.47.9 release APK, AAB and bundletool universal APK built with JDK 17.0.20; debug signing key only | API 10 and real fixture inference passed, including cancellation, unload/reload and public model load/remove path on one ARM64 emulator | Android 16 / API 36 Google APIs ARM64 emulator; 4 KiB pages | N/A | Not tested | Candidate min API 24; arm64-v8a and x86_64 artifacts built. x86_64 runtime, 16 KiB runtime and physical-device tests remain open. |
| iOS | First release | Local Flutter 3.47.9 debug Simulator app built with Xcode 27.3 | Not verified | Build only; simulator not run | N/A | Not verified | Open; #23 must measure and document. |
| macOS | First release | Local arm64 candidate built and bundled | Local arm64 host inference verified; no release artifact | N/A | N/A | Not verified | Open; #23 must measure and document deployment targets and supported architectures. |
| Windows | First release | Server 2022 x86_64 candidate built; 39 C API exports and system DLL dependency list verified | Server 2022 x86_64 clean consumer passed relocated real inference, cancellation and model lifecycle | N/A | N/A | Not verified | Tested baseline: Windows Server 2022 build 20348, x86_64 only; Windows client minimum and ARM64 unverified. |
| Linux | First release | Ubuntu 22.04 x86_64 candidate built; 39 C API exports, dependency list and `GLIBC_2.34` maximum verified | Ubuntu 22.04 x86_64 clean release consumer passed real inference and lifecycle smoke | N/A | N/A | Not verified | Tested baseline: Ubuntu 22.04 / glibc 2.35, x86_64 only; other distributions and architectures unverified. |
| Web | First release | Clean consumer built normal Flutter Web and Dart Wasm with packaged assets at `/` and `/nested/` | Chrome 159 ran public BYOM model lifecycle, private worker inference and public English/Persian one-shot transcription with API 10 and one thread | N/A | Chrome 159 on macOS arm64; no COOP/COEP | N/A | Open; Safari, Firefox, other OS/architectures and mobile browsers remain unverified. |

Build means artifact/link success. Runtime/inference means target code initializes and executes a smoke/inference path. Emulator/simulator, browser and physical-device runs are recorded separately; none is inferred from another. Rust target availability alone proves none of these.

## Private backend architecture

- One shared public Dart package and typed contract. Internal import boundaries isolate platform code; no `dart:ffi`/`dart:io` in Web code and no JS interop objects in the public API.
- Native Android, iOS, macOS, Windows and Linux use pinned TinyASR C ABI bindings. A private worker owns FFI memory and session lifecycle. Native libraries are prebuilt by reproducible GitHub Actions and packaged for standard Flutter builds. Consumer machines do not need Cargo.
- Web uses modern static JS interop and an explicitly packaged Worker that owns TinyASR Wasm memory. Worker/Wasm assets resolve under application subpaths and clean hosting paths. Optional SIMD/acceleration fallback is reported truthfully.
- Normal Flutter Web and actual Dart Wasm execution are separate compatibility rows. TinyASR's Wasm module is not evidence that Dart Wasm works.
- Issue #17 records the first macOS arm64 package_ffi/build-hook and clean-consumer experiment in ADR 0003. Web packaging/runtime evidence is recorded in #18/#21; Linux x86_64 candidate and consumer evidence is recorded in #25; Windows x86_64 candidate and consumer evidence is recorded in #24. Android #22 and Apple #23 remain separately open; Linux and Windows support beyond their recorded baselines is unverified.

## Reproducible artifact and source provenance

Pin the TinyASR/TinyLID upstream commit, headers, ABI, toolchains, dependencies, artifact URLs and model revisions. Record license, notices, generated-source inputs and patches. Every distributed artifact has a verified cryptographic checksum and provenance manifest. CI uses least-privilege tokens and reproducible inputs; no secret is written into artifacts/logs.

Native and Wasm runtime artifacts are built in GitHub Actions. A clean consumer validates package resolution, asset/library inclusion, linking, relocation, subpath hosting, offline boundaries and runtime capability detection. The repository example alone is not sufficient. Prebuilt artifacts must not require consumer-side Rust/Cargo.

Preserve upstream GPL and model-card obligations. The maintainer approved MIT for original project-owned material and preservation of GPL-3.0-or-later plus applicable permissions for TinyASR-derived material. The package or combined TinyASR-based work is not MIT-only. See [LICENSING.md](../../LICENSING.md), the [third-party inventory](../../THIRD_PARTY_NOTICES.md), and [ADR 0004](../decisions/0004-component-scoped-licensing.md). Do not publish, release or redistribute restricted native/model artifacts until licensing, notices, complete matching source, platform-specific evidence and release authorization are satisfied.

The tracked Web runtime packages the complete TinyASR runtime and Web build source needed for that artifact, its local patch, build recipe, notices and machine-readable artifact identity in `web/runtime/tinyasr-corresponding-source.zip`. Model weights, training data and unrelated upstream tools are not part of that runtime source bundle. The macOS, Linux and Windows candidate recipes emit a target-specific source ZIP next to each candidate library. These package assets and ignored candidate outputs are not final app releases. Issue #30 must carry the source/notice bundle and complete consuming-app source into each native release payload; Issue #6 checks the exact candidate and its consumer-facing license page. Hashes and manifests establish identity, not legal clearance or bit-identical rebuilding.

### Artifact manifest identity

Every future native or WebAssembly runtime artifact carries a machine-readable manifest with: upstream repository, full commit and C API/model-format version; Flutter wrapper and native metrics source commit/digest; build recipe path and SHA-256; target platform/triple; exact toolchain/version; profile, features and flags; artifact size and SHA-256; corresponding-source references with per-file checksums; and notice/license references. These fields are defined in [`native/upstream/artifact-manifest.schema.json`](../../native/upstream/artifact-manifest.schema.json); the current source identity is in [`tinyasr.lock.json`](../../native/upstream/tinyasr.lock.json). The wrapper source digest uses the canonical sorted path/checksum byte stream defined in `native/upstream/README.md`, and the manifest includes source records matching both the pinned upstream and wrapper repository/commit. Runtime artifacts enable the pinned `c-api` feature. Native libraries target Android, iOS, macOS, Windows or Linux; Web consumers use Wasm modules. A consumer/build check rejects a manifest whose upstream commit, API, feature set, source identities, or target/artifact kind does not match the reviewed identity. A manifest is identity evidence, not proof of a successful build or runtime test. No actual artifact manifest is checked in until a reproducible build task produces an artifact.

### Candidate payload and CI retention

The candidate packaging step places the runtime file, schema-checked manifest, complete corresponding-source archive, matching license and notice files, and a checksum list in one target-specific ZIP. The manifest binds both upstream and wrapper source inventories to the exact source archive path and hash; the package verifier checks every listed source file and notice. A second SHA-256 sidecar covers the complete candidate ZIP. The wrapper commit ID follows that repository's Git object format: TinyASR's upstream source uses 40-character SHA-1 IDs and this SHA-256 GitHub repository uses 64-character IDs.

Pull request workflows use read-only repository permissions and do not publish GitHub Releases, tags, pub.dev packages, or signed production artifacts. Each target job uploads a separately named immutable Actions artifact keyed by target, run ID and attempt. Candidate workflow artifacts are retained for 30 days and are temporary CI evidence, not a durable release archive. The current pipeline has no Rust/Cargo build cache: every candidate rebuild starts from the pinned upstream revision and locked crate archives, preventing stale native artifacts from being restored. Flutter Web build intermediates use an exact cache key over package/example dependencies, library, package assets and Web inputs, test fixtures, and the upstream/artifact schema; changing any listed build input produces a cache miss. Cache contents are disposable acceleration only and never satisfy artifact identity or integrity checks.

If one target job fails, fix the failure and rerun that target's job. The rerun creates an artifact with a new attempt-qualified name; retain the earlier candidate for audit, but do not substitute it into a candidate set without checking that its manifest points to the exact same source commit, upstream lock, recipe, target and toolchain. A future release workflow must download the selected successful target artifacts, verify their candidate ZIP sidecars and manifests, and promote those same bytes. It must not rebuild them silently. If identity or source differs, rerun the complete candidate matrix for one commit instead of combining incompatible results.

## Web assets, storage and offline boundary

Package worker/Wasm assets explicitly and resolve them relative to the application base path. Test clean deployment under a subpath and documented caching headers. Explicitly selected application assets may be fetched; catalog/model URLs are never contacted unless a download method is called. Inference, monitoring and logs do not make network requests.

Browser model bytes use verified persistent storage with quota handling, atomic completion markers, corruption recovery and caller-source ownership. Keep browser storage semantics separate from native filesystem semantics. Browser RSS is not exposed as if it were directly measurable.

## Planned source and dependency boundaries

Create code only when an issue owns it. The intended layout keeps public exports and shared types separate from backend imports:

```text
lib/flutter_tinyasr.dart
lib/src/{model,transcribe,language,monitor,audio,errors,runtime,logs}/
lib/src/storage/{native,web}/
lib/src/monitor/{native,web}/
lib/src/runtime/{native,web}/
native/                 pinned ABI bindings/build inputs and notices
web/                    explicitly packaged worker/Wasm assets
test/                   shared Dart contract and unit tests
integration_test/       platform runtime and consumer-facing tests
example/                six-target Flutter reference app
scripts/                reproducible build, checksum and validation tools
.github/workflows/      native/Wasm artifacts, checks and consumer qualification
```

Shared Dart code owns value types, validation and portable normalization. Native FFI, JS interop, worker protocols, platform storage and process/device measurement adapters stay in private platform-specific modules. Tests distinguish pure Dart contracts, native builds, target runtime tests, browser tests and physical-device observations. Add only dependencies needed by a delivered issue; recorder packages belong to the example, not the SDK.

## Acceptance scenarios

- **PLAT-01:** all six platforms remain first-release scope and appear in CI, docs and the example plan.
- **PLAT-02:** each artifact records upstream commit, ABI, toolchain, inputs, notices and checksum.
- **PLAT-03:** consumer build succeeds without installing Rust/Cargo and links the packaged artifact for its target.
- **PLAT-04:** Android includes actual device evidence and a measured 16 KiB page-size compatibility result before claiming it.
- **PLAT-05:** iOS device, simulator and macOS results are separate and use tested deployment targets.
- **PLAT-06:** Windows/Linux artifacts are relocatable in clean consumers and record architecture/OS evidence.
- **PLAT-07:** Web worker/Wasm loads from a subpath with no native-only imports and capability fallback is truthful.
- **PLAT-08:** normal Flutter Web and Dart Wasm are separately tested.
- **PLAT-09:** model download is explicit; offline inference and diagnostics issue no remote audio/telemetry request.
- **PLAT-10:** clean-consumer checks validate installed artifacts, not just the repository example.
- **PLAT-11:** browser quota/corrupt installation failure never appears installed and recovers without deleting caller-owned sources.
- **PLAT-12:** exact platform, runtime, browser and physical-device evidence is recorded without extrapolation.
- **PLAT-13:** notices, licenses, checksums and corresponding source are present before candidate distribution.
- **PLAT-14:** public publication is blocked until the authorized release checklist is satisfied.
- **PLAT-15:** the reference app uses only the public SDK, owns recorder permissions/capture, and documents a journey for each first-release platform.
- **PLAT-16:** consumer-facing recipes and deployment instructions match executable examples and state their actual platform availability.
