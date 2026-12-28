# SDK contract

**Status:** API bootstrap. The package defines the shared typed surface and reports runtime availability, but model, recognition and diagnostics operations are not implemented. No platform runtime support is claimed. The approved cross-platform scope in [issue #12](https://github.com/mirzawho/flutter_tinyasr/issues/12) governs this document. Detailed behavior is versioned under [docs/specs](specs/README.md).

## Product contract

- One public Flutter package, `flutter_tinyasr`, rooted at `FlutterASR()`.
- Stable namespaces: `model`, `transcribe`, `language` and `monitor`; `runtime.info()` and optional `logs.stream()` expose local diagnostics.
- Android, iOS, macOS, Windows, Linux and Web are all first-release targets.
- Native FFI runs behind a private worker boundary. Web uses modern JS interop and a Web Worker running TinyASR Wasm. Platform-only imports cannot leak into Web code.
- Applications select a typed model and language explicitly for each recognition operation. The constructor has no language argument. There is no `downloadFor()`, implicit download or default model.
- BYOM covers compatible selected files, memory-backed input, Flutter assets and explicitly requested HTTPS sources. A selected external file or asset is never overwritten or deleted.
- Audio and diagnostics stay local. No account, telemetry, audio upload or cloud inference.
- Consumers use normal Flutter platform toolchains and do not install Rust or Cargo.

## Planned usage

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

The snippet compiles against the bootstrap API, but the model and recognition operations currently fail with `runtimeUnavailable`. It is not evidence of inference or platform support.

## Namespace index

| Namespace | Planned operations | Contract |
| --- | --- | --- |
| `model` | `all`, `get`, `download`, `load`, `loadFromAsset`, explicit HTTPS import, `installed`, `isInstalled`, `warmup`, `unload`, `remove` | [public API](specs/public-api.md), [models](specs/models.md) |
| `transcribe` | `fromFile(XFile)`, native `fromPath`, `fromBytes`, `fromPcm`, raw PCM `stream` | [public API](specs/public-api.md), [audio and transcription](specs/audio-transcription.md) |
| `language` | list actual language metadata and explicit TinyLID detection | [public API](specs/public-api.md), [models](specs/models.md) |
| `monitor` | opt-in snapshots and streams | [public API](specs/public-api.md), [observability](specs/observability.md) |
| `runtime` | `info()` without hidden initialization | [public API](specs/public-api.md), [distribution](specs/distribution.md) |
| `logs` | opt-in bounded local structured events | [public API](specs/public-api.md), [observability](specs/observability.md) |

The namespace signatures and typed values are implemented. The private native worker and API-version probe, a local macOS arm64 host candidate, and a pinned Web Worker/Wasm candidate have local execution evidence. Issue #21's candidate packages explicit assets and passes clean-consumer hosting checks; this private smoke does not make the public Web model or transcription APIs available. See [Web hosting and package assets](web.md), [testing evidence](testing.md) and the platform matrix below.

## Platform and architecture evidence

| Platform | Scope | Build | Runtime/inference | Emulator/simulator | Browser | Physical device |
| --- | --- | --- | --- | --- | --- | --- |
| Android | First release | Not verified | Not verified | Not verified | N/A | Not verified |
| iOS | First release | Not verified | Not verified | Not verified | N/A | Not verified |
| macOS | First release | Not verified | Not verified | N/A | N/A | Not verified |
| Windows | First release | Not verified | Not verified | N/A | N/A | Not verified |
| Linux | First release | Not verified | Not verified | N/A | N/A | Not verified |
| Web | First release | Clean-consumer JavaScript and Dart Wasm release builds at `/` and `/nested/`; pinned TinyASR Wasm | Packaged private worker recognized the FLEURS fixture | N/A | Chrome 159 on macOS arm64, Dart JS and Dart Wasm | N/A |

Build means artifact/link success. Runtime/inference is executed target code, not inferred from a build. Emulator/simulator, browser and physical-device runs are reported separately.

These are separate evidence states, not platform deferrals. Minimum OS/toolchain versions, CPU architectures and browser capabilities are established by the relevant platform proofs. Normal Flutter web and Dart Wasm execution are distinct checks from TinyASR's Wasm runtime. See [distribution](specs/distribution.md).

The Web row is candidate evidence for one Chrome/macOS environment. It does not qualify packaged assets, subpath deployment, Safari/Firefox, another OS/CPU architecture, a consumer app or a release artifact; see [the Web smoke handoff](testing.md#web-worker-and-wasm-candidate-smoke).

## Requirements and implementation map

The stable requirements `API-001`, `PLAT-001`, `MODEL-001`, `BYOM-001`, `SDD-001`, `RUNTIME-001`, `NATIVE-001`, `WEB-001` through `WEB-003`, `AUDIO-001` and `AUDIO-002`, `TRANS-001`, `LIVE-001`, `LANG-001`, `FMT-001`, `RESULT-001`, `MON-001`, `MON-002`, `CAP-001`, `LOG-001`, `EXAMPLE-001`, `BUILD-001`, `QA-001`, `PERF-001`, `DOC-001` and `RELEASE-001` are indexed in issue #12. Each detailed spec links requirements to implementing issues and subordinate scenarios.

## Release and licensing boundaries

No public package release, native/model artifact distribution or pub.dev upload until pinned inputs, reproducibility, upstream notices and corresponding source, license compatibility and release authorization are satisfied. The proposed SDK license is GPL-3.0-or-later pending maintainer confirmation. See [distribution](specs/distribution.md).
