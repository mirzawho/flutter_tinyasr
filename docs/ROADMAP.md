# Roadmap

The [approved scope and backlog](https://github.com/mirzawho/flutter_tinyasr/issues/12) supersede earlier mobile-first ordering. The [SDK contract](SDK.md) and [versioned specifications](specs/) define intended behavior. This roadmap gives the delivery shape; GitHub Issues remain the task tracker.

## Evidence states

Each platform is first-class. Track evidence independently; a result in one column does not imply another.

| Platform | Planned | Build | Runtime/inference | Emulator/simulator | Browser | Physical device |
| --- | --- | --- | --- | --- | --- | --- |
| Android | Yes | Open PR #45 head `44d7627` has hosted checks. Refreshed local Issue #51 candidate used app `cf60a1c`, PR #45 head `44d7627`, and main `9290413`; ARM64 debug APK plus ARM64/x86_64 native candidates were built, and both native ELFs passed 16 KiB load-alignment inspection. | Public model loading, English transcription, cancellation, reload, selected-file transcription, warmup, removal and disposal passed on an ARM64 emulator. | Android 16/API 36 `sdk_gphone64` ARM64 emulator, 4 KiB pages | N/A | Not verified; a 16 KiB-aligned ELF was inspected but runtime on 16 KiB pages and x86_64 emulator inference remain open |
| iOS | Yes | Open PR #46 head `9165c07` remains separate. Refreshed local Issue #51 candidate used app `cf60a1c`, PR #46 head `9165c07`, and main `9290413`; device ARM64 and simulator ARM64 runtimes were built with both current patches; the IPA is unsigned. | Public model loading, English transcription, cancellation, reload, selected-file transcription, warmup, removal and disposal passed on the simulator. | iPhone 17 Pro simulator / iOS 26.5 / arm64 | N/A | Not verified; the unsigned IPA needs maintainer signing before device acceptance |
| macOS | Yes | Local arm64 candidate built with Xcode 27.3; open PR #65 hosted runner attempt did not execute a workflow step | Local candidate passed native worker/inference and clean-consumer checks on macOS arm64 | N/A | N/A | Not verified |
| Windows | Yes | Server 2022 x86_64 candidate built; 39 C API exports and system DLL dependencies verified | Server 2022 x86_64 clean consumer passed real inference and lifecycle smoke | N/A | N/A | Not verified |
| Linux | Yes | Ubuntu 22.04 x86_64 candidate built; 39 C API exports and `GLIBC_2.34` maximum verified | Ubuntu 22.04 x86_64 clean consumer passed real English inference, cancellation and model lifecycle | N/A | N/A | Not verified |
| Web | Yes | Clean consumer JavaScript and Dart Wasm builds at `/` and `/nested/`; candidate artifact/source inventory checked | Public model lifecycle and English/Persian one-shot/live inference passed; TinyLID, automatic selection, context, TinyPar and compressed format smoke passed | N/A | Chrome 159 on macOS arm64, Dart JavaScript and Dart Wasm | N/A |

Build means artifact/link success. Runtime/inference is an executed target-runtime smoke or inference path and is not inferred from build success. Emulator/simulator, browser and physical-device runs are recorded in their own columns and remain distinct.

The recorded Linux evidence applies to Ubuntu 22.04 x86_64 and does not qualify another distribution or architecture. Windows evidence applies only to Server 2022 build 20348 x86_64; it does not establish a Windows client minimum or ARM64 support. Android and Apple candidates are open PR evidence and are not merged release evidence. No physical-device result is claimed. Minimum support versions, other native architectures, browser capabilities and format limits remain unset until their platform-specific proofs establish them. See the [distribution specification](specs/distribution.md), [Android candidate PR](https://github.com/mirzawho/flutter_tinyasr/pull/45), [Apple candidate PR](https://github.com/mirzawho/flutter_tinyasr/pull/46), and [macOS pipeline PR](https://github.com/mirzawho/flutter_tinyasr/pull/65).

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

Component licensing is in place: MIT for original project-owned files, preserved GPL-3.0-or-later terms and applicable permissions for TinyASR-derived code/artifacts/models, and preserved third-party notices. The Web runtime carries a versioned corresponding-source bundle and the package license assets. Native release payloads, complete consumer source, model attribution, and target-specific distribution terms remain gates for #30, #33 and #6. See [LICENSING.md](../LICENSING.md), [the third-party inventory](../THIRD_PARTY_NOTICES.md), and [ADR 0004](decisions/0004-component-scoped-licensing.md).

See issue #12 for requirement-to-issue mapping, explicit dependency links and the accepted product contract.
