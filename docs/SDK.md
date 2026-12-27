# SDK contract (draft v1)

This is the agreed implementation target, not a claim that code exists. Package: `flutter_tinyasr`; import: `package:flutter_tinyasr/flutter_tinyasr.dart`. The user-facing constructor is `FlutterASR()`; no default language or model, no `downloadFor()`, no implicit model downloads. All examples use the same typed API. Changes to this contract require a documented maintainer decision before implementation.

## 1. Public surface and lifecycle

```dart
final asr = FlutterASR();
final model = await asr.model.download('en-fa');
final result = await asr.transcribe.fromFile(
  'voice.wav', model: model, language: 'fa',
);
print(result.text);
await asr.dispose();
```

The root exposes four stable, typed namespaces (`model`, `transcribe`, `language`, `monitor`), each backed by the same instance-owned runtime. Optional root parameters: `modelDirectory` and `threads` (positive integer; default upstream single thread initially). Construction must be cheap; start worker(s) only when needed. No global mutable language, model, or runtime singleton. Public types are ordinary Dart types, not FFI pointers, native JSON or platform-specific objects. Operations use Future/Stream; results and metadata are immutable. Explicit dispose is idempotent, cancels/settles active work and waits for safe release before native handles are freed. Reject operations after disposal. No deletion of downloaded model files on dispose.

## 2. Models

Model IDs identify packs/artifacts, not languages. At the pinned upstream revision, examples include `en-fa`, `fa`, `en-ru-uk`, `fr-de`, and auxiliary artifacts `tinylid`, `tinypar`; Silero VAD is a shared dependency. Do not infer the full supported language list by splitting IDs. Preserve actual upstream codes (including script variants) and validate loaded models through native metadata.

```dart
final catalog = await asr.model.all();
final model = await asr.model.download('en-fa', onProgress: (p) {
  print(p.fraction);
});
final existing = await asr.model.get('en-fa');
final installed = await asr.model.installed();
final available = await asr.model.isInstalled('en-fa');
await asr.model.warmup(model);
await asr.model.unload(model);
await asr.model.remove('en-fa');

final local = await asr.model.load(
  '/models/custom.tzf',
  vadPath: '/models/silero_vad.onnx',
);
```

Public method shapes (optional named arguments may be omitted):

| Method | Return | Meaning |
| --- | --- | --- |
| all() | Future<List<AsrModel>> | Bundled, versioned catalog; no network request |
| get(String id) | Future<AsrModel> | Resolve installed/registered model, else typed error |
| download(String id, {onProgress, cancellation}) | Future<AsrModel> | Explicit, idempotent download to managed disk cache; not a native load |
| load(String path, {required String vadPath, String? id}) | Future<AsrModel> | Register and validate existing local ASR files, load into RAM; no copy or network |
| installed() | Future<List<AsrModel>> | Managed, complete on-disk installations |
| isInstalled(String id) | Future<bool> | Managed installation is valid and complete |
| warmup(AsrModel model) | Future<void> | Explicitly prepare native resources before recognition; idempotent |
| unload(AsrModel model) | Future<void> | Free native handle(s), not disk files; reject if in use |
| remove(String id) | Future<void> | Remove managed model files or unregister local reference; never delete externally owned files; require idle/unloaded |

`AsrModel` is a typed descriptor/reference: id, name, kind (recognizer, languageIdentification, paragraphFormatting), languages, version/revision, downloadSizeBytes, installedSizeBytes where known, isInstalled (snapshot only). A catalog item is not proof of installation; validate at use. Model references resolved against the owning runtime/store; no raw pointers in public handles. Transcription requires a recognizer model, language detection a LID model, paragraph option a paragraph model. Never accept a silent string-to-object coercion or untyped dynamic union. Managed storage may be shared on disk across instances with safe concurrent writes, while loaded handles are instance-owned. Local paths are explicitly registered for the instance; external files remain owned by caller.

Catalog artifacts: pin exact upstream source/model revisions and SHA-256, store real compressed/uncompressed sizes and supported language codes where available. Include dependencies, format and compatible runtime ABI; no moving-main downloads or guessed hashes. Download via HTTPS, stream to temp file, verify integrity, decompress incrementally, validate expected format, atomically install; cleanup on cancellation/failure; reuse already verified files and shared VAD without duplication. Coalesce same-artifact downloads safely; cancel one subscriber without invalidating unrelated users. If concurrency is initially serialized, document it. No authentication tokens or user audio in logs. Provide download progress (phase: downloading/verifying/extracting/installing, downloadedBytes, totalBytes?, fraction?); null when unknowable. Partial/corrupt installations must never be reported installed.

## 3. Transcription

