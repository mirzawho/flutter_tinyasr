# Performance benchmark method

This benchmark uses the public `FlutterASR` API and caller-provisioned fixtures.
It records a machine-readable JSON report with raw observations and descriptive
summaries. It does not impose a speed target or claim that process memory is an
exact allocation for one model.

## Host-native run

Build the package's native candidate for the host first, provision the pinned
fixture set outside the repository, then run:

```sh
python3 scripts/provision_native_smoke_fixture.py \
  --source-dir /path/to/fresh/pinned/tinyasr \
  --output-dir /tmp/flutter_tinyasr_benchmark_fixtures

python3 scripts/run_native_benchmarks.py \
  --fixtures /tmp/flutter_tinyasr_benchmark_fixtures \
  --output /tmp/flutter_tinyasr_benchmark.json \
  --samples 5 \
  --lifecycle-cycles 5 \
  --model-source file \
  --long-recording-repeats 0 \
  --live-chunk-bytes 640 \
  --live-interval-ms 20
```

The runner refuses to replace an existing report. The live-chunk-bytes and
live-interval-ms options set the 16 kHz mono s16le fixture chunk size and
requested delay after each yield. Both are recorded as requested configuration.
The configured sample count applies to file transcription, paced live
first-update/finalization, and the fast unpaced producer workload. Every live
trial gets a separate session and sample index; expected bufferOverflow
outcomes remain individual samples rather than being dropped from the report.
If the benchmark process fails, the runner writes a bounded failed-run JSON
containing source/fixture hashes, process exit code and available cgroup
context, without stderr or exception text. Fixture files and report output
remain outside Git. The source commit in the report is the checked-out Flutter
TinyASR commit at runner start.
`model.loadAndInitialize` measures explicit model registration and runtime model
loading. The report compares runtime state before and after that call to show
whether it included lazy backend startup on the measured target.
`model.explicitWarmupAfterLoad` is measured separately. File recognition
samples then reuse the loaded model. Each sample records API-reported audio,
processing and inference durations separately from wall-clock operation time.
The real-time factor is copied only when the backend supplies it. Initial,
unsupported or invalid resource values remain null.

For a source-mode comparison, run the same command twice in separate fresh
processes, once with `--model-source file` and once with `--model-source bytes`.
The file mode passes selected model paths to `model.load`; bytes mode reads the
same verified recognizer and VAD into memory-backed `XFile` inputs through the
benchmark's small `cross_file_platform_interface` adapter (cross_file 0.4.x no
longer exposes `XFile.fromData`), and includes those reads in the model-load
timer. Compare the recorded
`resources.before` and `resources.afterModelLoad` fields, including
`peakProcessMemoryBytes` or `wasmLinearMemoryBytes` where available. These
remain process/runtime-wide observations, not per-model allocation. Separate
processes keep each process high-watermark independent; allocator retention and
runtime startup still affect the observed delta.

Set `--long-recording-repeats` to a positive value to send repeated copies of
the same paced PCM fixture in one live session. The report records the repeat
count, final API-reported duration, latency, processing/inference measurements,
and a post-stream resource snapshot. A value of zero omits this workload. The
limit is 100 repetitions; choose enough repetitions to state the actual input
duration rather than calling a short sample a long recording.

The runner compares the same verified WAV, model handle and language with no
monitor, the default one-second monitor, and a log listener. It reports absolute
samples and median relative overhead, without assuming that timing on a shared
runner is stable enough for a pass/fail threshold. Lifecycle, live first/final
update, an unpaced live producer, repeated cancellation settlement, malformed
audio rejection, unload/reload, remove and dispose observations are also
recorded. The unpaced producer may complete or reach the SDK's documented
`bufferOverflow` bound; either outcome is recorded, and the post-operation
snapshot checks that no active operation remains.

While each file workload runs, a periodic `Timer` observes scheduling delay on
the caller Dart isolate. This is an explicit event-loop responsiveness signal;
it is not rendered Flutter frame or raster timing. A zero-sample series means
the workload ended before the first probe tick. It does not establish UI frame
smoothness.

## Browser JavaScript and Dart-Wasm run

Use the same pinned fixture directory as the clean-consumer smoke. The checkout
must be clean so the report's SDK commit identifies the exact package source.
The command builds a fresh path-dependent Flutter consumer, removes Rust tools
from its PATH, and runs release-mode browser inference once with normal
JavaScript and once with Dart-Wasm:

```sh
python3 scripts/test_clean_web_consumer.py \
  --fixture-dir /tmp/flutter_tinyasr_native_smoke \
  --benchmark-output docs/benchmark-results-web.json
```

The benchmark output path is create-only; choose a new path for another run.
`--benchmark-build-only` compiles this entry point for both backends without
fixture provisioning or inference. The ordinary clean-consumer command still
runs the broader smoke at `/` and `/nested/`.

