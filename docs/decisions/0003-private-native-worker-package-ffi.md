# ADR 0003: Private native worker and package_ffi host proof

- **Status:** accepted for local macOS arm64 development; not a release authorization.
- **Date:** 2026-12-28
- **Requirements:** `NATIVE-001`, `RUNTIME-001`, `PLAT-001`
- **Issue:** [#17](https://github.com/mirzawho/flutter_tinyasr/issues/17)

## Decision

Generate the private Dart declarations with `ffigen` 20.1.1 from `tinyasr.h` and `tinylid.h` at the pinned upstream commit. The generated library has the explicit asset ID `package:flutter_tinyasr/tinyasr`. C `size_t` is generated as `ffi.Size`; opaque model, file and session types remain opaque. The binding script validates the upstream commit, all 15 locked source checksums and the patch inventory before staging the two headers temporarily. The headers are not vendored.

Use Flutter's `code_assets` build hook with a bundled dynamic library for the first host proof. The hook includes only a macOS arm64 candidate, requires a valid SHA-256 sidecar, and lets Flutter rewrite the install name while bundling. Other targets emit no TinyASR asset until they have their own artifact recipe. The local candidate lives in the gitignored `native/artifacts/` directory.

One worker isolate owns the FFI pointers, models and file handles. The parent sees only owner-bound integer model identities. The worker admits one request at a time and rejects another call instead of buffering it. It copies each borrowed JSON result before another C API call. PCM is transferred as typed data and copied into worker-owned native memory for each 4,000-sample push, then freed after that call returns. Cancellation is checked between native calls; disposal cancels active work, waits for it to settle, then frees models and exits. Model unload during its active operation fails with `modelInUse`.

`runtime.info()` lazily starts the worker and checks the actual C API version before reporting availability. A missing artifact or symbol and an incompatible version produce an unavailable status. At the time of this ADR, the public model and transcription namespaces still reported unavailable; issue #19 later exposed the model lifecycle and issue #3 added one-shot transcription without introducing a public handle API.

## Upstream patch

The exact pinned source failed its ARM64 debug kernel test because `o0 = (...) * stride - c0` could underflow before the output-panel start was added. The local patch moves `j0 - c0` into the later checked offset, preserving the documented destination address and preventing the debug underflow. The patch is at [`native/upstream/patches/0001-mmla-output-offset-debug-underflow.patch`](../../native/upstream/patches/0001-mmla-output-offset-debug-underflow.patch), SHA-256 `4352b7d93293ee5aeb52fa55c947bad56bb2c0304e2607f366c4e81c067a9753`. The recipe applies it only after validating a fresh pinned checkout, then runs the upstream tests.

## Host evidence

The tested host was macOS arm64, Flutter 3.47.9 / Dart 3.13.7, Rust/Cargo 1.98.1, Xcode 27.3 and Apple clang 21.0.0. `scripts/build_macos_candidate.sh` validated upstream commit `39021c5372df3d311c9968583c60331e03ab097b`, applied the recorded patch, passed 32 Rust unit tests and 2 doc tests, built the release static library and wrapped it as a bundled dylib. The local candidate was 2,463,856 bytes with SHA-256 `ef445056b900a75ac71da48bbdaa618ee73e87a62049e69f9b1daa311497a097`. Flutter's first attempt exposed insufficient Mach-O install-name header padding; the recipe now includes `-headerpad_max_install_names`, and Flutter then bundled the candidate successfully.

The fixture provisioner extracts the recognizer and Silero VAD from that exact upstream Git tree and verifies the compressed and decompressed hashes before use:

| Asset | Compressed SHA-256 | Decompressed SHA-256 |
| --- | --- | --- |
| `en-fa.tzf.gz` / `recognizer.tzf` | `026ec5da9f9eede7619f2c18e1fe2766a389dd6368f998572d2edc7cb9e36411` | `35464d05b0f542c898a1194fb7d5abcb99f2743760abcf4dc48934e08a0583c8` |
| `silero_vad.onnx.gz` / `silero_vad.onnx` | `4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13` | `f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31` |

The speech fixture is `fleurs_en_test_3529855487992513201.wav`, SHA-256 `b15246f0a22a7de701f6a6abd331edc7817ddd8795f3911af5e1c1d51cc77784`. It is a short 16 kHz mono PCM16 English sample from [Google FLEURS](https://huggingface.co/datasets/google/fleurs), fetched through the [pinned fixture manifest](https://huggingface.co/datasets/podscripter-project/test-fixtures/blob/6e1c1eced6e68bb35b1f1d89c56478229201a2f7/README.md), which records CC-BY 4.0. The models and WAV stay outside the repository.

The opt-in worker smoke test passed real English recognition, two load/unload cycles, foreign-handle rejection, invalid model/language errors, pre-start and in-flight cancellation, busy-model rejection, responsiveness ticks, and dispose during active work. The same test ran under `leaks --atExit` and exited 0 without leak findings. `flutter analyze` reported no issues; regular `flutter test` passed 11 tests and skipped the opt-in native test when no fixture path was set. The explicit native smoke test passed separately.

`scripts/test_clean_macos_consumer.py` created a temporary Flutter macOS app and loaded API 10 through a path dependency with Cargo absent from the child process `PATH`; the consumer test passed. Temporary negative-path consumers also verified that a missing artifact reports unavailable, a stub API 9 reports incompatibility with version 9, and a library missing `tinyasr_load_file` maps to `runtimeUnavailable`. Those stubs tested error handling only and are not runtime/inference evidence.

## Limits

This evidence is a local candidate proof on one macOS arm64 host. It does not establish a published package, release artifact, signed build, minimum macOS version, iOS or Android device/simulator behavior, Windows/Linux packaging, or support for other macOS architectures. No model or runtime binary is committed or redistributed. At the time of this experiment, the SDK's proposed GPL-3.0-or-later license and upstream/model notice requirements remained release gates. The maintainer's component-scoped decision and current status are recorded in [ADR 0004](0004-component-scoped-licensing.md); target-specific source and notice requirements remain release gates.

## Android candidate update (Issue #22)

The package hook now selects checksum-verified Android arm64-v8a and x86_64 candidates built by `scripts/build_android_candidate.sh`. They target Android API 24, use NDK 28.2.13676358 and Rust/Cargo 1.98.1, and retain the `tinyasr_*` C exports. See the [Issue #22 evidence](../testing.md#android-arm64-and-x86_64-candidate-issue-22) for upstream identity, checksums, ELF/ZIP alignment and ARM64 emulator smoke results. That emulator reported 4 KiB pages; physical-device, x86_64 runtime and 16 KiB runtime acceptance remain open. The Android examples are candidate evidence and do not authorize a release.
