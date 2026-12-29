# Roadmap

The [approved scope and backlog](https://github.com/mirzawho/flutter_tinyasr/issues/12) supersede earlier mobile-first ordering. The [SDK contract](SDK.md) and [versioned specifications](specs/) define intended behavior. This roadmap gives the delivery shape; GitHub Issues remain the task tracker.

## Evidence states

Each platform is first-class. Track evidence independently; a result in one column does not imply another.

| Platform | Planned | Build | Runtime/inference | Emulator/simulator | Browser | Physical device |
| --- | --- | --- | --- | --- | --- | --- |
| Android | Yes | Not verified | Not verified | Not verified | N/A | Not verified |
| iOS | Yes | Simulator debug and unsigned device release built; min iOS 15.0 encoded | iOS Simulator arm64 inference passed on iOS 26.5 | iPhone 17 Pro simulator, iOS 26.5 | N/A | Build only; physical runtime not verified |
| macOS | Yes | Cargo-free universal release consumer built; arm64/x86_64 candidate slices; min macOS 12.0 encoded | Apple Silicon arm64 worker inference passed; x86_64 candidate API inference passed under Rosetta C-API smoke | N/A | N/A | N/A |
| Windows | Yes | Not verified | Not verified | N/A | N/A | Not verified |
| Linux | Yes | Not verified | Not verified | N/A | N/A | Not verified |
| Web | Yes | Not verified | Not verified | N/A | Not verified | N/A |

Build means artifact/link success. Runtime/inference is an executed target-runtime smoke or inference path and is not inferred from build success. Emulator/simulator, browser and physical-device runs are recorded in their own columns and remain distinct.

Minimum OS and toolchain versions, supported CPU architectures, browser capabilities and format limits are intentionally unset until platform-specific proofs establish them. See the [distribution specification](specs/distribution.md).

## Delivery increments

| Increment | Backlog | Outcome |
| --- | --- | --- |
| Contract and workflow foundation | #13, #14 | Versioned capability specs, traceable requirements and issue-to-PR handoff. |
| Package and runtime foundations | #1, #15, #16, #17, #11, #18, #20 | Shared Dart API, pinned upstream baseline, early checks, native and Web workers, browser storage and portable audio contract. |
| First-class platform proofs | #21–#25 | Web asset delivery plus Android, Apple, Windows and Linux runtime packaging and consumer evidence. |
| Models and recognition | #19, #2, #3, #26, #4 | Explicit verified model management, BYOM, file/bytes/PCM transcription and bounded streaming. |
| Diagnostics and reference app | #27, #5, #28, #29 | Truthful capabilities, local logs and monitoring, native measurement adapters, six-platform example. |
| Feature increments | #7–#10 | Tested compressed codecs, TinyLID, optional context/TinyPar and transcript export helpers. These do not defer any platform. |
| Qualification and release preparation | #30–#33, #6 | Reproducible artifacts, clean-consumer/matrix qualification, benchmarks, executable docs and a reviewed candidate. Public publication remains gated. |

## Completion rules

The first release candidate includes all six platforms, explicit verified catalog and custom model handling, file/WAV/PCM/live recognition, safe lifecycle, diagnostics, the reference example, distribution evidence and documentation. Later feature increments remain visible and independently tracked. Build, emulator/simulator, browser, inference and physical-device evidence must be reported separately. Do not attach dates, performance targets or support claims without measured evidence.

See issue #12 for requirement-to-issue mapping, explicit dependency links and the accepted product contract.
