# Flutter TinyASR example

This status-only app creates `FlutterASR()` and calls `runtime.info()`. It does
not load models, download files, request microphone access or run recognition.
The bootstrap reports `runtimeAvailable: false` until a platform runtime lands.

The generated project includes Android, iOS, macOS, Windows, Linux and Web
targets. Platform scaffolding is present; no platform runtime support is claimed
by this example.

From this directory, run `flutter pub get`, then use `flutter run -d <device>`
or the platform's standard Flutter build command. Web can be built with
`flutter build web`; the package issue also checks the Wasm web build. Record
build and runtime evidence separately for each platform.
