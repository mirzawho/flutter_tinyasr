## Objective and links

- Issue: `Fixes #N` only if this PR satisfies every acceptance criterion; otherwise `Refs #N`.
- Requirement IDs and scenarios:
- Short objective:

## Scope and implementation

- Delivered behavior and affected components:
- Public API or specification changes (or None):
- Ownership, cancellation, disposal and concurrency decisions:
- Explicit exclusions:

## Acceptance status

For every issue criterion, mark **implemented**, **verified**, **blocked** or **not applicable** and link evidence. Implementation is not verification.

- [ ] Criterion — status and evidence
- [ ] Criterion — status and evidence

## Checks and platform evidence

| Exact command / check | Target and toolchain | Result, exit code and evidence link |
| --- | --- | --- |
|  |  |  |

Separate build, runtime/inference, browser, emulator/simulator and physical-device evidence. Write `not run` or `blocked` when applicable. Include exact manual steps and expected observations for any remaining check.

## Release and publication authorization

- State: not requested / preparation only / pending explicit authorization / authorized (select one).
- Evidence or maintainer decision link, when authorization is required:
- Do not describe release preparation, a passing build or merge eligibility as publication authorization.

## Flutter TinyASR review

- [ ] Model/runtime handles remain instance-owned and are not freed while in use.
- [ ] Cancellation, disposal and stream backpressure follow the owning specification.
- [ ] Shared/Web imports do not leak `dart:io`, `dart:ffi` or browser-only types.
- [ ] Audio, transcripts, credentials and metrics remain local; logs are redacted and bounded.
- [ ] Capability and monitoring values are evidence-based; unsupported values remain unavailable.
- [ ] Source pins, checksums, notices, license and distribution claims match the change.
- [ ] No generated model or unintended native/build output is included.

## Review and handoff

- Review pass: independent agent / self-review (choose one; neither implies human approval).
- Findings and fixes:
- CI state and required repository checks:
- Remaining blockers and exact required action:
- Next safe action or manual handoff:
