# AGENTS.md

## Mission

Build the independent `flutter_tinyasr` SDK described by [docs/SDK.md](docs/SDK.md) and its versioned [capability specifications](docs/specs/). The approved scope in [GitHub issue #12](https://github.com/mirzawho/flutter_tinyasr/issues/12) is authoritative: Android, iOS, macOS, Windows, Linux and Web are first-class targets for the first release. Older mobile-first plans are superseded.

Keep one public Flutter package and `FlutterASR()` with discoverable `model`, `transcribe`, `language` and `monitor` namespaces. Keep FFI pointers, Rust, isolates, JavaScript objects, workers and native sessions private. Do not add a constructor language, `downloadFor()`, default model, implicit download, mandatory builder, cloud service or app framework.

## Workflow

1. Read issue #12, the selected issue, this file and the relevant specifications. Inspect current `main`, dependencies and existing work before claiming an issue.
2. Work on one bounded issue in a clean branch or isolated worktree from the latest appropriate `main`. Preserve unrelated files and changes. Do not commit implementation work directly to `main`.
3. Implement a complete vertical slice with meaningful tests. Pin upstream revisions and reproducible dependencies, preserve notices and corresponding-source duties, and update docs/examples only for delivered behavior.
4. Run relevant formatting, static analysis, tests, builds, smoke tests and `git diff --check`. Report exact commands and observed results. Separate build, emulator/simulator, browser, runtime and physical-device evidence; never claim an unrun test.
5. Open a PR referencing the issue and requirement IDs. Review the full diff for correctness, ownership, disposal races, backpressure, privacy, licensing and scope. Resolve findings and inspect actual CI. Do not fabricate independent approval or bypass a repository gate.
6. Keep issues/PRs open when acceptance evidence, a required human approval or a real technical dependency is missing. Give precise commands and expected observations for required manual checks.

## Product and engineering constraints

- `docs/SDK.md` and `docs/specs/` define behavior. Check upstream headers at the pinned revision before binding work. Record a genuine conflict as a proposed design change in the owning issue/PR; do not silently reopen approved decisions.
- Keep shared Dart contracts portable. `dart:io` and `dart:ffi` must not enter Web import paths. Native FFI work runs behind a worker boundary; Web uses a Web Worker running the TinyASR Wasm runtime.
- Model selection and recognition language are explicit. Downloads are explicit and integrity-checked. Inference and diagnostics stay local: never send audio, transcripts or metrics off device.
- Keep model-store state separate from runtime residency. Preserve caller ownership, serialize access to each native object, bound admission and buffering, cancel cooperatively, wait for native work before freeing resources, and make disposal deterministic and idempotent.
- Unknown or unsupported metrics stay unavailable. Do not infer `hasSpeech` from empty text alone, invent model/device measurements, or imply one core/platform result proves another.
- Do not assume a Rust target proves platform support. Minimum OS/toolchain versions, architectures, browser features and codec matrices must come from the corresponding platform proof and be recorded with evidence.
- Consuming apps must not need Rust or Cargo. Do not publish to pub.dev, create a public release or distribute restricted native/model artifacts before source, license and release gates are satisfied.
- Keep examples executable as stages land and label unimplemented design snippets clearly. The example owns capture and microphone permission; the SDK does not require a recorder. Use licensed or self-recorded speech and synthetic fixtures; do not put personal audio or unlicensed fixtures in the repository or logs.

## Handoff

For each issue, record delivered behavior, requirement IDs, files and commit/PR, checks actually run, platform evidence, limitations, exact manual steps and remaining blockers. Keep GitHub status labels aligned with actual lifecycle state. Do not close an issue until its acceptance criteria are met.
