# Contributing and agent workflow

This document defines the issue-to-PR workflow for people and agents working on Flutter TinyASR. GitHub Issues remain the task tracker; the versioned documents in `docs/specs/` and `docs/SDK.md` define intended behavior. Read [issue #12](https://github.com/mirzawho/flutter_tinyasr/issues/12), the selected issue and [AGENTS.md](../AGENTS.md) before changing code or specifications.

## Responsibilities

| Role | Responsibility |
| --- | --- |
| Architect / specification owner | Keep requirement IDs and acceptance scenarios traceable. Describe the approved behavior and dependencies. If implementation evidence conflicts with a specification, propose the smallest change in the owning issue or PR before changing behavior. |
| Implementer | Own one bounded issue, inspect current code and existing PRs, write the implementation and meaningful tests, report exact evidence, and prepare the PR and handoff. One agent may perform this role and the specification role. |
| Reviewer | Independently inspect the complete diff against the issue and specifications, identify actionable defects, and distinguish review evidence from tests or human approval. A second agent is useful when available. A single agent must still perform a separate review pass and must label it self-review; it must not claim independent or GitHub approval. |
| Maintainer | Resolve consequential product or licensing decisions and any explicit release or human-acceptance gate. Routine implementation, reversible validation, documentation and draft PR work do not need a new blanket approval. |

## Choose and claim work

1. Refresh issue and PR state. Inspect current `main`, local changes, existing branches and worktrees. Do not start a duplicate while relevant work already exists.
2. Read the selected issue, issue #12, `AGENTS.md`, `docs/SDK.md` and the owning specifications. Requirement IDs and the issue's acceptance criteria define the task boundary.
3. Treat the dependency list in the issue body as authoritative until GitHub dependency metadata is configured. An open prerequisite is not delivered just because a branch or PR exists; verify the required merge and evidence. `ready` means every blocking prerequisite is delivered.
4. Choose the highest-priority ready issue. Priority orders work only after dependency readiness: P0 is foundation/critical path, P1 is core/release work and P2 is a planned feature increment. Do not pick the tracking issue as an implementation task.
5. Issue forms are intake, not a lifecycle transition. After triage, apply exactly one lifecycle label to each executable issue and update it when the real state changes. Preserve its priority, area, platform, type and other metadata. Tracking issues are coordination records and do not need an executable lifecycle state. If the needed lifecycle label does not exist, create it in repository label settings before using it; a form does not create missing labels.

Lifecycle labels:

| Label | Meaning |
| --- | --- |
| `status:blocked` | An unresolved dependency or technical blocker prevents the next implementation step. State the blocker and the action that removes it. |
| `status:ready` | Dependencies are delivered and the issue can be selected. |
| `status:planning` | The issue is selected and the bounded plan or specification is being prepared. |
| `status:in-progress` | Implementation is actively underway. |
| `status:testing` | Implementation is in place and the planned checks are being run. |
| `status:in-review` | A reviewable PR is open and its complete diff is being reviewed. |
| `status:changes-requested` | Review found actionable changes; document them and move back to in-progress. |
| `status:needs-human` | A required manual test, independent approval, maintainer decision, or unavailable resource needs a named human action. |
| `status:ready-to-merge` | Acceptance evidence, required CI, review and human gates are complete; the PR is mergeable. |
| `status:done` | The eligible PR is merged, the issue is closed and the roadmap is updated where applicable. |

Normal progression is `ready → planning → in-progress → testing → in-review → ready-to-merge → done`. Review changes loop `in-review → changes-requested → in-progress → testing → in-review`. Use `blocked` and `needs-human` only for the conditions above. Never label planned work as completed or keep two lifecycle labels on one executable issue.

## Branches and scope

Keep one bounded issue per branch and PR by default. Start from the latest appropriate `origin/main`.

For sequential work, prefer the primary checkout at `~/Desktop/flutter_tinyasr`. Fetch and switch branches there only when its working tree is clean and no other agent is using it:

```sh
cd ~/Desktop/flutter_tinyasr
git status --short --branch --ignored
git fetch origin
git switch main
git merge --ff-only origin/main
git switch -c feat/issue-26-custom-models
```

The Desktop must contain only the primary `flutter_tinyasr` project directory. Never create another clone or issue-specific worktree on the Desktop.

Use a dedicated worktree only when isolation or parallel work is genuinely needed. Reuse an existing checkout when possible. Every manually created project worktree must be under `~/.codex/worktrees/flutter_tinyasr/`:

```sh
git -C ~/Desktop/flutter_tinyasr worktree list --porcelain
git -C ~/Desktop/flutter_tinyasr worktree add -b feat/issue-26-custom-models \
  ~/.codex/worktrees/flutter_tinyasr/issue-26 origin/main
```

Before creating, moving or removing a worktree, check that no active agent is using it; inspect tracked, untracked and relevant ignored files, the branch and commit, remote synchronization, and its associated PR. Preserve all uncommitted changes and unpushed commits. A PR does not make local work disposable. Keep recovery branches when needed. Never force-remove a dirty worktree or delete unrelated files.

After a PR is merged and its issue is closed, verify that its work is preserved in the merge and any required recovery branch. Remove only its redundant clean worktree with `git worktree remove <path>`, then run `git worktree prune` when stale metadata remains. Preserve unfinished or unrelated work. Workspace cleanup is part of task completion.

Use descriptive branch names such as `feat/issue-26-custom-models`, `fix/issue-45-worker-cleanup`, `docs/issue-14-agent-workflow` or `ci/issue-30-native-artifacts`. Never reset or clean a user's dirty checkout to make a branch.

For a required dependency PR, prefer merging the prerequisite first; if a stacked PR is necessary, name its base dependency, do not imply the dependent work is independently mergeable, and retarget it after the prerequisite lands. Before two contributors edit overlapping files, coordinate ownership and sequence merges; preserve both changes and resolve conflicts explicitly. Never force-push a shared branch without explicit authorization.

## Implement and verify

- Link implementation and tests to the requirement IDs and named acceptance scenarios. Add tests at the layer that owns the behavior; do not postpone lifecycle or failure tests to a later QA issue.
- Keep platform claims tied to exact commands, target, toolchain and result. A compile check is not runtime inference. Browser, emulator/simulator and physical-device evidence are separate. If hardware or credentials are absent, finish independent work and record the precise missing evidence.
- For Flutter TinyASR, review ownership and safe release of model/runtime handles; cancellation and disposal races; bounded admission and PCM backpressure; private native/Web boundaries; offline behavior; checksum and source integrity; truthful nullable metrics; and license, notice and distribution metadata.
- Treat original project code as MIT only where its contributors have the rights to grant it. Preserve upstream and third-party licenses, notices, patches, generated-source provenance, and matching source for every conveyed binary. Review every new package version, model, generated binding and native/Web asset in [the licensing inventory](../THIRD_PARTY_NOTICES.md) and [license FAQ](../LICENSING.md); never assign an unknown BYOM license or imply a proprietary-use exception.
- Never include secrets, user audio or transcripts in logs, issue comments, fixtures or CI artifacts. Do not claim a runtime, model, platform, codec or metric that was not exercised.

## PR, review and merge

The PR describes its objective, issue and requirement IDs, behavior and API changes, acceptance status, exact checks/results, platform evidence, limitations, remaining blockers and manual steps. Use `Fixes #N` only when merging this PR will satisfy every acceptance criterion and close that issue. Use `Refs #N` when work remains, a required test is pending or another PR must land first. A parent tracking issue closes only after its required child work is complete.

Review the full diff against the issue and specifications. Resolve findings, rerun affected checks and inspect actual CI. An agent review or self-review is not a human approval and must not be submitted as one. A PR can merge only when acceptance evidence, required checks, review findings, repository rules and any explicit human gate are satisfied. If a human action remains, keep the issue/PR open, use `status:needs-human`, and provide exact commands, expected observations and the next safe action.

Use [the handoff template](templates/handoff.md) to record a state that another contributor can resume from. On resumption, re-read GitHub state and current code; a handoff is a dated snapshot, not authority to skip verification.

## Dry run against package bootstrap

Issue [#1](https://github.com/mirzawho/flutter_tinyasr/issues/1) lists `API-001`, `PLAT-001` and `SDD-001`, and names #13 as its blocking prerequisite. The reviewer checks that #13 is merged and closed before treating #1 as ready. The issue's scope identifies `pubspec.yaml`, the public entry point and `lib/src/flutter_asr.dart`, shared model/transcribe/language/monitor/audio/error code, private native/Web runtime boundaries, tests and a six-platform example. The exact acceptance and exclusion lists remain in the issue rather than being copied into a competing tracker.

The expected evidence comes from #1 and the [distribution specification](specs/distribution.md): dependency resolution; formatting; analyzer and unit tests; normal Flutter Web and Dart Wasm example builds; `git diff --check`; six platform project files; and explicit statements about which platform builds and runtime/device checks were not run. The review also checks that no constructor language, `downloadFor()`, default model, implicit download or exposed native/JS handle appears. At the 2026-12-28 handoff snapshot, PR #35 had implementation and static review evidence but pub.dev resolution and package-dependent checks remained blocked; the [worked handoff](templates/handoff.md) names the exact next commands. This dry run shows how an agent can locate prerequisites, files, exclusions and evidence from repository content alone. Always refresh the issue and PR before acting on the snapshot.

### Ambiguities found and resolved in the dry run

- The old planning text described desktop and Web as optional. Issue #12 and merged PR #34 are authoritative, so #1 keeps all six platforms in the scaffold and records actual compile/runtime evidence without claiming runtime support.
- The issue's dependency on #13 is a real readiness condition, not a suggestion. The reviewer verifies the specification PR is merged and the issue closed before selecting #1.
- The issue asks for a package scaffold and private seams, not ASR inference. The handoff separates implemented contracts and static review from passing package tests, runtime inference and device evidence.
- The required Flutter commands are explicit in the issue, but no CI workflow existed at this snapshot. Local commands and their actual results must be recorded; a future CI task does not count as evidence for this PR.
