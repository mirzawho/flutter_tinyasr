# Benchmark results

## macOS arm64 native baseline — 2026-12-30

This is one real host-native run from the benchmark harness, not a cross-device
comparison or a performance guarantee.

| Field | Observed value |
| --- | --- |
| Flutter TinyASR commit | `d998b591dd2b009e0ab73445911b74463acdd76ff3bbbba48633741d0e66d483` |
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
1.496 s `model.loadAndInitialize` sample includes lazy backend startup and model
loading on this target. The subsequent explicit warmup took 1.100 ms. The
single startup observations are not repeated-sample distributions.

| File workload | Median wall time | p95 | Difference from unmonitored median |
| --- | ---: | ---: | ---: |
| Monitoring off | 201.485 ms | 397.530 ms | baseline |
| Default 1 s monitor | 218.080 ms | 424.789 ms | +16.595 ms (+8.24%) |
| Log listener | 169.496 ms | 314.755 ms | -31.989 ms (-15.88%) |

These are sequential samples from one machine and one run. The negative
log-listener delta is measurement noise, not evidence that logging improves
speed. They do not define a stable performance threshold. The monitor
subscription received five snapshots while its workload ran. The caller-isolate
scheduling probe p95 was 84.803 ms with monitoring off, 50.413 ms with the
default monitor, and 1,282.485 ms with a log listener. These timer deadline
drifts are not Flutter frame timings and are especially noisy in this single
run.

The paced live run delivered its first update at 2.709 s and finalized at
6.998 s for 5.64 s of input. Backend processing was 1.358 s, inference was
1.335 s, and the reported real-time factor was 0.241. Twenty cancellation
settlements had a 2.743 ms median and 4.951 ms p95. Twenty unload/warmup cycles
had a 199.649 ms median and 366.889 ms p95.

The unpaced live fixture reached the documented `bufferOverflow` bound. Its
post-operation snapshot had zero active operations and sessions. A malformed
WAV returned `invalidAudio`; its snapshot also had zero active operations. The
loaded model reported 61 successful transcriptions (60 file plus one paced
live success); failed and cancelled requests did not increment the count.
After removal, the snapshot had zero tracked models and zero active operations.

Process RSS was 119,078,912 bytes before the workload and 86,769,664 bytes
after the lifecycle cycles; its observed high-watermark was 138,723,328 bytes.
These are process-wide observations, not model allocations. Device-memory
headroom and native effective thread count were unavailable and remain null.

The raw versioned JSON, including per-sample timings, source and patch
provenance, checksums, runtime state and nullable resource measurements, is
[`benchmark-results-macos-arm64.json`](benchmark-results-macos-arm64.json).

## Remaining evidence

This result covers macOS arm64 host-native inference only. Linux and Windows
hosted benchmark runs, browser JavaScript and Dart-Wasm runtime benchmarks,
Android emulator/physical-device results, iOS simulator/physical-device
results, long-recording measurements, and the file-versus-memory-backed model
load peak-memory comparison remain pending. No browser, mobile, or
physical-device performance is inferred from this baseline.
