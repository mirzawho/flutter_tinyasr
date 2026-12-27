# Roadmap

The [SDK contract](SDK.md) is the source of truth. Implement vertical slices in the order below; keep each PR reviewable and independently testable. Versions are targets, not published releases or promises.

| Order | Work | Evidence / human checkpoint |
| --- | --- | --- |
| 1 | Package skeleton and Android/iOS native FFI proof | Build pinned upstream, ABI v10, load local model + VAD, run a small real WAV/PCM recognition on Android and iOS, show text and clean release. No fake platform support. |
| 2 | Model API and explicit verified downloads | Catalog, local loading, managed store, progress, failure/cancellation, warmup/reuse/unload/remove. Test online download then offline reopen. |
| 3 | File/bytes/PCM public transcription | Normalize supported audio, typed transcript with timestamps, progress/cancellation, worker isolation and error handling. Test Persian/English and long file. |
| 4 | Live transcription | PCM stream, partial/commit/replace/EOU handling, final flush and cancel, bounded buffering; demo using recorder only in example. Human mic test. |
| 5 | Local monitoring | Snapshot and stream, model/task lifecycle and process resources, per-result timings, no fabricated model allocation/CPU. Validate before/during/after load/recognition/unload. |
| 6 | v0.1.0 mobile core delivery | Clean example app consumes package without Rust, license/source/notice gate, CI release artifacts, docs and device evidence, pub publish dry-run; human approval before publication. |
| 7 | Expanded codecs | MP3, AAC/M4A, OGG/Opus, FLAC where tests succeed. Publish actual support matrix; no unnecessary mandatory FFmpeg dependency. |
| 8 | TinyLID and advanced recognition | Explicit LID/auto one-language selection, confidence handling, buffered live prefix, context bias and optional TinyPar formatting. Test no speech and language variants. |
| 9 | Transcript helpers and further benchmarks | SRT/VTT/JSON/wordAt, device resource and throughput measurements, UX documentation. |
| 10 | Desktop/web exploration | macOS/Linux/Windows, then WebAssembly/browser; separate compatibility gates. Not required for mobile release. |

v0.1.x: proven Android/iOS core, WAV/PCM, explicit model management, live recognition and baseline monitoring. v0.2.x: additional validated codecs. v0.3.x: language detection/auto and optional formatting/context capabilities not already delivered. v0.4.x: subtitle helpers and expanded benchmarks. v1.0.0 only after API, distribution and lifecycle are stable on supported platforms. Desktop/web are optional future targets, not dependencies of v1.0.

Each issue must state scope, dependencies, acceptance criteria, tests, and exact human test instructions where applicable. Open issue does not mean ready; satisfy dependencies first. The maintainer owns release decisions. Keep unresolved follow-ups visible instead of marking unsupported functionality done.
