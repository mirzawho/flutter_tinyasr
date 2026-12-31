# Flutter TinyASR Performance Audit

**Date:** 2026-12-31 UTC
**SDK:** `2502f4f6f1ac1821d3fffb926a139c0a9aaf904026d83ec2a472683f0db987a9`
**TinyASR:** `39021c5372df3d311c9968583c60331e03ab097b` (C API 10)

## Executive findings

- **Verified:** the current Linux native candidate loads the pinned runtime and performs actual English inference from the licensed fixture. File/bytes one-shot, lifecycle/cancellation, fast-producer, and a 112.8-second paced stream were exercised.
- **Source-confirmed and reproduced:** live PCM has a two-second normalized pending-queue cap. Calls to native `session.push` are serialized. A broadcast source cannot be paused; if it emits faster than the consumer drains, the bounded queue fails with `bufferOverflow` and cleanup runs. A dedicated Dart test and native benchmark reproduce this.
- **Long constrained run:** a 564-second nominally paced run failed after 8:46 with the queue `bufferOverflow`. A later isolated instrumented reproduction captured the immediate trigger: a 2.005-second native push while the producer continued at about 21 ms per chunk. This is not a successful long-duration inference. The cgroup counters do not establish that the two-CPU quota caused the latency spike.
- **Measured on one English fixture:** live `lowCpu: true` cut median processing and process CPU time by about 24–25%; five paired final transcript hashes matched. This is not a broad recognition-quality guarantee.
- **Browser:** actual inference at the current revision remains unverified here because Chromium sandbox PID namespace creation fails with `EPERM`. The sandbox was not disabled. Existing macOS/Chrome project evidence is listed separately.
- **No implementation or cluster settings were changed.** Physical mobile performance, current-revision browser inference, and native allocation profiling remain open.

## Environment and interpretation

The workspace is AMD64 Debian 13.7/glibc 2.41, Linux `7.0.0-42-generic`, Flutter 3.47.9, Dart 3.13.7, Rust/Cargo 1.98.1. The processor reported by the runtime is Intel Xeon E5-2670 v2 @ 2.50 GHz. Although the guest sees 9 logical CPUs, cgroup `cpu.max=200000 100000` limits it to two CPU-equivalents. `memory.max` is 5,368,709,120 bytes (5 GiB). The native runtime selected `package:flutter_tinyasr/tinyasr`, API 10.

Stage 3 environment qualification had already passed all 162 package tests without skips. This audit did not rerun the full suite; it ran the focused streaming tests and benchmark harnesses listed here.

Before the benchmark group, cgroup counters already showed 6,101 throttled periods and 207.85 seconds cumulative throttled time. At the final snapshot they showed 6,201 periods and 209.21 seconds; this interval includes multiple runs. Memory current was 3,813,677,056 bytes, `oom=0`, `oom_kill=0`; lifetime `memory.peak` was 5,387,816,960 bytes and `max` events 15,270. These lifetime counters do not attribute an event to a specific run. Memory PSI totals did not rise from the captured pre-long-run snapshot. `$WORKSPACE_ROOT` had 84 GiB free on the backing filesystem; the 40 GiB local-path PVC request is not a hard filesystem quota.

At a later point-in-time sample, `kubectl top node` showed 596m CPU/2,929 MiB and the workspace Pod 294m/1,103 MiB. These are not contention history. Shared-node scheduling, the CPU quota and filesystem can affect results. Nothing here is equivalent to bare-metal or low-end phone measurements.

## Android `bufferOverflow` investigation

### Source-confirmed

`lib/src/transcribe/transcription_backend.dart` estimates each source chunk's normalized 16 kHz sample count. `maxNormalizedChunkSamples` is 32,000 (two seconds). If another queued chunk would exceed that limit, `_enqueueInput` fails with `AsrExceptionCode.bufferOverflow`. The pump awaits each normalization/native push sequentially. A non-broadcast subscription is paused at the limit; a broadcast stream cannot be paused and is instead bounded by failure/cancellation.

This is a backpressure policy, not evidence of heap exhaustion or memory corruption. It is not uniquely Android-specific. Other `bufferOverflow` paths exist for compressed byte/decode size bounds in `audio_input_reader.dart` and the platform workers, so code inspection alone cannot identify the user's incident path.

Per live chunk, the source contains several copy/allocation boundaries: the normalizer may allocate an independent output `Float32List`; `NativeWorker.pushLiveSession` makes a `Float32List` copy and wraps it in `TransferableTypedData`; the worker materializes that payload, allocates a native float buffer, copies samples, calls `tinyasr_session_push`, and frees the buffer. This is source-confirmed work, not a measured copy-byte count. It makes chunk size a throughput, latency and allocation trade-off.

### Evidence and attribution

- `flutter test --no-pub test/transcribe/transcription_stream_test.dart --reporter expanded`: **9 passed**. A gated fake session plus bursty broadcast producer reaches the queue cap, returns `bufferOverflow`, cancels its source, and does not finish the session. A pausable source test verifies pause/resume.
- Native file and bytes benchmark fast producers both returned the expected `bufferOverflow`; active operations settled to zero.
- A paced 20-repeat stream (112.8 seconds audio) passed. The 100-repeat attempt (564 seconds) failed after 8:46 with `Live PCM exceeded the two-second normalized input queue.` No OOM kill occurred.

**Assessment:** if the Android caller uses an unpausable/broadcast stream, large chunks, or production faster than native consumption, the current bounded queue explains the error. Device load can move a marginal source pace across this threshold. The exact Android incident remains unclassified until its API path, audio format/rate/channels, chunk size and cadence, source pausable/broadcast status, device/page size, model/runtime identity, and exception stack/code are captured and reproduced on the target device. The Linux experiment verifies the mechanism, not the Android incident.

## Linux native measurements

The existing harness used the same pinned English FLEURS 5.64-second fixture. RTF is processing time / audio duration; below 1 means faster than real time. Values below are medians/p95 from 20 samples unless noted.

| Workload | File source | Bytes source |
|---|---:|---:|
| Model load + runtime startup | 1.449 s | 2.808 s |
| Explicit warmup | 1.138 ms | recorded in JSON |
| File recognition, monitoring off | 597.9 / 624.4 ms; RTF .1058 | 557.5 / 608.7 ms; RTF .0987 |
| File recognition, monitoring on | 565.7 / 583.0 ms | 559.8 / 596.8 ms |
| File recognition, log listener | 566.3 / 602.8 ms | 568.9 / 591.0 ms |
| Paced live 5.64 s audio | 7.226 s elapsed; 3.493 s processing; RTF .619; first update 2.804 s | 7.718 s elapsed; 3.841 s processing; RTF .681; first update 2.818 s |
| Paced live 112.8 s audio | 120.280 s elapsed; 68.380 s processing; RTF .606; passed | not run |
| Unpaced producer | overflow at 711.8 ms | overflow at 703.3 ms |
| Cancellation settlement (n=20) | median 1.352 ms; p95 20.481 ms | median 1.488 ms; p95 20.863 ms |
| Unload/warmup lifecycle (n=20) | median 360.950 ms; p95 425.804 ms | median 376.100 ms; p95 399.443 ms |

Monitoring/listener differences are small and order-sensitive; they do not establish that instrumentation improves speed. File and bytes tests ran in separate processes, so load/RSS differences are observations from this pair, not universal or strictly causal comparisons.

Process RSS was about 152.1 MB before the file run and 202.8 MB after load (+50.7 MB). The bytes process began around 152.3 MB and was about 278.3 MB after load (+126.0 MB). This suggests additional memory on the bytes path in this run, but does not measure per-model allocation. After removal, RSS remained about 266–334 MB while SDK tracked models/operations were zero. Allocator/runtime retention is plausible, but a leak was not demonstrated. Harness process peak was 274.1 MB for the file run; outer `/usr/bin/time -v` peak RSS was 704.3 MB because it includes the test process and children. These scopes must not be conflated.

### Paired low-CPU run

Five interleaved pairs used the same 5.64-second 16 kHz PCM and real native runtime. Final hashes, not transcript text, were recorded.

| Metric | `lowCpu: false` median | `lowCpu: true` median |
|---|---:|---:|
| Wall time | 7.678 s | 7.191 s |
| Processing | 3.862 s | 2.915 s |
| Native inference | 3.834 s | 2.902 s |
| Process CPU | 4.261 s | 3.212 s |
| First update | 2.779 s | 2.577 s |
| RSS after | 234.7 MB | 237.5 MB |

All ten final hashes matched (`e1e80c3…e067bd`, 14 words), with no active sessions/operations after teardown. Pinned `tinyasr/src/session.rs` confirms lowCpu uses greedy beam 1 for mid-sentence refreshes, changes refresh/end-of-utterance cadence and retains configured beam for final/sentence-end passes. This aligns with lower measured CPU for this fixture. It does not show equal partial transcript quality across conditions, languages or devices, and does not measure phone energy.

## Streaming, memory and profiling

**Source-confirmed:** PCM normalization downmixes/resamples to 16 kHz and returns independent blocks. Each native push crosses isolate-transfer and FFI copy boundaries. Smaller chunks increase message/allocation/FFI overhead; larger chunks increase latency and queue occupancy, within 32,000 samples.

**Measured:** one-shot native inference is well below real time for this clip. Short paced streaming passes, but the constrained 564-second attempt overflows. Long stream throughput/backpressure deserves follow-up. The benchmark did not complete that long run, so no 564-second recognition or quality claim is made. Repeated lifecycle/cancel paths settled with zero active operations, which is not an hours-long leak test.

**Allocation limitation:** RSS cannot separate Dart heap, Rust allocations, ONNX/VAD, mapped pages or allocator arenas. Model load from files calls `tinyasr_load_file`; bytes input is read into Dart arrays then copied into native buffers. An approved heap/allocation profile is needed to attribute costs.

Available/used: `/usr/bin/time -v`, `strace`, `vmstat`, process RSS/CPU reporting from the harness, and cgroup counters/pressure. The three-sample traced syscall summary (timings are not comparable to untraced runs) attributed aggregate syscall wait time mostly to `futex` (60.3%), `epoll_wait` (20.0%) and `wait4` (16.8%). This is not a native CPU flame graph. `perf`, `pidstat`, and `valgrind` were absent from PATH and not installed. No host profiling permission or Pod security setting was changed. No Dart heap trace or symbolized native CPU profile was collected.

## Web and platform evidence

