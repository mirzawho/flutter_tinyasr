# Benchmark results

## macOS arm64 native baseline — 2026-12-30

This is one real host-native run from the benchmark harness, not a cross-device
comparison or a performance guarantee.

| Field | Observed value |
| --- | --- |
| Flutter TinyASR commit | `8f75fe8c75eb4c7a0b3a19823404b5966cf7307ec1cb187d4be52140762bc401` |
| Hardware / OS | Apple M2, macOS 27.3.1 (Build 26C91), arm64 |
| Toolchain | Flutter 3.47.9, Dart 3.13.7, Xcode 27.3 (27C47), Rust/Cargo 1.98.1 |
| Runtime | `dkaraush/tinyasr` `39021c5372df3d311c9968583c60331e03ab097b`, API 10 |
| Runtime source inventory | 17 pinned file checksums and 2 local patch hashes |
| Fixture | Google FLEURS English WAV, CC-BY-4.0, 5.64 seconds |
| Measurement setup | 20 file samples per mode, 20 unload/warmup cycles, 20 cancellations |
| Build mode | `flutter-test`; caller-isolate scheduling probe, no frame timing |

The native candidate build validated the pinned upstream source, 17 checksums
and 2 patch hashes; upstream tests passed 38 unit tests and 2 doctests. The
fresh macOS Flutter consumer loaded the packaged API with Cargo removed from
`PATH`.

`model.load` moved runtime state from `notInitialized` to `available`, so the
0.872 s `model.loadAndInitialize` sample includes lazy backend startup and model
loading on this target. The subsequent explicit warmup took 0.447 ms. The
single startup observations are not repeated-sample distributions.

| File workload | Median wall time | p95 | Difference from unmonitored median |
| --- | ---: | ---: | ---: |
| Monitoring off | 86.718 ms | 92.075 ms | baseline |
| Default 1 s monitor | 87.170 ms | 92.035 ms | +0.452 ms (+0.52%) |
| Log listener | 85.994 ms | 90.244 ms | -0.724 ms (-0.83%) |

These are sequential samples from one machine and one run. The negative
log-listener delta is measurement noise, not evidence that logging improves
speed. They do not define a stable performance threshold. The monitor
subscription received two snapshots while its workload ran. The caller-isolate
scheduling probe p95 was 2.856 ms with monitoring off, 2.848 ms with the
default monitor, and 2.045 ms with a log listener. These timer deadline drifts
are not rendered Flutter frame timings.

The paced live run delivered its first update at 2.289 s and finalized at
6.531 s for 5.64 s of input. Backend processing was 0.806 s, inference was
0.801 s, and the reported real-time factor was 0.143. Twenty cancellation
settlements had a 2.307 ms median and 3.543 ms p95. Twenty unload/warmup cycles
had a 107.937 ms median and 135.883 ms p95.

The unpaced live fixture reached the documented `bufferOverflow` bound. Its
post-operation snapshot had zero active operations and sessions. A malformed
WAV returned `invalidAudio`; its snapshot also had zero active operations. The
loaded model reported 61 successful transcriptions (60 file plus one paced
live success); failed and cancelled requests did not increment the count.
After removal, the snapshot had zero tracked models and zero active operations.

Process RSS was 138,297,344 bytes before the workload and 105,971,712 bytes
after the lifecycle cycles; its observed high-watermark was 156,385,280 bytes.
These are process-wide observations, not model allocations. Device-memory
headroom and native effective thread count were unavailable and remain null.

The raw versioned JSON, including per-sample timings, source and patch
provenance, checksums, runtime state and nullable resource measurements, is
[`benchmark-results-macos-arm64.json`](benchmark-results-macos-arm64.json).

## macOS arm64 load-source comparison and long stream — 2026-12-31

These schema-v2 reports use SDK commit
`bf4f944069e25ae296e623c4ae051e519e2b1afad36c6ee20c016d43eaf09b93`, the same
Apple M2 / macOS 27.3.1 host, Flutter 3.47.9 / Dart 3.13.7, Xcode 27.3,
TinyASR API 10 revision `39021c5372df3d311c9968583c60331e03ab097b`, model
hashes, and 5.64 second CC-BY-4.0 FLEURS fixture. Each load-source report is a
fresh process with five file samples and five lifecycle cycles. Initial model
load includes lazy native runtime startup in both modes.

