# Benchmark results

## macOS arm64 native baseline — 2026-12-30

This is one real host-native run from the benchmark harness, not a cross-device
comparison or a performance guarantee.

| Field | Observed value |
| --- | --- |
| Flutter TinyASR commit | `5caed1027a2e21cfd0019304458b6a68c7c936907d6d744d8296ed60d8e8f79a` |
| Hardware / OS | Apple M2, macOS 27.3.1 (Build 26C91), arm64 |
| Toolchain | Flutter 3.47.9, Dart 3.13.7 |
| Runtime | `dkaraush/tinyasr` `39021c5372df3d311c9968583c60331e03ab097b`, API 10 |
| Runtime source inventory | 17 pinned file checksums and 2 local patch hashes |
| Fixture | Google FLEURS English WAV, CC-BY-4.0, 5.64 seconds |
| Measurement setup | 20 file samples per mode, 5 unload/warmup cycles, 5 cancellations |
| Build mode | `flutter-test`; caller-isolate scheduling probe, no frame timing |

`model.load` moved runtime state from `notInitialized` to `available`, so the
4.923 s `model.loadAndInitialize` sample includes lazy backend startup and model
loading on this target. The subsequent explicit warmup took 0.863 ms. The
single startup observations are not repeated-sample distributions.

| File workload | Median wall time | p95 | Difference from unmonitored median |
| --- | ---: | ---: | ---: |
| Monitoring off | 90.932 ms | 124.123 ms | baseline |
| Default 1 s monitor | 104.853 ms | 139.322 ms | +13.921 ms (+15.31%) |
| Log listener | 88.265 ms | 99.984 ms | -2.668 ms (-2.93%) |

These are sequential samples from one machine. The negative log-listener
difference is measurement noise, not evidence that logging improves speed.
The monitor subscription received three snapshots while its workload ran.

The paced live run delivered its first update at 2.514 s and finalized at
6.867 s for 5.64 s of input. Backend processing was 0.964 s, inference was
0.947 s, and the reported real-time factor was 0.171. Five cancellation
settlements had a 1.523 ms median and 3.898 ms p95. Five unload/warmup cycles
had a 106.546 ms median and 175.438 ms p95.

The unpaced live fixture reached the documented `bufferOverflow` bound. Its
post-operation snapshot had zero active operations and sessions. A malformed
WAV returned `invalidAudio`; its snapshot also had zero active operations. The
loaded model reported 61 successful transcriptions (60 file plus one paced
live success); failed and cancelled requests did not increment the count.
After removal, the snapshot had zero tracked models and zero active operations.

Process RSS was 137,707,520 bytes before the workload and 122,404,864 bytes
after the lifecycle cycles; its observed high-watermark was 164,102,144 bytes.
These are process-wide observations, not model allocations. Device-memory
headroom and native effective thread count were unavailable and remain null.

The raw versioned JSON, including per-sample timings, source and patch
provenance, checksums, runtime state and nullable resource measurements, is
[`benchmark-results-macos-arm64.json`](benchmark-results-macos-arm64.json).

## Remaining evidence

This result covers macOS arm64 host-native inference only. Linux and Windows
benchmark runs, browser JavaScript and Dart-Wasm runtime benchmarks, Android
emulator/physical-device results, iOS simulator/physical-device results, and
the other required platform-family cells remain pending. No browser, mobile,
or physical-device performance is inferred from this baseline.
