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
7. Open the diagnostics icon for truthful runtime fields and a copyable local
   operation report. Runtime inspection does not load a model or claim inference
   passed. Reports omit all audio and transcript content.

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
