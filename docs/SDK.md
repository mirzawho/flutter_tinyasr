# SDK contract

**Status:** runtime candidate, not a published release. Offline catalog enumeration, verified explicit downloads, BYOM registration, one-shot and live PCM transcription, TinyLID detection and explicit automatic-language selection, context bias, TinyPar formatting, compressed decoding, result export, monitoring and local diagnostics are implemented. Actual execution evidence is recorded for specific macOS arm64, Chrome 159, Linux x86_64, Windows x86_64, Android ARM64 emulator, and iOS ARM64 simulator candidates; this is not six-platform physical-device acceptance. Android 16 KiB page-size device acceptance and iOS physical-device inference remain open. The approved cross-platform scope in [issue #12](https://github.com/mirzawho/flutter_tinyasr/issues/12) governs this document. Detailed behavior is versioned under [docs/specs](specs/README.md).

## Product contract

- One public Flutter package, `flutter_tinyasr`, rooted at `FlutterASR()`.
- Stable namespaces: `model`, `transcribe`, `language` and `monitor`; `runtime.info()` and optional `logs.stream()` expose local diagnostics.
- Android, iOS, macOS, Windows, Linux and Web are all first-release targets.
- Native FFI runs behind a private worker boundary. Web uses modern JS interop and a Web Worker running TinyASR Wasm. Platform-only imports cannot leak into Web code.
- Applications select a typed model and language explicitly for each recognition operation. The constructor has no language argument. There is no `downloadFor()`, implicit download or default model.
- BYOM covers compatible selected files, memory-backed input, Flutter assets and explicitly requested HTTPS sources. A selected external file or asset is never overwritten or deleted.
- Audio and diagnostics stay local. No account, telemetry, audio upload or cloud inference.
- Consumers use normal Flutter platform toolchains and do not install Rust or Cargo.

## One-shot transcription usage

```dart
import 'package:cross_file/cross_file.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';

Future<void> transcribeSelectedWav(String selectedWavPath) async {
  final asr = FlutterASR();
  try {
    final model = await asr.model.download('en-fa');
    final transcript = await asr.transcribe.fromFile(
      XFile.fileSystem(path: selectedWavPath),
      model: model,
      language: 'fa',
    );
    print(transcript.text);
  } finally {
    await asr.dispose();
  }
}
```

`selectedWavPath` comes from the application's native file picker; a browser
picker should pass its `XFile` or bytes through the Web-safe file API. Catalog
enumeration does not contact a server. Download explicitly installs verified
model bytes but does not load them into memory. Recognition uses the selected
installed model and may load it for the operation; it never downloads a missing
model. Recognition evidence is limited to the environments in the matrix
below.

## Namespace index

| Namespace | Implemented public operations | Contract |
| --- | --- | --- |
| `model` | `all`, `get`, `download`, `load`, `loadFromAsset`, explicit HTTPS import, `installed`, `isInstalled`, `warmup`, `unload`, `remove` | [public API](specs/public-api.md), [models](specs/models.md) |
| `transcribe` | `fromFile(XFile)`, native `fromPath`, `fromBytes`, `fromPcm`, live raw PCM `stream` | [public API](specs/public-api.md), [audio and transcription](specs/audio-transcription.md) |
| `language` | list actual language metadata and explicit TinyLID detection | [public API](specs/public-api.md), [models](specs/models.md) |
| `monitor` | opt-in snapshots and streams | [public API](specs/public-api.md), [observability](specs/observability.md) |
| `runtime` | `info()` without hidden initialization | [public API](specs/public-api.md), [distribution](specs/distribution.md) |
| `logs` | opt-in bounded local structured events | [public API](specs/public-api.md), [observability](specs/observability.md) |

The namespace signatures and typed values are implemented. Catalog storage and download tests run on native and Chrome/IndexedDB, including a real pinned VAD artifact smoke. Local macOS arm64 and Chrome evidence covers model lifecycle, one-shot and live transcription, TinyLID, automatic language selection, context and TinyPar. Compressed-format evidence is separately listed in [the format matrix](compressed-audio.md). `runtime.info()` does not initialize a Web worker; native API identity is reported after an explicit model operation. Monitoring snapshots and streams report live SDK lifecycle/timing plus measured Web Wasm memory; native process and selected device measurements have platform-specific nullable availability documented in [observability](specs/observability.md). Monitoring and logs remain local and opt-in. See [Web hosting and package assets](web.md), [model catalog and downloads](model-catalog.md), [test evidence](testing.md) and the platform matrix below.

## Platform and architecture evidence

| Platform | Scope | Build | Runtime/inference | Emulator/simulator | Browser | Physical device |
| --- | --- | --- | --- | --- | --- | --- |
| Android | First release | Open PR #45 head `44d7627` has hosted checks; a refreshed local Issue #51 candidate used app `cf60a1c`, PR #45 head `44d7627`, and main `9290413`. ARM64 debug APK built with Flutter 3.47.9/JDK 17; native ARM64 and x86_64 candidates passed 16 KiB ELF load-alignment inspection. | Public model loading, English transcription, cancellation, unload/reload, selected-file transcription, warmup, removal, and disposal passed on the ARM64 emulator candidate. | Android 16/API 36 `sdk_gphone64` ARM64 emulator; 4 KiB device pages. | N/A | Not verified. A 16 KiB-aligned ELF was inspected, but runtime on a 16 KiB-page device and x86_64 emulator inference remain unverified. |
| iOS | First release | Open PR #46 head `9165c07` remains separate. A refreshed local Issue #51 candidate used app `cf60a1c`, PR #46 head `9165c07`, and main `9290413`; device ARM64 and simulator ARM64 libraries were built with both current patches. The IPA is unsigned and has minimum iOS 15.0. | Public model loading, English transcription, cancellation, unload/reload, selected-file transcription, warmup, removal, and disposal passed on the simulator candidate. | iPhone 17 Pro simulator / iOS 26.5 / arm64. | N/A | Not verified. The unsigned IPA requires maintainer signing before device installation. |
| macOS | First release | Local arm64 candidate built with Xcode 27.3; hosted PR #65 macOS job has not executed a workflow step | Public file, path, encoded-byte and PCM recognition passed with English and Persian inputs; TinyLID, auto recognition, context and TinyPar passed on macOS arm64 | N/A | N/A | Not verified |
| Windows | First release | Windows Server 2022 x86_64 candidate built; 39 C API exports, system DLL dependencies and SHA-256 verified | Windows Server 2022 x86_64 clean consumer passed real inference and lifecycle smoke | N/A | N/A | Not verified |
| Linux | First release | Ubuntu 22.04 x86_64 candidate built; 39 C API exports and `GLIBC_2.34` maximum verified | Ubuntu 22.04 x86_64 clean consumer passed real English inference, cancellation and model lifecycle | N/A | N/A | Not verified |
| Web | First release | Clean-consumer JavaScript and Dart Wasm release builds at `/` and `/nested/`; pinned TinyASR Wasm | Public model lifecycle and public English/Persian transcription passed; Issue #8 language smoke is run in Chrome on Dart JS and Dart Wasm | N/A | Chrome 159 on macOS arm64, Dart JS and Dart Wasm | N/A |

Build means artifact/link success. Runtime/inference is executed target code, not inferred from a build. Emulator/simulator, browser and physical-device runs are reported separately.

These are separate evidence states, not platform deferrals. Windows evidence covers Server 2022 build 20348 x86_64 only; the Windows client minimum and ARM64 remain unverified. Minimum OS/toolchain versions, CPU architectures and browser capabilities are established by the relevant platform proofs. Normal Flutter web and Dart Wasm execution are distinct checks from TinyASR's Wasm runtime. See [distribution](specs/distribution.md).

The listed candidate and browser results apply only to their exact host, toolchain, architecture, runtime and fixture. Open PR and local candidate evidence is not merged release evidence. The Issue #51 emulator/simulator report and exact APK/IPA identities are recorded in [the maintainer handoff](https://github.com/mirzawho/flutter_tinyasr/issues/51#issuecomment-8237726259). No physical-device acceptance is claimed; see [public transcription validation](testing.md#public-transcription-validation-issue-3), [the clean-consumer Web smoke](testing.md#clean-web-package-consumer-issue-21), [Android candidate](https://github.com/mirzawho/flutter_tinyasr/pull/45), [Apple candidate](https://github.com/mirzawho/flutter_tinyasr/pull/46) and [Web model lifecycle validation](testing.md#native-model-lifecycle-validation).

## Requirements and implementation map

The stable requirements `API-001`, `PLAT-001`, `MODEL-001`, `BYOM-001`, `SDD-001`, `RUNTIME-001`, `NATIVE-001`, `WEB-001` through `WEB-003`, `AUDIO-001` and `AUDIO-002`, `TRANS-001`, `LIVE-001`, `LANG-001`, `FMT-001`, `RESULT-001`, `MON-001`, `MON-002`, `CAP-001`, `LOG-001`, `EXAMPLE-001`, `BUILD-001`, `QA-001`, `PERF-001`, `DOC-001` and `RELEASE-001` are indexed in issue #12. Each detailed spec links requirements to implementing issues and subordinate scenarios.

## Release and licensing boundaries

No public package release, native/model artifact distribution or pub.dev upload until pinned inputs, reproducibility, upstream notices and corresponding source, license compatibility and release authorization are satisfied. Mobile runtime candidates do not yet have an attached matching Corresponding Source bundle; Issue #30 owns that packaging gap. MIT covers original project-owned material only; TinyASR-derived components and models keep their GPL terms and applicable permissions. See [licensing](../LICENSING.md) and [distribution](specs/distribution.md).