| Platform | Existing evidence | This audit |
|---|---|---|
| Linux x86_64 | Current SDK/upstream revisions, actual native inference in this Debian Pod using the compatible artifact. | Verified for recorded workloads; quota/shared host applies. |
| Web JS/Wasm | `docs/benchmark-results.md`: real browser clean-consumer evidence on Apple M2, macOS 27.3.1 arm64, Chrome 159.0.8154.113, Flutter 3.47.9/Dart 3.13.7, SDK revision `ef6539c7caed637c80c093daf1d5156aa13d11a2b65826c1754b127824d9bf4f`; five-sample runs and roughly .25 live RTF. | Current Pod Chromium sandbox PID namespace creation fails `EPERM`; actual browser inference unverified at current SDK revision. Historical Mac evidence is not current-revision or Linux-browser proof. |
| Android | `docs/SDK.md` records inference on Android 16/API 36 `sdk_gphone64` ARM64 emulator for an older candidate (app `cf60a1c`, PR #45 head `44d7627`, main `9290413`), 4 KiB pages. | No current-revision device performance, physical-device, 16 KiB-page runtime, or x86_64 emulator evidence. |
| iOS | `docs/SDK.md` records older candidate inference on iPhone 17 Pro simulator/iOS 26.5 arm64. | Simulator functionality only; no physical-device profiling here. |
| macOS/Windows | Historical native project reports exist at their recorded revisions/runners. | Not rerun; not directly comparable to this Pod. |

**Supplementary browser verification required:** on a runner where Chromium works with its normal sandbox, check out the exact SDK revision under audit, use the same pinned fixtures, and run `python3 scripts/test_clean_web_consumer.py --fixture-dir $WORKSPACE_ROOT/fixtures/flutter-tinyasr` per `docs/benchmarks.md`. Record separate JS and Wasm build/inference outcomes, Chrome version, runner/OS, fixture/model hashes and SDK revision. Do not treat the older Mac run as current-revision proof.

## Performance opportunities (not claimed fixes)

1. **Android/iOS streaming:** on representative devices measure chunk cadence/size, queue occupancy, `session.push` duration, isolate and native copy costs; compare pausable and broadcast inputs and evaluate explicit flow control without unbounded buffering. Capture the originating Android exception and test 16 KiB-page hardware.
2. **Model lifecycle:** measure file/bytes load peak memory, parse, warmup, unload RSS and repeated swaps with an approved allocation profiler before labeling retained RSS a leak.
3. **CPU/quality:** expand lowCpu pairs across languages, noise, partial/final transcripts and devices; collect quality and energy before choosing defaults.
4. **Linux:** repeat this exact revision/artifact/fixture on an unthrottled documented host; retain this Pod as constrained evidence and separate Debian execution from Ubuntu 22.04 artifact qualification.
5. **Web:** rerun clean-consumer JS/Wasm at current revision in a sandbox-capable browser; measure worker startup, transfer costs, Wasm growth and streaming.
6. **Windows/macOS:** rerun the same revision and fixture with platform-native artifacts; distinguish hosted runners from local devices.

## Raw evidence

All evidence is persistent under `$WORKSPACE_ROOT/reports/performance-audit/`:

- `linux-file.json` SHA-256 `0e1f38b5943056cd299c9e68bc416fd301432a1c2730f319508adef6d646a338`; run log, time output, cgroup snapshots. Command: `python3 scripts/run_native_benchmarks.py --fixtures $WORKSPACE_ROOT/fixtures/flutter-tinyasr --output $WORKSPACE_ROOT/reports/performance-audit/linux-file.json --samples 20 --lifecycle-cycles 20 --model-source file --long-recording-repeats 20`.
- `linux-bytes.json` SHA-256 `91ab922fa18b053863a32255d80b762b98e712ad829805ec2b7cfc55029dcc7d`; run log, time and cgroup snapshots. Same command with `--model-source bytes --long-recording-repeats 0`.
- `low_cpu_live.json` SHA-256 `480ce728159166c8a45b42a45788cdadcc03357c8dcc05b21fad8a216a16bf84`; temporary test, log and PCM (`12bf7165ac5920e69cab9eae881ba53b6e20b9a85740665951fd36d2a1d6364e`). Temporary test is outside project tree.
- `transcription-stream-tests.log`: 9 focused tests passed.
- `linux-long-100-run.log`, `linux-long-100-time.txt`, before/after snapshots: 564-second attempt failed at 8:46 with bounded overflow; no completed JSON.
- `linux-native-strace-summary.txt`, `linux-strace-sample.json` SHA-256 `b7c483e40619c96f56db0c3d94148f2685d4a423a68905445fc71dc7692b2713`, trace log and snapshots. Traced timings are not performance samples.

## Final status

**Source and Linux native audit complete for this workspace; cross-platform performance qualification remains incomplete.** Current Linux inference and the listed bounded workloads passed, but the 564-second stream overflowed, current-revision browser inference is blocked by sandbox namespace creation, and physical mobile profiling is unavailable here. Android incident attribution still needs the originating call path and an on-device reproduction. No source implementation, infrastructure, Git history, issue, or pull request was changed.

---

# Comprehensive engineering continuation

**Scope and revision lock.** The conclusions below apply to SDK `2502f4f6f1ac1821d3fffb926a139c0a9aaf904026d83ec2a472683f0db987a9` and upstream TinyASR `39021c5372df3d311c9968583c60331e03ab097b` (C API 10). Both identities were rechecked before this continuation. No tracked production file was edited. Additional instrumentation ran from `$WORKSPACE_ROOT/tmp/audit-sdk`, a disposable copy, and its raw outputs remain under `$WORKSPACE_ROOT/reports/performance-audit/`.

## 1. Long paced-stream failure: measured queue timeline

### Instrumented reproduction

The diagnostic run used the same pinned runtime and licensed fixture, 100 repeats, one benchmark/lifecycle sample, 640-byte mono S16LE chunks, and a requested 20 ms delay per chunk. This configuration differs from the earlier five-sample run, so compare mechanisms and internal counters rather than treating wall-clock durations as a repeatability series. The async generator awaits a delay after every yield; it is not a periodic timer that catches up by emitting a burst. Immediately before failure, observed producer inter-arrival times were about 21.0–22.0 ms.

The run ended after 275.555 s wall time with `bufferOverflow` and emitted a timestamped trace. Its accounting was:

| Quantity at failure/run | Observation |
|---|---:|
| Accepted input | 13,099 chunks; 8,383,360 raw bytes; 261.98 s nominal audio |
| Normalized | 4,160,000 samples = 260.00 s |
| Pushed to native | 4,128,000 samples = 258.00 s in 129 pushes |
| Completed `push` calls | 154.236 s total; 1.196 s mean per 2 s push; 2.005108 s maximum completed duration |
| Final in-flight call at failure | Started at 273.449473 s; overflow was observed at 275.554436 s (2.104963 s elapsed). This is time to failure observation, not a completed `push` duration. |
| Normalization duration | 0.565 s total across the diagnostic timing points |
| Pending-queue high-water | 31,779 samples, 99 raw chunks, 63,360 raw bytes |
| At overflow | 31,779 pending samples (~1.986 s), one 32,000-sample/~2 s push in flight, plus the 640-byte newly arriving source chunk |

The sample accounting closes: 261.98 s accepted is approximately 258 s pushed + 2 s currently in the worker + 1.986 s pending. It is not evidence that the queue cap itself is miscounting those audio durations. The cap measures estimated normalized samples still held in the input queue. It does **not** include the dequeued input currently being normalized/pushed, the worker's copy/native allocation, the source's own paused-subscription buffer, or an arbitrarily large first accepted chunk.

The decisive tail is:

| Trace-relative time | Event | Evidence |
|---:|---|---|
| 271.345 s | Native push starts from an empty queue | 32,000 samples, pending 0 |
| 271.366 s | Next 640-byte producer chunk arrives | ~21.1 ms since prior chunk; pending becomes 321 samples |
| 272.332 s | Previous push completes | 986.891 ms service time; 46 chunks / 14,766 samples pending |
| 273.449 s | Following 32,000-sample push starts | Pump had drained pending inputs; source continues independently |
| 273.470 s | Producer chunk arrives | ~21.084 ms interval; pending becomes 321 samples |
| 275.554 s | Overflow | ~21.063 ms from previous input; 31,779 samples / 99 chunks pending while the push remains in flight |

Thus the immediate trigger was an in-flight native request concurrent with a near-real-time producer. The longest completed push took 2.005108 s. The final call began at 273.449473 s and the overflow was observed at 275.554436 s, an elapsed 2.104963 s; the trace does not establish a completed duration for that call. These observations show a request interval longer than the 2 s pending allowance at failure, while the run-wide mean completed push time was 1.196 s. This supports a **latency-spike plus bounded-queue** explanation. It does not identify why the final in-flight interval lasted 2.104963 s to failure observation. Growing full-context decode cost, event serialization, scheduling, node contention, runtime work and combinations remain candidates. The trace has aggregate push sum/mean/max and a 512-event tail; it does not retain every historical push duration or directly time Rust subphases.

Cgroup `cpu.stat` deltas across this diagnostic run were approximately 3,680 quota periods, +39 throttled periods, and +0.639 s cumulative throttled time. Memory `oom` and `oom_kill` remained zero. These counters do not establish that quota caused the single 2.005 s call; the observed throttling increment is small relative to the 275.6 s run. No synchronized node-contention or per-call cgroup timeline was collected. The two-CPU quota remains a measurement condition, not a causal finding.

### What causes service time to vary

Source inspection of pinned `tinyasr/src/session.rs` shows that `Session::push` accumulates input into 40 ms frames, runs the streaming `asr.stream` path, evaluates VAD/gap/refresh conditions, and can call `redecode(false)`. `redecode` constructs a full-context audio window and calls `asr.full`; default mid-sentence full-context beam is 4. A longer accumulated utterance makes some full-context refreshes do more work. This is a plausible contributor to occasional high service time and repeated work, but the Dart trace cannot prove that the overflow-causing push executed a refresh or that transcript length was the cause. The engine's comments state it schedules refreshes according to prior decode duration (roughly at most one third of realtime spent redecode, one quarter in `low_cpu`) and it can skip the streaming path when its measured RTF becomes high. This is adaptive work, not a hard per-call latency guarantee.

The source normalizer measured only 0.565 s cumulative over 275.6 s and is not the dominant accumulated time in this run. The trace did not separately time isolate round-trip, FFI memcpy, event JSON parse, transcript snapshot construction, Dart event-loop delay, VAD, stream encoder, or full decoder. The total `push` stopwatch includes those worker-call stages; it cannot assign their shares. Queue state is observed in the Dart input layer and does not include native-internal queued audio. The underlying producer is an async generator and requests are paced; no timer catch-up burst was observed in the failure tail. Broadcast sources and microphone plugins may behave differently.

Pausing the SDK's `StreamSubscription` prevents further `onData` delivery to that subscription while paused, and the `async*` benchmark generator honors that pause. It does not guarantee backpressure to the hardware/audio callback or to a plugin's internal queue. Broadcast inputs cannot be paused by this subscription. A finite producer buffer may absorb a pause and later burst; only a producer API with explicit stop/credit semantics provides end-to-end backpressure. The SDK's post-TinyLID recognition stream also relies on the same live backend behavior.

The stable `bufferOverflow` code has multiple origins: (a) normalized live pending queue cap (`transcription_backend.dart`); (b) automatic-language input held while TinyLID observes up to its detection window, with a separate two-second broadcast queue (`flutter_asr.dart`); (c) complete compressed file encoded size >16 MiB and decoded output >60 seconds (`audio_input_reader.dart` and platform workers); (d) a single PCM worker call larger than its 32,000-sample request limit (`native_worker_entrypoint.dart`, Web client/worker); and (e) related malformed/oversize decoder return guards. Therefore the reported Android incident is still unclassified. Required incident packet: exact thrown exception and stack, originating public method, input source type/broadcast status, sample rate/channels/encoding, chunk byte histogram and timestamps, model/runtime/API/revision, whether language is `auto`, and an on-device trace with queue/service timing.

### Queue-bound assessment and next reproduction

The intended steady-state live pending cap is two seconds of **normalized mono float32** (32,000 samples / 128,000 bytes), plus implementation and source buffers. The measurable raw-input queue can be larger or smaller depending on source format; normalization can expand or contract it. Additional peak memory includes each raw queued `Uint8List`, one input currently being normalized, an output block (up to 128,000 bytes), a copied `Float32List`, `TransferableTypedData` backing storage, its materialized worker buffer, a native `calloc` block, native session state and result JSON. The bound is therefore not a strict whole-process 128 KiB bound. The `startsImmediately` path skips the pre-enqueue overflow check for the first chunk; accounting is clamped at 32,000 samples, so callers should still be tested with a single huge first input. No claim is made that such input is accepted indefinitely: downstream normalizer/worker limits may fail it. A regression test should cover it explicitly.

The existing pausable-source unit test proves pause/resume and the broadcast test proves bounded failure with a gated fake worker. Existing native paced/unpaced evidence covers one 640-byte chunk size. The 320-byte/20 ms run completed successfully for 112.8 s of audio in 238.30 s elapsed, with 67.98 s processing and RTF .603; this is a deliberate 0.5x-realtime producer (10 ms audio per 20 ms wall time), so it is not comparable to the prior 1.0x run as a latency trial. The 1280-byte/40 ms run completed 112.8 s of audio in 117.26 s elapsed, with 67.82 s processing and RTF .601; this supplies 40 ms audio per 40 ms wall time. First-update times were 4.848 s and 2.669 s respectively (one sample each). The JSON harness metadata still reports its default `liveInputChunkIntervalMicros=20000` for both injected variants; the actual interval/size comes from the disposable test's `_pacedPcm(pcm, chunkInterval, chunkBytes)` closure, so use the named run configuration plus source and elapsed result, not that stale metadata field. The large-chunk run is consistent with the earlier 1.0x result, while these runs do not establish a chunk-size benefit because cadence differs and n=1. These are measurements in a disposable diagnostic copy. Neither is physical microphone evidence. No controlled broadcast-native long run or actual plugin-buffer pause test has been performed. The immediate mechanism is well reproduced; attribution of rare latency spikes and end-to-end source backpressure remain open.

## 2. One-shot versus live processing: timing and algorithm difference

The 5.64 s fixture produced one-shot RTF about 0.106 and live `processingDuration` RTF about 0.619. These figures are not a controlled comparison of one identical algorithm. One-shot file recognition constructs a `tinyasr_file` operation. The pinned Rust file path segments audio with VAD and decodes speech pieces using full-context inference; live recognition constructs `tinyasr_session`, sends small normalized pushes through streaming inference, evaluates VAD and emits partials, with periodic full-context re-decoding. Full-context file decoding uses beam width 4 by default; live stream inference is greedy for the streaming path, while full-context partial/final passes can use beam width 4. Full-context redecoding is repeated work that one-shot does not perform in the same cadence. The live path also incurs per-message Dart isolate transfer, native allocation/copy, C ABI call, JSON event encoding/decoding and transcript reduction.

The benchmark's one-shot `processingDuration` begins before `AudioInputReader.open`, so includes input opening/normalization and file pushes/finalization. Live `processingDuration` is `_processingMicros + _inferenceMicros`: input processing/normalization plus elapsed time awaiting each native push/finish. That inference stopwatch includes isolate request/response transport, worker validation, FFI copies, Rust work, event JSON, and Dart decode; it is not CPU-only model time. It excludes producer inter-chunk sleeps. Live elapsed duration includes the paced source and backlog, whereas live processing duration does not include the intended 20 ms sleeps. One-shot's result reporting does not furnish exactly the same category breakdown. Therefore RTF is useful as an end-to-end SDK work indicator, but not a pure engine throughput comparison.

For this fixture, live's first update was ~2.8 s, consistent with the engine waiting for streaming evidence/refresh rather than a per-chunk UI update. The measured native file path processed 5.64 s in ~0.598 s. The live path accumulated ~3.49 s of SDK/worker processing over the same audio. Source confirms repeated full-context refreshes and message overhead as plausible structural reasons; current measurements do not separate these terms. VAD itself is present in both paths and is not established as the main difference. Beam-search contribution is also not isolated; file full-context beam4 versus live streaming greedy plus occasional beam4 re-decodes means algorithm work and output semantics differ. No conclusion that live is defective follows from these numbers: its purpose includes incremental partials and latency, which require work one-shot does not do.

Discriminating experiment: same pre-normalized PCM, model, language and context; collect per push duration and audio samples, engine refresh count/duration (temporary Rust timing in a separate candidate build), partial count and bytes, worker-message round-trip, and process CPU. Compare live with partial delivery disabled only if the existing API offers that behavior; otherwise compare native session's stream-only vs scheduled full-context passes in an isolated experimental harness. Keep quality checks on final and intermediate text. No results in this audit support removing refreshes or changing beam defaults.

## 3. Pinned native engine: CPU, threading and ISA source analysis

### Execution model and kernels

The upstream release profile at the locked revision is `opt-level=3`, thin LTO, one codegen unit, `panic=abort`; its root Cargo manifest lists no third-party dependencies. The Linux native candidate build recipe uses Rust/Cargo 1.98.1, x86_64 GNU target and `-C target-cpu=x86-64`, a portable baseline rather than tuning the artifact to the build host. Runtime kernel dispatch in `src/kernels.rs` chooses available x86 paths for SSE2/AVX/AVX2/AVX-512 and integer paths including AVX-VNNI/AVX512-VNNI where compiled and detected; scalar fallbacks exist. ARM64 has NEON and runtime-detected dot-product / i8mm paths in source, with scalar fallbacks. Web is separately built for `wasm32-unknown-unknown` with `-C target-feature=+simd128`; the project documents no scalar Wasm artifact fallback, relaxed SIMD or shared-memory threading. The runtime package selects a single-thread Wasm C API worker.

The hot model path is quantized: packed INT4 weight storage, quantized activations and specialized matrix/convolution kernels feed encoder execution; the decoder performs RNN-T/TDT greedy or beam search. Full-context search retains hypothesis state and prunes to the configured beam; wider beam expands candidate work and temporary state. VAD uses a separately loaded model parsed into custom packed data and processes windows of 512 samples. It is not a general ONNX Runtime session or an OS-accelerated provider. TinyLID parses its model and VAD, computes speech and language candidates over bounded audio; TinyPar is optional parser/model state used on finalized output. File recognition holds segmentation/context state and performs piece decode; live session holds stream state, VAD/gap counters, transcript tokens, context graph and refresh bookkeeping.

`Models::set_threads` and `tinyasr_set_threads` exist. `Models::load` initializes no execution pool; `par::threads()` returns one absent an explicitly configured pool. The SDK's generated binding exposes `tinyasr_set_threads`, but the runtime worker does not call it. The shipped native inference therefore uses the calling worker thread unless upstream internals use an explicitly enabled host pool (not enabled by this SDK path). The Dart main/isolate worker adds concurrency but does not make one native inference call use two CPU cores. The Pod guest sees nine logical CPUs, while its 2-CPU quota limits aggregate scheduling. Avoid interpreting `available_parallelism` as a safe thread count under cgroups; current SDK sets one explicitly by omission/default.

### What is and is not profiled

The previous `strace` summary reports syscall wait, dominated by futex/epoll/wait, and is not a CPU profile. `perf` is unavailable/restricted in this container; no permission or capability was added. No symbolized native CPU flame graph or allocation profile was captured. Rust source inspection confirms the kernel/decoder structure above but cannot rank runtime hot functions on this one x86 host. The instrumented Dart trace establishes push latency and low aggregate normalization time, not exact Rust layer cost.

Safe useful follow-up when supported by ordinary process permissions: an optimized symbolized Linux build in a separate candidate directory, `cargo flamegraph`/`perf` only if host policy already permits it, otherwise temporary `Instant` counters at FFI/session/refresh/stream/full-context boundaries and statistical sampling from userspace. Keep instrumentation outside production and report profiler perturbation. For allocation, use allocator-supported heap profiling if available, instrument FFI allocation sizes/lifetimes, and measure process `/proc`/cgroup concurrently. This audit did not install a profiler or assert unavailable hotspots.

### Platform ISA implications

| Target class | Source-confirmed path / risk | Evidence limit |
|---|---|---|
| Older ARM64 (NEON, no dotprod/i8mm) | NEON or portable scalar is the applicable path; runtime feature checks avoid requiring newer instructions. Larger INT4 kernel work can be slower without dotprod/i8mm. | No old physical ARM device measured. Confirm actual artifact's baseline and runtime dispatch with device feature enumeration. |
| Newer ARM64 with dotprod and/or i8mm/MMLA | Source has runtime-selected integer matrix paths; baseline must not assume these CPU features. | Source and host build evidence only; no current Android/iOS device profile. |
| x86_64 | Generic Linux artifact is compiled for x86-64 baseline and has source dispatch to host-supported vectors. | This Pod is E5-2670 v2; its available features are one server CPU, not Windows/macOS/mobile behavior. |
| WebAssembly | SIMD128 is required and enabled by build; no threads/shared memory or scalar fallback is packaged. | Actual current-revision browser inference blocked here. Browser SIMD execution must be measured on each browser/device class. |

Optimization candidates are runtime feature-dispatched kernels and data layout already present upstream, so replacing them with platform-specific builds would add artifact, CI and correctness burden. Any new target-specific optimization needs per-ISA differential tests, deterministic fallback coverage, ABI/export checks, model checksum/format identity, and corresponding-source/license retention. A separate architecture-specific binary can silently narrow compatibility; do not infer benefit without runtime profiles on representative devices.

## 4. Allocation and copy inventory

The table names source-visible boundaries. “Allocation/copy” describes code behavior; byte figures are derived from public bounds or measured fixture size, not heap-profiler measurements unless stated.

| Path / boundary | Source → destination; lifetime and repetition | Allocation/copy and scale | Safe alternative / note |
|---|---|---|---|
| Managed download | HTTP chunks → `BytesBuilder` in `ModelArtifactDownloader`, then verified/decoded result | Builder retains all encoded bytes for the in-memory path; SHA-256 scans them. Identity decode wraps/copies depending on helper; gzip decode allocates expanded payload. `DownloadedModelArtifact` copies payload into owned `Uint8List`; temporary install writes a staged digest payload, then atomically commits manifest. Peak can include encoded + decoded + owned copy. | Stream-to-file install could reduce peak but must preserve incremental integrity, decompression bounds and atomic rollback. Existing temp storage path still reads all content into bytes before decoded artifact construction. Measure before redesign. |
| Integrity/storage | artifact bytes → SHA-256; stage file → managed content-addressed payload | Hash pass reads all bytes; `writeFrom` writes payload. Reinstall/recovery validates manifest/content. File IO buffers and platform page cache add memory outside Dart heap. | Hash while streaming only if compressed and installed identities can both be verified transactionally. Existing strict integrity/atomic install is justified. |
| Native file model load | persistent recognizer/VAD paths → Rust `tinyasr_load_file` | Dart sends UTF-8 path copies; recognizer loader parses tensor data from file using bounded scratch (~1 MiB per tensor path in upstream); VAD loader reads ONNX bytes then parses/repacks. No Dart full-model byte copy for managed file path. Runtime weights and parsed VAD structures become resident. | File-backed path is already the lower-copy option observed in this run; preserve integrity checks and paths. OS page cache is separate from process RSS. |
| Native bytes/BYOM | caller/managed byte payload → worker message → materialized bytes → native input allocation → parser/runtime model | BYOM memory source may be staged into SDK temporary storage. Worker materializes transferred data, allocates native bytes and copies before parser builds resident model state. Native parser may retain transformed tensors, so source + native parse peak coexist. Linux observed +126 MB RSS after bytes load vs +50.7 MB file load for this sample; this is a measured process-RSS difference in separate runs, not an attributed allocation total. | Prefer managed verified file-backed artifacts where runtime supports it; bytes path remains useful for memory-backed sources/portability. A mmap/native file API or parser ownership transfer requires ABI and lifetime design. |
| Native warmup | loaded handle → small recognizer invocation/verification | Executes runtime setup/cache path and may allocate pooled/transient buffers; no model copy presumed. 1.138 ms observed in one recorded warmup row. | Keep explicit and idempotent; quantify cold versus warm separately. |
| WAV/PCM | source chunks (WAV reads up to 64 KiB) → normalizer → up to 32,000-sample `Float32List` blocks | PCM parser can stream incrementally. Downmix/resample writes fixed normalizer buffer then `_takeOutput` allocates/copies an independent output block (max 128 KiB). Upstream raw chunk plus output block can coexist. | Reuse/transfer ownership only where source lifetime and async cancellation are safe. Current copies prevent a producer mutating a buffer after yield. |
| Compressed audio | full encoded file → Rust/Symphonia decode → mono 16 kHz F32 → chunks | Complete file is bounded to 16 MiB encoded and 60 s / 3.84 MB decoded; decoder C boundary can temporarily hold output buffer and Rust vector (~7.68 MB), plus encoded/worker copies and codec internals. SDK returns full decoded PCM, then yields sublist views in 2 s windows; views retain the whole decoded array until consumed. | True incremental decoder would reduce latency/peak retention but changes codec state, cancellation semantics and platform parity. Format is explicitly whole-file in docs. |
| Native isolate live push | normalized samples → `Float32List.fromList` → `TransferableTypedData` → worker materialization | Per message, copies/builds transferable representation; materialization returns a new worker-side `ByteBuffer`; worker validates and allocates native float buffer then `setRange` copies `4 × sampleCount` bytes. Max request is 32,000 samples = 128 KiB. Repeat per chunk. It is not established as zero-copy. | Larger chunks lower message count but increase latency/burst memory; actual Dart API and measured cost must guide alternatives. TransferableTypedData avoids generic object graph copying but materialization still yields destination storage. |
| Native FFI results | C/Rust allocated JSON → UTF-8/Dart string → event objects/transcript reducer | Per push, output JSON is created natively and decoded to events. Large partial/result payloads scale with transcript/event count; native buffer is freed after conversion. | A compact typed ABI/event delta could reduce serialization/copying but raises ABI, ownership, platform and compatibility cost. |
| Web worker model load | browser storage/JS Uint8Array → structured-clone message → worker JS → Wasm heap → Rust parser | `postMessage(message)` uses no transfer list; `loadModel` payloads are ordinary typed arrays. Worker `withBytes` allocates Wasm memory and copies bytes; C API constructs resident model. Rust/Wasm memory is worker-owned. Peak can include browser storage read, main-thread bytes and Wasm copy. | Transfer list could move/detach ArrayBuffers if ownership can be relinquished and API semantics are proven; shared memory needs cross-origin isolation and changes security/hosting requirements. Not assumed free. |
| Web audio | Float32 input → copied `Float32List` → `postMessage` structured clone → Wasm allocation/copy | Each `pushLiveSession` makes `Float32List.fromList`; JS worker copies into Wasm using `Float32Array.set`, allocates/deallocates C buffer each request. Up to 128 KiB per two-second chunk, plus clone and Wasm copy. JSON response is cloned back. | Transferable buffers and reusable Wasm staging buffer are candidates; measure main-thread latency, detachment, maximum Wasm memory and cancellation behavior first. |
| Web compressed decode | encoded typed array → worker clone → Wasm input; Wasm output view `.slice()` → result | Additional copy is explicit on `samples.slice()` to return stable audio outside Wasm. Decoded full PCM persists during whole-file processing; JS/Wasm linear memory may grow and generally does not shrink. | Transfer output ownership through one worker boundary or incremental decoder can reduce peak; Wasm views cannot outlive memory growth safely without copying/reacquiring views. |
| Transcript | native events → Dart objects; committed/partial word lists → full update snapshots | Reducer creates `allWords=[...committed,...partial]`, complete joined text and committed text for each update. O(current transcript size) copied/joined on each emitted update; cumulative work can approach O(number of updates × transcript length). Full history is intentional snapshot API semantics. | Delta event API or UI-side coalescing can reduce work but requires public API design and consumer migration; preserve current snapshot correctness. |
| Model unload/dispose | handle → `tinyasr_free`/worker terminate, store retains managed disk bytes | Engine frees model/session state; process RSS and Wasm linear memory/allocator arenas may retain committed capacity. SDK maps/operations and worker handles can be zero while allocator arenas/pages remain resident. | Repeated load/unload with per-process RSS, native allocator bytes if obtainable, Wasm `memory.buffer.byteLength`, and cgroup measurements distinguishes stable allocator retention from monotonic growth. RSS not returning to baseline alone is not a leak. |

The observed bytes-loading RSS gap is consistent with the extra caller/worker/native input copy and parse coexistence, but neither 50.7 MB nor 126.0 MB is a model allocation measurement. Distinguish parent test-process RSS, child/high-water RSS, Dart heap, Rust allocations, file-backed page cache, cgroup memory and Wasm memory. The existing 20-cycle lifecycle results show operation cleanup, not plateau stability over repeated cold process cycles. No leak is claimed.

## 5. `lowCpu`: interpretation and evidence boundary

The five interleaved pairs remain the only measured comparison. The ~24–25% median reduction in processing/native/process CPU is a real result for one short English fixture on this Linux artifact; matching final hashes only show identical output bytes in those five pairs. They do not prove equal WER/CER, partial stability, Persian quality, long-run queue reliability or energy.

Source-confirmed changes in pinned `session.rs`: lowCpu uses beam 1 for mid-sentence full-context refreshes, doubles refresh spacing, changes the end-of-utterance window from 30 s to 10 s, adjusts gap/skip thresholds and handles a single EOU check per pause; the configured beam is still used for final/sentence-end passes. This trades more/less partial work and possibly partial timing/quality, while final decoder capacity remains. It can reduce average cost. It does not remove a synchronous call's latency variance and the long diagnostic run was not repeated with lowCpu enabled. Therefore it is not established as a remedy for the 564 s overflow.

Required matrix before recommendation/default change: same model revision with (1) short/long English, licensed Persian, and mixed-language speech where reference labels exist; (2) speech-to-silence transitions and silence-only; (3) 320/640/1280-byte chunks at documented rates; (4) pausable, actual broadcast and microphone-like producer; (5) sustained run with repeated boundary resets; (6) CPU contention and thermal-aware physical mobile runs. Record native service time and process CPU, real-time factor, first partial, cadence, queue high-water/overflow, finalization, final and partial text stability, word timestamps, WER/CER against a verified transcript. Keep model/noise/fixture identities fixed. Until then, `lowCpu` is an explicit workload option, not a general quality or reliability profile.

## 6. Public SDK capability audit

### Model catalog, download, storage and residency

`model.all/get` resolve a bundled versioned catalog and local installation metadata; catalog enumeration does not download or load. Download checks source hashes/size, optional gzip, decoded hashes/signatures and atomic managed storage. Custom sources require stable identity/revision and explicit hashes; caller-owned file/asset is registered without mutating its original. `model.load`/BYOM validates and stages as required; `warmup` is explicit/idempotent; unload frees runtime state but keeps managed bytes; remove only deletes managed bytes or unregisters caller-owned sources. Model-in-use leases prevent replacement/removal while operations are active. Switching releases/replaces handles under lifecycle locks. These checks and immutable content-addressed storage cost extra full-file passes but are justified integrity and race protection; optimization should stream digest work only without weakening atomicity or provenance.

Native store may retain multiple model handles subject to engine/runtime ownership and memory. Web store starts a private worker per active runtime, and worker code itself rejects a second loaded recognizer in the same worker (`models.size !== 0`); the store can isolate loads with separate worker/runtime records, consuming separate Wasm linear memories. This makes multi-model residency a browser memory multiplier and deserves measured limits. VAD is part of recognizer loading; TinyLID loads its additional language model plus VAD; TinyPar is a separate optional resident/attached model. No evidence here measured concurrent multi-model peak.

### Audio formats and whole-file behavior

PCM/WAV can be read incrementally and normalized to 16 kHz mono float32, including channel downmix and resampling. MP3, AAC-LC audio-only M4A, Ogg/Opus, WebM/Opus and FLAC are decoded as complete bounded inputs (16 MiB encoded, 60 s decoded, mono F32 at 16 kHz) with the pinned Rust decoder. Compressed decode therefore has whole-file latency/memory and cancellation only around a synchronous decode call. Web worker reports compressed decoder capability at runtime; current packaged Web artifact has not been exercised in this Pod. The format is format/runtime-specific; do not infer every extension on every OS uses the SDK decoder. The format matrix and `docs/compressed-audio.md` identify constraints. Large WAV/PCM retains incremental chunk processing but the final `Transcript` and snapshot word list grow with duration. No generalized incremental file-export guarantee exists.

### TinyLID, TinyPar, context and transcript

TinyLID adds resident model/VAD, up to 30 seconds accepted into detection call in native worker, separate allocated `audio` and `speech` float buffers (each 4 bytes/sample), VAD/detection passes, then auto-stream's five-second observation window and replay of held audio into recognition. Auto streaming's broadcast hold queue has a two-second bound while detection is underway; a slow language decision can overflow it independently of post-detection live queue. Avoiding replay would require reliable incremental LID semantics; current implementation preserves input order and explicit one-language selection.

TinyPar loads a persistent formatting model when selected and runs final text formatting, not the acoustic model. Worker applies/clears paragraph model state around operations. Cost should scale with model parse and final text length; no evidence here shows it dominates short inference. Very long text needs a measured formatting latency/peak and state-clear check. Context preparation constructs a context graph at session/file setup and passes it into decoder search; per-token search cost and graph size can grow with supplied phrases. Context is per-operation rather than repeatedly downloaded, so avoid rebuilding it per audio chunk. No isolated context-size benchmark was run.

Transcript reducers retain committed words and current partials, publish complete snapshot text and a copied word list for each update. This favors simple immutable-consumer semantics and creates repeated work as transcripts grow. JSON/SRT/WebVTT export is a post-recognition pass over transcript words. SRT/VTT line wrapping, cue grouping and string creation are O(output size); no continuous export path exists and no export benchmark was run. A delta API, bounded history option or UI update coalescing may be beneficial for long sessions but changes API/UX semantics and needs timestamp/order regression tests.

### Monitoring and diagnostics

Local logs are opt-in and do not send data externally. Without an explicit metrics stream, no timer-driven snapshot sampling is started; operation begin/end bookkeeping still happens. Active monitoring uses a timer and samples metrics, and the implementation prevents overlapping snapshots. Native process metrics and Web Wasm memory have different availability; Web reported memory is Wasm linear memory, not browser process RSS. A caller that does not cancel a subscription may retain it, and each snapshot can allocate immutable value objects. Logging/listener on/off rows in the baseline are close and order-sensitive; they do not prove zero overhead. Repeated snapshot/event export should be benchmarked only when an app actually subscribes.

## 7. Web architecture: source audit with browser limitation

The Web backend detects Worker, SIMD128 and secure-context capabilities without starting a worker. Explicit runtime/model warmup loads and validates the package worker/Wasm asset, protocol/build identity, API 10, selected `tinyasr.wasm`, and single effective thread. The worker is long-lived and owns Wasm pointers, models, recognitions and storage handles; commands are serialized by a busy/command gate. It is a same-origin classic Web Worker. It does not require SharedArrayBuffer, COOP/COEP, service worker, or threaded Wasm.

`WebWorkerClient` uses JS interop `postMessage(message)` without a transfer list. PCM messages are copied by Dart `Float32List.fromList` then structured-cloned. The worker validates and copies to Wasm memory. Result objects/JSON cross back via structured clone. Model bytes similarly cross into worker and `withBytes` copies into Wasm allocation. Worker calls allocate/deallocate input on each push; Wasm `memory.buffer.byteLength` is returned for monitoring. When memory grows, existing JS views over the old buffer must be reacquired; the worker creates views from current `exports.memory.buffer`. Compressed decoder outputs a `.slice()` so the returned PCM remains stable after Wasm allocation lifetime ends.

Browser persistence uses Web Locks for cross-tab safety, IndexedDB metadata/staging/download records, and OPFS payloads when the API is available, with IndexedDB payload fallback. It records browser storage quota/usage and persistence grant if exposed. This is origin quota storage, not a guarantee of persistence across user clearing/site eviction. Models are read and hash-checked on use. Browsers can evict non-persistent data, impose tighter memory/worker limits and change CPU frequency under power/thermal conditions.

JS versus Dart-Wasm is a Flutter/Dart compilation boundary; TinyASR is separately a Rust Wasm SIMD artifact. The current source supports this target through generated package build, but actual current-revision inference is blocked by this Pod's Chromium sandbox `EPERM`. Existing historical evidence is at SDK revision `ef6539c7caed637c80c093daf1d5156aa13d11a2b65826c1754b127824d9bf4f`, Apple M2/macOS 27.3.1 arm64, Chrome 159.0.8154.113, Flutter 3.47.9/Dart 3.13.7; keep its values and original fixture/revisions attached to that source. It is not a measurement of current commit or this Debian/Chromium environment.

No optional threads are packaged. Adding them would require SharedArrayBuffer and secure cross-origin-isolation headers, changed hosting and embedder compatibility, browser support checks, synchronization/runtime proof, and a mobile-browser test matrix; the project explicitly avoids this deployment requirement today. SIMD128 is mandatory, so older/incomplete browser engines fail capability checks rather than silently selecting scalar. Browser-specific audio codecs and storage quotas need current device/browser evidence.

Supplemental test on sandbox-capable normal browser runner: exact current SDK revision and pinned fixtures; production sandbox enabled; separate `--web-renderer`/JS and `--wasm` builds; clean consumer at root and nested base paths; worker/model hash and API identity; OPFS and forced IndexedDB fallback; offline/reload, quota and corruption recovery; model load/unload; JavaScript and Dart-Wasm file and live inference; chunk transfer sizes and worker round-trip; Wasm growth/current views; cancellation; Safari/Firefox/Chrome desktop and Android/iOS browser versions; low-memory/mobile thermal runs. Preserve browser security and report mobile browser runtime separately from installed app.

## 8. Six-platform engineering assessment

The repository's `docs/SDK.md` marks these as intended first-release targets. Its exact build/runtime evidence is candidate evidence, not a claim that the package is published or all hardware qualified.

| Platform | Architecture/package and CPU | Memory/scheduling/audio considerations | Confirmed evidence and risks | Validation needed |
|---|---|---|---|---|
| Android | ARM64 native candidate; x86_64 candidate was ELF-alignment inspected, not inference tested. Runtime-dispatched NEON/dotprod/i8mm source. Android ABI/package integration uses Flutter plugin/native FFI. | Dart worker isolate plus native synchronous inference; audio capture callbacks/queues can outpace worker. Device RAM and Android process limits; big/LITTLE scheduling, background restrictions, thermal throttling and battery. 16 KiB page alignment is a packaging/runtime constraint. | English inference/lifecycle on API36 ARM64 emulator, 4 KiB pages at older candidate identity. Current Linux queue result is not a phone result. No physical test; current exact Android incident unknown. | Physical older ARM64 without dotprod/i8mm plus modern device; 4 KiB and 16 KiB page runtime; capture source instrumentation, sustained 30+ min, thermal headroom/status, foreground/background, cold start, peak PSS/RSS, battery/energy, WER/CER. Android ADPF thermal guidance explains sustainable throughput can differ from burst performance. |
| iOS | ARM64 device and simulator artifacts; Apple signing/app packaging. Rust runtime features depend on hardware detection. | iOS process memory pressure/termination, app lifecycle, audio-session callbacks and interruption, thermal and battery limits; simulator host scheduling is not phone behavior. | Public inference/lifecycle on iPhone 17 Pro simulator/iOS26.5 at older candidate; unsigned IPA. Physical device not tested. No current SDK evidence. | Signed physical older iPhone and current iPhone; cold/warm model startup, audio interruptions, sustained thermal/power, memory warnings, low-memory termination, queue/error telemetry, WER/CER. MetricKit on physical use can add CPU/memory/launch/disk diagnostics. |
| macOS | Existing native arm64 artifact; x86_64 distribution remains separately qualified only if manifest/build matrix says supported. M-series dispatch uses ARM paths. | Desktop memory headroom higher but unified memory and power mode matter; worker isolate and native thread defaults. File import/compressed decode remain bounded. | Richest older local arm64 tests; historical Mac M2 Web evidence separate. No current commit result described by older benchmark evidence. | Current exact commit on Intel and Apple Silicon, release build, idle/active power, app launch/model load, live stream, suspend/resume and repeated model lifecycle. |
| Windows | x86_64 native DLL candidate; Windows Server2022 x86_64 clean consumer. Runtime SSE/AVX dispatch. | DLL loading/dependencies and minimum client OS unresolved; process memory/CPU scheduling and antivirus/file IO can affect cold load; worker isolate semantics. | Server2022 inference/lifecycle candidate only; client minimum and ARM64 unverified. | Windows 10/11 client matrix, CPU baseline/AVX2 variants, installer/package path, DLL load cold start, sustained streaming, concurrent app load, clean consumer and memory. |
| Linux | x86_64 GNU artifact qualified against Ubuntu22.04/glibc compatibility; current workspace runs Debian13/glibc2.41. Generic x86-64 baseline plus runtime dispatch. Other native architectures not qualified. | Cgroup quotas, kernel scheduling, allocator and filesystem/page cache materially shape measurement. Current SDK native worker thread plus one native inference thread. | Actual current revision inference on this Debian Pod after CI artifact validated; quota=2 CPU, memory=5GiB. 112.8 s paced pass and 564 s overflow trace. Not bare metal. | Repeat same artifact on unthrottled documented x86 hosts and ARM64 Linux if supported; record CPU features, glibc, cgroup, RSS and throttling; run load cases and source fixtures. |
| Web | Rust `wasm32-unknown-unknown` SIMD128 worker; browser feature-gated. No shared-memory threading or scalar fallback. | Worker isolates UI, one worker thread; structured-clone and Wasm copies; Wasm linear memory high-water and browser origin storage quota; browser tab suspension/background timer throttling. | Historical Chrome159/M2 current-*then* revision ran JS and Wasm; this workspace current revision not executed because sandbox EPERM. Safari/Firefox/mobile browsers not evidence here. | Exact-current-revision sandbox-enabled clean consumer; browser and mobile browser matrix; low-memory, background/foreground, storage fallback/quota, SIMD detection, transfer and Wasm growth, lifecycle and actual inference. |

Older Android ARM64 and older iPhone are explicit acceptance categories, not inferred from newer simulators. Record exact device SoC, CPU features, RAM, OS, page size, thermal state, battery mode, build and model. Keep cold start, warm inference and sustained throttled phases distinct. CPU quota experiments on this server cannot predict mobile speed, schedulers, thermal policy, capture behavior, or accuracy.

## 9. External technique assessment

This is a feasibility comparison, not an implementation request.

| Technique | Project comparison and feasibility | Cost / risk / acceptance |
|---|---|---|
| Transferable typed data | Native isolate already uses `TransferableTypedData`; Web currently clones typed arrays with no transfer list. Dart documents materialization as a one-time transferred resource that creates a buffer, so this is not zero-copy by definition. Web `ArrayBuffer` transfer could avoid one structured clone if caller ownership can be detached. | Measure copy and GC pressure. Detachment surprises callers; fallback and browser support needed. Add exact per-boundary bytes and cancellation/lifetime tests. See [Dart TransferableTypedData](https://api.dart.dev/dart-isolate/TransferableTypedData/materialize.html) and [Flutter isolates](https://docs.flutter.dev/perf/isolates). |
| Reusable native/Wasm input buffers | Both native FFI and Web worker currently allocate and copy PCM input per push. A reusable capacity-bounded staging buffer could reduce allocator calls but requires serialized ownership and growth safety. | Keep sample validation and free-on-cancel. Measure allocation churn and latency; memory retained capacity can rise. Web must recreate JS views after Wasm memory growth. |
| Memory mapping/file-backed models | Native file path already avoids Dart full-model copy and performed lower observed RSS delta than bytes path. `mmap` can avoid eager copies but page faults and mapping lifetime remain, and current parser is not proven zero-copy. | Change Rust parser/ABI and platform file ownership; preserve content hashes, Windows mapping semantics, iOS sandbox and GPL corresponding source. Do not equate mmap with lower RSS. |
| Incremental compressed decode | Existing compressed API is complete-file and bounded; whole output is 60 s/3.84MB. Streaming demux/decode could lower first-result latency and peak, but requires codec states and compatible cancellation across platforms. | High complexity, more failure states, audio clock/resampling correctness and format compatibility. Keep current safe bounds absent measured need. |
| Runtime SIMD dispatch / quant kernels | Pinned upstream already contains runtime dispatch for x86 and ARM and Wasm SIMD128. Build baseline stays portable; no unsupported CPU feature is forced. | Validate selected path and numerical equivalence on representative ISA; maintain scalar fallback and model/runtime compatibility. Do not add a per-device fork without profiles. |
| Hardware-aware thread selection | Upstream permits `set_threads`; this SDK leaves default at one. CPU quota is not device core count and mobile little/big topology/thermal state matter. | Thread pools can cause contention, memory, spin/power and latency variance. ORT's threading guidance is a relevant comparison, not evidence that ORT or NNAPI applies here. Benchmark 1 vs bounded counts per device and sustained thermal phase before API change: [ORT threading](https://onnxruntime.ai/docs/performance/tune-performance/threading.html). |
| Optional hardware acceleration | TinyASR has custom quantized kernels; it is not an ONNX Runtime model path. Replacing/bridging to NNAPI/Core ML/XNNPACK is not a drop-in optimization and may partition operators, add copies, alter model format and output quality. | Requires conversion/maintained backend, device-specific EP coverage, model quantization/quality evidence, fallback, distribution/license review. ORT itself says provider results are model/device-specific: [ORT mobile](https://onnxruntime.ai/docs/tutorials/mobile/). No recommendation without costed prototype and quality comparison. |
| Adaptive partial decoding | Current upstream already adapts stream/full-context refresh using measured RTF and `low_cpu` policy. Further reducing refresh can lower CPU while delaying/altering partial text. | Tune only with first partial, cadence, final WER/CER and overflow objectives. Preserve explicit user-selectable behavior until broad evidence. |
| Bounded real-time queues | Current SDK uses two-second normalized pending cap and pause for single-subscription source; broadcast can overflow. This protects finite memory and fails explicitly instead of unbounded latency/memory growth. | Improve diagnostics/backpressure contract, distinguish queue bytes/audio, maybe expose caller policy. Increasing queue trades overflow for latency/memory and cannot solve sustained producer > consumer. Test hardware producer buffering. |
| Model residency/low-memory strategy | Explicit warmup/load/unload and operation leases are safe. Web one model per worker; extra model residency consumes independent Wasm memories. | Lazy load saves idle memory but increases first-use latency. Eviction requires app-visible policy and model reload costs. Measure concurrent model peaks before limits. |
| Dart isolate/browser worker | Dedicated native worker isolate protects Flutter UI; dedicated Web worker protects browser UI. Flutter docs caution isolates have isolated memory and messages can copy; Flutter `compute` on Web runs main thread, but this SDK has its own Web Worker. | Keep Worker protocol serialized and worker reuse; typed/compact protocol only after benchmark. Avoid claims that `compute` could replace this architecture. |
| Quantization and accuracy | Upstream INT4 model/kernel is already a principal small-device strategy. More aggressive quantization or alternate models may reduce memory/CPU. | Needs licensing/source provenance, per-language WER/CER, architecture compatibility and regression datasets. No quantization change is proposed from current evidence. |

Primary platform references used: [Android thermal headroom](https://developer.android.com/games/optimize/adpf/thermal), [Apple MetricKit](https://developer.apple.com/documentation/metrickit/monitoring-app-performance-with-metrickit), [Rust AArch64 runtime feature detection](https://doc.rust-lang.org/beta/std_detect/macro.is_aarch64_feature_detected.html), [Flutter WebAssembly support](https://docs.flutter.dev/platform-integration/web/wasm). The Flutter WebAssembly page describes Flutter 3.50+ browser requirements in its current section; this audit pins Flutter 3.47.9 and does not apply those later-version constraints as its own runtime baseline.

## 10. Example application audit

The current `example/lib/main.dart` is a runtime/model status and benchmark-oriented example shell, not a user-facing recorder/transcription screen with a microphone plugin, waveform accumulation, text controller or live transcript widget. Its state creates the SDK/runtime and renders status; disposal releases the SDK. No current code path in this file starts capture before warmup, buffers full recorded audio, repeatedly replaces a growing transcript in a text controller, or schedules a high-frequency monitoring stream. Consequently those recorder/UI concerns cannot explain the measured SDK stream overflow. The benchmark harness intentionally uses `_pacedPcm`, a synthetic fixture source.

For a future recording UX, keep recorder permission/capture lifecycle separate from SDK warmup; begin the stream only after model/runtime readiness; use the plugin's real pause/stop or bounded ring-buffer semantics; forward fixed, frame-aligned PCM chunks; coalesce UI updates to display cadence and append committed words while replacing only the partial tail; avoid rebuilding on every audio chunk; cancel then await session completion before disposal/navigation; and distinguish capture buffering from SDK queue occupancy. This is an advisory application structure only; no UI redesign or code change was made.

## 11. Source-backed architecture and ownership diagrams

All diagrams describe the pinned revisions above. `copy` labels are source-confirmed; sizes are maxima or fixture-specific values.

### Native model loading

```mermaid
sequenceDiagram
  participant App as Flutter app
  participant Store as NativeModelStore
  participant Main as Dart isolate
  participant Worker as native_worker isolate
  participant FFI as TinyASR C API
  participant Rust as TinyASR Models
  App->>Store: warmup/load model
  Store->>Main: verified artifact path + manifest identity
  Main->>Worker: loadModel(path strings)
  Note over Main,Worker: UTF-8 path message; file path avoids Dart whole-model byte copy
  Worker->>FFI: tinyasr_load_file(recognizer path, VAD path)
  FFI->>Rust: read/parse tensors; VAD bytes are read and packed
  Rust-->>Worker: model handle + language metadata
  Worker-->>Main: handle/API identity
  Main-->>Store: owned runtime handle
```

### Native one-shot recognition

```mermaid
sequenceDiagram
  participant Caller
  participant Reader as AudioInputReader
  participant Norm as PCM normalizer
  participant Main as Dart isolate
  participant Worker as native worker
  participant FFI as file C API
  participant Rust as File/VAD/ASR
  Caller->>Reader: file / bytes / PCM
  Reader->>Reader: decode compressed whole file (bounded) or stream WAV/PCM
  Reader->>Norm: source chunks
  Norm->>Norm: downmix/resample; output Float32 block (copy)
  Norm->>Main: up to 32,000 samples
  Main->>Worker: TransferableTypedData (per block)
  Worker->>Worker: materialize + calloc + sample copy
  Worker->>FFI: tinyasr_file_push
  FFI->>Rust: VAD segmentation + streaming/file accumulation
  Rust-->>Worker: drain pieces/result JSON
  Worker-->>Main: UTF-8/event conversion
  Main-->>Caller: transcript/word snapshots
  Caller->>Worker: finish
  Worker->>FFI: tinyasr_file_finish
  FFI->>Rust: full-context decode (beam default 4)
```

### Native live recognition and overflow

```mermaid
sequenceDiagram
  participant Producer as PCM producer
  participant Queue as _LivePcmTranscriptionStream
  participant Norm as normalizer
  participant Main as Dart isolate
  participant Worker as native worker isolate
  participant Rust as Session::push
  Producer->>Queue: Uint8List chunk
  Queue->>Queue: estimate normalized samples; pending cap 32,000
  alt subscription can pause
    Queue-->>Producer: pause subscription at high water
  else broadcast / producer ignores pause
    Producer->>Queue: chunks continue
    Queue-->>Producer: bufferOverflow, cancel
  end
  Queue->>Norm: dequeue raw chunk (no longer counted as pending)
  Norm->>Main: Float32 output block (allocation/copy)
  Main->>Worker: TTD payload (copy/transfer boundary)
  Worker->>Worker: materialize + native calloc/copy
  Worker->>Rust: serialized push, await completion
  Rust->>Rust: 40 ms framing, VAD, streaming inference, occasional full-context refresh
  Rust-->>Worker: event JSON
  Worker-->>Main: decode events
  Main->>Queue: reduce/snapshot transcript (copies word list/text)
```

### Web load and live recognition

```mermaid
sequenceDiagram
  participant App as Flutter Web app
  participant Storage as OPFS / IndexedDB
  participant Client as WebWorkerClient
  participant Worker as classic TinyASR Worker
  participant Wasm as Rust Wasm C API
  App->>Storage: verify/read model artifacts
  Storage-->>Client: Uint8Array
  Client->>Worker: postMessage typed array (structured clone; no transfer list)
  Worker->>Wasm: alloc + copy bytes; parse model
  Wasm-->>Worker: model handle/API identity
  Worker-->>Client: response via structured clone
  App->>Client: PCM chunk
  Client->>Client: Float32List.fromList copy
  Client->>Worker: postMessage samples (clone)
  Worker->>Wasm: alloc + Float32Array.set copy
  Wasm->>Wasm: session push / VAD / stream + refresh
  Wasm-->>Worker: allocated JSON event output
  Worker-->>Client: events via structured clone
  Client-->>App: parse transcript updates
```

### Ownership and disposal

```mermaid
flowchart LR
  A[Caller audio / model bytes] -->|borrowed or caller-owned| B[SDK reader/store]
  B -->|normalized Float32 block: allocated copy| C[Dart main isolate]
  C -->|TTD / worker message boundary| D[Native worker isolate]
  D -->|materialize + calloc + copy| E[Native Rust session/model]
  E -->|JSON allocated output| D
  D -->|decoded events| F[Transcript reducer]
  F -->|immutable snapshot copies| G[Caller]
  H[Managed model artifact] -->|persistent file, checksum verified| E
  I[Web model artifact] -->|OPFS/IndexedDB + structured clone| J[Web worker]
  J -->|alloc/copy| K[Wasm linear memory]
  L[finish/cancel/unload/dispose] --> E
  L --> K
  L --> F
```

## 12. Actionable findings register

Priority reflects impact/risk and evidence strength, not a promise of implementation. “Measured” points to a recorded run; “source-confirmed” is code-path evidence; “hypothesis” must not be presented as a proven root cause.

### PERF-AUDIT-001 — Native live push latency spike can fill the two-second queue

- **Priority / scope:** P0 reliability investigation; native Android/iOS/macOS/Linux/Windows live, with platform worker differences.
- **Sources:** `lib/src/transcribe/transcription_backend.dart:405-496`; `lib/src/audio/pcm_normalizer.dart:63-65,253`; `lib/src/runtime/native/native_worker.dart:500-580`; `lib/src/runtime/native/native_worker_entrypoint.dart:660-690`; pinned `tinyasr/src/session.rs:171-220,346-380,600-620`.
- **Current/root cause:** source-confirmed two-second normalized pending cap and serialized `await session.push`; the longest completed push took 2.005108 s. At overflow, the final request had been in flight for 2.104963 s to the failure observation (not a completed duration), with 1.986 s queued. Root trigger reproduced; cause of spike unresolved.
- **Evidence/reproduction:** `diagnostic-long-100-20ms-trace.jsonl`; pinned native, async* 640-byte/20 ms fixture, 100 repeats, overflow at275.555s. Cgroup added only ~0.639 s cumulative throttled time, no OOM. Earlier 112.8s run passed; earlier 564s run failed at8:46.
- **Impact:** a plausible producer experiences explicit failure and loses the unfinished operation; no inference that this explains the maintainer's physical Android report.
- **Proposal/alternatives:** instrument refresh/service stages; improve error diagnostics/producer flow-control contract. Increasing queue only buys temporary latency and memory, not sustainable throughput. Consider adaptive/caller-visible overload policy only after measurements.
- **Benefit/uncertainty:** potential reliability and diagnosability high; exact spike mechanism and device incidence unknown; no measured fix benefit.
- **Quality/compatibility:** dropping/merging audio or skipping partials risks accuracy/timestamps; preserve bounded memory and API semantics. Cross-platform stream behavior differs.
- **Complexity/risk:** medium-high (producer contracts, queues, audio plugins, cancellation).
- **Required tests/acceptance:** actual Android originating stack; measured raw/normalized queue and push P50/P95/P99; no overflow on supported producer profile for at least 60 min on low-end target under sustainable conditions; bounded memory; report overload deterministically; final WER/CER and timestamps meet agreed non-regression bounds.
- **Evidence class:** measured + source-confirmed; spike cause hypothesis.

### PERF-AUDIT-002 — Live path repeats full-context work and has higher service cost than one-shot

- **Priority:** P1 latency/CPU.
- **Sources:** `transcription_backend.dart:463-530`; `tinyasr/src/session.rs:346-380,600-620`; `tinyasr/src/file.rs:300-350`; `tinyasr/src/model.rs:2405-2438`.
- **Current behavior:** one-shot file uses VAD segmentation/full-context pieces; live uses incremental stream and periodic full-context partial/final decode. Live inference timing includes worker/FFI/JSON, not just engine CPU.
- **Evidence:** same FLEURS 5.64s: one-shot RTF .106 vs live processing RTF .619; live first update ~2.8s. The semantic algorithms differ.
- **Hypothesis/opportunity:** adapt refresh cadence or avoid redundant re-decodes; split worker and native stage timing before tuning.
- **Impact/benefit:** CPU and partial latency could improve; unquantified, may change partial quality and stable text. Do not infer defect from RTF gap.
- **Alternative:** keep current behavior as quality/latency policy; expose workload choice only after validation.
- **Tests/acceptance:** per-stage timing; long/short multi-language WER/CER; first-partial and update cadence; timestamp stability; no increase in overflow or sustained memory.
- **Evidence class:** measured + source-confirmed; optimization benefit hypothesis.

### PERF-AUDIT-003 — Per-chunk native transport performs repeated allocations and copies

- **Priority:** P1 CPU/allocation; all native targets.
- **Sources:** `native_worker.dart` live payload creation; `native_worker_entrypoint.dart:676-690`; Web counterparts `web_worker_client.dart:655-682`, `web/workers/tinyasr_worker.js:653-675`.
- **Current behavior:** normalized block, TTD/typed-array message, worker materialization/clone, `calloc`, native/Wasm copy, and per-chunk result JSON.
- **Evidence:** source-confirmed; 128 KiB maximum float block; no allocation profiler or boundary byte timing yet.
- **Proposal:** reuse bounded staging buffers or transfer Web ArrayBuffers only if ownership can move safely; benchmark chunk-size curve.
- **Impact:** possibly lower allocator/GC/message overhead and latency variance, especially small chunks; benefit unknown.
- **Risks:** stale buffer lifetime, Wasm growth, cancellation, API aliasing, ABI changes.
- **Tests/acceptance:** payload integrity under mutation/cancel, one final identity, memory bound, no regression across all six targets, measured per-chunk allocation count/bytes and P95 service time.
- **Evidence class:** source-confirmed; benefit hypothesis.

### PERF-AUDIT-004 — Transcript snapshot construction scales with history and update count

- **Priority:** P1 for long streams, P2 otherwise.
- **Sources:** `lib/src/transcribe/transcription_events.dart` reducer; public snapshot contract `docs/specs/public-api.md` stream semantics.
- **Current behavior:** merges committed/partial words and joins full text for each emitted update.
- **Evidence:** source-confirmed; no long-transcript CPU allocation profile.
- **Proposal:** internal delta representation or consumer/UI coalescing; retain public immutable snapshot option.
- **Impact:** reduce Dart allocations and isolate/event-loop pauses for long sessions; uncertainty grows with transcript length/update frequency.
- **Risks:** public semantics, word ordering/timestamps, consumer compatibility, history retention.
- **Acceptance:** synthetic 1/10/60 minute word streams with proportional memory bound, stable text/timestamps, lower snapshot bytes or CPU, and no UI update loss.
- **Evidence class:** source-confirmed; benefit hypothesis.

### PERF-AUDIT-005 — Bytes-backed model startup has higher observed RSS than file-backed load

- **Priority:** P1 low-memory devices.
- **Sources:** `native_model_store.dart`, `native_worker.dart` model load, `native_worker_entrypoint.dart` model byte/path handling, pinned Rust `src/ffi.rs` and model parser.
- **Current behavior:** file API loads from path; byte API transports/materializes/copies bytes while runtime representation is built.
- **Evidence:** measured process delta +50.7 MB file versus +126.0 MB bytes in separate Linux runs; non-causal RSS observation.
- **Proposal:** favor file-backed storage when available; profile peak allocations; explore parser ownership/mapping only if measured.
- **Impact:** lower peak memory/startup on constrained mobile if confirmed; benefit unknown across models/OS.
- **Risks:** caller BYOM ownership and Web/asset portability; mmap could still fault pages and not reduce RSS.
- **Acceptance:** concurrent peak RSS/cgroup/Dart/native allocation measurement for file and bytes over repeated independent processes, same model hash; accuracy/identity unchanged; no leak conclusion from post-unload RSS alone.
- **Evidence class:** measured observation + source-confirmed copies.

### PERF-AUDIT-006 — Compressed audio decodes whole bounded files before inference

- **Priority:** P2; large clip/start-latency use cases.
- **Sources:** `audio_input_reader.dart:206-270`; `docs/compressed-audio.md`; decision `docs/decisions/0005-compressed-audio-decoder.md`; FFI compressed decode implementation.
- **Current behavior:** <=16MiB encoded, <=60s mono 16k F32; full result retained, then viewed in 2s chunks.
- **Evidence:** source-confirmed bounds and documented peak estimate; no current long compressed performance test.
- **Proposal:** incremental decoder only if user scenarios justify; keep safe limits.
- **Impact:** potential lower first-result latency and memory; codec workload/platform dependent.
- **Risks:** resampling/codec state, cooperative cancellation, MPL/license provenance, output parity.
- **Acceptance:** codec/container fixture matrix, bounded-memory streaming, sample-level tolerance, cancellation, licensing and package checks.
- **Evidence class:** source-confirmed.

### PERF-AUDIT-007 — `lowCpu` reduces measured CPU on one English fixture; quality/sustained effect unknown

- **Priority:** P1 validation; no default change.
- **Sources:** pinned `tinyasr/src/session.rs:346-380,507-580,600-620`; public `TranscriptionOptions`/stream lowCpu pass-through.
- **Current behavior:** narrower/infrequent intermediate refresh and changed EOU while final configured beam retained.
- **Evidence:** five pairs show ~24–25% median processing/process CPU reduction and matching final hashes; no WER/CER or long-run lowCpu comparison.
- **Proposal:** broaden workload matrix and consider documented explicit use only after evidence.
- **Impact:** lower CPU/thermal load possible; partial/final accuracy trade-off unresolved; not proven overflow fix.
- **Acceptance:** exact matrix in §5; report language-specific WER/CER, latency and overflow, no hash-only accuracy claim.
- **Evidence class:** measured + source-confirmed.

### PERF-AUDIT-008 — Web typed arrays are cloned and copied into Wasm per command

- **Priority:** P1 Web CPU/memory and responsiveness.
- **Sources:** `web_worker_client.dart:317-360,655-682,1010-1018`; `web/workers/tinyasr_worker.js:72-90,653-675`.
- **Current behavior:** model/PCM structured clones without transfer list, then Wasm allocation/copy; current Worker isolates inference from UI.
- **Evidence:** source-confirmed; no current-revision browser measurement due EPERM.
- **Proposal:** benchmark transfer-list ownership and Wasm scratch reuse, preserving worker protocol and model integrity.
- **Benefit/uncertainty:** potentially lower copies and main-thread pressure, unmeasured.
- **Risks:** buffers detach, browser/version compatibility, Wasm memory growth and thread isolation.
- **Acceptance:** current-revision sandbox-capable Chrome + Safari/Firefox where supported, JS and Dart-Wasm, per-message copy latency/peak, cancellation and ownership tests.
- **Evidence class:** source-confirmed; Web runtime measurement unavailable.

### PERF-AUDIT-009 — Browser persistence and Wasm residency need quota/low-memory qualification

- **Priority:** P1 Web reliability.
- **Sources:** `browser_model_storage_web.dart`, `web_model_store.dart`, `tinyasr_worker.js` model map and dispose.
- **Behavior:** OPFS preferred, IndexedDB fallback; Web Locks; origin quota metadata; Wasm model/state lives in worker linear memory; worker itself permits one recognizer handle.
- **Evidence:** source-confirmed, no current runtime measurements.
- **Proposal:** test quota/error recovery, extra workers for multiple model handles and Wasm memory high-water. Avoid promising storage permanence.
- **Risk:** browser eviction, separate Wasm memory per worker, stale storage, mobile browser caps.
- **Acceptance:** OPFS/IDB fallback and forced quota/corrupt record tests; exact memory high-water and cleanup.
- **Evidence class:** source-confirmed; runtime unavailable here.

### PERF-AUDIT-010 — Native Rust hotspots and allocation cause are not directly measured

- **Priority:** P1 evidence gap.
- **Sources:** pinned `src/model.rs`, `kernels.rs`, `session.rs`, `file.rs`, `vad.rs`, `lid.rs`, `para.rs`, `pool.rs`, `par.rs`, `ffi.rs`.
- **Current behavior:** optimized quantized kernels and runtime dispatch exist; default one thread; upstream scratch pool retains bounded temporary vectors per outer inference operation and clears after it.
- **Evidence:** source-confirmed, strace only; no CPU flame graph/heap attribution.
- **Proposal:** supported userspace sampling and boundary timing in separate candidate build.
- **Impact:** prevents ranking Rust opportunities based on guesses.
- **Acceptance:** repeatable profile with symbols, exact artifact/flags/CPU ISA; separate stream/full decode/VAD/LID/Para workloads; no security weakening.
- **Evidence class:** source-confirmed plus profiler unavailable.

### PERF-AUDIT-011 — Current browser and physical mobile execution evidence is incomplete

- **Priority:** P0 before cross-platform performance guarantees.
- **Sources:** `docs/SDK.md` platform matrix; historical result files and build candidate manifests.
- **Current behavior:** current Linux native tested; browser current revision blocked by Chromium EPERM sandbox PID namespace; mobile current revision not physically tested.
- **Impact:** cannot claim six-platform performance, mobile thermal sustain, iOS behavior or browser current-revision inference.
- **Proposal:** supplemental exact-revision sandbox-capable Web and physical Android/iPhone qualification per matrix.
- **Acceptance:** report exact hardware/runtime/fixture, normal security, inference plus sustained latency/quality/memory/power evidence.
- **Evidence class:** unavailable runtime evidence, with prior revision evidence explicitly attributed.

### PERF-AUDIT-012 — SDK benchmark RTF hides platform/runtime stage boundaries

- **Priority:** P2 diagnostics.
- **Sources:** `transcription_backend.dart`, `native_worker.dart`, worker entry point; Web client/worker.
- **Current behavior:** `inferenceDuration` aggregates worker request/response, validation, FFI, engine, JSON and parsing; does not identify native-only CPU time.
- **Evidence:** source-confirmed timing semantics; Linux measured aggregate only.
- **Proposal:** test-only phase counters/trace IDs in isolated diagnostic build or opt-in instrumentation API after maintainer review.
- **Impact:** enables root-cause attribution and comparison; overhead risk.
- **Acceptance:** instrumentation overhead measured against uninstrumented baseline, monotonic timestamps, no audio/text logging, zero credentials/sensitive audio, all stage sums reconcile.
- **Evidence class:** source-confirmed.

### PERF-AUDIT-013 — Do not replace custom runtime with accelerator/provider without evidence

- **Priority:** P3 / explicitly not approved recommendation.
- **Sources:** quantized custom TinyASR kernels and C ABI, native/web packaging/lock manifests.
- **Behavior:** project does not use ONNX Runtime for ASR; VAD ONNX bytes are parsed into custom structures.
- **Evidence:** source-confirmed; external ORT documentation indicates provider performance is model/device specific.
- **Recommendation:** do not implement an NNAPI/CoreML/ORT migration on assumption of speed. Prototype only if CPU profile demonstrates headroom and model export/quality/ABI and license work is funded.
- **Acceptance if revisited:** side-by-side exact-device latency, sustained power, peak memory, all language WER/CER, fallback, package size, provenance/license and maintenance plan.
- **Evidence class:** source-confirmed + external research.

### PERF-AUDIT-014 — Example synthetic pacing is not hardware capture backpressure

- **Priority:** P1 reliability qualification.
- **Sources:** `example/lib/benchmark_harness.dart`, `example/test/benchmark_harness_test.dart`, `example/lib/main.dart`, public stream contracts.
- **Current behavior:** benchmark generator paces fixture chunks; current Example UI does not contain microphone capture pipeline.
- **Evidence:** source-confirmed; actual plugin behavior not available.
- **Proposal:** later add an example recording adapter with measurable bounded buffer and lifecycle; do not attribute hardware error to fixture generator.
- **Risks:** plugin-specific pause semantics, UI disposal/navigation, audio format mismatches.
- **Acceptance:** real capture source timestamps/chunk statistics, pause/stop behavior, no lost/doubled samples, cancellation, lifecycle, no hot-loop widget rebuilding, sustained device test.
- **Evidence class:** source-confirmed; device behavior unavailable.

### PERF-AUDIT-015 — Multi-model residency and auxiliary model concurrency need peak-memory data

- **Priority:** P2 constrained-memory devices.
- **Sources:** native/web model stores, worker model maps, TinyLID/TinyPar attachment, model leases.
- **Behavior:** auxiliary language and paragraph models add residency; Web can use separate workers/linear memories; model store locking and leases protect lifecycle.
- **Evidence:** source-confirmed; no concurrent model peak experiment.
- **Proposal:** quantify single recognizer, TinyLID, TinyPar and switching/overlap profiles before introducing eviction.
- **Acceptance:** peak Dart/native/Wasm/cgroup/PSS; no stale handles; concurrent load semantics documented; no OOM on supported low-memory device.
- **Evidence class:** source-confirmed; measurement gap.

## 13. Advisory roadmap and acceptance matrix

No work item below was implemented.

| Order | Work item | Priority / owner area | Proposed acceptance |
|---:|---|---|---|
| 0 | Capture Android overflow incident and instrument source cadence/worker latency | Reliability; Android + SDK | Exact public API, stack, format, chunk inter-arrival histogram, queue and worker service time, runtime/model/device/page size; reproduce or clearly close as unclassified with evidence. |
| 1 | Isolate long-stream latency spike and backpressure semantics | Reliability; SDK + TinyASR | 60-minute paced microphone-like stream on low-end physical Android/iOS and desktop; zero overflow under supported input profile, no unbounded buffering, final quality/timestamps within agreed baseline, queue high-water and P99 push recorded. If overload occurs, error includes enough non-audio diagnostics to classify. |
| 2 | Cross-platform current-revision functional baseline | Release confidence | exact revision/model/fixtures; run native smoke on six targets where supported; browser JS/Wasm current revision with normal sandbox; signed physical mobile tests. Keep emulator/simulator results separate. |
| 3 | Rust and transport profile | Performance evidence | symbolized per-stage CPU and allocation profile with exact build/ISA; compare file/bytes and one-shot/live; stage time reconciliation and no instrumentation leakage. |
| 4 | Profile model bytes peak and repeated residency | Memory | 20 independent process cold loads and 100 lifecycle swaps; measure peak RSS/PSS, Dart heap, native allocs where available, cgroup/WasM; stable plateau and no monotonic handle/resource growth. RSS alone not leak criterion. |
| 5 | LowCpu quality/latency matrix | Accuracy/performance | English, Persian, supported mixed speech and silence/transitions with references; WER/CER, partial/final stability, first partial, RTF, energy/thermal, queue and quality thresholds approved by maintainer. |
| 6 | Evaluate bounded buffer/producer interface | API/reliability | microphone producer stop/credit semantics demonstrated; queue maximum is explicit in bytes and normalized audio; no unbounded plugin pause queue; cancellation returns active resources to zero. API changes require approval. |
| 7 | Evaluate lower-copy native/Web transport | FFI/Web | quantify bytes/allocation and P50/P95/P99; show meaningful improvement on at least low-end target, same output/timestamps, error/cancel tests, compatibility fallback, no higher peak bound. |
| 8 | Long-transcript reducer/export and Example UX | SDK + Example | synthetic and real long sessions, bounded update cadence/UI frame time, stable final transcript/timestamps/exports and disposal; current public snapshot semantics preserved or migration approved. |
| 9 | Compressed incremental decoding feasibility | Audio | only if long-file use case needs it; format parity, memory/latency, cancellation and licensing tests; retain existing bounded path as fallback. |

### Supported-device test matrix proposal

| Category | Minimum sample | Required capture |
|---|---|---|
| Older Android | ARM64 phone with NEON but no dotprod/i8mm; plus 16 KiB page device if target ecosystem requires it | model cold/warm, file/stream, audio capture, 30–60 min sustained, queue, PSS, thermal status/headroom, battery, Android version/API, page size and CPU features |
| Current Android | ARM64 with dotprod/i8mm; 4 KiB and 16 KiB pages represented | same plus feature dispatch identity and background/interruption behavior |
| Older iPhone | oldest supported physical device and OS after signing | file/stream, memory warning, audio-session interruption, thermal/power, MetricKit/app signposts, WER/CER |
| Current iPhone | current supported physical device | cold/warm and sustained phases, same metrics; simulator is not substitute |
| Desktop | Intel x86_64 and ARM64 each on native OS | exact ISA/build, CPU time, memory, cold/warm startup and sustained stream |
| Web desktop/mobile | Chrome, Safari, Firefox only where feature gates pass; Android/iOS browser separately | JS/Wasm, SIMD, Worker, OPFS/IDB, tab background, memory quota, device thermal and current-revision inference |

Proposed reliability target is an experimental gate, not a proven guarantee: 60-minute real-time stream at 1.0x producer rate under thermally sustainable device conditions, no SDK `bufferOverflow`, bounded queue, no unbounded RSS/PSS trend, finalization/cancellation succeeds, and quality meets model-specific WER/CER threshold set by maintainer. Stress tests at >1.0x should explicitly document expected failure or backpressure; do not hide overload. Set target error and P99 latency thresholds only after the device/fixture baseline exists.

## 14. Coverage matrix and evidence index

| Audit requirement | Files/components inspected | Analysis/experiment completed | Evidence classification / conclusion | Remaining evidence and reason |
|---|---|---|---|---|
| Preserve baseline and revisions | existing report, SDK/upstream Git identities, all baseline JSON/logs | rechecked both commit IDs; old 112.8s pass, 564s fail, five pairs and memory numbers retained | measured/source-confirmed; historical audit results, not claimed rerun | none for preservation; see original raw index above |
| Long-stream queue root cause | live backend, PCM normalizer, async generator, worker, upstream session; diagnostic trace | timestamped instrumented long reproduction and occupancy/sample accounting | overflow trigger reproduced; service-time-spike mechanism measured | exact native subphase of 2.005s spike; actual microphone/backpressure; physical Android origin |
| Chunk/cadence and source modes | benchmark chunk generation and stream tests | prior 640/20ms, 112.8s, fast producer, unit pause/broadcast; one 320/20ms and one 1280/40ms 20-repeat run completed | measured + source-confirmed; JSON cadence metadata is stale for injected test variants | actual hardware producer and native broadcast long run |
| One-shot/live difference | transcriber timing, native FFI, `file.rs`, `session.rs`, model decode | timing definitions and algorithm trace; shared fixture measurements retained | measured + source-confirmed; non-equivalent algorithm | per-stage Rust CPU and refresh counts |
| CPU/ISA/threading | pinned Cargo/build scripts, `kernels.rs`, `par.rs`, FFI binding calls | release config and ISA dispatch; SDK does not invoke set_threads | source-confirmed | hot function flame graph; ARM/other x86 actual feature selection |
| Allocation/copy and memory lifecycle | downloader/store, audio reader/normalizer, native/Web workers, reducer, Rust pools | ownership/copy matrix; file vs bytes RSS observations; lifecycle results retained | source-confirmed + measured RSS observation | allocation attribution; stable long repeated-cycle profile; Wasm/browser memory |
| lowCpu | session options/source, existing 5 pair JSON | retained five-pair result and source semantics; long lowCpu not yet measured | measured narrow workload + source-confirmed | languages, reference quality, chunks, contention, sustained and device energy |
| Public model/audio/LID/Para/context/transcript/monitor APIs | model stores/download/storage, audio reader/decoder, LID, Para, context, events/exports, metrics/logs | source-level cost and lifecycle assessment; audio bounds and per-model risk called out | source-confirmed; no broad profile | multi-model peak, large context, long exports, compressed long-file benchmark |
| Web architecture | Web worker client/runtime/store/JS worker/browser storage/build script | worker ownership, structured clones, Wasm copies/growth, storage and security audit | source-confirmed | current-revision inference blocked by Chromium EPERM; browser matrix needed |
| Six platforms | `docs/SDK.md`, candidate manifests/results, platform runtime code | separate platform assessment based on exact repository candidate evidence | historical evidence + source-confirmed | current revision Android/iOS/Windows/macOS/Web results and physical mobile performance |
| External mature techniques | Flutter/Dart/Rust/Android/Apple/ORT docs | evaluated copy/thread/SIMD/accelerator/thermal ideas against current architecture | external research + source-confirmed | project-specific prototype measurements before recommendation |
| Example behavior | `example/lib/main.dart`, harness, public API docs | confirmed benchmark synthetic source; no microphone capture/UI loop in current main example | source-confirmed | future plugin/device integration behavior |
| Diagrams | native/Web worker/store code, runtime lifetimes | model load, file, live, Web and ownership diagrams | source-confirmed | keep revision-linked if code changes |
| Optimization register/roadmap | findings 001–015 | recommendations include alternatives/risks/acceptance and no implementation | evidence classified per item | maintainer must approve thresholds and any implementation |

### New raw evidence

- `$WORKSPACE_ROOT/reports/performance-audit/diagnostic-long-100-20ms.log` — isolated instrumented 100-repeat run log.
- `$WORKSPACE_ROOT/reports/performance-audit/diagnostic-long-100-20ms-trace.jsonl` — extracted timestamped trace with queue tail and accounting.
- `$WORKSPACE_ROOT/tmp/audit-sdk` — disposable SDK copy containing temporary diagnostic instrumentation only; not the production checkout. It is retained for reproducing this trace. The production SDK Git state was not modified; before this continuation, its only untracked file was this audit report.
- Chunk-size runs: `chunk-320b-20ms.json` SHA-256 `40c3458bbdbf8fcd54b188330ee48fbe84bcbf00e0dcaf5a0e3c5210fcd269ef`; `chunk-1280b-40ms.json` SHA-256 `9f61b8bbfb58067fd206dfcd4df90266ad42251eec3af9a7c8c64a2ffdf70087`; paired `.log` files preserve command output and expected fast-producer overflow traces. Both use one-sample 20-repeat harness requests in the disposable copy; the 320-byte setting yields 0.5x realtime audio production.
- After the added chunk runs, cgroup `cpu.stat` read `nr_throttled=6254`, `throttled_usec=210067007`; `memory.events` retained `max=15270`, `oom=0`, `oom_kill=0`. These are cumulative snapshots, not per-run attribution.

### Final audit status

**Comprehensive source engineering assessment and Linux evidence expansion completed to the limits of this workspace; cross-platform performance qualification is not complete.** The 564-second live failure is now tied to a measured ~2.005 s worker push and a nearly full two-second pending queue, but the internal cause of that latency spike and the maintainer's physical Android exception are not proven. Linux tests establish only the stated Debian/k3s CPU/memory environment. Current-revision Web inference is unavailable because Chromium refuses normal sandbox PID namespace setup with `EPERM`; no sandbox or security policy was weakened. No physical Android/iOS performance data exists. The exact supplementary validation is listed above. No production implementation, infrastructure, Git history, issue, pull request or authentication state was changed.


## Issue #70 diagnostic update

The audited failure evidence distinguishes the maximum completed `push` call (2.005108 s) from the final in-flight interval (273.449473 s start to 275.554436 s overflow observation = 2.104963 s). The latter is not represented as a completed native duration. The trace does not establish why service time varied or attribute it to CPU quota.

The source review now tags overflow errors with safe stage categories for the normalized live queue, automatic-language hold, encoded input limit, decoded input limit, native request limit, Web request limit, and native worker decode limit. The opt-in local log emits one bounded typed overflow event with numeric byte/sample context; it never copies exception messages, PCM, transcript content, paths, or credentials. The paused-source reproduction in the Issue #70 branch confirms 99 queued 640-byte chunks = 31,779 estimated samples / 63,360 raw bytes, followed by a rejected 640-byte chunk while the worker is gated. Queue admission behavior remains unchanged in this diagnostics task.

Historical chunk-size experiments recorded a requested/default cadence field that was not overridden along with injected chunk settings. Their artifact facts remain useful, but that JSON field must not be interpreted as measured or actual cadence. Raw evidence is preserved separately; private workspace paths have been replaced with `$WORKSPACE_ROOT` in this public report.


### Mobile candidate provenance and incident handoff

The main branch reviewed for this task is SDK `2502f4f6f1ac1821d3fffb926a139c0a9aaf904026d83ec2a472683f0db987a9`. The current mobile Example PR #53 head is `022f55700ce132391aefb5550cc7edc3ceb8daaaa9289e7da9b6a1099601a4cf`; Android PR #45 is `e420b1458f4db12360b4ef23d45649959b7dda2d5b7a7f1bfb92b94722100dfb`; Apple PR #46 is `9165c078e49c1ac463144bfaea75b78c94e1c6dd22a7f7e809a3cd33fd3062d0`. These are separate refs and are not the same build as `main`. PR #53's checked-in handoff describes a temporary candidate composed with older `main`/Android heads. The matching `BUILD-INFO.json`, `SHA256SUMS.txt`, and actual APK/IPA are not present in this persistent Linux workspace, so the exact candidate tested by the maintainer cannot be established from available server evidence. Requested recorder buffer size is configuration, not measured delivered chunk size. The previous Android incident remains unclassified.

For a physical reproduction, use the existing PR #53 app and current reviewed candidate, then export its redacted local diagnostics report. Record the exact app/native candidate hashes, runtime/model/API identities, public API (`Record` or `Live`), input sample rate/channels/encoding, chunk byte count and monotonic arrival intervals, model/language selection (including auto-language), start/permission/capture/session order, typed error and overflow stage, queue pending/high-water counts, in-flight request and cleanup result. Do not include speech, transcripts, tokens, signed URLs, private paths, or user identifiers. Keep the reproduction pending on the device owner; Linux evidence does not classify or satisfy the physical Android incident.

### Issue #70 implementation validation

The branch implementation was validated without changing overflow admission policy. flutter analyze passed for the SDK and Example. The Example benchmark harness tests passed (3 tests); the Python benchmark runner tests passed (1 test). The fixture-backed package run TINYASR_SMOKE_DIR=$WORKSPACE_ROOT/fixtures/flutter-tinyasr flutter test --reporter expanded passed 163 tests with 2 existing skips, including real native worker inference and model-store reuse. Its captured output is at $WORKSPACE_ROOT/reports/performance-audit/issue70-final-package-test.log. Browser inference remains unverified in this container.

The benchmark harness now records requested chunk size/cadence and adds bounded paired live samples with diagnostics listener absent/present (up to five pairs). This estimates observer overhead under the same fixture workload; it is not a general profiling result and does not change the SDK diagnostics-off fast path. The runner also writes a redacted failure JSON with command configuration, source/fixture identities and cgroup context, omitting stderr and exception text. The bounded runner command with one sample, one lifecycle cycle, a 640-byte chunk and requested 20 ms cadence passed on committed SDK revision d0561b7c5abeb7c0fb274c3d0ee656491e859dbc4d0fc1dfd295a9b008c6767b. Its report is $WORKSPACE_ROOT/reports/performance-audit/issue70-bounded-benchmark-success.json (SHA-256 690da15d557175bb3c6395030cae1ba0df4e86a4e73113be72649376dd7f7ef2). For the 5.64 s FLEURS fixture, the one diagnostics-off/on pair both completed: processing was 3.859/3.785 s, wall time 7.725/7.667 s, and first update 2.773/2.765 s. A single pair is only an execution/serialization check and does not establish a diagnostics performance benefit. The benchmark-side source observer has since been extended to record 8-bin chunk/inter-arrival histograms, actual byte/chunk totals, maximum gap and a 64-interval tail on both paths. It is the same observer in both diagnostic modes and adds harness cost; it does not separate worker send/receive, native-call CPU, return, or parse stages. Both emitted zero overflow events. The captured cgroup was 2 CPU-equivalent and 5 GiB memory; cumulative cpu.stat and memory counters are in the JSON and cannot be attributed to this individual run.

### Matched-cadence paced stream follow-up

The existing harness now measures chunk arrival at the stream boundary with fixed-size histograms and a rolling 64-interval tail. Three sequential runs used the same pinned English FLEURS fixture (SHA-256 b15246f0a22a7de701f6a6abd331edc7817ddd8795f3911af5e1c1d51cc77784), the same warmed model and runtime, 20 fixture repetitions (112.8 s audio), and matched nominal audio chunk duration/cadence. Each was one observation, not a statistical comparison.

| PCM chunk / requested cadence | Actual chunks / bytes | Inter-arrival bins | Max observed gap | Wall time | Processing / inference | RTF | Outcome |
|---|---:|---|---:|---:|---:|---:|---|
| 320 B / 10 ms | 11,280 / 3,609,600 | all 11,279 intervals in >10–20 ms | 15.080 ms | 125.907 s | 68.972 / 68.690 s | 0.6115 | completed, no overflow |
| 640 B / 20 ms | 5,640 / 3,609,600 | all 5,639 intervals in >20–40 ms | 30.661 ms | 120.237 s | 68.684 / 68.427 s | 0.6089 | completed, no overflow |
| 1,280 B / 40 ms | 2,820 / 3,609,600 | all 2,819 intervals in >40–80 ms | 73.959 ms | 117.812 s | 68.342 / 68.083 s | 0.6059 | completed, no overflow |

The source-boundary observer itself adds fixed histogram and bounded-tail work in each measured long run. No throughput advantage is attributed to the larger chunks: these are sequential n=1 observations under a shared 2-CPU/5-GiB Pod, with different observed maximum scheduling gaps and no paired order randomization. They establish that these three paced configurations completed this 112.8-second Linux fixture workload with exact byte accounting; they do not explain the separate 564-second failure or qualify a physical microphone/device.

The runner's cgroup snapshots were taken at report creation and are cumulative. Across the three report snapshots, cpu.max stayed 200000/100000; nr_throttled moved 8231 → 8235 → 8243 and throttled_usec 295.373 s → 295.401 s → 295.520 s. memory.max was 5 GiB, memory.current was about 4.46 GB, memory.peak read about 5.39 GB, and memory.events continued to show zero OOM and OOM-kill events. Those counter differences are not isolated benchmark attribution and do not establish that quota caused any observed interval. Worker send/receive, native-call CPU-only, return, and result-parse durations are not separated by this harness; its measured arrival intervals and the SDK's live-push wall duration remain distinct from unavailable worker/native subphase timings.


A subsequent full suite run on the current source passed 163 tests with the existing 2 skips, including Linux native inference and model reuse. The output log is $WORKSPACE_ROOT/reports/performance-audit/issue70-final-package-test-3.log (SHA-256 05348967dd0b72ca7716e6533e25f92427e407d3370d0ad8dec959550e669ae7). One earlier full run had a cancellation timeout in the unrelated stalled-download test; its isolated rerun passed, and the next complete run passed. This is recorded as a transient test scheduling result under the shared Pod, not silently discarded.


### Issue #70 follow-up validation — normalizer step timing

The opt-in overflow diagnostic now records the count, summed wall duration, and maximum wall duration for synchronous PCM-normalizer iterator steps observed before overflow. These timings bracket each moveNext() call and are wall-clock observations, not CPU time. They exclude the separately measured live push wall duration; they do not split worker message transport, native allocation/copy, TinyASR CPU, result return, or parse work. The queue-boundary test asserts that real normalization steps are counted and both duration fields are emitted. This supplements the prior long-stream accounting but does not retroactively instrument or explain the historical 564-second failure at subphase resolution.

On the updated Issue #70 worktree, flutter analyze --no-pub passed, the focused diagnostics/stream tests passed (16 tests), and the complete package run passed 163 tests with the same two explicitly configured network catalog smoke skips. The full log is $WORKSPACE_ROOT/reports/performance-audit/issue70-final-package-test-4.log, SHA-256 e9d9e445df7f57bd93e03f1c9b9ac75fb63005f2704a8a0d790d3ff6afcd2621. Real Linux native worker inference and model reuse were included. This is a new validation run, separate from the earlier environment qualification run and earlier audit suite runs. It adds regression coverage for the timing fields; the historical 112.8-second paced stream and the three chunk/cadence runs remain the benchmark evidence and were not repeated.

## Issue #74 — native PCM worker transfer copies

Candidate `ec8669d6100061431683acfd5be10af76fb89cdcea8575aaa7ebb6fcbf88abf6`
removes an explicit `Float32List.fromList` from the four PCM messages sent by
`NativeWorkerClient`: TinyLID detection (`lib/src/runtime/native/native_worker.dart:309-315`),
one-shot PCM transcription (`:367-379`), live-session pushes (`:520-528`), and
recognition pushes (`:581-588`). Each path now passes the existing typed list
to `TransferableTypedData.fromList`.

This removes a redundant intermediate allocation and copy. It does not make
worker transfer zero-copy: Dart documents `TransferableTypedData.fromList` as
an O(n) construction, and the worker still materializes the transferable,
allocates native float storage, and copies samples into it before calling the
pinned native API. The C API accepts a borrowed `const float*` and consumes it
synchronously; the Rust FFI converts it to a borrowed slice for the call.
There is no evidence that the current per-request FFI staging allocation is a
measured hotspot, so a reusable native buffer was not introduced. This keeps
ownership and call lifetime simple and leaves cancellation and the 32,000
sample request limit unchanged.

The native smoke test now overwrites one-shot caller PCM immediately after
starting the request, and overwrites sliced input views immediately after
starting recognition and live pushes (`test/runtime/native/native_worker_smoke_test.dart:154-156,195-205,247-255`). The pinned real native runtime still returned recognized words and live events. This verifies the synchronous transferable snapshot boundary, including typed subviews, while exercising actual inference.

Three independent baseline and three candidate process runs used
`scripts/run_native_benchmarks.py --samples 1 --lifecycle-cycles 1
--model-source file`, sequentially, with the same pinned runtime/model and
5.64-second licensed English FLEURS fixture. Baseline/candidate medians were:
one-shot inference 575.7/547.8 ms, paced-live inference 3.957/3.961 s, first
update 349.5/353.5 ms, and unpaced fast-producer inference 3.844/3.998 s.
Model load medians were 1.535/1.544 s. Each process contributed one sample per
series; these values are too sparse and contention-sensitive for a speed claim.
They show no clear regression in the exercised smoke workloads. Full rows,
commit identities, fixture hashes and limitations are in
[benchmark-results-linux-audio-ffi.json](benchmark-results-linux-audio-ffi.json);
raw process reports are under `/workspace/reports/performance-audit/issue74/`.

The removed clone is at most 5,120 float32 samples (20,480 bytes) for one
maximum normalized block. At one such block every 320 ms, this derives to
11,250 avoided clones or 230.4 MB of copy traffic per hour. This is an
illustrative source-derived traffic figure, not measured RSS reduction or
allocation count; actual input chunk sizes vary. Pod measurements used a
2-CPU quota and 5-GiB memory limit with shared-node contention and cumulative
throttling. No physical-device result is claimed. The issue #70 Android
`bufferOverflow` incident remains unclassified: the present safe copy removal
does not identify its originating API path or reproduce it on a device.

Validation on the candidate: native worker smoke test passed with real model
inference; the complete package test suite passed 171/171 with no skips;
`flutter analyze --no-pub` passed for both SDK and Example. Browser execution was not repeated here; Chromium sandbox PID-namespace setup fails with EPERM. The shared native worker
edit is covered by the repository platform CI matrix, and actual Web inference
remains subject to its existing sandbox-capable CI evidence. The source
checkout has only the worker transfer change and mutation-safety regression
tests; no production API, native source, model, or infrastructure configuration
changed.
