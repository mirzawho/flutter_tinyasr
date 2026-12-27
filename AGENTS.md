# AGENTS.md

## Mission

Build the independent Flutter TinyASR SDK described by [docs/SDK.md](docs/SDK.md). Maintain a small, discoverable, namespace-based Dart API; do not make consumers manage Rust, FFI pointers, isolates or native sessions. The maintainer explicitly rejected a language in the constructor and downloadFor(); do not reintroduce them. Do not add default model selection or implicit downloads. Public class is FlutterASR.

## Workflow

1. Read the selected GitHub issue, SDK contract and roadmap. Check prerequisites, current main and existing work. Work on one bounded issue at a time; don't broaden scope or make unrelated refactors.
2. Start a branch/worktree from current main (not a dirty checkout). Use descriptive commits. Keep generated/native build outputs out of source unless their tracked presence is intentional and documented. Never delete unrelated local files.
3. Implement a vertical slice with tests. Pin upstream revisions and reproducible dependencies; preserve license/notice obligations. Prefer straightforward code over framework abstractions. Update docs/examples only for behavior actually delivered.
4. Run relevant format, analyze, unit/integration, native builds, smoke tests and git diff --check. Report exact commands/results/platforms and limitations; no simulated or claimed device tests. Treat unsupported hardware/SDK availability as a blocker, not a pass.
5. Open a PR referencing the issue, preferably with Fixes #N only when all acceptance conditions can be met. Explain public API changes, native memory ownership, tests, and manual test steps. Review the diff/CI for leaks, use-after-free, races, backpressure, privacy, licensing and scope. No fabricated approval or bypass of failing checks.
6. Where real-device/manual testing is required, keep the PR open until maintainer reports evidence. Provide build/run instructions and expected observations. Merge only with passing checks and explicit maintainer approval when a human gate applies. Confirm merge and issue state; don't prematurely close blocked work.

## Technical constraints

- Source of truth: docs/SDK.md; check upstream headers at pinned commit rather than guessing ABI. First test on actual Android and iOS builds before expanding API.
- Never send audio, transcripts or metrics off device. Explicit model download only; validate integrity. No secret tokens, personal audio or unlicensed fixtures in repository/logs.
- Long-running native calls must not block UI isolate; serialize access to each native object; wait for native work before freeing. Reject invalid model/language, safe cancellation, deterministic dispose. Do not fabricate monitoring metrics; unsupported fields nullable.
- Target mobile first. No mandatory recorder, cloud, telemetry, app framework or excessive abstraction. Only add dependencies with clear benefit. Keep examples executable as stages land, and label planned snippets.
- No release/upload to pub.dev, signed production deployment, or distribution of native artifacts/models until licensing/source requirements and maintainer approval are satisfied. Proposed license GPL-3.0-or-later; confirm before publishing.
- Prefer GitHub Actions for reproducible native binaries and verified consumer builds. Don't assume local Rust on consumers' machines.

## Handoff

For each PR/issue report: implemented behavior, files/commit/PR, tests actually run and outcomes, unsupported cases, exact manual test instructions, and remaining blockers. If a contract decision is ambiguous, record proposed change in issue/PR rather than silently expanding the API.
