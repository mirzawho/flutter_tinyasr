# Model management specification

**Status:** approved contract; offline catalog enumeration and verified explicit catalog downloads, plus BYOM registration and model lifecycle, are implemented for native and Web backends. One-shot public transcription is implemented on native macOS arm64 and Chrome 159 on macOS arm64 with Dart JavaScript and Dart Wasm. Other platform runtime evidence is recorded separately. Model files are downloaded only after an explicit call and are not bundled in this repository.

**Specification version:** 1.0 (design contract).

## Requirements and issues

| Requirement | Issues | Scenarios |
| --- | --- | --- |
| MODEL-001 | #13, #18, #19 | MOD-01 through MOD-09. |
| MODEL-002 | #2 | MOD-01 through MOD-06. |
| BYOM-001 | #13, #26, #29, #33 | MOD-07 through MOD-13. |
| LANG-001, FMT-001 | #8, #9 | MOD-10 through MOD-12. |

## Identity and typed handles

`AsrModel` is an immutable handle/descriptor, not a path or pointer. It carries a stable id, `ModelKind` (`recognizer`, `languageIdentification`, `paragraphFormatting`), `ModelSourceKind` (`catalog`, `selectedFile`, `asset`, `customUrl`), validated language codes, upstream/runtime compatibility, revision, artifact hashes/sizes where known, ownership and storage/runtime snapshots. A catalog entry does not prove bytes are installed, valid or loaded. Resolve handles against the owning `FlutterASR` instance. Passing a handle to another instance fails with `modelNotOwned` before backend use.

Do not infer supported languages by splitting a model ID. Obtain validated metadata from the pinned runtime/catalog. Keep upstream language codes and script variants unchanged. Reject collisions between catalog, registered and custom ids unless the caller selects an unambiguous explicit id.

## Store and runtime ownership

Managed catalog/custom downloads are stored under SDK-owned app storage and may be shared on disk across instances using atomic writes and locking. Loaded handles are instance-owned. A custom file path remains caller-owned and is never copied, overwritten or removed by `unload`, `remove` or `dispose`. Memory-backed `XFile` and Flutter assets may be copied into an SDK-owned temporary/managed location when a backend requires a path; the original buffer or asset remains untouched. Cleanup follows the storage/runtime state machine in [runtime](runtime.md).

Web custom sources use browser persistence with integrity metadata and quota-aware failure/recovery. The Web asset loader may read an explicitly named Flutter asset. Neither behavior permits an implicit catalog fetch.

### Browser managed storage (Issue #18)

The Web storage adapter is a private implementation seam for the common model store; it does not add a Web-only public model API. It accepts only catalog and custom-URL managed installs. Picked files and application assets remain caller-owned and are not imported or deleted by this adapter.

The adapter prefers the origin-private file system (OPFS) for content and falls back to IndexedDB when OPFS cannot be opened. IndexedDB stores versioned model manifests, incomplete stage records, and payloads when it is the selected adapter. An OPFS-backed manifest records that adapter explicitly, so a later process does not silently reinterpret its payload location. `BrowserStorageInfo` reports the selected adapter, the browser's current persisted-storage status (nullable if unavailable), and optional origin-wide usage/quota estimates. These estimates do not represent device RAM or free disk, and persisted storage can still be removed by the user or browser. The adapter never prompts for persistence permission.

Schema version 1 records the stable model id, source kind, revision, selected adapter, optional runtime-compatibility tag, commit time, and each artifact's name, installed SHA-256 and size. BYOM artifacts also retain source URL (without query credentials), compression, source digest/size, detected format, and computed installed digest/size. Payload files are named by SHA-256 so multiple manifests can share dependencies. Before staging, every supplied artifact is copied and its declared SHA-256 is recomputed with the asynchronous Web Crypto API. Installation writes an incomplete stage record, persists all content-addressed artifacts, then publishes the complete manifest and removes the stage record in one IndexedDB transaction. A hash mismatch, failed write, cancellation, or quota error cannot publish a new complete manifest; replacing an install leaves its previous manifest usable until the atomic commit succeeds. This layer verifies byte identity, not TinyASR model-format or runtime compatibility; the caller must perform those checks before invoking the adapter.

