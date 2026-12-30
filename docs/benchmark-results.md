# Benchmark results

## macOS arm64 native baseline — 2026-12-30

This is one real host-native run from the benchmark harness, not a cross-device
comparison or a performance guarantee.

| Field | Observed value |
| --- | --- |
| Flutter TinyASR commit | `03ce135657d5cffcbd4e0a9236ff7e332c88fb74528fc762acbe4e322b26f7fe` |
| Hardware / OS | Apple M2, macOS 27.3.1 (Build 26C91), arm64 |
| Toolchain | Flutter 3.47.9, Dart 3.13.7, Xcode 27.3 (27C47), Rust/Cargo 1.98.1 |
| Runtime | `dkaraush/tinyasr` `39021c5372df3d311c9968583c60331e03ab097b`, API 10 |
| Runtime source inventory | 17 pinned file checksums and 2 local patch hashes |
| Fixture | Google FLEURS English WAV, CC-BY-4.0, 5.64 seconds |
| Measurement setup | 20 file samples per mode, 5 unload/warmup cycles, 5 cancellations |
| Build mode | `flutter-test`; caller-isolate scheduling probe, no frame timing |

The native candidate build validated the pinned upstream source, 17 checksums
and 2 patch hashes; upstream tests passed 38 unit tests and 2 doctests. The
fresh macOS Flutter consumer loaded the packaged API with Cargo removed from
`PATH`.

`model.load` moved runtime state from `notInitialized` to `available`, so the
1.514 s `model.loadAndInitialize` sample includes lazy backend startup and model
loading on this target. The subsequent explicit warmup took 0.576 ms. The
single startup observations are not repeated-sample distributions.

| File workload | Median wall time | p95 | Difference from unmonitored median |
| --- | ---: | ---: | ---: |
| Monitoring off | 88.378 ms | 99.989 ms | baseline |
| Default 1 s monitor | 93.351 ms | 98.055 ms | +4.973 ms (+5.63%) |
| Log listener | 88.950 ms | 93.495 ms | +0.573 ms (+0.65%) |

These are sequential samples from one machine and one run. They do not define
a stable performance threshold. The monitor subscription received two
snapshots while its workload ran.

The paced live run delivered its first update at 2.386 s and finalized at
6.716 s for 5.64 s of input. Backend processing was 1.048 s, inference was
1.040 s, and the reported real-time factor was 0.186. Five cancellation
settlements had a 3.037 ms median and 3.950 ms p95. Five unload/warmup cycles
had a 165.452 ms median; p95 was 1,271.628 ms, including a single slow sample.

The unpaced live fixture reached the documented `bufferOverflow` bound. Its
post-operation snapshot had zero active operations and sessions. A malformed
WAV returned `invalidAudio`; its snapshot also had zero active operations. The
loaded model reported 61 successful transcriptions (60 file plus one paced
live success); failed and cancelled requests did not increment the count.
After removal, the snapshot had zero tracked models and zero active operations.

Process RSS was 59,031,552 bytes before the workload and 86,507,520 bytes
after the lifecycle cycles; its observed high-watermark was 155,648,000 bytes.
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
