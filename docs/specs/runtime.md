# Runtime and lifecycle specification

**Status:** approved behavioral contract; native and Web model lifecycle backends support explicit BYOM load, warmup, unload and removal. Catalog downloads and one-shot public transcription are implemented. The private native worker and public transcription path have macOS arm64 evidence; the packaged Web worker has Chrome clean-consumer evidence at root and subpath, and public transcription passed in Chrome 159 on macOS arm64 with Dart JavaScript and Dart Wasm. Streaming and other platform proofs remain planned.

**Specification version:** 1.0 (design contract).

## Requirements and issues

| Requirement | Issues | Scenarios |
| --- | --- | --- |
| RUNTIME-001, NATIVE-001 | #17, #19, #22–#25 | RT-01 through RT-09. |
| WEB-001 | #11 | RT-10 through RT-12. |
| LIVE-001, MODEL-001 | #4, #19 | RT-05 through RT-09 and audio scenarios AUD-08 through AUD-11. |

## Instance state

Each `FlutterASR` instance owns its scheduler, runtime handles, active-operation registry, subscriptions and diagnostics taps. Managed disk storage may be shared safely across instances, but a loaded native/worker handle belongs to one instance only.

```text
created → active → disposing → disposed
           │          │
           └──────────┴── reject new work once disposal begins
```

`FlutterASR()` is cheap. `active` may have no worker or loaded models. First supported operation starts the selected backend lazily. `dispose()` is idempotent and returns the same settled outcome on repeated calls. Calls after disposal fail with `engineDisposed`.

## Model state is two independent state machines

| Managed storage state | Allowed transitions |
| --- | --- |
| absent | explicit download/import → downloading; explicit external registration may exist without managed storage |
| downloading | verify and atomic install → verified; cancellation/failure → absent; corrupt temp data is removed |
| verified | explicit remove → absent; validation failure → invalid |
| invalid | explicit repair/import → downloading; remove → absent |

| Runtime residency state | Allowed transitions |
| --- | --- |
| unloaded | explicit `warmup` or first recognition → loading |
| loading | ready → loaded; error/cancel → unloaded |
| loaded | admitted operation → in-use; explicit unload/remove → unloading |
| in-use | settled/cancelled operation → loaded; no unload/free while active |
| unloading | safe release complete → unloaded |

Storage verification does not imply runtime load. Runtime load does not imply remote access. No automatic eviction occurs: applications explicitly unload/remove. When runtime capacity is insufficient, fail with `insufficientStorage` or `resourceBusy`; do not silently unload an unrelated or active model. Shared VAD/LID/TinyPar dependencies are kept alive for every referencing session.

## Admission, serialization and backpressure

- A runtime instance admits at most one recognition call across both native and Web backends in the initial contract. Later concurrency may increase only after a separate evidence-backed change. `threads` (if a future configuration exposes it) means native compute threads, not permission for parallel sessions.
- The per-instance waiting queue is bounded. An operation that cannot be admitted fails with `resourceBusy`; it is never appended to an unbounded Future chain. Per-session native access is serialized.
- Model downloads may progress independently of inference. Same-artifact requests are coalesced; cancellation of one caller does not cancel work still owned by another waiter.
- PCM stream consumption pauses its source when the backend is not ready. The SDK may hold at most two seconds of normalized mono float PCM (128 KiB at 16 kHz) in its own queue. If an upstream source cannot honor pause and exceeds this limit, fail once with `bufferOverflow`, cancel the input subscription and release the session.
- Monitoring and log streams use bounded buffers. Sampling must not block the UI isolate or inference worker.

## Cancellation and disposal order

1. Mark the operation cancelled and stop accepting its input.
2. Cancel the upstream subscription and request cooperative native/worker cancellation at the next safe boundary.
3. Await the active call to settle; do not free memory or handles while a call can still use them.
4. Release temporary normalized buffers and operation state.
5. Emit no successful final result for a cancelled operation; input/backend errors remain visible unless cancellation already won the race.

`dispose()` first marks the instance disposing, then cancels jobs and streams, waits for backend work, releases model handles and workers, closes diagnostics and marks disposed. Progress callbacks may stop after cancellation begins. A successful file/stream operation that finishes before cancellation returns exactly once.

