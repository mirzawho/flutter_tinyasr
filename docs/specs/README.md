# Specification index and traceability

**Status:** design contract, not implementation evidence.

This index connects the stable requirements in [roadmap issue #12](https://github.com/mirzawho/flutter_tinyasr/issues/12) to the six versioned capability specs, executable issues and acceptance scenarios. Requirement and scenario references are stable review points; implementation issues own test names and platform-specific evidence.

| Requirement | Specification | Implementing issues | Acceptance scenarios |
| --- | --- | --- | --- |
| SDD-001 | [Public API](public-api.md), this index | #13, #14, #1, #16 | SDD-01–SDD-03 |
| AGENT-001 | [AGENTS.md](../../AGENTS.md), this index | #14, #16 | AGENT-01 |
| API-001 | [Public API](public-api.md) | #13, #1, #3, #4, #8, #29, #33 | API-01–API-12 |
| PLAT-001 | [Distribution](distribution.md), [public API](public-api.md) | #13, #1, #11, #17, #20–#25, #2, #3, #7, #29–#31, #33, #6 | PLAT-01–PLAT-12 |
| RUNTIME-001 | [Runtime](runtime.md) | #13, #17, #11, #19 | RT-01–RT-09 |
| NATIVE-001 | [Runtime](runtime.md), [distribution](distribution.md) | #15, #17, #22–#25, #30 | RT-10, PLAT-02–PLAT-06 |
| WEB-001 | [Runtime](runtime.md), [distribution](distribution.md) | #11 | RT-11–RT-12, PLAT-07–PLAT-08 |
| WEB-002 | [Models](models.md), [distribution](distribution.md) | #18 | MOD-09, PLAT-11 |
| WEB-003 | [Distribution](distribution.md) | #21 | PLAT-07, PLAT-10, PLAT-12 |
| MODEL-001 | [Models](models.md), [runtime](runtime.md) | #13, #15, #18, #19 | MOD-01, MOD-06, MOD-10–MOD-12 |
| MODEL-002 | [Models](models.md) | #2, #26 | MOD-01–MOD-06, MOD-13 |
| BYOM-001 | [Models](models.md), [public API](public-api.md) | #13, #18, #26, #29, #33 | MOD-07–MOD-09, MOD-13, API-04–API-05 |
| AUDIO-001 | [Audio and transcription](audio-transcription.md) | #20, #3, #4 | AUD-01–AUD-07, AUD-08–AUD-13 |
| AUDIO-002 | [Audio and transcription](audio-transcription.md) | #7 | AUD-14 |
| TRANS-001 | [Audio and transcription](audio-transcription.md), [public API](public-api.md) | #3, #10 | AUD-01–AUD-07, RES-01–RES-03 |
| LIVE-001 | [Audio and transcription](audio-transcription.md), [runtime](runtime.md) | #4, #9 | AUD-08–AUD-13 |
| LANG-001 | [Models](models.md), [public API](public-api.md) | #8 | MOD-10–MOD-11, API-12 |
| FMT-001 | [Models](models.md), [audio and transcription](audio-transcription.md) | #9 | MOD-12, FMT-01–FMT-02 |
| RESULT-001 | [Audio and transcription](audio-transcription.md) | #10 | RES-01–RES-03 |
| MON-001 | [Observability](observability.md) | #5, #29, #32 | OBS-04, OBS-07–OBS-08, OBS-11 |
| MON-002 | [Observability](observability.md) | #28 | OBS-05–OBS-06 |
| CAP-001 | [Observability](observability.md), [public API](public-api.md) | #27 | OBS-01–OBS-03, API-10 |
| LOG-001 | [Observability](observability.md) | #27 | OBS-08–OBS-10 |
| EXAMPLE-001 | [Distribution](distribution.md), [roadmap](../ROADMAP.md) | #29 | PLAT-15 |
| BUILD-001 | [Distribution](distribution.md) | #15, #16, #21–#25, #30, #6 | PLAT-02–PLAT-03, PLAT-10, PLAT-13 |
| QA-001 | [Distribution](distribution.md) | #31 | PLAT-09–PLAT-12 |
| PERF-001 | [Observability](observability.md) | #32 | OBS-11 |
| DOC-001 | [Distribution](distribution.md) | #33, #6 | PLAT-16 |
| RELEASE-001 | [Distribution](distribution.md) | #6 | PLAT-13–PLAT-14 |

## Acceptance checks for the specification workflow

- **SDD-01:** every stable requirement above identifies an owning issue and acceptance scenario; no requirement is orphaned.
- **SDD-02:** code examples in the contract are labeled planned until an implementation issue delivers and verifies them.
- **SDD-03:** internal Markdown links resolve and each spec carries a version marker.
- **AGENT-01:** the issue/PR handoff records accepted behavior, exact checks/evidence, unsupported cases, reviewer findings and remaining human steps.

## Change rule

Implementations link back to these requirement IDs in their issue/PR and tests. A signature, lifecycle or support-matrix change requires editing the owning spec and documenting the reason in the owning issue/PR before treating the new behavior as accepted.
