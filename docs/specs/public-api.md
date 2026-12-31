# Public API specification

**Status:** approved contract. Shared API signatures, offline catalog lookup, verified explicit catalog downloads, BYOM, one-shot/live transcription, TinyLID, automatic language selection, context/TinyPar, compressed decoding, result helpers, and monitoring are implemented. Actual execution remains tied to the exact platform/runtime evidence in [SDK.md](../SDK.md#platform-and-architecture-evidence) and [testing.md](../testing.md); an API signature alone does not establish support on every target.

**Specification version:** 1.0 (design contract).

## Requirements and owning issues

| Requirement | Issues | Acceptance scenarios |
| --- | --- | --- |
| API-001, PLAT-001, MODEL-001, BYOM-001 | #13, #1, #3, #26, #29, #33 | API-01 through API-08 below; cross-platform availability is also tracked by PLAT-01 through PLAT-06 in [distribution](distribution.md). |
| SDD-001 | #13, #14, #1, #16 | SDD-01 through SDD-03 below and the full [traceability index](README.md). |
| LANG-001, TRANS-001, LIVE-001 | #3, #4, #8, #9 | API-09 through API-12. |
| CAP-001, MON-001, LOG-001, RUNTIME-001 | #5, #17, #27, #28 | API-12 through API-15; see [runtime](runtime.md) and [observability](observability.md). |

## Public surface

```dart
import 'package:cross_file/cross_file.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';

Future<void> transcribeSelectedWav(String selectedWavPath) async {
  final asr = FlutterASR();
  try {
    final model = await asr.model.download('en-fa');
    final transcript = await asr.transcribe.fromFile(
      XFile.fileSystem(path: selectedWavPath),
      model: model,
      language: 'fa',
    );
    print(transcript.text);
  } finally {
    await asr.dispose();
  }
}
```

The one public class is `FlutterASR()`. It exposes `model`, `transcribe`, `language`, `monitor`, `runtime` and optional `logs` namespaces. Namespace methods return ordinary typed Dart values, `Future`s or `Stream`s. No public method accepts or returns an FFI pointer, native session, worker or JS object. There is no constructor language, `downloadFor()`, implicit download or default model. Live PCM streaming starts on listen, owns only the SDK input subscription and recognition session, and leaves capture and microphone permission to the application.

Input, output and model metadata objects are immutable snapshots. A model handle is bound to the `FlutterASR` instance that created or resolved it; passing a handle to another instance fails with a typed ownership error.

## Canonical API signatures

```dart
final class FlutterASR {
  FlutterASR();
  Future<void> dispose();
}

model.all()
model.get(String id)
model.download(String id, {Uri? sourceBaseUri, DownloadProgressCallback? onProgress, CancellationToken? cancellation})
model.downloadFromUrl(Uri uri, {required String id, required String sha256, required String revision, required Uri vadUri, required String vadSha256, ModelKind kind = ModelKind.recognizer, ModelCompression compression = ModelCompression.none, DownloadProgressCallback? onProgress, CancellationToken? cancellation})
model.load(XFile file, {required XFile vad, String? id, CancellationToken? cancellation})
model.loadFromAsset(String assetKey, {required String vadAssetKey, String? package, String? id, CancellationToken? cancellation})
model.installed()
model.isInstalled(String id)
model.warmup(AsrModel model, {CancellationToken? cancellation})
model.unload(AsrModel model)
model.remove(String id)

transcribe.fromFile(XFile file, {required AsrModel model, required String language, AsrModel? languageModel, List<String>? candidates, String? context, AsrModel? paragraphModel, TranscriptionOptions options = const TranscriptionOptions()})
transcribe.fromPath(String path, {required AsrModel model, required String language, AsrModel? languageModel, List<String>? candidates, String? context, AsrModel? paragraphModel, TranscriptionOptions options = const TranscriptionOptions()})
transcribe.fromBytes(Uint8List encodedAudio, {required AsrModel model, required String language, AsrModel? languageModel, List<String>? candidates, String? context, AsrModel? paragraphModel, AudioFormat? format, TranscriptionOptions options = const TranscriptionOptions()})
transcribe.fromPcm(Uint8List pcm, {required AsrModel model, required String language, AsrModel? languageModel, List<String>? candidates, String? context, AsrModel? paragraphModel, required int sampleRate, required int channels, PcmEncoding encoding = PcmEncoding.s16le, TranscriptionOptions options = const TranscriptionOptions()})
transcribe.stream(Stream<Uint8List> pcm, {required AsrModel model, required String language, AsrModel? languageModel, List<String>? candidates, String? context, AsrModel? paragraphModel, int sampleRate = 16000, int channels = 1, PcmEncoding encoding = PcmEncoding.s16le, bool lowCpu = false})

language.all({AsrModel? model})
language.detect(XFile file, {required AsrModel model, List<String>? candidates, CancellationToken? cancellation})
monitor.snapshot({AsrModel? model})
monitor.stream({Duration interval = const Duration(seconds: 1), AsrModel? model})
runtime.info()
logs.stream()
```

`TranscriptionOptions` contains optional `TranscriptionWordsCallback? onWords`, `TranscriptionProgressCallback? onProgress`, `CancellationToken? cancellation`, `String? context` and `AsrModel? paragraphModel`. Equivalent direct `context` and `paragraphModel` named arguments are available on file, path, byte, PCM and stream operations. When both forms are supplied, a non-null direct argument takes precedence. Context is passed as TinyASR's description field with title/caption null and score 0, which selects the pinned API's default bias score of 1.5. It is raw local text bias only; it does not guarantee a particular word or accuracy improvement. TinyPar must be an instance-owned installed `ModelKind.paragraphFormatting` model compatible with the recognizer. The SDK pins and leases it for the operation, attaches it only while the recognizer is idle, and clears it after completion or failure. A formatted live result may send a final `replace` update; render `TranscriptUpdate.text` as a complete snapshot. File `onWords` callbacks carry incremental words; the returned `Transcript` is authoritative for the complete final file result. `DownloadProgressCallback` receives a typed `DownloadProgress`. `CancellationToken` is caller-owned and may be cancelled once; it is not reused as a model default. `downloadFromUrl` is an explicit install operation; it does not warm the model. `ModelCompression` identifies a supported wire encoding and is validated before install.

For `language: 'auto'`, each recognition method requires an instance-owned TinyLID `languageModel`. `candidates` defaults to the recognizer's supported languages and, when supplied, must be unique exact codes supported by that recognizer and TinyLID. TinyLID runs once before one recognizer session; the selected language does not change during that operation. `languageModel` and `candidates` are invalid with an explicit language. No model is downloaded implicitly. Auto returns `languageUndetermined` for no speech, no candidate result, or a candidate-relative probability below 0.6. TinyLID's probability is relative to the supplied candidate set and is not calibrated confidence; 0.6 is this SDK's documented decision policy, not a universal TinyLID confidence threshold. A live stream observes at most its first five seconds, detects once, then replays the complete observed prefix and any remainder of the current chunk before forwarding subsequent PCM. A stream that ends during the observation window is detected from the available prefix; an empty stream is undetermined.

```dart
typedef DownloadProgressCallback = void Function(DownloadProgress progress);
typedef TranscriptionWordsCallback = void Function(List<TranscriptWord> words);
typedef TranscriptionProgressCallback = void Function(TranscriptionProgress progress);

final class TranscriptionOptions {
  const TranscriptionOptions({this.onWords, this.onProgress, this.cancellation, this.context, this.paragraphModel});
  final TranscriptionWordsCallback? onWords;
  final TranscriptionProgressCallback? onProgress;
  final CancellationToken? cancellation;
  final String? context;
  final AsrModel? paragraphModel;
}
```

## Operation contracts

`XFile` means `package:cross_file` and permits a selected file or memory-backed file without importing `dart:io` into shared API code. `fromPath` is native-only. The public file, path, encoded-byte and PCM recognition paths have local macOS arm64 evidence; file, bytes and PCM also passed in Chrome 159 on macOS arm64 with Dart JavaScript and Dart Wasm. This candidate evidence does not establish support on other platforms.

| Operation | Inputs → return | Errors, side effects, ownership and cancellation | Availability |
| --- | --- | --- | --- |
| `FlutterASR()` | no arguments → `FlutterASR` | Cheap construction; no worker, download or model load. Instance owns later runtime resources. | Shared API and constructor behavior are tested; target runtime evidence is in [SDK.md](../SDK.md#platform-and-architecture-evidence). |
| `model.all()` | none → `Future<List<AsrModel>>` | Bundled/versioned catalog plus local managed-store state; no network. Invalid local cache records may be cleaned. May fail with `nativeError` if the catalog asset cannot be read, or `modelCorrupted` if its contents are invalid. | Implemented in native and Web stores; controlled tests cover native and Chrome. |
| `model.get(id)` | catalog or registered id → `Future<AsrModel>` | Resolve metadata only; does not download or load. `modelNotInstalled`, `modelCorrupted`, `engineDisposed`. | Implemented in native and Web stores. |
| `model.download(String id, {Uri? sourceBaseUri, DownloadProgressCallback? onProgress, CancellationToken? cancellation})` | explicit catalog id → `Future<AsrModel>` | HTTPS fetch, source and installed integrity/format verification and atomic managed install; does not load into RAM. Caller owns cancellation token; cancellation removes incomplete temporary data. A mirror base changes only the host/path prefix; pinned hashes and sizes remain authoritative. `invalidModelSource`, `downloadFailed`, `modelCorrupted`, `insufficientStorage`, `modelInUse` during replacement, `cancelled`, `engineDisposed`. | Implemented in native and Web stores; targeted native/Chrome tests and one real pinned VAD artifact smoke. Other platform/runtime evidence is tracked separately. |
| `model.downloadFromUrl(Uri uri, {required String id, required String sha256, required String revision, Uri? vadUri, String? vadSha256, ModelKind kind = ModelKind.recognizer, Uri? tinylidUri, String? tinylidSha256, Uri? tinyparUri, String? tinyparSha256, ModelCompression compression = ModelCompression.none, DownloadProgressCallback? onProgress, CancellationToken? cancellation})` | explicit HTTPS recognizer/VAD or standalone TinyPar sources, with optional TinyLID/TinyPar auxiliaries → `Future<AsrModel>` | Require a stable custom id/revision, a source SHA-256 for each URL, safe HTTPS redirects, supported TinyASR/ONNX/TLID/TPAR signatures and one explicit compression choice. Recognizers and TinyLID require an explicit VAD URL/hash; TinyLID's primary URL is its own artifact and optional auxiliaries are rejected. `kind: ModelKind.paragraphFormatting` uses its primary URL as the TPAR4 artifact and rejects VAD or nested auxiliary URLs. Install supplied artifacts atomically with measured source sizes and computed installed hashes; do not warm the model. Query parameters may carry signed CDN URLs; persisted provenance omits them and SDK diagnostics never include them. Reuse an identical id/revision/source; reject catalog collisions and conflicting custom revisions. `invalidModelSource`, `downloadFailed`, `modelCorrupted`, `modelIncompatible`, `modelInUse`, `insufficientStorage`, `cancelled`, `engineDisposed`. | Native and Web stores implemented; controlled integrity/format, lifecycle and persistence checks are recorded in [testing](../testing.md). Target-runtime evidence is tracked per backend. |
| `model.load(XFile file, {required XFile vad, String? id, CancellationToken? cancellation})` | selected `XFile` recognizer and required compatible VAD `XFile` → `Future<AsrModel>` | Validate metadata and compatibility, register the external source and prepare an instance-owned runtime handle. Keep caller files untouched. A memory-backed `XFile` may be staged in SDK-owned temporary storage; caller retains original byte ownership. `modelIncompatible`, `modelCorrupted`, `insufficientStorage`, `unsupportedPlatform`, `cancelled`, `engineDisposed`. No implicit network. | Native and Web implementations present; actual inference evidence remains target-specific. |
| `model.loadFromAsset(String assetKey, {required String vadAssetKey, String? package, String? id, CancellationToken? cancellation})` | explicit Flutter asset keys → `Future<AsrModel>` | Read only named assets, validate and stage SDK-owned runtime data as needed. Never alter the application asset. Explicit Web asset access is allowed. `invalidModelSource`, `modelIncompatible`, `modelCorrupted`, `insufficientStorage`, `cancelled`, `engineDisposed`. | Native and Web implementations present; actual inference evidence remains target-specific. |
| `model.installed()` | none → `Future<List<AsrModel>>` | Enumerate complete verified managed installs; no network or runtime load. `engineDisposed`, `nativeError`. | Native and Chrome store tests cover install/recovery; target evidence is in [SDK.md](../SDK.md#platform-and-architecture-evidence). |
| `model.isInstalled(id)` | id → `Future<bool>` | Check complete verified managed-store state. False means absent/incomplete/invalid, not a network request. `engineDisposed`. | Native and Chrome store tests cover install/recovery; target evidence is in [SDK.md](../SDK.md#platform-and-architecture-evidence). |
| `model.warmup(AsrModel model, {CancellationToken? cancellation})` | instance-owned recognizer or TinyPar artifact → `Future<void>` | Idempotently load recognizer runtime dependencies or verify the stored TinyPar artifact; no download. TinyPar remains an auxiliary and is not reported as a running recognizer. `modelNotInstalled`, `modelCorrupted`, `modelIncompatible`, `insufficientStorage`, `engineDisposed`. | Native and Web stores implemented; target runtime evidence is tracked per backend. |
| `model.unload(AsrModel model)` | instance-owned model → `Future<void>` | Release runtime handle after work settles; keep managed disk installation and caller originals. Fails `modelInUse` while an operation is active. `engineDisposed`, `nativeError`. | Native and Chrome lifecycle tests exercise unload/reload and ownership. Platform evidence is in [SDK.md](../SDK.md#platform-and-architecture-evidence). |
| `model.remove(String id)` | installed/registered id → `Future<void>` | Remove only SDK-managed bytes or unregister caller-owned files. Reject active/loaded handles with `modelInUse`; no original file or app asset is deleted. `modelInUse`, `modelNotInstalled`, `engineDisposed`. | Native and Chrome lifecycle/storage tests exercise removal. Platform evidence is in [SDK.md](../SDK.md#platform-and-architecture-evidence). |
| `transcribe.fromFile(XFile file, {required AsrModel model, required String language, AsrModel? languageModel, List<String>? candidates, String? context, AsrModel? paragraphModel, TranscriptionOptions options = const TranscriptionOptions()})` | encoded file selection → `Future<Transcript>` | Read WAV/PCM incrementally; decode supported compressed files as complete bounded inputs per the [audio specification](audio-transcription.md). Never upload or modify source. Context is per file operation. An optional installed compatible TinyPar model formats output. File `onWords` batches are incremental; returned `Transcript` is the authoritative complete result. With `language: 'auto'`, require TinyLID and select one supported language before opening one recognizer session. No model download. Errors are defined in the [audio specification](audio-transcription.md). | English WAV selected-file inference is recorded for macOS arm64, Linux x86_64, Windows Server 2022 x86_64, Chrome JavaScript/Dart Wasm, Android ARM64 emulator and iOS ARM64 simulator. Compressed formats and advanced options remain limited to the exact targets in [the format matrix](../compressed-audio.md) and [SDK evidence table](../SDK.md#platform-and-architecture-evidence). |
| `transcribe.fromPath(String path, {required AsrModel model, required String language, AsrModel? languageModel, List<String>? candidates, String? context, AsrModel? paragraphModel, TranscriptionOptions options = const TranscriptionOptions()})` | native path → `Future<Transcript>` | Native-only convenience; same language, context and TinyPar semantics as `fromFile`. Web returns `unsupportedPlatform`. Caller owns file. | macOS arm64 verified; Android, iOS, Windows and Linux runtime evidence pending. |
| `transcribe.fromBytes(Uint8List encodedAudio, {required AsrModel model, required String language, AsrModel? languageModel, List<String>? candidates, String? context, AsrModel? paragraphModel, AudioFormat? format, TranscriptionOptions options = const TranscriptionOptions()})` | encoded container bytes → `Future<Transcript>` | Bytes are encoded audio, not PCM. Content is sniffed; an optional `AudioFormat` hint must match. Compressed input limits and pairs are in the [audio specification](audio-transcription.md). Input remains caller-owned; SDK may copy while work is active. Context and TinyPar are operation-scoped; TinyPar must be installed and compatible. `language: 'auto'` follows the single-selection policy above. | WAV/PCM evidence and compressed format support are recorded per platform in [the format matrix](../compressed-audio.md). |
| `transcribe.fromPcm(Uint8List pcm, {required AsrModel model, required String language, AsrModel? languageModel, List<String>? candidates, String? context, AsrModel? paragraphModel, required int sampleRate, required int channels, PcmEncoding encoding = PcmEncoding.s16le, TranscriptionOptions options = const TranscriptionOptions()})` | raw interleaved PCM frames → `Future<Transcript>` | Validate frame alignment and numeric values; do not treat as encoded audio. Context and TinyPar are operation-scoped; `language: 'auto'` normalizes/detects once before recognition. | Explicit-language transcription and Issue #8 auto-language smoke are covered on native macOS arm64 and Chrome 159 on macOS arm64 with Dart JavaScript and Dart Wasm; other targets unverified. |
| `transcribe.stream(Stream<Uint8List> pcm, {required AsrModel model, required String language, AsrModel? languageModel, List<String>? candidates, String? context, AsrModel? paragraphModel, int sampleRate = 16000, int channels = 1, PcmEncoding encoding = PcmEncoding.s16le, bool lowCpu = false})` | single-subscription `Stream<Uint8List>` of raw PCM → `Stream<TranscriptUpdate>` | Lazy on listen; context is scoped to the session. TinyPar is optional and attached only while the recognizer is idle; a final replacement event replaces all prior committed words. Auto mode holds up to five seconds, detects once and replays each input sample in order. Caller may select TinyASR `lowCpu`. SDK queue is capped at two seconds/32,000 normalized samples (128,000 bytes), pauses input and reports `bufferOverflow` when it cannot throttle a producer. `text` is a complete snapshot. | Native macOS arm64 and Chrome 159 on macOS arm64 (Dart JavaScript and Dart Wasm) verified; other targets unverified. |
| `language.all({AsrModel? model})` | optional instance model → `Future<List<AsrLanguageInfo>>` | Return catalog metadata or exact language codes reported by the selected model. No implicit TinyLID load or network. `modelIncompatible`, `engineDisposed`. | Native macOS arm64 and Chrome 159 on macOS arm64 verified; model codes are validated against the loaded TinyLID metadata. |
| `language.detect(XFile file, {required AsrModel model, List<String>? candidates, CancellationToken? cancellation})` | encoded file, explicit TinyLID model and optional candidates → `Future<LanguageDetection>` | Normalize to mono float32 at 16 kHz and inspect at most 30 seconds. Candidates must be exact, unique codes in the LID model. No speech returns `{language: null, probability: null, hasSpeech: false}`; detected probability is candidate-relative and uncalibrated. No ASR model substitution or remote call. `unsupportedLanguage`, `invalidAudio`, `cancelled`, model errors, `engineDisposed`. | Native macOS arm64 and Chrome 159 on macOS arm64 verified with real English and Persian FLEURS inputs; other targets unverified. |
| `monitor.snapshot({AsrModel? model})` | optional model filter → `Future<AsrSnapshot>` | One on-demand local sample; no persistent sampler. Fresh store state and SDK operation timing are separate from immutable model handles. Native process/device fields vary by the verified OS APIs documented in [observability](observability.md); Web reports allocated Wasm linear memory as its own runtime-wide field. `engineDisposed`. | Lifecycle integration is covered by package tests; real Web memory and lifecycle are in the Web runtime smoke. Native adapter evidence and limits are tracked by #28. |
| `monitor.stream({Duration interval = const Duration(seconds: 1), AsrModel? model})` | positive interval and optional filter → `Stream<AsrSnapshot>` | Lazy, immediately samples on listen, then samples at the interval. Pause stops scheduling; cancellation/disposal stops timers and settles an in-flight sample. Bounded and local; no transcript/source path. Invalid interval throws before sampling. | Lifecycle integration is covered by package tests; real Web memory and lifecycle are in the Web runtime smoke. Native adapter evidence and limits are tracked by #28. |
| `runtime.info()` | none → `Future<RuntimeInfo>` | Reports platform/backend, pinned engine revision/expected API, startup state, selected artifact and actual API/thread values when available. Includes independent status values for MP3, AAC-LC/M4A, Ogg/Opus, WebM/Opus and FLAC; each remains unknown until successfully decoded on this runtime. State moves through `notInitialized`, `initializing`, `available` or `unavailable`; `available` means the artifact passed identity/API checks and can be started, even if the Web worker was later shut down after model unload. Capability statuses report implementation support separately from startup availability. Native requested/effective threads are null because this SDK does not configure/read them. Web Worker/SIMD/security values are browser probes; package identity is checked during explicit model warmup. No download or hidden worker initialization. Language codes remain model-specific and are reported by `language.all({model})`. | Targeted native no-initialization test and Web runtime smoke assertions cover pre-init and post-startup state; compressed support evidence is in [the format matrix](../compressed-audio.md). |
| `logs.stream()` | no transcript option → `Stream<AsrLogEvent>` | Opt-in local events with stable component/event codes, generated operation IDs, catalog-only model IDs, typed error codes and measured duration. Separate 64-entry per-listener queues drop old non-error entries first and report overflow. No history without listeners; stops on cancel/dispose. A bufferOverflow event may add a stable reason stage and bounded numeric queue/input counts and timing, never transcript, audio contents, caller IDs, language selections, paths, URLs, headers, credentials or native error text. | Targeted local tests cover no-history, cancellation, independent bounded queues, overflow and sensitive underlying error strings. Native and Web event paths are wired to runtime, model, transcription and language-detection task lifecycles. |
| `dispose()` | none → `Future<void>` | Idempotently reject new work, cancel/settle active work, stop streams and free handles only after native calls finish. No installed model deletion. | Unit, native worker and Web lifecycle tests cover disposal; target evidence is in [SDK.md](../SDK.md#platform-and-architecture-evidence). |



## Cancellation policy

Catalog and installed-state reads (`all`, `get`, `installed`, `isInstalled`, `language.all`, `runtime.info`) are bounded reads and expose no cancellation token; `dispose()` still waits for any in-flight read before releasing the instance. `monitor.snapshot()` is one bounded sample. `unload`/`remove` are atomic lifecycle operations and are not interrupted halfway; they fail with `modelInUse` instead of racing active work.

Downloads, external file/asset registration, warmup, language detection and one-shot transcription accept a caller-owned cancellation token. PCM stream cancellation is the stream subscription's `cancel()`. Monitoring and log streams also stop through subscription cancellation. `dispose()` cancels all remaining active work and is itself not cancellable.

## Shared value and error types

- `AsrModel`: immutable id, kind, source kind, runtime compatibility, validated language codes, revision, artifact identity/hash metadata, managed-install snapshot, loaded snapshot and private ownership identity. A catalog entry does not prove installation or compatibility.
- `Transcript`: full text, `List<TranscriptWord>`, nullable `hasSpeech` when the backend has no reliable speech signal, audio duration, processing duration and metrics available from evidence. The exported `TranscriptResultUtilities` extension adds `toJson()`, `toSrt()`, `toVtt()` and `wordAt(Duration)`.
- `TranscriptWord`: text, source-relative start/end and join/formatting metadata. No confidence field unless a backend truly supplies one.
- `TranscriptUpdate`: full current text, committed and replaceable partial text, words, language, final flag and optional end-of-utterance signal.
- `CancellationToken` is a one-shot caller-owned signal. `DownloadProgress` reports phase, bytes and nullable total/fraction; `TranscriptionProgress` reports monotonic processed duration, nullable total/fraction, active processing duration and measured backend inference duration. `AsrLanguageInfo` carries the exact code, display label and model compatibility. `LanguageDetection` carries nullable language/probability and evidence-based speech state; probability is candidate-relative. `AsrSnapshot`, `RuntimeInfo` and `AsrLogEvent` are typed local data defined in [observability](observability.md).
- `AsrException` has a stable code and safe message. The implemented code set is `modelNotInstalled`, `modelNotOwned`, `modelCorrupted`, `modelIncompatible`, `modelInUse`, `unsupportedLanguage`, `languageUndetermined`, `unsupportedAudioFormat`, `invalidAudio`, `invalidModelSource`, `downloadFailed`, `insufficientStorage`, `resourceBusy`, `bufferOverflow`, `cancelled`, `sessionClosed`, `engineDisposed`, `unsupportedPlatform`, `runtimeUnavailable` and `nativeError`.

`TranscriptResultUtilities.toJson()` returns schema version 1 as a deterministic JSON-compatible map for a `Transcript`. Durations and timed words are exact integer microseconds; nullable language, speech and metric values remain `null`. The result text and each word preserve Unicode code points and `join`; private model ownership, source paths and audio bytes are excluded. Encode it with `jsonEncode(transcript.toJson())` when a JSON string is needed.

SRT and WebVTT exports use only timed words from the final `Transcript`. They group no more than two lines of 42 Unicode code points and target six seconds per cue, ending a cue at sentence punctuation, a paragraph marker or a pause of at least 1.5 seconds. A single word stays intact when it exceeds a target. Positive word times round to the nearest millisecond with carry; timestamps use source-relative hours, minutes, seconds and milliseconds. Words without positive non-negative timing are omitted. Caption text escapes `&`, `<` and `>` without normalizing Unicode. WebVTT includes its header; SRT numbers cues from one. Streaming `TranscriptUpdate` values are provisional until `isFinal`; export the final snapshot so later replacement events cannot leave stale subtitles.

`wordAt(time)` uses half-open word intervals `[start, end)`. It returns `null` for negative times, time at or beyond `audioDuration`, gaps, formatting-only tokens and words without positive non-negative timing. When intervals overlap, the latest-starting word wins; equal starts keep the first word in source order.

## Acceptance scenarios

- **API-01:** constructing `FlutterASR()` performs no download, worker start or model load.
- **API-02:** every transcription call requires an instance-owned recognizer and explicit language; missing/incompatible inputs fail before inference.
- **API-03:** catalog lookup, installed lookup and model resolution never trigger a download.
- **API-04:** only explicit download/import calls access HTTPS; wrong hash, revision, format or VAD compatibility never yields an installed/loaded handle.
- **API-05:** `XFile` selections and assets preserve caller ownership; remove/unload cannot delete caller source.
- **API-06:** `fromBytes` rejects malformed encoded audio and `fromPcm` rejects malformed PCM as distinct typed errors.
- **API-07:** cancellation and disposal leave no operation using a released model handle.
- **API-08:** shared API imports compile for all target platforms without native-only types.
- **API-09:** unsupported language is rejected; no language fallback or silent model change occurs.
- **API-10:** `runtime.info()` reports only capabilities actually detected and does not initialize inference.
- **API-11:** monitoring/log cancellation stops sampling; diagnostics contain no audio, transcript or source path.
- **API-12:** language detection requires an explicit compatible TinyLID model, validates candidates and never falls back to a default language.
- **SDD-01:** every stable requirement maps to an owning issue and acceptance scenario.
- **SDD-02:** undelivered design examples are visibly marked planned; delivered examples state their actual platform evidence.
- **SDD-03:** spec and local Markdown links resolve within the repository.

## Design boundary

The implementation issue owns validation against pinned TinyASR/TinyLID headers and concrete package signatures. If evidence requires changing a signature, update this spec and its issue/PR with the compatibility reason before shipping. The approved namespace and explicit-selection decisions are not reopened.
