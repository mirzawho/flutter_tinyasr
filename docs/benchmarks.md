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
  --long-recording-repeats 0
```

The runner refuses to replace an existing report. Fixture files and report
output remain outside Git. The source commit in the report is the checked-out
Flutter TinyASR commit at runner start.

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

## Current results

The reviewed baseline report and exact host details are recorded in
[`benchmark-results.md`](benchmark-results.md). Platform rows without a report
remain pending; no result is inferred from another target.
