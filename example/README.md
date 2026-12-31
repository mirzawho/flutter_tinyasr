# Flutter TinyASR test app

This example exercises the public `FlutterASR` API with three separate
workflows: selecting a WAV file, recording PCM16 then transcribing it, and
streaming microphone PCM into the live transcription API. Its model library
lists the SDK catalog without downloading models. A tester must choose Download
before any model bytes are fetched.

## Use the app

1. Open **Models**, choose a recognizer and download it. Watch the real transfer,
   verification and install phases. Auxiliary catalog entries are shown too.
2. Select an installed recognizer and its catalog-provided language. Use **Load**
   to warm it up if desired. Installed and loaded states are shown separately.
3. In **File**, choose a WAV file (PCM16 or float32), then transcribe it.
4. In **Record**, grant microphone access after pressing Start recording, stop,
   then explicitly transcribe or discard the captured PCM16 audio.
5. In **Live**, grant microphone access after pressing Start live. Speak and
   observe transcript updates. **Stop and finalize** closes the input and waits
   for the SDK's final update; **Cancel session** cancels without a final result.
6. Return to **Models** to unload or remove an installed model. Removal asks for
   confirmation and is disabled while the model is loaded or in use.
7. Open the diagnostics icon for runtime capabilities, on-demand and live
   monitoring, and opt-in SDK log capture. Process, device, model, task, and Wasm
   values are labeled by scope; unsupported measurements stay unavailable.
   Runtime inspection does not load a model or claim inference passed. Reports
   omit audio, transcript content, and private source paths.

Audio and transcript processing remain on the device. The example uses its
recording plugin only in the example app; it is not an SDK-core dependency.
Android declares `RECORD_AUDIO`. iOS explains microphone use in its permission
prompt. If permission is denied, enable it in the operating system settings and
try again. The app stops capture when it leaves the foreground.

## Checks

From this directory:

```sh
flutter pub get
dart format --set-exit-if-changed lib test
flutter analyze
flutter test
flutter build web
flutter build web --wasm
flutter build apk --debug --target-platform android-arm64
flutter build ios --debug --no-codesign
```

These commands establish compilation and local test results only. Record actual
simulator/emulator and physical-device observations separately. A simulator
does not establish Android or iPhone device acceptance.

See [TESTING.md](TESTING.md) for the manual device acceptance checklist.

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