```dart
final result = await asr.transcribe.fromFile(
  'voice.wav', model: model, language: 'fa',
);
final bytesResult = await asr.transcribe.fromBytes(
  encodedAudio, model: model, language: 'fa',
);
final pcmResult = await asr.transcribe.fromPcm(
  pcmBytes, model: model, language: 'fa',
  sampleRate: 48000, channels: 2,
);
final updates = asr.transcribe.stream(
  audioStream, model: model, language: 'fa',
  sampleRate: 16000, channels: 1,
);
await for (final update in updates) {
  print(update.text);
}
```

All recognition methods require an explicit `AsrModel model` and `String language`; one operation uses one language. Missing model or incompatible language produces a typed error, never a network download. Model may be automatically warmed up on first use and cached for subsequent requests until unload/dispose.

- fromFile(String path, ...) -> Future<Transcript>
- fromBytes(Uint8List encodedAudio, ...) -> Future<Transcript>; detect supported container or optional format hint; not raw PCM or a raw Opus packet.
- fromPcm(Uint8List pcm, {required int sampleRate, required int channels, PcmEncoding encoding = PcmEncoding.s16le, ...}) -> Future<Transcript>; optional f32le. Validate frame alignment, finite float data, channel count and sample rate.
- stream(Stream<Uint8List> audio, {int sampleRate = 16000, int channels = 1, PcmEncoding encoding = PcmEncoding.s16le, ...}) -> Stream<TranscriptUpdate>; raw PCM only; single subscription, lazy start on listen.

Decode/downmix/resample to native mono Float32 16 kHz [-1, 1], preserve chunk boundaries, carry incomplete frames, bounded buffering/backpressure, process long files incrementally. Native file mode is separate from live mode. Supported codec claims must be tested per platform. First delivery WAV PCM and raw PCM; later add verified MP3/M4A/AAC/OGG/Opus/FLAC with a small justified decoder implementation, including explicit container support. Never assume a native OS decoder supports every format. No mandatory recording, playback, FFmpeg or Flutter state management dependency; example may use a recorder. App owns microphone permission and audio stream lifecycle.

Common optional parameters: beamWidth (native default when omitted), context (String mapped to native text biasing; optional richer context only if justified), paragraphModel (explicit installed auxiliary handle; later), languageModel (required with auto, later), candidates (auto only). File/bytes/PCM support onProgress and cancellation (package-owned simple token), plus optional incremental onWords for long files. Live additionally supports lowCpu. Beam settings apply to full-context passes, not streaming greedy partials. Do not imply word confidences are provided. Do not add a builder or duplicate convenience API without evidence.

Cancellation is cooperative between native calls; never free while FFI is in flight. File progress is based on actual decoded audio position / total known duration; null fraction for unknown duration, monotonic processedDuration, completion only after final flush. Stream pause/backpressure must not cause unbounded queues; input completion flushes and emits one final update; subscription cancel cancels the job and input subscription, safely releases resources without promising a final update. Input errors propagate. No simultaneous access to a single native session; initial scheduler may serialize jobs with explicit semantics. Allow multiple model references and avoid duplicate loads.

## 4. Output and events

`Transcript`: text (String), language (String? for auto with no speech), immutable words, hasSpeech, duration (audio Duration), processingTime (Duration), metrics. `TranscriptWord`: text, start/end Duration relative to source audio, join flag for joining/formatting tokens. Respect native joining, punctuation and script rules; no arbitrary whitespace normalization. Preserve raw timestamp semantics for non-word formatting markers. No speech returns empty text/words and hasSpeech=false, not an error.

`TranscriptUpdate`: text (current full snapshot), committedText, partialText, words, language, isFinal, optional endOfUtterance (at Duration, probability double), metrics as available. Native partial events replace previous partials; commit appends stable words; final replace (TinyPar) can revise prior committed formatting. EOU is a probabilistic end-of-utterance signal, not stream completion; `isFinal` is true only after successful final flush. SDK handles all native events; consumer never appends partial strings blindly.

`TranscriptMetrics`: audioDuration, processingDuration (active decode/normalization/inference wall time, excludes waiting for input, queue and download), optional inferenceDuration, elapsedDuration (whole operation), realtimeFactor = processingDuration/audioDuration, speedMultiplier = inverse. Ratios null if denominator zero or metrics unavailable. Timings use monotonic clocks; no fabricated per-word confidence. Later pure Dart result utilities: toJson(), toSrt(), toVtt(), wordAt(Duration). Subtitle grouping policy and escaping/timestamp handling must be tested.

## 5. Language identification and formatting (after core)

```dart
final lid = await asr.model.download('tinylid');
final detection = await asr.language.detect(
  'voice.wav', model: lid, candidates: ['fa', 'en'],
);
final auto = await asr.transcribe.fromFile(
  'voice.wav', model: model, language: 'auto',
  languageModel: lid, candidates: ['fa', 'en'],
);
```

