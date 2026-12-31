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
