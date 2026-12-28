# Observability specification

**Status:** opt-in local diagnostics contract; runtime capability probes are partially implemented, while monitoring and logs remain planned.

**Specification version:** 1.0 (design contract).

## Requirements and issues

| Requirement | Issues | Scenarios |
| --- | --- | --- |
| MON-001, MON-002 | #5, #28, #29, #32 | OBS-01 through OBS-10. |
| CAP-001 | #27 | OBS-01 through OBS-03. |
| LOG-001 | #27 | OBS-08 through OBS-10. |
| PERF-001 | #32 | OBS-11. |

## Runtime capabilities

`runtime.info()` returns detected backend, runtime/ABI version when available, platform, worker availability, SIMD/optional acceleration, supported audio inputs, supported model kinds/languages and measured capability flags. It performs no model load, inference, download or hidden worker initialization. Native runtime availability and API version stay unknown until an explicit model operation initializes and validates the worker. On Web, `workerApiAvailable`, `secureContext` and `webAssemblySimd128Available` are capability probes; package identity, runtime availability and effective threads are checked during explicit warmup. Capability values are `supported`, `unsupported` or `unknown` with a safe reason where useful. Do not equate a compiled target with a working backend.

## Snapshot data

`monitor.snapshot({AsrModel? model})` returns one local `AsrSnapshot`. `monitor.stream({Duration interval = 1 second, AsrModel? model})` validates a positive interval, begins sampling on listen and stops when cancelled/disposed. Filtering affects model/task lists only; process metrics remain process-wide. Samples include a monotonic timestamp and actual sample interval.

| Scope | Fields and truth rules |
| --- | --- |
| Process | `memoryBytes` is process RSS where available, not heap/model memory. `peakMemoryBytes` may be unavailable. `cpuTime` is process CPU. `cpuPercent` is based on two valid monotonic samples; null for an initial/invalid sample. 100% is one logical core and values may exceed 100. |
| Device | `cpuCores`, thermal state, low-power mode and comparable available memory only where supported. `processMemoryHeadroomBytes` is separate from system available RAM. Unknown is null. |
| Model | id/kind, loaded/processing, active sessions, configured threads, load time/duration, managed disk size, successful transcription count and estimated memory with basis. Model allocation is not inferred by subtracting process RSS. |
| Operation | opaque id, model id, selected/detected language, state, progress, audio/processing duration, optional inference time/realtime factor. Never transcript or source path. |
| Web | Wasm linear memory is distinct from browser process RSS and model-size estimates. Never label linear memory as device/process memory. |

Sampling is opt-in and bounded. Cancelled subscribers stop receiving/scheduling samples. No sampling loop is attached to every audio chunk. No telemetry or remote export.

## Structured local logs

`logs.stream()` is opt-in and bounded. Entries use a stable level, event name, timestamp, operation/model ids when safe, backend and typed error code. Do not include transcript, audio, bytes, source paths, credential-bearing URLs, secrets or unrestricted native error buffers. On overflow, drop oldest noncritical entries and expose a dropped-count marker rather than growing memory. Logging stops when the last subscriber cancels or the instance is disposed.

## Performance and measurement

Use monotonic clocks for operation durations. `processingDuration` includes active decode/normalization/inference work, excludes queue wait, waiting for stream input and model download. `elapsedDuration` spans the whole operation. Ratios are null if either measurement is unavailable or the denominator is zero. Model memory and per-model CPU are nullable estimates unless the backend exposes a valid direct measurement. Do not invent battery/energy use.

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