Each browser run records five equivalent file samples with monitoring disabled
and five with the default one-second monitoring stream, model load plus lazy
runtime startup from an initially uninitialized state, explicit warmup,
equivalent WAV/byte and PCM recognition, one real live stream, cancellation
settlement, model counters, Wasm linear-memory snapshots, and a caller-isolate
timer-drift series. Browser process RSS remains null. Reports contain hashes
and immutable fixture/runtime provenance, never audio or transcript text.
Before Chrome starts, the helper verifies that every external and checked-in
fixture reached the served clean-consumer output. It records HTTP 404s and
rejects missing fixture paths; only the runtime's intentional negative tests
for `missing_worker.js` and `missing.wasm` may return 404.

## Provenance and interpretation

Reports include the SDK commit, pinned TinyASR revision/API, upstream source
checksums, local patch hashes, model and fixture revisions, artifact SHA-256
values, fixture license and attribution, OS, architecture, CPU model when
available, Dart/Flutter versions, selected backend, runtime identity and
effective thread count when reported. They contain no audio, transcript,
credential or local input path. Audio duration is measured by transcription
from the pinned fixture.

Process RSS/CPU are process-level observations, not per-model allocations.
Allocator or browser capacity may remain resident after unload. Wasm linear
memory is a separate value from native process RSS. Missing measurements are
null and must not be interpreted as zero.

Each target has a separate evidence row. Native desktop, browser JavaScript,
Dart-Wasm, emulator/simulator and physical-device observations are not
interchangeable. A compile-only check or unit test is not runtime inference
evidence. Do not compare different devices or settings as a speedup.

## Long-transcript reducer benchmark (Issue #76)

Run the deterministic synthetic history workload with:

```sh
flutter test --no-pub test/performance/transcript_reducer_benchmark_test.dart
```

The fixture models 120 word tokens per minute. At two events per second, each
pair replaces the current two-word partial and commits those same words. It
runs 1, 10 and 60 minute histories, returns every complete immutable snapshot,
and retains one snapshot per 100 events to check earlier histories remain
stable. The report includes per-event p50/p95/p99/max, aggregate elapsed time,
word references and text lengths; those counts describe output volume, not
heap allocation bytes. Results below are three sequential runs per source
version in the same Linux AMD64 Pod (2 CPU quota, 5 GiB memory limit), using
Flutter 3.47.9 and Dart 3.13.7. This isolates Dart reducer work and does not
represent audio inference or physical mobile performance.

| Synthetic history | Baseline median reducer time (range) | Candidate median reducer time (range) | Median event p99, baseline → candidate |
| --- | ---: | ---: | ---: |
| 1 minute / 120 words | 20.5 ms (19.2–31.2) | 21.5 ms (20.6–22.3) | 2.08 ms → 1.89 ms |
| 10 minutes / 1,200 words | 184.3 ms (183.1–184.7) | 66.6 ms (63.2–72.2) | 0.689 ms → 0.156 ms |
| 60 minutes / 7,200 words | 5.647 s (5.567–5.678) | 1.251 s (1.195–1.295) | 2.214 ms → 0.810 ms |

The candidate preserves the same word count and complete text for every
snapshot. The 60 minute reducer time fell 77.9% in this synthetic workload;
the 1 minute difference is below a useful practical scale. The candidate
caches committed text between commit/replace events and builds the immutable
word snapshot with one materialization instead of a concatenation followed by
a second defensive copy. Full text and full word history remain part of every
public snapshot, so output-size work and consumer retention still grow with
history. Raw run logs and exact source hashes are retained under
`/workspace/reports/performance-audit/issue76/`.

The same test measures three JSON/SRT/WebVTT exports and three rounds of
`wordAt` over synthetic alternating Persian/English word tokens. Each lookup
round queries one timestamp every ten seconds; timings are descriptive, with
only three export samples per format, so the test reports median/min/max
instead of p95/p99. Median export time and UTF-8 output size were:

| History | JSON | SRT | WebVTT | `wordAt` queries / total time |
| --- | ---: | ---: | ---: | ---: |
| 1 minute / 120 words | 2.56 ms / 10,142 B | 4.06 ms / 1,275 B | 3.17 ms / 1,262 B | 18 / 2.54 ms |
| 10 minutes / 1,200 words | 4.39 ms / 102,555 B | 8.66 ms / 12,848 B | 7.71 ms / 12,564 B | 180 / 10.30 ms |
| 60 minutes / 7,200 words | 22.77 ms / 627,242 B | 50.00 ms / 77,633 B | 40.03 ms / 75,349 B | 1,080 / 416 ms |

Exports necessarily construct outputs proportional to their size. `wordAt`
currently scans the word list for each query; the measured ten-second lookup
cadence remained below half a second for 60 minutes of synthetic history in
this Pod. No index/cache was added because that adds state and memory and the
available measurements do not show a user-visible need at that cadence.

## Current results

The reviewed baseline report and exact host details are recorded in
[`benchmark-results.md`](benchmark-results.md). Platform rows without a report
remain pending; no result is inferred from another target.
