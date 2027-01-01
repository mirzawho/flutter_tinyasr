# Observability specification

**Status:** runtime capabilities, bounded opt-in local logs, opt-in SDK lifecycle snapshots/streams, and native process RSS/CPU measurement are implemented. Native available device memory is reported on Linux, Android and Windows; iOS process memory headroom is reported when the OS API is present. Web snapshots report allocated Wasm linear memory. Other device-wide memory, thermal and power measurements remain unavailable where the runtime cannot establish them through a supported API.

**Specification version:** 1.0 (design contract).

## Requirements and issues

| Requirement | Issues | Scenarios |
| --- | --- | --- |
| MON-001, MON-002 | #5, #28, #29, #32 | OBS-01 through OBS-10. |
| CAP-001 | #27 | OBS-01 through OBS-03. |
| LOG-001 | #27 | OBS-08 through OBS-10. |
| PERF-001 | #32 | OBS-11. |

## Runtime capabilities

`runtime.info()` returns detected backend, platform, the pinned TinyASR source revision and expected C API, plus the selected artifact and actual API/thread values only after runtime startup has checked them. It performs no model load, inference, download or hidden worker initialization. Before startup, `state` is `notInitialized`; during an explicit startup check it is `initializing`; `runtimeAvailable` is false until a check succeeds. A failed startup before any successful check reports `unavailable`. `available` means this package's selected artifact passed identity and API validation and can be started; it does not mean a Web Worker is currently alive. Web workers are created for model use and shut down when their model is unloaded. The last successful validation remains the package's known capability if a later startup attempt fails. Native requested/effective threads remain null because this SDK does not configure or read them. The current Web worker reports one effective thread after its startup response has been validated. Web `workerApiAvailable`, `secureContext` and `webAssemblySimd128Available` are browser capability probes and do not prove package assets are installed or usable. Capability status values describe implementation support: `supported` follows a successful runtime check, `unsupported` means the implementation does not provide that capability, and `unknown` means no check established it. A startup or packaging failure does not by itself make a model or input format unsupported. Do not equate a compiled target with a working backend.

The current model and input status fields describe recognizer, TinyLID, TinyPar auxiliary formatting, WAV, PCM s16le and PCM f32le support separately. TinyLID and TinyPar status remain `unknown` before runtime startup and become `supported` after the pinned worker/API check succeeds on an implemented backend. TinyPar is an auxiliary artifact configured on an idle recognizer, not an independently running recognizer. A status of `unknown` means no runtime check has established support for that target; it is not a synonym for unsupported.

## Snapshot data

`monitor.snapshot({AsrModel? model})` returns one local `AsrSnapshot`. `monitor.stream({Duration interval = 1 second, AsrModel? model})` validates a positive interval, samples immediately after listen and then at the interval, and stops its timer and pending sample when cancelled/disposed. Paused subscriptions stop scheduling samples. Filtering narrows model/task details; process metrics and Wasm linear memory remain process/runtime-wide. Samples include a UTC observation time and actual monotonic sample interval; the on-demand snapshot interval is zero. Model records are bounded to 128. `modelsTruncated` is true once the registry has omitted model details because of that bound. Operation detail records are bounded to 128; `activeOperationCount` is an exact aggregate for the whole registry or the selected tracked model, and `operationsTruncated` reports when active detail records were omitted. Successful operation counters remain accurate for tracked models even when an operation's detail record was omitted.

