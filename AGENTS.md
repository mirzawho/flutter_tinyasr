# AGENTS.md

## Mission

Build the independent `flutter_tinyasr` SDK described by [docs/SDK.md](docs/SDK.md) and its versioned [capability specifications](docs/specs/). The approved scope in [GitHub issue #12](https://github.com/mirzawho/flutter_tinyasr/issues/12) is authoritative: Android, iOS, macOS, Windows, Linux and Web are first-class targets for the first release. Older mobile-first plans are superseded.

Keep one public Flutter package and `FlutterASR()` with discoverable `model`, `transcribe`, `language` and `monitor` namespaces. Keep FFI pointers, Rust, isolates, JavaScript objects, workers and native sessions private. Do not add a constructor language, `downloadFor()`, default model, implicit download, mandatory builder, cloud service or app framework.

## Workflow

1. Synchronize GitHub issues, pull requests and the latest `main`; read issue #12, the selected issue, this file and the relevant specifications. Check issue dependencies and existing work before claiming it.
2. Prepare a short plan with requirement IDs, owned files, acceptance checks and platform evidence. Use the role boundaries and label rules in [docs/contributing.md](docs/contributing.md).
3. Use one bounded issue per branch and PR. For sequential work, use the primary checkout at `~/Desktop/flutter_tinyasr` and switch branches only when it is clean and no agent is using it. When isolation or parallel work genuinely needs a worktree, reuse or create it under `~/.codex/worktrees/flutter_tinyasr/`; never create another repository clone or task worktree on the Desktop. Before moving or removing any checkout, confirm no agent is using it; inspect tracked, untracked and relevant ignored files; verify its branch, commits, remote synchronization and associated PR; and preserve every uncommitted change and unpushed commit. After merge and issue closure, verify the work is preserved on the remote or primary checkout, then remove only a redundant clean worktree with `git worktree remove` (never force), prune stale metadata with `git worktree prune` when appropriate, and preserve unfinished or unrelated work.
4. Implement the smallest complete vertical slice with meaningful tests. Pin upstream revisions and reproducible dependencies, preserve notices and corresponding-source duties, and update docs/examples only for behavior actually delivered.
5. Run relevant formatting, analysis, tests, builds and smoke checks plus `git diff --check`. Record exact commands and results. Separate build, runtime, browser, emulator/simulator and physical-device evidence; never claim an unrun check.
6. Open a reviewable PR with requirement links and accurate acceptance evidence. Review the complete diff, resolve findings, inspect CI and leave a handoff. Merge only when the issue's completion conditions and repository gates are met; keep blocked or unverified work open.

## Product and engineering constraints

- `docs/SDK.md` and `docs/specs/` define behavior. Check upstream headers at the pinned revision before binding work. Record a genuine conflict as a proposed design change in the owning issue/PR; do not silently reopen approved decisions.
- Keep shared Dart contracts portable. `dart:io` and `dart:ffi` must not enter Web import paths. Native FFI work runs behind a worker boundary; Web uses a Web Worker running the TinyASR Wasm runtime.
- Model selection and recognition language are explicit. Downloads are explicit and integrity-checked. Inference and diagnostics stay local: never send audio, transcripts or metrics off device.
- Keep model-store state separate from runtime residency. Preserve caller ownership, serialize access to each native object, bound admission and buffering, cancel cooperatively, wait for native work before freeing resources, and make disposal deterministic and idempotent.
- Unknown or unsupported metrics stay unavailable. Do not infer `hasSpeech` from empty text alone, invent model/device measurements, or imply one core/platform result proves another.
- Do not assume a Rust target proves platform support. Minimum OS/toolchain versions, architectures, browser features and codec matrices must come from the corresponding platform proof and be recorded with evidence.
- Consuming apps must not need Rust or Cargo. Do not publish to pub.dev, create a public release or distribute restricted native/model artifacts before source, license and release gates are satisfied.
- Licensing is component-scoped: MIT applies only to original project-owned material; TinyASR-derived code, patches, bindings and runtime artifacts retain GPL-3.0-or-later and applicable permissions; models and other third-party materials retain their evidenced terms. Keep license texts, provenance, notices, source bundles, package assets and dependency inventory in sync with [LICENSING.md](LICENSING.md) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Leave unknown model rights unknown.
- Keep examples executable as stages land and label unimplemented design snippets clearly. The example owns capture and microphone permission; the SDK does not require a recorder. Use licensed or self-recorded speech and synthetic fixtures; do not put personal audio or unlicensed fixtures in the repository or logs.

## Handoff

For each issue, record delivered behavior, requirement IDs, files and commit/PR, checks actually run, platform evidence, limitations, exact manual steps and remaining blockers. Use [the handoff template](docs/templates/handoff.md), keep exactly one lifecycle label on each executable issue, and do not close an issue until its acceptance criteria are met.
