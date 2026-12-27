# flutter_tinyasr

An independent, on-device speech recognition SDK for Flutter, powered by [TinyASR](https://github.com/dkaraush/tinyasr).

> **Status: design and bootstrap.** The snippets below describe the intended public API, not an implemented or published package. No platform support or benchmark is claimed yet.

## Developer experience

```dart
import 'package:flutter_tinyasr/flutter_tinyasr.dart';

final asr = FlutterASR();

final model = await asr.model.download('en-fa');

final result = await asr.transcribe.fromFile(
  'voice.wav',
  model: model,
  language: 'fa',
);

print(result.text);
await asr.dispose();
```

One entry point, four discoverable namespaces: `model`, `transcribe`, `language`, and `monitor`. Models and recognition languages are explicitly selected per operation. Downloading is explicit; inference is offline. No telemetry or UI framework dependency.

## Project scope

- First platforms: Android and iOS, with a real-device validation gate for each.
- Native Rust TinyASR C API through Dart FFI; generated bindings remain private.
- Model discovery, download, local loading, memory lifecycle, file/bytes/PCM transcription, streaming, language identification, timestamps, optional paragraph formatting, and opt-in local resource monitoring.
- A small example Flutter app and reproducible native builds in GitHub Actions. Consumers should not need Rust installed.
- Later: broader codecs, subtitle utilities, desktop and web, subject to separate compatibility tests.

## Project documents

- [Public API and engineering contract](docs/SDK.md)
- [Delivery roadmap](docs/ROADMAP.md)
- [Agent contribution instructions](AGENTS.md)
- [GitHub issues](https://github.com/mirzawho/flutter_tinyasr/issues)

## Upstream and licensing

Independent community project, not an official Telegram or TinyASR SDK. Upstream code and recognition models are GPL-3.0-or-later; distribution of linked applications and models has licensing obligations. See [TinyASR](https://github.com/dkaraush/tinyasr), [upstream package licensing](https://crates.io/crates/tinyasr), and [model card](https://huggingface.co/TelegramMessenger/TinyASR). The proposed SDK license is GPL-3.0-or-later, pending maintainer confirmation; do not distribute native artifacts, model bundles, or publish the package before the licensing and notices gate is satisfied. No third-party model or binary is included in this bootstrap.