| Source mode | Load and initialization | RSS after load | Peak RSS after load | RSS increase from process start |
| --- | ---: | ---: | ---: | ---: |
| Selected file paths | 2.386 s | 190,693,376 B | 190,693,376 B | 47,235,072 B |
| Memory-backed bytes | 1.125 s | 325,566,464 B | 325,566,464 B | 180,224,000 B |

The memory-backed mode used an in-memory `XFile` adapter and included reading
both inputs in the measured load and released its input buffers after model
registration. The observed peak increase was 132,988,928 B higher in that run.
These are process-wide RSS observations from one run per
mode, not model allocations or a stable performance claim. Both one-repeat live
smoke runs finalized the 5.64 second fixture, left zero active operations and
sessions, and reported approximately 6.8 seconds wall time.

A separate memory-backed run sent 20 paced repetitions (112.8 seconds of
audio) through one live stream. It finalized in 130.375 seconds, reported a
0.149 realtime factor, and reached a 345,178,112 B process high-watermark.
After the stream, the snapshot showed zero active operations, zero active
sessions, and no processing model; after removal it showed zero tracked models.
The recorded process memory is still not an allocation measurement for the
model.

Raw reports:

- [`benchmark-results-macos-arm64-file-v2.json`](benchmark-results-macos-arm64-file-v2.json), SHA-256 `97bbb44a91ca9b01338dc5a6f32234e97c68c1119f60a308a2c1c59cb710d3a8`
- [`benchmark-results-macos-arm64-bytes-v2.json`](benchmark-results-macos-arm64-bytes-v2.json), SHA-256 `08bd3df6e118f76e04474719ce889af4779f61cefe0da6cd703927c58edb673a`
- [`benchmark-results-macos-arm64-long-v2.json`](benchmark-results-macos-arm64-long-v2.json), SHA-256 `cb96cbd1627be24fb467831f3618c221bcec7faee17b6e82d76fc64701347854`

## Linux and Windows x86_64 hosted baselines — 2026-12-30

