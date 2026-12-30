# SDK contract

**Status:** runtime candidate. Offline model catalog enumeration, verified explicit catalog downloads and BYOM model lifecycle operations are implemented. One-shot and live PCM recognition use the pinned TinyASR runtime on local macOS arm64 and Chrome 159 on macOS arm64, with both Dart JavaScript and Dart Wasm backends. Issue #8 adds explicit TinyLID detection and per-operation `language: 'auto'` selection on those same tested backends. Runtime evidence is recorded separately from all-platform claims. Monitoring snapshots and bounded local structured diagnostics are implemented; unavailable device-level measurements remain null. The approved cross-platform scope in [issue #12](https://github.com/mirzawho/flutter_tinyasr/issues/12) governs this document. Detailed behavior is versioned under [docs/specs](specs/README.md).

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

final asr = FlutterASR();
final model = await asr.model.download('en-fa');
final transcript = await asr.transcribe.fromFile(
  XFile('voice.wav'),
  model: model,
  language: 'fa',
);
await asr.dispose();
```

Catalog enumeration, explicit download, one-shot recognition and live PCM streaming are implemented. Models remain explicitly selected, and model download does not warm or load the model implicitly. Recognition evidence is limited to the environments in the platform matrix below.

## Namespace index

| Namespace | Planned operations | Contract |
| --- | --- | --- |
| `model` | `all`, `get`, `download`, `load`, `loadFromAsset`, explicit HTTPS import, `installed`, `isInstalled`, `warmup`, `unload`, `remove` | [public API](specs/public-api.md), [models](specs/models.md) |
| `transcribe` | `fromFile(XFile)`, native `fromPath`, `fromBytes`, `fromPcm`, live raw PCM `stream` | [public API](specs/public-api.md), [audio and transcription](specs/audio-transcription.md) |
| `language` | list actual language metadata and explicit TinyLID detection | [public API](specs/public-api.md), [models](specs/models.md) |
| `monitor` | opt-in snapshots and streams | [public API](specs/public-api.md), [observability](specs/observability.md) |
| `runtime` | `info()` without hidden initialization | [public API](specs/public-api.md), [distribution](specs/distribution.md) |
| `logs` | opt-in bounded local structured events | [public API](specs/public-api.md), [observability](specs/observability.md) |

The namespace signatures and typed values are implemented. The native and Web model stores support offline catalog lookup, explicit verified catalog downloads, BYOM registration, ownership checks, warmup, unload and removal. Catalog storage and download tests run on native and Chrome/IndexedDB, with a real pinned VAD artifact smoke; public runtime support is still tracked per platform. Local macOS arm64 and Chrome evidence covers model lifecycle, one-shot and live transcription, and Issue #8 language identification. Issue #21 packages the pinned Web worker/Wasm assets; Issue #19 wires them into the public Web model namespace. `runtime.info()` does not initialize a worker; native API identity is reported after an explicit model operation. Monitoring snapshots and streams report live SDK lifecycle/timing plus measured Web Wasm memory; native process and selected device measurements are implemented with platform-specific nullable availability documented in [observability](specs/observability.md). Monitoring and logs remain local and opt-in. See [Web hosting and package assets](web.md), [model catalog and downloads](model-catalog.md), [testing evidence](testing.md) and the platform matrix below.

## Platform and architecture evidence

| Platform | Scope | Build | Runtime/inference | Emulator/simulator | Browser | Physical device |
| --- | --- | --- | --- | --- | --- | --- |
| Android | First release | Local debug APK built with Flutter 3.47.9 and JDK 17 | Not verified | Not verified | N/A | Not verified |
| iOS | First release | Local iOS Simulator debug app built with Flutter 3.47.9 and Xcode 27.3 | Not verified | Metrics-only snapshot run in iPhone 17 Pro Simulator on iOS 26.5; no native inference | N/A | Not verified |
| macOS | First release | Local arm64 candidate built | Public file, path, encoded-byte and PCM recognition passed with English and Persian inputs; Issue #8 TinyLID detection and auto recognition passed when the language smoke was enabled | N/A | N/A | Not verified |
| Windows | First release | Windows Server 2022 x86_64 candidate built; 39 C API exports, system DLL dependencies and SHA-256 verified | Windows Server 2022 x86_64 clean consumer passed real inference and lifecycle smoke | N/A | N/A | Not verified |
| Linux | First release | Ubuntu 22.04 x86_64 candidate built; 39 C API exports and `GLIBC_2.34` maximum verified | Ubuntu 22.04 x86_64 clean consumer passed real English inference, cancellation and model lifecycle | N/A | N/A | Not verified |
| Web | First release | Clean-consumer JavaScript and Dart Wasm release builds at `/` and `/nested/`; pinned TinyASR Wasm | Public model lifecycle and public English/Persian transcription passed; Issue #8 language smoke is run in Chrome on Dart JS and Dart Wasm | N/A | Chrome 159 on macOS arm64, Dart JS and Dart Wasm | N/A |

Build means artifact/link success. Runtime/inference is executed target code, not inferred from a build. Emulator/simulator, browser and physical-device runs are reported separately.

These are separate evidence states, not platform deferrals. Windows evidence covers Server 2022 build 20348 x86_64 only; the Windows client minimum and ARM64 remain unverified. Minimum OS/toolchain versions, CPU architectures and browser capabilities are established by the relevant platform proofs. Normal Flutter web and Dart Wasm execution are distinct checks from TinyASR's Wasm runtime. See [distribution](specs/distribution.md).

The macOS and Web rows are candidate evidence for one native host and one Chrome/macOS environment. They do not qualify other native platforms, Safari/Firefox, another OS/CPU architecture, mobile devices, or a release artifact; see [public transcription validation](testing.md#public-transcription-validation-issue-3), [the clean-consumer Web smoke](testing.md#clean-web-package-consumer-issue-21) and [Web model lifecycle validation](testing.md#native-model-lifecycle-validation).

## Requirements and implementation map

The stable requirements `API-001`, `PLAT-001`, `MODEL-001`, `BYOM-001`, `SDD-001`, `RUNTIME-001`, `NATIVE-001`, `WEB-001` through `WEB-003`, `AUDIO-001` and `AUDIO-002`, `TRANS-001`, `LIVE-001`, `LANG-001`, `FMT-001`, `RESULT-001`, `MON-001`, `MON-002`, `CAP-001`, `LOG-001`, `EXAMPLE-001`, `BUILD-001`, `QA-001`, `PERF-001`, `DOC-001` and `RELEASE-001` are indexed in issue #12. Each detailed spec links requirements to implementing issues and subordinate scenarios.

## Release and licensing boundaries

No public package release, native/model artifact distribution or pub.dev upload until pinned inputs, reproducibility, upstream notices and corresponding source, license compatibility and release authorization are satisfied. MIT covers original project-owned material only; TinyASR-derived components and models keep their GPL terms and applicable permissions. See [licensing](../LICENSING.md) and [distribution](specs/distribution.md).
