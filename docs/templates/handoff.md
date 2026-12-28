# Issue handoff

Copy this section into the PR or issue when another contributor needs to continue. Replace each prompt with observed facts. Use `not run`, `blocked` or `not applicable` explicitly; never leave an ambiguous check that could be read as passed.

## Handoff record

- **Snapshot date:** YYYY-MM-DD
- **Issue / PR:** #N / URL
- **Requirements and scenarios:** IDs
- **Branch / base / commit:** name / main SHA / commit SHA
- **State:** what is implemented and what remains
- **Acceptance criteria:** list each as implemented, verified, blocked or not applicable, with evidence
- **Changed files and decisions:** paths and short rationale
- **Checks:** exact commands, platform/toolchain, exit/result and relevant CI link
- **Platform evidence:** separate build, runtime, browser, emulator/simulator and physical-device results
- **Review:** findings, fixes and whether the pass was independent review or self-review
- **Blocker and required action:** owner/action, commands and expected observation; write `none` when clear
- **Next safe action:** one concrete step that does not overwrite unrelated work

## Worked example: package bootstrap validation handoff

Snapshot: 2026-12-28. This is a real partial-work example from [issue #1](https://github.com/mirzawho/flutter_tinyasr/issues/1) and [PR #35](https://github.com/mirzawho/flutter_tinyasr/pull/35), captured while dependency access was unavailable.

- **Branch / base / commit:** `feat/issue-1-package-skeleton`; based on merged specification commit `33d782d`; PR head `62dcc4e`.
- **Requirements:** `API-001`, `PLAT-001`, `SDD-001`.
- **Implemented:** public package scaffold and private runtime boundaries; six example platform projects; typed contract and fake-backend tests. No runtime inference or platform support is claimed.
- **Verified:** `dart format --set-exit-if-changed lib test example/lib example/test` passed (19 files, 0 changed; it warned that the example's `flutter_lints` include could not resolve); `git diff --check` passed.
- **Blocked checks:** `flutter pub get` exited 69 with a socket error resolving `web` from pub.dev. `flutter analyze` stopped at dependency resolution. `flutter test --no-pub` could not find `flutter_test`. Example Web and Wasm builds stopped because `example/.dart_tool/package_config.json` was absent. No browser, native, simulator or device test is claimed.
- **Review:** a separate static review found no remaining static findings after ownership, exports and stream lifecycle were corrected. It could not verify compilation or runtime behavior; it is not GitHub approval.
- **Required action:** in a network-enabled checkout of the branch, run `flutter pub get`, `dart format --set-exit-if-changed lib test example/lib example/test`, `flutter analyze`, `flutter test`, then from `example/` run `flutter pub get`, `flutter analyze`, `flutter build web` and `flutter build web --wasm`. Post exact results to PR #35.
- **Next safe action:** continue the validation on the existing PR branch after dependency resolution succeeds; keep issue #1 open and do not merge until its acceptance checks pass. Preserve the unrelated worktree and branches.