Both reports were produced by hosted workflow run [52834588781](https://github.com/mirzawho/flutter_tinyasr/actions/runs/52834588781)
for reviewed PR head `51757cf429e0aa79b305f0a7087be4bbe57454759d70c90cc139e8dae01e48eb`.
The runner checked out the pull request merge commit recorded in each JSON
report. Each target used TinyASR
`39021c5372df3d311c9968583c60331e03ab097b`, API 10, the same verified 5.64 s
Google FLEURS English fixture, 20 file samples per mode, 20 cancellation
settlements and 20 unload/warmup cycles.

| Target | Hosted environment | Native toolchain |
| --- | --- | --- |
| Linux x86_64 | Ubuntu 22.04, AMD EPYC 9V74 | Flutter 3.47.9 / Dart 3.13.7; Rust/Cargo 1.98.1; GCC 11.4.0 |
| Windows x86_64 | Windows Server 2022, AMD64 Family 25 Model 17 | Flutter 3.47.9 / Dart 3.13.7; Rust/Cargo 1.98.1; Visual Studio 17.14.37930.15; MSVC 14.44.35207; Windows SDK 10.0.26100.0 |

| Target | File workload | Median | p95 |
| --- | --- | ---: | ---: |
| Linux | Monitoring off | 104.513 ms | 106.983 ms |
| Linux | Default 1 s monitor | 104.137 ms | 106.805 ms |
| Linux | Log listener | 103.390 ms | 105.089 ms |
| Windows | Monitoring off | 107.386 ms | 108.527 ms |
| Windows | Default 1 s monitor | 108.928 ms | 111.174 ms |
| Windows | Log listener | 108.428 ms | 110.358 ms |

The measured median deltas from each target's unmonitored run were -0.376 ms
(-0.36%) and -1.123 ms (-1.07%) for Linux monitoring and logging, and +1.542 ms
(+1.44%) and +1.042 ms (+0.97%) for Windows. These are sequential samples on
shared runners; small or negative deltas are noise, not evidence that
instrumentation improves performance or a stable cross-machine comparison.
Twenty cancellation settlements had p95 values of 1.396 ms on Linux and
3.880 ms on Windows. Twenty unload/warmup cycles had p95 values of 146.768 ms
and 168.811 ms respectively. The unpaced producer reached the documented
`bufferOverflow` bound on both targets. Snapshots after fast-producer,
cancellation, rejected-audio and removal checks reported zero active
operations; removal reported zero tracked models.

Process RSS is process-wide. Linux reported 151,662,592 bytes before the
workload, a 249,024,512-byte observed high-watermark, and 242,774,016 bytes
after removal. Windows reported 144,855,040 bytes before the workload, a
232,947,712-byte high-watermark, and 163,938,304 bytes after removal. Retained
allocator/runtime capacity means these values do not identify per-model
allocations or require RSS to return to its initial value. Effective thread
count and unavailable device-memory fields remain null.

The full per-sample reports are
[`benchmark-results-linux-x86_64.json`](benchmark-results-linux-x86_64.json)
and
[`benchmark-results-windows-x86_64.json`](benchmark-results-windows-x86_64.json).
Their SHA-256 values are `a701acc5a89b14013b50b492283f263bf08c428c8b1bbc07d210802ae6db1724`
and `d4ff51ec134b702b22d4c3b24597a145be030496db61742ab95d648ccedb6fc2`.
The same workflow also passed real JavaScript and Dart-Wasm browser inference;
that is runtime smoke evidence, not a browser performance result.

## Browser JavaScript and Dart-Wasm baselines — 2026-12-31

These are real release-mode clean-consumer runs from one Apple M2, macOS
27.3.1 arm64 host, using Flutter 3.47.9 / Dart 3.13.7 and Chrome 159.0.8154.113.
The exact SDK commit is `ef6539c7caed637c80c093daf1d5156aa13d11a2b65826c1754b127824d9bf4f`.
Both runs used TinyASR revision
`39021c5372df3d311c9968583c60331e03ab097b`, API 10, effective threads 1, the
same verified 5.64-second FLEURS English input, and identical file workloads.
`model.load` began with an uninitialized Web runtime and includes lazy worker
startup plus model loading. Each mode has five file samples; the monitored run
received two snapshots.

| Dart backend | Load and runtime start | Monitor off median / p95 | Default monitor median / p95 | Observed median delta |
| --- | ---: | ---: | ---: | ---: |
| JavaScript | 511.699 ms | 353.699 / 376.900 ms | 352.800 / 369.300 ms | -0.899 ms (-0.25%) |
| Dart-Wasm | 529.700 ms | 356.700 / 399.300 ms | 348.300 / 366.400 ms | -8.400 ms (-2.35%) |

These are sequential measurements from one run. The small negative deltas are
noise; they do not show that monitoring improves throughput or establish a
performance target. Each backend also recognized the same WAV through encoded
bytes and PCM and returned a matching non-empty result. The live stream
finalized 5.64 seconds of audio in 1.418 s (JavaScript) and 1.415 s (Dart-Wasm),
with reported real-time factors 0.251 and 0.250. The pre-cancelled request
settled in 0.5 ms in both runs and left the successful-transcription count at
13. Each run ended with zero active operations and, after unload/removal, zero
tracked models.

Wasm linear memory after model load was 86,179,840 bytes for each backend;
browser process RSS was unavailable and remains null. The worker, Wasm, source
archive, 17 upstream source checksums and two patch hashes are included in the
raw report. They bind the corresponding-source archive SHA-256
`44d73ae0d4baf47dbaae2820494614006668fc7c980fa0c39524df3c2f9f882e` to the
runtime SHA-256 `3ff6c831269dc690bf3c40f8902cc961b9200942f281eaee00e74e314baa682b`.

The complete machine-readable results, including per-sample observations,
fixture hashes, runtime/source identities, nullable measurements and cleanup
snapshots, are in
[`benchmark-results-web.json`](benchmark-results-web.json), SHA-256
`4dce91ab1489890717929c3f772c2986ebffc1ad591c57e5f4a65434f40a43ae`.

The broader clean-consumer smoke also passed JavaScript and Dart-Wasm at `/`
and `/nested/`; each session completed 14 English segments and the lifecycle,
monitoring, cancellation and cleanup checks. Its only HTTP 404 responses were
the intentional negative-test requests for `missing.wasm` and
`missing_worker.js` at both bases. Fixture preflight passed and no unexpected
fixture or packaged-runtime 404 occurred.

## Remaining evidence

These native baselines cover macOS arm64, Linux x86_64 and Windows x86_64. Web
JavaScript and Dart-Wasm performance is now recorded for Chrome 159 on macOS
arm64. Android emulator/physical-device results and iOS simulator/physical-device
results remain pending with their native candidate acceptance. The macOS
long-stream and file-versus-memory-backed observations above do not stand in
for browser, Android or iOS performance. No browser, mobile, simulator, or
physical-device performance is inferred from another target.

## Linux native threading and lowCpu trade-off — 2026-12-31

This experiment used the existing AMD64 k3s Pod (Debian 13.7 / glibc 2.41, cgroup limit 2 CPUs / 5 GiB), SDK commit `c916688d5878975213faac9ca83266a2fe33cf875b0f1743068e1ad149c45cad`, TinyASR `39021c5372df3d311c9968583c60331e03ab097b` (API 10), and the verified Linux artifact SHA-256 `4286d328878d5b0411222dcf4ce6b5c297841b7295c12d34e73872b33b0ba52a`. An isolated scratch worker called the already-exported `tinyasr_set_threads` immediately after model load and before any session. Production SDK and native sources were not changed.

Five repeated short English pairs used the same warm model, 5.64 s FLEURS fixture, 640-byte PCM16 chunks and awaited 20 ms after each yield. Values are medians:

| Threads | lowCpu | Paced wall | Processing | Inference wait | Process CPU | First update |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 1 | false | 6.721 s | 3.705 s | 3.693 s | 4.118 s | 324 ms |
| 2 | false | 6.549 s | 3.221 s | 3.197 s | 5.629 s | 320 ms |
| 1 | true | 6.687 s | 3.051 s | 3.039 s | 3.379 s | 323 ms |
| 2 | true | 6.401 s | 2.174 s | 2.160 s | 3.951 s | 321 ms |

Two threads reduced inference wait by 13.4% (normal) and 28.9% (lowCpu), while process CPU rose by 36.7% and 16.9%. Paced end-to-end wall moved by 2.6% and 4.3%. Five pairs on one utterance do not establish device-wide performance.

The 112.8 s sustained lowCpu English stream completed with both settings, no overflow and zero active operations/sessions after finalization. One run per setting measured RTF 0.488 at one thread and 0.384 at two; process CPU was 61.66 s and 78.50 s, wall was 119.42 s and 119.64 s, updates were 218 and 207, and both returned 280 words with matching final hashes. Hash agreement is not an accuracy result.

A separate scratch timing probe on one 112.8 s lowCpu / one-thread stream measured 353 FFI pushes of 5,120 samples (320 ms) each. Synchronous `session_push` wall time had a 32.3 ms median, 532.4 ms p95, 580.4 ms p99 and 615.8 ms maximum. Its p95 by audio quarter was 522.5, 539.3, 540.0 and 522.8 ms; this clip did not show a monotonic increase over stream time. FFI wall is not native CPU time.

A 16.98 s licensed Persian FLEURS clip was also tested once per lowCpu/thread cell. Its reference was matched through the exact FLEURS revision `70bb2e84b976b7e960aa89f1c648e09c59f894dd`, member `data/fa_ir/audio/test/10039392309700583023.wav`, TSV row 1665. All four normalized outputs had WER/CER 0 for this single utterance. Normalization used NFC, Arabic-to-Persian yeh/kaf mapping, ZWNJ-to-space, combining-mark removal, punctuation/symbol removal, digit folding, case-folding and whitespace collapse. The results do not establish broad Persian quality.

A scratch-only per-call probe split worker buffer preparation/copy, synchronous FFI, JSON event decoding and handler wall time. Each Persian stream had 54 FFI calls. FFI p50 / p95 / max were: one-thread normal 33 ms / 1.103 s / 1.381 s; one-thread lowCpu 33 ms / 815 ms / 1.546 s; two-thread normal 27 ms / 687 ms / 834 ms; two-thread lowCpu 26 ms / 600 ms / 807 ms. Preparation summed to 1.9–2.9 ms and Dart JSON decoding to 5.8–13.3 ms per stream. Most timed worker service was inside the FFI call; that call also includes native JSON serialization. SDK `inferenceDuration` includes worker transport/scheduling, so subtracting worker duration only estimates the outside-worker portion.

Source confirms that TinyASR defaults to one caller thread. `set_threads(N)` is per-model, creates `N-1` workers plus the caller, starts workers lazily and serializes parallel steps on one model ([pinned API](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/src/lib.rs#L157-L208), [pool](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/src/par.rs#L216-L315)). The SDK native recognizer worker does not call `tinyasr_set_threads`; TinyLID is explicitly set to one. The two-thread measurements are scratch candidates, not shipped behavior.

Live recognition includes VAD and streaming state, repeated full-context refresh and finalization. lowCpu uses greedy beam 1 for intermediate refreshes, doubles periodic refresh spacing and changes the adaptive decode gap; the configured final beam remains. See [pinned refresh logic](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/src/session.rs#L346-L382) and [schedule](https://github.com/dkaraush/tinyasr/blob/39021c5372df3d311c9968583c60331e03ab097b/src/session.rs#L545-L615).

This host is an Intel Xeon E5-2670 v2 with AVX but no AVX2; source contains runtime x86 dispatch and separate ARM NEON/dotprod/i8mm and Web SIMD128 paths. Only the x86 host path was exercised. `perf`, `valgrind` and `pidstat` were unavailable. Therefore VAD, streaming encoder, refresh, full-context beam and native JSON costs cannot be split further from these measurements. During the instrumented long run, cgroup throttling rose by four periods / 16.9 ms, with no OOM-count change.

A separate two-instance scratch lifecycle check ran two 5.64 s lowCpu streams concurrently at two native threads per model: both completed with the same 14-word output hash, about 7.38 s aggregate wall and 9.75 s process CPU. Each instance reported zero active operations/sessions afterward. One subsequent stream was cancelled after its first update; the instance returned to zero active operations/sessions and then completed a recovery stream. Both models and recognizers were awaited through unload/dispose. Process task counts rose from 12 before model load to 14 after load/use and 13 after recovery; these include VM/worker threads and do not prove exact native pool thread attribution. This is an isolated scratch test, not production SDK behavior. Full sanitized measurement rows are in the JSON evidence file linked below.

**Decision:** retain the one-thread production default and make no runtime or public API change. Two threads lowered native service wall on these clips but spent materially more CPU, did not materially shorten paced end-to-end time and have unmeasured mobile power/thermal impact. Keep device policy and sustained mobile qualification with #32/#51/#22. The specific Android `bufferOverflow` API path remains unclassified. Sanitized rows and environment data are in [benchmark-results-linux-native-threading.json](benchmark-results-linux-native-threading.json); per-call traces and scratch instrumentation remain at `/workspace/reports/performance-audit/issue72/`.
## Native model download and managed-install memory — 2027-01-01

A paired source-level and process-level probe compared SDK baseline
`cce0af653141d8b3c767f336225f96c863728f20c890f1b4ea5bb448e96b587f` with
candidate `cbcd681594eef501f8a8c288bc141f7fb022b01cfd1ae09219f5c121fb1d7ee3`.
Both used Flutter 3.47.9 / Dart 3.13.7 in the Debian 13.7 AMD64 k3s Pod
(cgroup CPU quota 2 CPUs, memory limit 5 GiB). Five independent fresh test
processes per revision streamed the same pinned upstream gzip artifact through
the production downloader and atomically installed it through
`NativeModelStorage`. The test client read the local pinned compressed file;
these timings do not measure Internet transport.

The exact GPL-3.0-or-later fixture was 30,111,631 compressed bytes
(SHA-256 `026ec5da9f9eede7619f2c18e1fe2766a389dd6368f998572d2edc7cb9e36411`)
and 34,619,127 installed bytes (SHA-256
`35464d05b0f542c898a1194fb7d5abcb99f2743760abcf4dc48934e08a0583c8`).

| Process RSS delta from pre-download to | Baseline median (range), n=5 | Candidate median (range), n=5 |
| --- | ---: | ---: |
| After verified download/decompression | 122.71 MB (118.60–130.36) | 85.93 MB (83.46–96.92) |
| After atomic install | 127.58 MB (123.39–135.18) | 120.80 MB (118.35–131.83) |
| Process high-water RSS | 161.46 MB (157.50–168.99) | 154.89 MB (152.31–165.68) |

The after-download median fell by 36.78 MB, close to the 34.62 MB installed
payload, consistent with removing the full decoded-buffer clone formerly made
by `DownloadedModelArtifact`. Final RSS delta and process high-water medians
were 6.78 MB and 6.56 MB lower. These are process-wide RSS observations from
five runs per revision, not per-model allocation counts or significance claims.
The 5-GiB Pod also had unrelated cgroup memory usage; RSS is not cgroup memory.
Download/install timings varied substantially (baseline download median 2.85 s,
candidate 3.02 s; install medians 1.19 s and 1.39 s), so no speed improvement is
claimed.

The candidate also streams memory-backed BYOM `XFile.openRead()` chunks to an
SDK-owned staged file, avoiding `readAsBytes()` and its model-sized duplicate;
the test uses small reused source views and asserts that `readAsBytes()` is
never called and caller bytes remain unchanged. Internal catalog/custom
verified buffers transfer ownership into managed storage without another clone,
while the defensive-copying constructor remains for caller-owned input. Hash
verification, content-addressed installation and atomic manifest publication
remain in place.

A separate current-candidate public-API benchmark ran 100 sequential
model.unload / model.warmup cycles on one loaded bytes-backed model.
All 100 cycles completed (median 357.95 ms, nearest-rank p95 385.79 ms,
range 339.00–425.33 ms). The tracked model count stayed at one and active
operations were zero after the loop; removing the registration returned the
tracked model count to zero. Process RSS rose 11.1 MB over the loop and stayed
near that value after removal. This is one constrained-Pod run, not proof of
no leak or a per-model memory value; allocator retention and process-wide
inference work remain possible. The raw report records the full lifecycle and
cgroup snapshot.

This is a measured, bounded alternative for removing avoidable copies; it is
not incremental gzip decompression. The decoder still produces a full installed
model buffer, so compressed and decoded representations may coexist. Web
storage is unchanged and remains governed by its separate platform interface.
Raw per-process snapshots and the summary JSON are under
`/workspace/reports/performance-audit/issue73/`; the tracked measurements are in
[benchmark-results-linux-model-memory.json](benchmark-results-linux-model-memory.json).

## Native worker PCM transfer copy reduction — 2027-01-01

Candidate `ec8669d6100061431683acfd5be10af76fb89cdcea8575aaa7ebb6fcbf88abf6`
removes an explicit `Float32List.fromList` before each of four
`TransferableTypedData.fromList` calls in the native worker (language detection,
one-shot PCM, live session push, and recognition push). The worker still
materializes the transferable and copies into the synchronous FFI staging
buffer. Integration smoke tests mutate source and subview buffers immediately
after each asynchronous call starts; native inference remains valid, confirming
the caller-buffer snapshot boundary.

Three sequential independent harness processes per revision ran the same pinned
model and 5.64 s English FLEURS fixture (`scripts/run_native_benchmarks.py`,
`samples=1`, `lifecycle-cycles=1`). Baseline and candidate live inference
medians were 3.957 s and 3.961 s; first-update medians were 349.5 ms and
353.5 ms. File inference medians were 575.7 ms and 547.8 ms. Fast-producer
inference medians were 3.844 s and 3.998 s. With one sample per process,
shared-node CPU throttling, and varying contention, these data do not establish
a performance change. They do show no obvious functional regression in the
bounded smoke workloads.

The direct memory effect is derived from source: each former clone contained
up to 5,120 float32 samples (20,480 bytes). At one maximum block every 320 ms,
that corresponds to 11,250 avoidable clones or 230.4 MB of copy traffic per
hour. This is illustrative traffic, not an observed RSS saving; actual chunks
vary. `TransferableTypedData.fromList` remains an O(n) snapshot, and the native
worker still makes its FFI buffer copy. The native pointer is consumed
synchronously by the pinned C API, so FFI buffer reuse was not introduced.

Raw per-process JSON is retained under
`/workspace/reports/performance-audit/issue74/`; sanitized values and exact
provenance are in [benchmark-results-linux-audio-ffi.json](benchmark-results-linux-audio-ffi.json).

## Repeated native benchmark workloads — 2027-01-01

The benchmark harness was updated so --samples applies to paced live
first-update/finalization and unpaced fast-producer recognition as well as file
transcription. Each live sample uses a new session. A bounded bufferOverflow
is retained as an individual fast-producer result. This avoids reporting a
single live observation as a percentile.

The same harness source (231ca8d16cec102545edcd4ba79f297a106e27bac11e0e3328216a7c3293853e), Linux x86_64 native artifact, pinned TinyASR API 10 revision
39021c5372df3d311c9968583c60331e03ab097b, English FLEURS fixture
(5.64 s; SHA-256 b15246f0a22a7de701f6a6abd331edc7817ddd8795f3911af5e1c1d51cc77784),
640-byte PCM chunks, requested 20 ms delay, 20 measured samples, and 20
unload/reload cycles were used in two sequential runs. One loaded model and one
warm-up preceded recognition samples. File-path and memory-bytes model loading
were measured in separate processes. The Pod was limited to 2 CPU-equivalents
and 5 GiB memory; it reported 9 logical CPUs. These are constrained Linux
container observations, not bare-metal or mobile measurements.

| Model input | Load + initialize (one sample) | One-shot wall median / p95 (n=20) | Paced live finalization median / p95 (n=20) | Reported live RTF median | Unpaced producer median / p95 (n=20) | Unload/reload median / p95 (n=20) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| File path | 1.417 s | 0.551 / 0.573 s | 6.876 / 7.098 s | 0.664 | 3.670 / 3.785 s | 0.358 / 0.393 s |
| Memory bytes | 3.948 s | 0.538 / 0.576 s | 6.906 / 7.130 s | 0.670 | 3.729 / 3.842 s | 0.351 / 0.367 s |

All 20 paced live samples, all 20 unpaced-producer samples, all 20 one-shot
samples, and all 20 lifecycle cycles completed in each run. Neither unpaced
run overflowed. The requested cadence is a delay after each iterable yield;
it does not establish microphone or plugin-level producer backpressure. The
reported RTF is the runtime metric, distinct from the wall-time columns.

Monitoring-off versus default-monitoring one-shot medians were 0.5514 s versus
0.5566 s (file path) and 0.5375 s versus 0.5518 s (memory bytes). A log listener
run measured 0.5550 s and 0.5455 s respectively. Five diagnostics-disabled and
five diagnostics-enabled paced samples had medians of 6.857 s / 6.873 s (file)
and 6.884 s / 6.934 s (bytes). Because each mode ran in a fixed sequence within
one process and each model source was run once, these small differences are
noisy observations, not established instrumentation costs or model-source
speedups.

The process RSS snapshot was 151.0 MB before model load, 203.1 MB after
file-path load, and 262.3 MB after removal and the complete workload. The
memory-bytes process measured 151.0 MB, 244.4 MB, and 316.1 MB at those points.
These process-wide values do not identify per-model allocations, and retained
RSS after removal does not prove a leak. Across each 5.4-minute run, cgroup
memory.current changed by about 1.3 MB; oom and oom_kill did not increase.
The cgroup's pre-existing memory.peak value was 5,387,816,960 bytes, while
its configured memory.max was 5,368,709,120 bytes; this cumulative counter
cannot attribute a peak to either run.

Cgroup CPU usage rose by 25.8 s in the file-path run and 26.0 s in the
memory-bytes run. throttled_usec rose by 0.086 s and 0.428 s respectively;
nr_throttled increased by 9 and 10 periods. The different throttling and
contention prevent treating the sequential one-shot or live differences as an
apples-to-apples speed comparison. Runtime telemetry did not report effective
native thread count, so no native threading claim is made.

Reproduction command (replace file with bytes for the second process):

    python3 scripts/run_native_benchmarks.py --fixtures /workspace/fixtures/flutter-tinyasr --output /workspace/reports/performance-audit/issue32/final-main-231ca8d-linux-file-repeated.json --samples 20 --lifecycle-cycles 20 --model-source file --long-recording-repeats 0 --live-chunk-bytes 640 --live-interval-ms 20

Raw schema-v2 reports and before/after cgroup snapshots are preserved under
/workspace/reports/performance-audit/issue32/. The file-path report SHA-256
is d70c0e1e8bc6713ef1fc4eec8a655522662576d1cde915cc2b1fa98d522262a3; the
memory-bytes report SHA-256 is
6480960af933756e54c4592925e7288adb0fbcf7b82584116daf38f7b743ee8b.


## Hosted Linux and Windows candidate benchmark observations

Workflow [53076725533](https://github.com/mirzawho/flutter_tinyasr/actions/runs/53076725533) ran the benchmark on both Linux x86_64 and Windows x86_64. The reports identify SDK merge commit `827e7e2b66fed852ffeb6ac473d4c1e238413e475db28abf671de8f76fbbd0b3`, the workflow merge result for PR #84 head `6a63e21a7df9c8357f59d1d2ffe4d0bcce11d6b5022611fa748a29a1c328ad98` against main `2ae31a0d5d01bbd445b3ad8fb68305bda0312d46d5eec26d6e285b68380ddd40`. Both reports used TinyASR API 10 at upstream revision `39021c5372df3d311c9968583c60331e03ab097b`, file-backed model loading, the same licensed 5.64 s English FLEURS WAV (SHA-256 `b15246f0a22a7de701f6a6abd331edc7817ddd8795f3911af5e1c1d51cc77784`), 20 repeated warm trials, and requested 640-byte 16 kHz mono s16le live chunks with a 20 ms delay after each yield.

| Measurement | Linux x86_64 hosted runner | Windows x86_64 hosted runner |
| --- | ---: | ---: |
| One-shot wall median / p95 (20) | 56.455 / 57.564 ms | 192.489 / 195.033 ms |
| One-shot reported RTF median | 0.0099 | 0.0340 |
| Paced live first-update median / p95 (20) | 316.284 / 317.156 ms | 325.960 / 329.256 ms |
| Paced live finalization wall median / p95 (20) | 5.994 / 5.996 s | 6.269 / 6.292 s |
| Paced live reported RTF median | 0.0967 | 0.2904 |
| Unpaced producer wall median / p95 (20) | 543.200 / 552.788 ms | 1.622 / 1.631 s |
| Unpaced producer overflow | 0 / 20 | 0 / 20 |
| Load and initialize (one observation) | 409.066 ms | 746.895 ms |
| Unload and reload median / p95 (20) | 91.103 / 92.332 ms | 185.361 / 199.038 ms |

These are separate runner observations, not a controlled Linux-versus-Windows speed comparison. The Linux runner reported Ubuntu 22.04 on an AMD EPYC 9V45 host with four logical CPUs. Windows reported Server 2022 on an AMD64 Family 25 Model 1 host with four logical CPUs. The report did not capture cgroup CPU/memory constraints or effective native thread counts. Different host hardware, OS/runtime overhead, scheduling, and measurement providers can affect the results; neither row predicts mobile performance. Process-memory values remain platform-specific and are not compared as per-model allocation.

Monitoring-off, default monitoring, log-listener, and diagnostics-on/off series are present in each raw report. They ran in one fixed sequence with small sample groups; their small differences do not establish instrumentation overhead or a benefit.

Raw CI reports and original artifact ZIPs are preserved under `/workspace/reports/performance-audit/issue32/ci-53076725533/`. The Linux JSON SHA-256 is `2d41b24181ef2e340294ed26e14ef86a98f2021240e2d3a9f2a9df59a942646b`; the Windows JSON SHA-256 is `0b3eaff704390e1c93134aa0c875e062910bea2a84ef6278ddcbfca4e1c886c2`. `README.md` in that directory records the ZIP hashes, source, fixture and runner provenance.
