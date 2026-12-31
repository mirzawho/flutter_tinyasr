# flutter_tinyasr

An independent Flutter SDK for local speech recognition with [TinyASR](https://github.com/dkaraush/tinyasr). The public API keeps native sessions, FFI pointers, Rust and Web Workers private.

> **Release status: candidate, not published.** The package is not available from pub.dev. Android, iOS, macOS, Windows, Linux and Web are the approved first-release targets, but a build, runtime, browser, simulator/emulator and physical-device result are separate evidence. See the [current platform matrix](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/SDK.md#platform-and-architecture-evidence) before making a support claim.

## Add the package

For local development, add the checked-out package as a path dependency:

```yaml
dependencies:
  flutter_tinyasr:
    path: ../flutter_tinyasr
```

Then run `flutter pub get`. Consumer apps need the normal Flutter platform toolchains, but do not need Rust or Cargo. The package requires Dart 3.13.7 or later and Flutter 3.47.9 or later. Native runtime availability depends on the platform artifact included by the corresponding verified candidate; a successful Flutter compile alone does not establish inference support.

## Explicitly select a model and transcribe

`model.all()` reads bundled catalog metadata without network access. A download happens only when the app calls `model.download`. The example below uses a native local-file reference; Web apps should pass a picker-provided `XFile` or its bytes from the browser file selection.

```dart
import 'package:cross_file/cross_file.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';

Future<void> transcribeSelectedWav(String selectedWavPath) async {
  final asr = FlutterASR();
  try {
    await asr.model.all(); // Bundled metadata; no request is made.
    final recognizer = await asr.model.download(
      'en-fa',
      onProgress: (progress) {
        print('${progress.phase.name}: ${progress.fraction ?? 'unknown'}');
      },
    );

    // The native file picker supplies this path after the user selects a WAV.
    final audio = XFile.fileSystem(path: selectedWavPath);
    final transcript = await asr.transcribe.fromFile(
      audio,
      model: recognizer,
      language: 'en',
    );
    print(transcript.text);
  } finally {
    await asr.dispose();
  }
}
```

`selectedWavPath` is supplied by the app's native file picker. In a browser, a file picker returns bytes under browser security rules; pass those bytes to `asr.transcribe.fromBytes(..., format: AudioFormat.wav)`. The SDK does not ask a Web app to access an arbitrary filesystem path. Recognition after installation can load the selected model as part of the operation; it does not download a missing model. Model installation and runtime loading are distinct states.

The maintained, analyzer-checked version of the native and browser helpers is
in [`example/lib/quickstart_recipes.dart`](https://github.com/mirzawho/flutter_tinyasr/blob/main/example/lib/quickstart_recipes.dart).
For a browser file picker that returns a cross-file `XFile`, the public call
is:

```dart
import 'package:cross_file/cross_file.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';

Future<Transcript> transcribeSelectedBrowserWav(
  FlutterASR asr,
  AsrModel recognizer,
  XFile selectedAudio,
) async {
  final bytes = await selectedAudio.readAsBytes();
  return asr.transcribe.fromBytes(
    bytes,
    model: recognizer,
    language: 'en',
    format: AudioFormat.wav,
  );
}
```

Here `selectedAudio` is the `XFile` returned by the application-owned picker.
The picker and its permissions remain application responsibilities.

For API signatures, cancellation, model ownership, BYOM and Web setup, follow the [SDK guide](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/SDK.md), [model guide](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/model-catalog.md), [Web deployment guide](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/web.md), and [capability specifications](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/specs/README.md). The central API examples are exercised by the maintained package tests and recorded in the [validation matrix](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/testing.md).

## Audio, language and results

- File inputs use `XFile`; byte inputs accept complete encoded audio; PCM inputs require explicit sample rate, channel count and encoding; live streaming consumes caller-owned raw PCM.
- WAV and raw PCM are the core input paths. Compressed inputs are limited to the tested MP3, AAC-LC/M4A, Ogg/Opus, WebM/Opus and FLAC matrix in [compressed audio support](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/compressed-audio.md).
- Recognition language is explicit. TinyLID detection and `language: 'auto'` require a compatible, explicitly supplied TinyLID model. TinyPar formatting is opt-in. Context bias is a hint, not an accuracy guarantee.
- Completed transcripts include text, word timings and nullable measurements. JSON, SRT, VTT and timed word lookup helpers are described in the [SDK guide](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/SDK.md).

The SDK does not capture microphone audio. An application may add its own recorder and must stop it when the live stream ends. Audio, transcript and monitoring data stay local; the SDK does not upload them.

## Web deployment

The package carries its Web Worker and TinyASR Wasm runtime as Flutter assets. Serve Wasm with `application/wasm`, allow the same-origin worker and Wasm fetch in the app's CSP, and deploy assets under the app base path. Web model downloads from an external host require that host to allow the app origin through CORS. A packaged runtime is not proof of offline cold-start behavior: the app must arrange any service-worker or cache policy it needs. See [Web runtime assets and hosting](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/web.md).

## Evidence and limits

The repository records actual candidate builds and inference separately. Runtime inference evidence includes macOS arm64, Linux x86_64, Windows Server 2022 x86_64, Chrome 159 on macOS arm64 using both Dart JavaScript and Dart Wasm, and local Android ARM64 emulator plus iOS ARM64 simulator candidates. The Android and Apple emulator/simulator results are tied to the open Issue #51 candidate and do not establish physical-device acceptance or merged-release support. The full release artifact matrix, Windows client minimums, additional native architectures and other browsers remain unverified. See [docs/testing.md](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/testing.md), Issues [#22](https://github.com/mirzawho/flutter_tinyasr/issues/22), [#23](https://github.com/mirzawho/flutter_tinyasr/issues/23), [#30](https://github.com/mirzawho/flutter_tinyasr/issues/30), [#31](https://github.com/mirzawho/flutter_tinyasr/issues/31), and [#51](https://github.com/mirzawho/flutter_tinyasr/issues/51).

## Project documents

- [SDK contract and platform matrix](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/SDK.md)
- [Model catalog, BYOM and downloads](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/model-catalog.md)
- [Compressed audio matrix](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/compressed-audio.md)
- [Web assets and hosting](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/web.md)
- [Test evidence and CI](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/testing.md)
- [Versioned capability specifications](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/specs/README.md)
- [Delivery roadmap](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/ROADMAP.md)
- [Contribution and handoff workflow](https://github.com/mirzawho/flutter_tinyasr/blob/main/docs/contributing.md)
- [Approved backlog](https://github.com/mirzawho/flutter_tinyasr/issues/12)

## Licensing

This is not an official Telegram or TinyASR SDK. MIT covers original project-owned material only, to the extent contributors can license it. TinyASR-derived bindings, patches and runtime artifacts retain GPL-3.0-or-later and applicable additional permissions. Catalog models and other dependencies keep their own evidenced terms. The package is not MIT-only, and this policy is not a proprietary-linking exception. Read [LICENSING.md](https://github.com/mirzawho/flutter_tinyasr/blob/main/LICENSING.md) and [THIRD_PARTY_NOTICES.md](https://github.com/mirzawho/flutter_tinyasr/blob/main/THIRD_PARTY_NOTICES.md) before conveying the package or runtime. Public package publication and release distribution remain separately gated.