All adapter reads and mutations take one origin-wide exclusive Web Lock. This serializes adapter instances in separate tabs and keeps removal/recovery from racing an in-progress artifact read or install. IndexedDB transactions provide the atomic manifest commit. On open, recovery drops abandoned stages, verifies every manifest payload, removes incomplete/corrupt manifests, and garbage-collects candidate payloads whose hashes can be recovered from abandoned stages or invalid manifests while preserving every still-referenced payload. Missing or altered content makes `isInstalled` return false and never triggers a network request. Removal only unregisters a managed install and garbage-collects its no-longer-referenced payloads.

The browser smoke exercises OPFS and the forced IndexedDB fallback in headless Chrome, including reload, content reads, shared VAD retention, injected quota failures at each staged-write/commit boundary, cancellation, cross-tab coordination, missing-payload detection, and removal of the adapter's IndexedDB database and OPFS directory followed by reload. Synthetic smoke bytes prove storage behavior only; they do not prove that the adapter validates TinyASR model format or runtime compatibility. The validation record in [testing](../testing.md) identifies the exact browser and the limits of the evidence.

## Catalog and public operations

The bundled catalog schema, pinned source provenance, artifact hashes, storage layout, revision behavior and mirror rules are documented in [Model catalog and downloads](../model-catalog.md).

| Method | Contract | Side effects and errors |
| --- | --- | --- |
| `all()` | Return the pinned offline catalog with identity, kind, languages, revision, runtime compatibility, compressed/uncompressed sizes and SHA-256 per artifact, marked installed only when matching local bytes verify. | Reads bundled metadata and local managed-store state; no network. Invalid local cache records may be cleaned. `nativeError` if the catalog cannot be read. |
| `get(id)` | Resolve a descriptor from catalog or explicitly registered models. | No download/load. `modelNotInstalled`, `modelCorrupted` or collision/incompatibility errors as applicable. |
| `download(String id, {Uri? sourceBaseUri, DownloadProgressCallback? onProgress, CancellationToken? cancellation})` | Fetch catalog artifacts only after explicit invocation. Verify both transferred and installed hashes, expected format and dependency set; atomically commit all required files. | Managed native/browser storage; no runtime load. Optional HTTPS mirror base retains the pinned artifact identity. `invalidModelSource`, `downloadFailed`, `modelCorrupted`, `insufficientStorage`, `modelInUse` during replacement, `cancelled`. |
| `load(XFile file, {required XFile vad, String? id, CancellationToken? cancellation})` | Register/validate a selected compatible recognizer and required VAD input; prepare a runtime handle. `XFile` may wrap a picked path or memory bytes. | Never modify or delete caller input. Native loading uses stable SDK-owned temporary copies; Web retains an in-memory copy for unload/warmup. `modelIncompatible`, `modelCorrupted`, `insufficientStorage`, `unsupportedPlatform`, `cancelled`. |
| `loadFromAsset(String assetKey, {required String vadAssetKey, String? package, String? id, CancellationToken? cancellation})` | Read only named compatible recognizer/VAD Flutter assets and prepare a runtime handle. | Read-only application assets; may create managed runtime staging bytes. Missing assets fail with `invalidModelSource`; `modelIncompatible`, `modelCorrupted`, `insufficientStorage`, `cancelled`. |
| `downloadFromUrl(Uri uri, {required String id, required String sha256, required String revision, required Uri vadUri, required String vadSha256, ModelKind kind = ModelKind.recognizer, Uri? tinylidUri, String? tinylidSha256, Uri? tinyparUri, String? tinyparSha256, ModelCompression compression = ModelCompression.none, DownloadProgressCallback? onProgress, CancellationToken? cancellation})` | Explicit custom HTTPS recognizer/VAD sources, with optional TinyLID and TinyPar artifacts. | Requires a stable id/revision and source SHA-256 per artifact. The shared downloader checks HTTPS redirects, wire hashes, decompressed signatures, bounded sizes and cancellation; native and browser stores atomically persist all supplied artifacts with observed source size and installed hash provenance. `kind: ModelKind.languageIdentification` treats the primary URL as TinyLID and requires its compatible VAD URL; nested TinyLID/TinyPar URLs are rejected for that model kind. Installation does not warm a model. Signed URL query data is omitted from persisted provenance and SDK diagnostics. |
| `installed()` | Return complete, validated managed installs. | Store read only; no load/network. Invalid/partial records are not listed as installed. |
| `isInstalled(id)` | Return whether verified managed bytes for this id/revision exist. | No load/network; false for missing/corrupt/incomplete. |
| `warmup(AsrModel model, {CancellationToken? cancellation})` | Idempotently load model plus declared compatible runtime dependencies into memory. | Runtime-only transition; no network. `modelNotInstalled`, `modelCorrupted`, `modelIncompatible`, `insufficientStorage`, `cancelled`. |
| `unload(model)` | Release runtime handles after uses settle. | Keep managed bytes and caller source. `modelInUse` when active. |
| `remove(id)` | Delete only SDK-managed files or unregister an external reference. | Requires unloaded/idle model; never delete caller file or app asset. `modelInUse`, `modelNotInstalled`. |

