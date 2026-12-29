# Model catalog and downloads

## Offline catalog

`assets/model_catalog/v1.json` is bundled as a Flutter asset. Constructing
`FlutterASR()` and calling `asr.model.all()` do not access the network. The
catalog parser accepts schema version 1 and validates stable IDs, kinds,
languages, full pinned revisions, artifact bindings, HTTPS source URLs, sizes,
checksums and supported formats before exposing typed `AsrModel` descriptors.

Catalog revision `tinyasr-api-10-models-fd84d0d9d53869464859e521b7e783ddae89f056`
contains `en-fa`, `fa`, `fr-de`, `tinylid` and `tinypar`. Recognizer languages
come from the pinned checkpoint configuration. LID and paragraph-formatting
language lists come from their pinned metadata. The catalog pins TinyASR
`39021c5372df3d311c9968583c60331e03ab097b`, C API 10, and the model repository
revision `fd84d0d9d53869464859e521b7e783ddae89f056`. It also records the pinned
checkpoint manifest hash and artifact license identifiers. The source lock and
the catalog data are committed; model binaries are not.

Each artifact exposes its license statement, provenance status, and verified
license/notice links through `AsrModelArtifact`. Custom BYOM artifacts leave
these fields null. The pinned model revision contains the model card, GPL text,
App Store permission, and a checkpoint manifest. That manifest identifies
checkpoint files and marks some weights as dequantized, but it does not
establish an original training checkpoint for every runtime artifact. The
upstream README attributes training primarily to YODAS v3 (CC BY 3.0) and
points to per-source attribution; a model distributor must preserve applicable
model-card and dataset attribution rather than relying on the catalog hash.

The VAD record pins the exact downloaded bytes and preserves Silero's MIT
attribution. Its ONNX format does not encode an exact Silero release, and the
pinned model-repository files do not record the upstream Silero source commit.
The catalog marks that provenance unresolved; it does not present the license
attribution as complete source clearance.

Each artifact records two identities:

- `sourceSha256` and `sourceSizeBytes` cover the exact transferred response
  representation, before decompression.
- `installedSha256` and `installedSizeBytes` cover the bytes stored for the
  runtime after decompression.

`revision` and Git commit IDs describe provenance; neither substitutes for a
content hash. The downloader checks the response length when supplied, caps
input at the pinned size, checks the complete source hash, performs bounded
gzip extraction, checks installed length/hash, then checks the declared TZF,
TLID, TPAR or ONNX structure. Redirects are limited and may only continue to
HTTPS. Failures, cancellation and truncated data do not publish an install.

## Explicit download and mirrors

```dart
final asr = FlutterASR();
final models = await asr.model.all(); // Bundled metadata; no request.
final model = await asr.model.download(
  'en-fa',
  onProgress: (progress) => print(progress.phase),
);
assert(model.isInstalled && !model.isLoaded);
await asr.dispose();
```

`download` is the only catalog network operation. It fetches the artifacts
bound to the selected ID, installs them atomically, and returns a typed handle
without loading a recognizer. An already installed, verified matching revision
is reused without requests. A changed catalog revision is downloaded explicitly;
the previous complete install stays available until the replacement commits.
Replacement is rejected while that store has the previous revision loaded or
leased.

`sourceBaseUri` optionally points to an HTTPS mirror base. The catalog artifact
path is appended to that base. A mirror cannot change the pinned expected
lengths, hashes, compression or formats. The URI cannot contain credentials,
query parameters or a fragment. Redirect targets must remain HTTPS. In a
browser, the artifact host must permit the app origin using CORS. Callers must
not put credentials or signed URLs in logs.

This operation accepts catalog IDs only. Arbitrary custom HTTPS model imports
through `downloadFromUrl` remain unimplemented and tracked by the BYOM work;
the catalog mirror option does not accept a replacement model identity.

Progress includes download, verification, extraction and installation phases.
Unknown totals and fractions remain null. Identical artifacts and model-level
operations are coalesced; cancellation removes a caller's wait, and the shared
request is cancelled when no waiter remains. The received network chunks are
written incrementally to private SDK-owned temporary storage. The current
implementation then reads one complete compressed artifact into memory before
verification/decompression; extraction is bounded by the pinned installed
size, but peak memory can include the compressed and expanded copies.

## Managed storage and recovery

Native files live below the app support directory in
`flutter_tinyasr_models_v1/`:

| Directory | Contents |
| --- | --- |
| `downloads/` | Private `.part` files for in-flight response chunks. |
| `staging/` | Files used while atomically committing verified payloads. |
| `payloads/` | Content-addressed installed artifacts named by SHA-256. |
| `manifests/` | Per-model manifests committed only after all artifacts are present. |

Startup removes abandoned transfer files older than seven days. Install
recovery verifies manifest paths, lengths and hashes, removes invalid records,
and garbage-collects only payloads no longer referenced by a valid manifest.
It does not touch caller files or application assets.

The Web adapter stores manifests and temporary download chunks in IndexedDB.
Verified payload bytes use OPFS when available and fall back to IndexedDB;
storage metadata records which adapter owns each artifact. Browser recovery
removes expired/incomplete temporary records and invalid installs. A missing or
evicted browser payload makes `isInstalled` false. It never triggers a hidden
network retry; the app can explicitly call `download` again. Quota errors fail
the operation without publishing a partial manifest, and an older complete
revision remains intact until replacement commits.

## Validation scope

The catalog and downloader unit tests use controlled responses for valid and
unknown lengths, redirects, failures, cancellation, truncation, mismatched
hashes, malformed gzip and unsupported formats. Native store tests cover offline
enumeration, unloaded explicit install, shared VAD transfers, cancellation,
failed dependencies and catalog revision changes. Chrome tests exercise the
real IndexedDB temporary adapter, shared VAD, revision replacement, missing
payload detection and simulated quota failure. A separate opt-in smoke uses the
actual pinned compressed VAD artifact and checks both source and installed
hashes. See [testing](testing.md) for exact commands and host/toolchain details.

These checks do not claim model runtime support on every target, actual browser
quota exhaustion, physical-device behavior or coverage of every platform's
public transcription path.