| Scope | Fields and truth rules |
| --- | --- |
| Process | `memoryBytes` is current process RSS, not heap/model memory. `peakMemoryBytes` is the process RSS high-watermark where available. `cpuTime` sums process CPU time across threads. `cpuPercent` is based on two valid monotonic samples; null for an initial/invalid sample. 100% is one logical core and values may exceed 100. |
| Device | `cpuCores` is the logical processor count reported by the runtime. Thermal state, low-power mode and comparable available memory are reported only where supported. `processMemoryHeadroomBytes` is separate from system available RAM. Unknown is null. |
| Model | allowlisted catalog id or SDK-generated opaque id, kind, lifecycle state (`idle`, `loading`, `loaded`, `unloading`, `failed`), loaded/processing, active sessions, configured threads, last load time/duration, managed disk size, successful transcription count and estimated memory with basis. Model allocation is not inferred by subtracting process RSS. |
| Operation | opaque SDK-generated operation id and model id, selected language only when it matches validated model metadata and the language-code form, `initializing`/`active` state, processed fraction, total and processed audio duration, elapsed time, processing time, optional inference time and realtime factor. Never transcript, source path, URL, credentials or arbitrary caller strings. Live PCM has nullable file progress/audio totals; elapsed time does not include an invented file-completion fraction. |
| Web | `wasmLinearMemoryBytes` is the sum of the most recently worker-reported allocated linear-memory buffer sizes in live TinyASR workers. It is distinct from browser process RSS and model-size estimates. Each worker reply refreshes the measurement; monitoring sends no additional command to the inference worker and therefore does not contend with recognition. |

Model state and operation state come from the SDK's live lifecycle and leases, not the immutable `AsrModel` handle originally returned to the caller. A successful completed one-shot or live transcription increments the per-model counter once; failure/cancellation does not. Active operations disappear from the snapshot after any terminal outcome. Loads without caller IDs use a temporary opaque monitoring identity while pending, then adopt the returned model's identity on success. A stale filtered handle never seeds a record when the model store no longer contains that ID. After disposal, snapshots reject with `engineDisposed` and active monitoring subscriptions close.

Sampling is opt-in and bounded. Cancelled subscribers stop receiving/scheduling samples. No sampling loop is attached to every audio chunk. No telemetry or remote export.

## Native process measurement method

- `ProcessInfo.currentRss` and `ProcessInfo.maxRss` supply the current resident set and high-watermark in bytes. Their OS accounting semantics are platform-dependent; they are process-wide and may include shared pages.
- POSIX targets read process CPU time with `clock_gettime(CLOCK_PROCESS_CPUTIME_ID)`. Windows reads the sum of process kernel and user time with `GetProcessTimes`. If the API or call fails, CPU time and rate stay null.
- CPU rate divides a nonnegative process CPU-time delta by a positive monotonic elapsed-time delta. The first sample after startup or an unavailable/reset sample is null. 100% is one logical processor; a multithreaded process may exceed 100%.
- `device.cpuCores` reports the Dart runtime's logical processor count, not physical cores. Linux and Android read `MemAvailable` from `/proc/meminfo`; Windows uses `GlobalMemoryStatusEx`. macOS does not currently have a device available-memory adapter. On iOS, `os_proc_available_memory()` supplies process memory headroom when exported by the OS (iOS 13 and later); it is distinct from system available RAM. Apple documents zero when no app limit applies or the process has exceeded it, so zero is reported as unavailable. No field is inferred from RSS. Thermal and low-power fields remain null until a supported public API is integrated and exercised.
- The adapter reads values only when `monitor.snapshot()` or a monitored stream requests a sample. It performs no background polling and does not attribute process values to a model.