`model.unload()` and `remove()` reject with `modelInUse` while any admitted operation references the model or an auxiliary dependency. Removal also waits for no loaded handle. No use-after-free is permitted.

## Backend boundary

- Native Android, Apple and desktop builds use generated bindings against the pinned C API. A private worker isolate owns each FFI session and all pointer allocation/free. Native output borrowed from an ABI buffer is copied to Dart-owned memory before the next ABI call or free. The same one-active-recognition-per-instance admission rule applies to this worker.
- Web uses modern static JS interop. A same-origin classic Web Worker owns TinyASR Wasm memory and performs long-running work off the UI thread. The current candidate is single-threaded SIMD128, validates C API version 10, and requires neither `SharedArrayBuffer` nor COOP/COEP. Its package manifest pins worker and Wasm identities; the worker checks the Wasm MIME type and SHA-256 before compiling. There is no verified scalar fallback or optional accelerated artifact. The worker follows the same one-active-recognition-per-instance rule; each PCM message is capped at 32,000 float samples (two seconds / 128 KiB). It copies borrowed C API JSON before the next engine call and creates fresh memory views after allocations that may grow Wasm memory. Worker startup, crashes and protocol mismatches settle pending operations with typed errors. Worker termination occurs after an active operation settles or cancellation is acknowledged. See [Web package and hosting notes](../web.md).
- Shared API and audio logic cannot import `dart:ffi`, `dart:io` or browser-only JS interop. Conditional entry points are explicit and tree-shakeable.
- ABI version and capability checks run before a handle is exposed. Unsupported feature/runtime combinations produce typed errors or false capability fields, not fallback to a different recognizer.

### Web Worker protocol

Protocol v1 wraps each request and reply with a monotonically increasing request ID, a per-client instance identity and the protocol version. Replies carry either a value or a stable error code/message. Model handles and recognition operation IDs are scoped to that worker instance; stale or foreign handles are rejected. The request sequence is `initialize → loadModel → beginRecognition → pushPcm* → finishRecognition`, with `cancel`, `unloadModel` and idempotent `dispose` lifecycle requests. The worker admits one command at a time; cancellation is the only control request accepted while an upstream call is running. It takes effect at the next boundary after the synchronous C API call returns. Each PCM message is capped at two seconds, and the caller's buffers are copied before structured cloning. The worker fetches only its explicit Wasm runtime URL; model and VAD bytes are supplied by the caller and are never downloaded by this client. The pinned worker and Wasm assets are covered by the clean-consumer checks in [testing](../testing.md#clean-web-package-consumer-issue-21).

## Errors and privacy

Validate arguments before entering FFI/worker code. Preserve safe causes without raw model paths, URLs containing credentials, audio bytes, transcripts or secrets in diagnostics. Stable runtime errors include `modelNotOwned`, `resourceBusy`, `bufferOverflow`, `cancelled`, `sessionClosed`, `engineDisposed`, `modelInUse`, `modelIncompatible`, `insufficientStorage`, `unsupportedPlatform`, `runtimeUnavailable` and `nativeError`.

## Acceptance scenarios

- **RT-01:** construction and `runtime.info()` leave workers and model residency untouched.
- **RT-02:** storage state and runtime state can be independently observed; download alone does not load.
- **RT-03:** first use warms only the explicitly supplied compatible model/dependencies.
- **RT-04:** queued work remains bounded; excess admission returns `resourceBusy`.
- **RT-05:** model access is serialized; active work prevents unload/remove.
- **RT-06:** stream pause is honored; non-pausable overflow stops at the documented bound with `bufferOverflow`.
- **RT-07:** cancellation never reports success and never frees resources before native/worker completion.
- **RT-08:** repeated dispose is safe; every later API rejects with `engineDisposed`.
- **RT-09:** one recognizer remains usable with its required VAD and explicitly attached auxiliary handles.
- **RT-10:** native FFI work is off UI isolate and ABI output is copied before reuse/free.
- **RT-11:** Web inference runs inside a worker and termination waits for safe cleanup.
- **RT-12:** shared Web imports contain no native-only symbols and unsupported capabilities stay unavailable.
