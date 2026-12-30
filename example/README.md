# Flutter TinyASR example

This status-only app creates `FlutterASR()` and calls `runtime.info()`. It does
not load models, download files, request microphone access or run recognition.
The bootstrap reports `runtimeAvailable: false` until a platform runtime lands.

The generated project includes Android, iOS, macOS, Windows, Linux and Web
targets. Platform scaffolding is present; no platform runtime support is claimed
by this example.

## Optional context and paragraph formatting

The public API supports a per-operation text hint and an explicitly installed
TinyPar artifact. A context hint biases decoding; it does not guarantee that a
term will appear or improve accuracy. TinyPar is opt-in and does not download
implicitly. These snippets assume the app already owns a `FlutterASR asr`
instance and the user selected an `XFile selectedAudioFile`:

```dart
final recognizer = await asr.model.download('en-fa');
final ordinaryTranscript = await asr.transcribe.fromFile(
  selectedAudioFile,
  model: recognizer,
  language: 'en',
);

final tinypar = await asr.model.download('tinypar');
final formattedTranscript = await asr.transcribe.fromFile(
  selectedAudioFile,
  model: recognizer,
  language: 'en',
  context: 'The project name is Flutter TinyASR.',
  paragraphModel: tinypar,
);
```

`ordinaryTranscript` shows the call without context or TinyPar. The
`formattedTranscript` is the complete final formatted result. For live streams,
render each `TranscriptUpdate.text` as the current snapshot because a final
update can replace earlier committed words.

## Save or display a final transcript

`TranscriptResultUtilities` is available from the package's public import:

```dart
import 'dart:convert';

final json = jsonEncode(formattedTranscript.toJson());
final subtitles = formattedTranscript.toVtt();
final word = formattedTranscript.wordAt(const Duration(seconds: 2));
```

`toJson()` uses schema version 1 and preserves nullable measurements. `toSrt()`
and `toVtt()` use source-relative word times; call them with the final
`Transcript`, not a provisional stream snapshot.

From this directory, run `flutter pub get`, then use `flutter run -d <device>`
or the platform's standard Flutter build command. Web can be built with
`flutter build web`; the package issue also checks the Wasm web build. Record
build and runtime evidence separately for each platform.

## Licensing before distribution

The example uses the TinyASR runtime and is not an MIT-only application. Review
the repository's [license FAQ](../LICENSING.md) and
[third-party notices](../THIRD_PARTY_NOTICES.md) before distributing an app
built from this example. The Web output includes package license assets and
the matching TinyASR source bundle. Native candidate payloads need the
target-specific source and notice checks tracked by Issues #30 and #6.