Current native adapter evidence is tracked in Issue [#28](https://github.com/mirzawho/flutter_tinyasr/issues/28) and [docs/testing.md](../testing.md). A passing host test does not establish a mobile-device or untested-architecture result.

## Structured local logs

`logs.stream()` is opt-in and bounded. Each entry has a timestamp, stable component and event code, severity, optional SDK-generated operation id, optional catalog model id, fixed backend kind, typed error code and measured operation duration. Events cover runtime checks, model lifecycle, transcription and language-detection tasks, errors, cancellation, disposal and overflow. Model identifiers are emitted only for the pinned public catalog (`en-fa`, `fa`, `fr-de`, `tinylid`, `tinypar`); caller identifiers are omitted. Do not include transcript text, audio contents, language selections, source paths, asset keys, URLs, headers, credentials, device identifiers or unrestricted native error buffers. A bufferOverflow event may include a stable overflow stage, the stage's sample limit, in-flight raw input sample estimate, and numeric byte/sample counts, queue high-water, in-flight request wall time, completed push count/total/max, normalizer step count/total/max wall time, and pause/resume counts. pendingNormalizedSamples, acceptedSampleEstimate, queueHighWaterSamples, and rejectedSamples are queue-admission estimates; normalizedSamples, inFlightSamples, and consumedSamples are actual normalized-sample counts. Its optional 64-entry chunk tail is oldest-to-newest. The eight chunk-size histogram bins are <=320, 321-640, 641-1280, 1281-2048, 2049-4096, 4097-8192, 8193-16384, and >16384 bytes. The eight inter-arrival bins are <=5, <=10, <=20, <=40, <=80, <=160, <=320, and >320 ms. Histograms include the rejected chunk and interval when observed. These values are emitted only when a local log listener is active. They never imply native CPU time; worker/native CPU-only timing is unavailable unless a backend reports it directly. Unknown errors become `unexpected_error`; typed `AsrException` failures contribute only their enum code and explicitly safe numeric diagnostic context. A stream diagnostic clock uses monotonic elapsed time and is allocated only for an opted-in stream. No audio, transcript, raw buffer, or exception message is retained. Each listener has a 64-entry FIFO. When full, the oldest non-error item is discarded first (otherwise the oldest entry is discarded) and a `diagnostics.droppedEvents` marker reports the accumulated count when delivery resumes. A paused listener cannot block the operation or grow memory. No event history is kept without a listener. Logging stops when the last subscriber cancels or the instance is disposed.

Example:

```dart
final asr = FlutterASR();
final logs = asr.logs.stream().listen((event) {
  debugPrint('${event.component.name}.${event.eventCode.name} '
      'operation=${event.operationId ?? '-'} '
      'error=${event.errorCode ?? '-'}');
});

final info = await asr.runtime.info();
// `info.state` is `notInitialized` until an explicit model warmup checks the runtime.

await logs.cancel();
await asr.dispose();
```

## Performance and measurement

Use monotonic clocks for operation durations. `elapsedDuration` starts when the public operation begins and includes model admission/warmup and the full operation. `processingDuration` includes active decode/normalization/inference work and excludes model admission/warmup, download, and waiting for live stream input. `inferenceDuration` covers only measured backend pushes/finish calls. The active realtime factor uses processing time divided by processed audio duration, not the unprocessed file total. Ratios are null if either measurement is unavailable or the denominator is zero. Model memory and per-model CPU are nullable estimates unless the backend exposes a valid direct measurement. Do not invent battery/energy use.

## Acceptance scenarios

- **OBS-01:** capability query does not load a model or start inference.
- **OBS-02:** each advertised capability matches an exercised backend/runtime feature; unknown remains unknown.
- **OBS-03:** Web Wasm memory, process RSS and model estimates use distinct fields/labels.
- **OBS-04:** snapshot values before/during/after load and inference reflect real lifecycle state.
- **OBS-05:** first CPU sample is null until a valid delta exists; later values use monotonic elapsed time and documented normalization.
- **OBS-06:** unavailable device/process fields are null, never zero-filled.
- **OBS-07:** model/task filtering does not imply process values belong to a model.
- **OBS-08:** monitoring starts on demand and stops on subscription cancellation/disposal.
- **OBS-09:** log buffer remains bounded and overflow is observable.
- **OBS-10:** logs contain no audio, transcript, source paths, tokens or secrets.
- **OBS-11:** lifecycle, latency, memory and monitoring-overhead benchmarks record hardware/runtime/fixture identity, warm-up, sample count and raw summaries; instrumentation overhead is measured against the same workload.
