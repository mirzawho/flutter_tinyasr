# Model management specification

**Status:** approved contract; catalog and model execution are not implemented. Model files are data inputs, not bundled in this repository.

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

## Catalog and public operations

| Method | Contract | Side effects and errors |
| --- | --- | --- |
| `all()` | Return the pinned offline catalog with identity, kind, languages, revision, runtime compatibility, compressed/uncompressed sizes and SHA-256 per artifact. | Read only; no network. `nativeError` if the catalog cannot be read. |
| `get(id)` | Resolve a descriptor from catalog or explicitly registered models. | No download/load. `modelNotInstalled`, `modelCorrupted` or collision/incompatibility errors as applicable. |
| `download(String id, {DownloadProgressCallback? onProgress, CancellationToken? cancellation})` | Fetch catalog artifacts only after explicit invocation. Verify transport and content hashes, expected format/version and dependency set; atomically commit all required files. | Managed disk write; no runtime load. `downloadFailed`, `modelCorrupted`, `insufficientStorage`, `cancelled`. |
| `load(XFile file, {required XFile vad, String? id, CancellationToken? cancellation})` | Register/validate a selected compatible recognizer and required VAD input; prepare a runtime handle. `XFile` may wrap a picked path or memory bytes. | Preserve source ownership; stage memory bytes only as needed. `modelIncompatible`, `modelCorrupted`, `insufficientStorage`, `unsupportedPlatform`, `cancelled`. |
| `loadFromAsset(String assetKey, {required String vadAssetKey, String? package, String? id, CancellationToken? cancellation})` | Read only named compatible recognizer/VAD Flutter assets and prepare a runtime handle. | Read-only application assets; may create managed runtime staging bytes. Missing assets fail with `invalidModelSource`; `modelIncompatible`, `modelCorrupted`, `insufficientStorage`, `cancelled`. |
| `downloadFromUrl(Uri uri, {required String id, required String sha256, required String revision, required Uri vadUri, required String vadSha256, ModelCompression compression = ModelCompression.none, DownloadProgressCallback? onProgress, CancellationToken? cancellation})` | Explicitly fetch custom HTTPS recognizer/VAD objects, verify each representation hash before decode, validate expanded format/metadata and install as a custom managed model. | HTTPS only; no redirects to non-HTTPS; no load until warmup/recognition. Partial data is removed on failure/cancel. `invalidModelSource`, `downloadFailed`, `modelCorrupted`, `insufficientStorage`, `cancelled`. |
| `installed()` | Return complete, validated managed installs. | Store read only; no load/network. Invalid/partial records are not listed as installed. |
| `isInstalled(id)` | Return whether verified managed bytes for this id/revision exist. | No load/network; false for missing/corrupt/incomplete. |
| `warmup(AsrModel model, {CancellationToken? cancellation})` | Idempotently load model plus declared compatible runtime dependencies into memory. | Runtime-only transition; no network. `modelNotInstalled`, `modelCorrupted`, `modelIncompatible`, `insufficientStorage`, `cancelled`. |
| `unload(model)` | Release runtime handles after uses settle. | Keep managed bytes and caller source. `modelInUse` when active. |
| `remove(id)` | Delete only SDK-managed files or unregister an external reference. | Requires unloaded/idle model; never delete caller file or app asset. `modelInUse`, `modelNotInstalled`. |

Compression metadata is explicit and versioned. The SHA-256 for an HTTPS source refers to the downloaded representation before decompression; expanded bytes are then format/version checked against TinyASR metadata. A `revision` is provenance and must not replace a hash. Catalog revisions and checksums are pinned, never fetched from moving `main`.

Recognizer readiness includes a compatible VAD dependency as declared by the pinned ABI/catalog. Validate kind, format, version and language metadata before use. TinyLID and TinyPar are auxiliary dependencies with separately validated readiness and lifetime; TinyPar attaches only to an idle recognizer and is not presented as an independent active ASR session. Avoid creating a standalone auxiliary runtime handle when the backend does not expose one.

## Progress, failure and cancellation

`DownloadProgress` reports explicit phases (`downloading`, `verifying`, `extracting`, `installing`), bytes and optional total/fraction. Unknown totals/fractions are null. Progress is monotonic within a phase and never invented. Same artifact requests can share transport; cancelling one waiter leaves a shared transfer running for remaining waiters. If no waiter remains, stop safely and remove incomplete state. A failed multi-file install is not partially reported as installed.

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
- **MOD-09:** Web quota/eviction/recovery preserves checksum and completion truth; quota failure is typed.
- **MOD-10:** recognizer, VAD, LID and TinyPar compatibility/kind are checked separately.
- **MOD-11:** model IDs do not imply language support; exact upstream codes and variants survive metadata projection.
- **MOD-12:** TinyPar attachment is rejected while a recognizer is active and cannot race model replacement.
- **MOD-13:** URI sources require HTTPS, stable revision and digest metadata; credentials are not logged.