Compression metadata is explicit and versioned. The SHA-256 for an HTTPS source refers to the downloaded representation before decompression; expanded bytes are then format/version checked against TinyASR metadata. A `revision` is provenance and must not replace a hash. Catalog revisions and checksums are pinned, never fetched from moving `main`.

Recognizer readiness includes a compatible VAD dependency as declared by the pinned ABI/catalog. Validate kind, format, version and language metadata before use. TinyLID is an explicit language-identification model with its own runtime handle and required VAD; it never becomes a recognizer or downloads implicitly. TinyPar remains an auxiliary dependency that attaches only to an idle recognizer and is not presented as an independent active ASR session.

## Progress, failure and cancellation

`DownloadProgress` reports explicit phases (`downloading`, `verifying`, `extracting`, `installing`), bytes and optional total/fraction. Unknown totals/fractions are null. Progress is monotonic within a phase and never invented. Same artifact requests can share transport; cancelling one waiter leaves a shared transfer running for remaining waiters. If no waiter remains, stop safely and remove incomplete state. A failed multi-file install is not partially reported as installed. Network chunks are written to SDK-owned temporary storage; the current verifier reads each complete compressed artifact into memory before bounded decompression and atomic install.

## Disposal error rule

After `FlutterASR.dispose()` begins, every other namespace operation fails with `engineDisposed`, even where an operation row lists only its domain-specific errors. Disposal is idempotent and waits for active reads, downloads, runtime work and cleanup to settle safely.

## Acceptance scenarios

- **MOD-01:** catalog metadata and supported language codes match the pinned source/revision; catalog listing never opens a network connection.
- **MOD-02:** only explicit catalog/custom HTTPS methods fetch bytes; hash, version, format and VAD mismatch fails closed.
- **MOD-03:** download produces verified managed storage while `isInstalled` remains independent from `isLoaded`.
- **MOD-04:** concurrent same-artifact downloads do not corrupt storage; one cancellation does not invalidate another subscriber.
- **MOD-05:** cancellation, insufficient space, truncation and invalid archives leave no completed installation.
- **MOD-06:** remove/unload reject active models; dispose never deletes a managed installation.
- **MOD-07:** selected XFile paths and bytes can register a custom model without changing caller data.
- **MOD-08:** only explicit Flutter asset keys are read; app assets are never deleted or treated as implicit catalog downloads.
- **MOD-09:** Web quota/eviction/recovery preserves checksum and completion truth; quota failure is typed, previous valid installs survive failed replacement, and recovery never makes an implicit network request.
- **MOD-10:** recognizer, VAD, LID and TinyPar compatibility/kind are checked separately.
- **MOD-11:** model IDs do not imply language support; exact upstream codes and variants survive metadata projection.
- **MOD-12:** TinyPar attachment is rejected while a recognizer is active and cannot race model replacement.
- **MOD-13:** URI sources require HTTPS, stable revision and digest metadata; credentials are not logged.
