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

## Licensing before distribution

The example uses the TinyASR runtime and is not an MIT-only application. Review
the repository's [license FAQ](../LICENSING.md) and
[third-party notices](../THIRD_PARTY_NOTICES.md) before distributing an app
built from this example. The Web output includes package license assets and
the matching TinyASR source bundle. Native candidate payloads need the
target-specific source and notice checks tracked by Issues #30 and #6.
