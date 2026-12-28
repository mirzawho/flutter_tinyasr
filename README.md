# flutter_tinyasr

An independent, on-device speech recognition SDK for Flutter, powered by [TinyASR](https://github.com/dkaraush/tinyasr).

> **Status: API bootstrap.** The package exports the typed API and reports runtime availability, but inference and model operations are not implemented. Platform runtime and device verification remain pending.

## Developer experience

The planned API has one entry point and four namespaces. Choose a typed recognizer model and a language for every recognition operation. A model download is always explicit; recognition and diagnostics remain on device.

```dart
import 'package:cross_file/cross_file.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';

final asr = FlutterASR();
final model = await asr.model.download('en-fa');
final result = await asr.transcribe.fromFile(
  XFile('voice.wav'),
  model: model,
  language: 'fa',
);

print(result.text);
await asr.dispose();
```

Recognition methods are part of the bootstrap API, but currently fail with `AsrExceptionCode.runtimeUnavailable`. The sketch shows the intended flow; it does not claim that inference or model downloads work.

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
