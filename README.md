# flutter_tinyasr

An independent, on-device speech recognition SDK for Flutter, powered by [TinyASR](https://github.com/dkaraush/tinyasr).

> **Status: runtime candidate.** Explicit bring-your-own model load, warmup, unload and removal work on the native and Web lifecycle backends. Catalog downloads and public transcription are still unimplemented. Runtime evidence includes macOS arm64, Linux Ubuntu 22.04 x86_64, Windows Server 2022 x86_64 and Chrome on macOS; Android and iOS runtime/device evidence remains separate and incomplete. Windows client minimum and ARM64 remain unverified.

## Developer experience

The API has one entry point and four namespaces. Choose an explicit model source; model load never downloads implicitly. Public recognition and diagnostics remain on device.

```dart
import 'package:cross_file/cross_file.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';

final asr = FlutterASR();
final model = await asr.model.loadFromAsset(
  'models/en-fa.tzf',
  vadAssetKey: 'models/silero_vad.onnx',
);

print(model.languages);
await asr.model.unload(model);
await asr.model.remove(model.id);
await asr.dispose();
```

`model.loadFromAsset`, `load`, `get`, `installed`, `isInstalled`, `warmup`, `unload` and `remove` implement the current model lifecycle. `model.all`, catalog downloads and public transcription still return `AsrExceptionCode.runtimeUnavailable`; the transcription sketch remains planned until its task delivers.

## Platform scope

All six platforms are first-release targets: Android, iOS, macOS, Windows, Linux and Web. Platform support will be claimed only as separate build, runtime, emulator/simulator, browser and physical-device evidence is recorded. Minimum OS versions and extra CPU architectures remain open until the corresponding platform proofs establish them.

## Product boundaries

- One public package with `FlutterASR()` and `model`, `transcribe`, `language` and `monitor` namespaces.
- Explicit model and per-operation language selection. No default recognizer or implicit model download.
- Compatible bring-your-own models from selected files, memory, Flutter assets and explicitly requested HTTPS sources.
- File, encoded-byte, raw PCM and streaming transcription; local runtime capability, monitoring and structured diagnostics.
- Private native FFI and Web Worker/Wasm execution boundaries. Applications do not manage Rust, pointers, workers or native sessions.
- No audio, transcripts or metrics uploaded to a service; no mandatory recorder or telemetry dependency.

## Project documents

- [SDK contract](docs/SDK.md)
- [Versioned capability specifications](docs/specs/README.md)
- [Delivery roadmap](docs/ROADMAP.md)
- [Agent contribution instructions](AGENTS.md)
- [Contribution, review and handoff workflow](docs/contributing.md)
- [GitHub backlog and approved scope](https://github.com/mirzawho/flutter_tinyasr/issues/12)

## Upstream and licensing

This is an independent community project, not an official Telegram or TinyASR SDK. The approved upstream baseline and its license obligations are recorded in the roadmap issue and distribution specification. The proposed SDK license is GPL-3.0-or-later pending maintainer confirmation. Issue #21 carries a pinned TinyASR Web runtime candidate for package-consumption review, with its upstream license and source identity; this does not authorize publication or release distribution. No third-party model bundle is included. Keep runtime/model artifact distribution gated on the license, notices, corresponding-source and maintainer release checks.