language.all({AsrModel? model}) -> Future<List<AsrLanguageInfo>> lists actual available recognition codes or selected model's codes. language.detect(String path, {required AsrModel model, List<String>? candidates}) -> Future<LanguageDetection>; returns code?, probability?, hasSpeech. Probability is among candidate languages, not a universal confidence score. Aux model must be installed. TinyLID chooses one language before recognition, using speech/VAD and bounded initial audio; for live, buffer and replay prefix without lost audio. Auto candidates must be compatible with supplied ASR model; for several distinct packs, detect then explicitly choose a model in app code. No code-switching guarantee. No speech -> empty transcript. Uncertain speech -> documented typed languageUndetermined error, never silently assume a language. Evaluate confidence policy against actual fixtures before promising it. Optional TinyPar model adds formatting; configure model before sessions, never mutate an active model handle. Distinct configs must be safely serialized/reused. Auxiliary local import can be added when needed, without overloading recognizer load with undocumented semantics.

## 6. Monitoring (opt-in)

```dart
final snapshot = await asr.monitor.snapshot(model: model);
print(snapshot.models.single.isLoaded);
print(snapshot.process.memoryBytes);

final sub = asr.monitor.stream(
  interval: const Duration(seconds: 1),
  model: model,
).listen((stats) {
  print(stats.process.cpuPercent);
  print(stats.models.single.activeSessions);
});
await sub.cancel();
```

Exactly two monitoring methods: snapshot({AsrModel? model}) -> Future<AsrSnapshot>; stream({Duration interval = 1s, AsrModel? model}) -> Stream<AsrSnapshot>. Filter model list, never claim process metrics are model-specific. Sample only on demand or active subscription, stop on cancellation/dispose; no telemetry. Validate positive interval and document safe sampling limits. Include timestamp and actual sample interval.

- process: memoryBytes (process RSS, not heap or model memory), peakMemoryBytes when available, cpuTime, cpuPercent (100% = one fully used logical core; can exceed 100; null without two valid samples). CPU deltas across monotonic interval, no fake first sample.
- device: cpuCores, thermalState, isLowPowerMode, availableMemoryBytes when comparable; processMemoryHeadroomBytes distinct from device available RAM. Platform unavailable metrics null, not zero.
- models: id/kind, isLoaded, isProcessing, activeSessions, configured threads, loadedAt, loadDuration, diskSizeBytes, totalTranscriptions, estimatedMemoryBytes (nullable and labeled with estimation basis; no RSS subtraction presented as precise model allocation). Accurate lifecycle counters, estimated/unsupported separated from measured.
- activeTranscriptions: operation id, modelId, language (nullable until detected), state, progress?, audio/processing durations, realtimeFactor?; never include transcript or source path by default.

No mandatory CPU sampling on every audio chunk. Initial implementation uses process RSS and native process CPU sampling on supported platforms, plus internal lifecycle/task counters and monotonic timers. Per-model native allocations/CPU attribution and energy measurement are optional future instrumentation, not a release claim. Never invent battery/model CPU estimates. Monitoring must not block UI or significantly slow inference; report measured overhead on devices.

## 7. Errors and implementation boundaries

Use typed `AsrException` with stable code, safe message and optional cause: modelNotInstalled, modelCorrupted, modelIncompatible, modelInUse, unsupportedLanguage, languageUndetermined, unsupportedAudioFormat, invalidAudio, downloadFailed, insufficientStorage, cancelled, sessionClosed, engineDisposed, unsupportedPlatform, nativeError. Add codes only with a real need. Validate inputs before FFI; copy native JSON before next native call; check null and error buffers; use try/finally around allocation/free and track native owners. Exact memory measurement unavailable -> null, not an error or fabricated value.

Architecture: private Dart runtime and audio normalization, generated FFI bindings against pinned C headers, long-running work on worker isolate(s), native Rust upstream (minimal patch for packaging only if required), no reimplementation of ASR/VAD/LID. Native ABI version check before load. Upstream reference revision: [39021c5372df3d311c9968583c60331e03ab097b](https://github.com/dkaraush/tinyasr/commit/39021c5372df3d311c9968583c60331e03ab097b), C API version 10, [tinyasr.h](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/include/tinyasr.h), [tinylid.h](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/include/tinylid.h). [Flutter FFI build hooks](https://docs.flutter.dev/interop/bind-native-code) are preferred starting with Flutter 3.38, but choose the packaging route based on an actual Android/iOS artifact and symbol/link test, not assumptions. Document tested minimum Flutter/Dart, OS and architecture versions; ship reproducible CI-built artifacts with checksums, source/notice obligations and no Rust installation required for consuming apps.

## 8. Non-goals and release gates

No cloud inference, accounts, API keys, analytics, translation, speaker identification/diarization, LLM summarization, embedded UI/state management, mandatory recorder or playback. Desktop/web are separate later work. No platform, format, precision, performance, license compatibility or automatic language support claims until validated. Proposed SDK license GPL-3.0-or-later; confirm with maintainer and include full license/attribution, corresponding source and redistribution instructions before distribution. Upstream GPL applies regardless of whether downloads are deferred. No pub.dev publication without human approval and completed release checklist.
