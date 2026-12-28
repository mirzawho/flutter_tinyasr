# Test matrix and CI evidence

This document separates checks the repository can run on every pull request from platform build, runtime and device evidence owned by later tasks. A passing Dart analysis or Web compilation does not establish native inference or another platform's support.

## Versioned fast-check baseline

The pull-request workflow pins Flutter 3.47.9 (Dart 3.13.7) and the GitHub-hosted `ubuntu-24.04` runner. It initializes checkout as Git SHA-256 because this repository uses 64-character SHA-256 object IDs; without that setting `actions/checkout` initializes SHA-1 and cannot fetch the PR merge ref. It runs on pull requests and pushes to `main`, has read-only `contents: read` permission, disables credential persistence for checkout, cancels obsolete runs for the same change and applies a 30-minute job timeout. Cache entries cover only the Dart package cache and Flutter Web build intermediates. Their exact keys include the OS, architecture where applicable, Flutter/Dart version, dependency locks, package manifests, Web source and upstream lock/schema identity. A cache hit is only an optimization; dependency resolution, tests and both Web builds still execute. Cache misses proceed through those commands, and a failed cache restore cannot mark a check passed. No user files, recordings, credentials or mutable models are cached.

Direct Actions are pinned to immutable commits in `.github/workflows/ci.yml`: `actions/checkout` v4.2.2, `subosito/flutter-action` v2.24.0, `actions/cache` v4.2.4 and `actions/upload-artifact` v4.6.2. The Flutter action's SDK cache is disabled. To update a tool or action, inspect its release notes and source at the proposed full commit, update the pin and documented version together, run the complete local command set, and verify a real workflow run before merging.

| Check group | Runner and target | Commands | Evidence and limits |
| --- | --- | --- | --- |
| Dart format, analysis and tests | Ubuntu 24.04 x64; Flutter 3.47.9 / Dart 3.13.7 | `dart format --set-exit-if-changed lib test integration_test example/lib example/test example/integration_test`; `flutter analyze`; `flutter test` | Formatting, static diagnostics and shared fake-backend/unit contracts. No inference is claimed. Android emulator inference is recorded separately below. |
| Upstream identity | Same runner and toolchain | `python3 -m json.tool native/upstream/tinyasr.lock.json`; `python3 -m json.tool native/upstream/artifact-manifest.schema.json`; `python3 scripts/check_upstream_lock.py`; `python3 scripts/test_upstream_lock.py` | Validates committed lock/schema structure and synthetic mismatch cases. The macOS candidate recipe also validates a fresh pinned checkout, its patch hash/application, and upstream tests. |
| Flutter Web compile | Same runner; normal Web target | From `example/`: `flutter pub get`, `flutter analyze`, `flutter build web` | Compile evidence only. It does not exercise a browser worker or ASR inference. |
| Dart Wasm compile | Same runner; Flutter Web with `--wasm` | From `example/`: `flutter build web --wasm` | Compile evidence only. TinyASR's own Wasm artifact and browser runtime are separate. |
| Native package/build/link | Local macOS arm64 host; Flutter 3.47.9 / Dart 3.13.7; Rust 1.98.1; Xcode 27.3 | `bash scripts/build_macos_candidate.sh <fresh-pinned-tinyasr-checkout>` | Built and bundled a local macOS arm64 candidate through Flutter's native assets hook. Android candidate builds are recorded separately below. iOS, Windows, Linux and other macOS architectures remain unverified. |
| Android/iOS consumer build | Local macOS arm64 host; Flutter 3.47.9 / Dart 3.13.7; JDK 17.0.20; Xcode 27.3 | From `example/`: `JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home flutter build apk --debug`; `flutter build ios --simulator --debug` | Android debug APK and iOS Simulator app built. Issue #22 additionally built Android release-mode APK, AAB and a bundletool universal APK with Cargo absent from the consumer build PATH; these use the example's debug signing key and are not production-signed. The Android ARM64 emulator run is recorded below. No iOS simulator runtime or physical Android device was tested. |
| Native runtime and clean consumer | Local macOS arm64 host | `python3 scripts/provision_native_smoke_fixture.py --source-dir <fresh-pinned-tinyasr-checkout>`; `TINYASR_SMOKE_DIR=/tmp/flutter_tinyasr_native_smoke flutter test test/runtime/native/native_worker_smoke_test.dart`; `python3 scripts/test_clean_macos_consumer.py` | The opt-in smoke covers real English recognition, ownership/cancellation/disposal and repeated worker load/unload. Its model-store case loads the selected recognizer/VAD through the lifecycle adapter, checks idempotent warmup and active-use protection, unloads/reloads/removes it, and confirms the caller files remain. The clean consumer ran with Cargo absent from `PATH`; this is candidate evidence only and does not qualify a release artifact or device. |
| Runtime inference and physical devices | Per target OS, CPU architecture, model/runtime revision and device | Defined by each platform/runtime issue with a licensed or synthetic test fixture. | Record build, emulator/simulator, browser, runtime inference and physical-device results separately. A device result applies only to its recorded matrix entry. |

Every run writes a compact status report for dependency resolution, formatting, analysis, tests, manifest validation and both Web builds. The report contains workflow/run identity, commit, runner/toolchain and step outcomes; it excludes logs, environment values, user content and build products. GitHub Actions retains this report artifact for seven days. A skipped step is recorded as skipped, never passed.

## Local commands

Run these commands from the repository root before opening or updating a pull request:

```sh
flutter pub get
dart format --set-exit-if-changed lib test integration_test example/lib example/test example/integration_test
flutter analyze
flutter test
python3 -m json.tool native/upstream/tinyasr.lock.json
python3 -m json.tool native/upstream/artifact-manifest.schema.json
python3 scripts/check_upstream_lock.py
python3 scripts/test_upstream_lock.py
(cd example && flutter pub get)
(cd example && flutter analyze)
(cd example && flutter build web)
(cd example && flutter build web --wasm)
git diff --check
```

The workflow runs the same commands in named steps. Generated plugin registrants are recreated by `flutter pub get`; caches, build directories, device outputs and downloaded models are not CI artifacts.

## Evidence recorded for platform work

For every platform build or runtime result, record:

- issue/requirement and the exact workflow run or local command;
- Flutter/Dart and native toolchain versions;
- OS version, CPU architecture, browser/runtime version where applicable;
- upstream TinyASR commit, API version and model revision/checksum;
- whether the result is format, analyze, unit, build/link, browser, emulator/simulator, inference or physical-device evidence;
- exact outcome, skipped/not-applicable state and any unsupported coverage.

Run the macOS host proof with a fresh checkout recovered using the commands in [`native/upstream/README.md`](../native/upstream/README.md). The build recipe runs the pinned upstream unit and doc tests before linking the candidate. The model/VAD and speech fixture are provisioned only into `/tmp`; the recognizer and VAD source hashes, decompressed hashes and pinned English speech source are in the provisioning script. The FLEURS WAV is attributed to [Google FLEURS](https://huggingface.co/datasets/google/fleurs) and its pinned fixture manifest; it is not checked into the repository.

Run the native checks after building the candidate:

```sh
python3 scripts/provision_native_smoke_fixture.py --source-dir "$UPSTREAM_DIR"
TINYASR_SMOKE_DIR=/tmp/flutter_tinyasr_native_smoke \
  flutter test test/runtime/native/native_worker_smoke_test.dart
python3 scripts/test_clean_macos_consumer.py
```

The candidate is gitignored and its SHA-256 sidecar is checked by the build hook. Run `flutter clean` after replacing the local candidate so Flutter reruns the hook. Apple `leaks --atExit` also wrapped the opt-in worker smoke test and exited successfully without a leak report. These results cover a local macOS arm64 host only. Android, iOS, other desktop architectures, physical devices, release signing and distribution remain unverified. Never use a test artifact, skipped job or cache hit as proof of platform support.

## Web Worker and Wasm candidate smoke

The local Web smoke validates the pinned `web/wasm` wrapper and patch inventory, builds a single-thread SIMD128 TinyASR candidate, then runs the private `WebWorkerClient` against actual model/VAD bytes and a licensed FLEURS speech fixture in both Flutter Dart-to-JavaScript and Dart Wasm builds. Its temporary assets stay under ignored `example/build/web/tinyasr-smoke/`; fixture files are verified against the hashes in `scripts/provision_native_smoke_fixture.py` and are never committed. The runner serves plain HTTP without COOP/COEP and disables Flutter PWA generation so this check can prove the SDK does not register a service worker.

```sh
scripts/test_web_runtime_smoke.sh "$UPSTREAM_DIR"
```

The runner uses Chrome from `CHROME_BIN` or `/Applications/Google Chrome.app/Contents/MacOS/Google Chrome`; it requires Rust/Cargo 1.98.1, Node.js with built-in WebSocket support, and `ffmpeg`. `TINYASR_WEB_SMOKE_FIXTURE_DIR` and `TINYASR_WEB_SMOKE_PORT` can select an existing verified fixture directory or a free local HTTP port. It performs JS syntax checks, pinned source/API/checksum/patch validation, upstream Cargo unit and doc tests, a Cargo Wasm build, both Flutter Web builds and real browser inference. On 2026-12-28, Chrome 159.0.8154.113 on macOS arm64 passed both Dart backends: API 10, one effective thread, 14 transcript segments with non-empty speech output, and linear memory grew from 1,179,648 to 86,048,768 bytes during model load. The harness also exercised model unload/reload, idempotent disposal, stale/foreign handles, cancellation, single-operation admission, caller-buffer preservation, SIMD rejection, worker startup failure, crash and malformed reply; it observed UI timer progress, no cross-origin isolation, no service-worker registration and no resource request during model load or recognition. TinyASR Wasm SHA-256 was `3a58f41bfa75513888c2fa9bdf9ac58f7ea09a0aa954794105e0cc0120ac44df`.

This is private candidate evidence only. This older runner uses the repository example and manually stages the worker and Wasm into its smoke directory; it does not prove package asset delivery or subpath hosting. Issue #21's separate clean-consumer procedure below covers that boundary. Safari, Firefox, other operating systems/architectures, release artifacts and physical devices were not tested. No scalar fallback or optional acceleration is claimed. The speech fixture is from Google FLEURS and its pinned fixture manifest, CC-BY 4.0; the temporary models are pinned upstream test inputs and remain outside the repository.

## Android ARM64 and x86_64 candidate (Issue #22)

The recipe consumes a fresh checkout matching `native/upstream/tinyasr.lock.json`, checks API 10, all locked upstream source checksums and the one recorded patch, runs the upstream tests, and builds Rust 1.98.1 release libraries with Android NDK `28.2.13676358` for `aarch64-linux-android` and `x86_64-linux-android`. It links only the `tinyasr_*` C exports, checks their presence, requires every ELF LOAD segment to use at least 16 KiB alignment, and writes a SHA-256 sidecar. Flutter's hook verifies that checksum and reports unsupported Android ABIs. The candidate minimum Android API is 24. Artifact outputs are ignored under `native/artifacts/`.

On 2026-12-29, source validation passed for TinyASR commit `39021c5372df3d311c9968583c60331e03ab097b`, API 10, 17 source checksums and one patch. The recipe passed 32 upstream unit tests and 2 doctests and built both ABIs. SHA-256 values were `443fa280eefb7aa8f94727afb5c8e09dd11ab8f0aa28226daa2949c941b68eeb` (arm64-v8a) and `74a2f90317b0bd2312cff7708b5c26c3b057280388408910f8a7aa91855bdd9a` (x86_64). Both ELF files had four LOAD segments aligned to `0x4000`; required C exports and dynamic dependencies were inspected. The ARM64 and x86_64 candidates were preserved byte-for-byte in an APK. APK and AAB release-mode builds passed with Cargo absent from the consumer build PATH. A universal APK derived from the AAB with bundletool 1.18.3 also passed `zipalign -c -P 16 -v 4`; it contained both expected libraries with the candidate hashes. The example's Android release build currently uses its debug signing key, so no production signing or distribution is established.

The integration test passed on a running Android 16 / API 36 Google APIs ARM64 emulator (`emulator-5554`). `adb shell getconf PAGE_SIZE` returned `4096`. The test loaded the API 10 library and licensed local model/VAD/audio fixtures, recognized non-empty English output, observed UI timer progress, rejected unload during active use, cancelled a request, unloaded/reloaded and recognized again, exercised the public model path and model files copied from byte content, and disposed twice. The fixture staging script places the inputs under the app's private files directory and uses a Unicode directory name containing spaces. The manifest had no `RECORD_AUDIO` permission. A negative build check confirmed `android-arm` fails with the supported-ABI diagnostic.

This establishes build and runtime evidence only for the recorded ARM64 4 KiB emulator. It does not establish a physical-device run, x86_64 emulator run, 16 KiB page-size runtime, production signature or release authorization. No Android SDK license was accepted to install an additional system image. Issue #22 remains open for its hardware and page-size acceptance requirements.

For a reproducible local run, provision the pinned smoke fixture using the native fixture procedure above, then:

```sh
bash scripts/build_android_candidate.sh "$UPSTREAM_DIR"
cd example
flutter pub get
flutter build apk --release --target-platform android-arm64,android-x64
flutter build appbundle --release --target-platform android-arm64,android-x64
```

From `example/`, run `JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home bash ../scripts/test_android_runtime_smoke.sh /tmp/flutter_tinyasr_native_smoke emulator-5554`. The runner launches the integration test, waits for its app process, stages only the already provisioned fixtures into app-private storage, and waits for the test result. Check the emulator's page size separately with `adb -s emulator-5554 shell getconf PAGE_SIZE`; do not infer 16 KiB support from a 4 KiB result. The test assets remain outside Git.

## Clean Web package consumer (Issue #21)

The package-owned worker, Wasm artifact and identity manifest are explicit
Flutter assets. Rebuild them from a fresh checkout of the exact TinyASR pin,
then run the independent consumer build and browser proof from the committed
candidate package file set:

```sh
bash scripts/package_web_candidate.sh "$UPSTREAM_DIR"
python3 scripts/check_web_assets.py
python3 scripts/test_clean_web_consumer.py --build-only
python3 scripts/test_clean_web_consumer.py
```

The clean-consumer script exports `HEAD` with `git archive`, creates a separate
Flutter app with a path dependency on that exported package, and confirms the
three package assets are emitted by all four release builds (normal and Dart
Wasm, each at `/` and `/nested/`). Full mode also serves those builds under a
same-origin CSP, verifies response MIME and package URL paths, and executes
the public model lifecycle smoke plus private inference using locally provisioned
fixtures. The public smoke confirms `runtime.info()` makes no asset request and
does not start a worker; `loadFromAsset` returns the pinned English language
metadata; a foreign instance rejects the model; unload is idempotent; warmup
reloads it; removal while loaded returns `modelInUse`; and unload followed by
remove leaves the caller's source asset available. Its policy permits same-origin
scripts/workers and app-created blob URLs; it builds with
`--no-web-resources-cdn` so Flutter's matching CanvasKit assets stay under the
app base. It does not copy the production worker or Wasm out of the source
checkout into the consumer app. The temporary models and FLEURS audio remain
outside Git.

The proof is limited to the exact browser and host recorded below. A successful
build or Chrome run does not establish Safari, Firefox, mobile, another OS or
physical-device support. The candidate artifact is not a release authorization.

On 2026-12-29, `bash scripts/package_web_candidate.sh /tmp/tinyasr-issue17-source-verify`
revalidated the detached upstream pin, API 10, 17 source checksums and one
patch; it passed 32 upstream unit tests and 2 doctests and rebuilt the Wasm
candidate with SHA-256
`3a58f41bfa75513888c2fa9bdf9ac58f7ea09a0aa954794105e0cc0120ac44df`.
`python3 scripts/check_web_assets.py` passed. The full clean-consumer command
then passed four release runs in Chrome 159.0.8154.113 on macOS 27.3.1 arm64:
normal Dart JavaScript and Dart Wasm at `/` and `/nested/`. Every run recognized
the pinned English fixture into 14 segments with API 10 and one thread, with no
uncaught browser exceptions, no cross-origin isolation and no service worker.
The host returned `application/wasm`; the smoke also exercised missing worker
and Wasm responses, invalid MIME, stale worker identity and checksum mismatch.
The `dart pub publish --dry-run` package inventory includes the worker, Wasm,
manifest and upstream license/notice, but pub validation correctly rejects
publication because the package's root SDK `LICENSE` is still awaiting the
maintainer's license decision. Nothing was published.

## Browser model-storage acceptance smoke

Issue #18 extends the command above with storage checks under the same isolated, temporary Chrome profile. The run used a fresh detached TinyASR checkout at commit `39021c5372df3d311c9968583c60331e03ab097b`; the script validated API 10, all 17 locked source checksums and the one local patch, then passed 32 upstream Rust tests and 2 doctests. `flutter analyze` reported no issues, and `flutter test` passed 34 tests with one pre-existing native worker smoke test skipped because its local fixture/candidate was not provisioned.

On 2026-12-28, Chrome 159.0.8154.113 on macOS arm64 passed the complete browser smoke in both JavaScript and Dart Wasm, with no uncaught browser exceptions. The storage cases exercised OPFS and IndexedDB installations across page reloads; verified ids, source kinds, revisions and artifact bytes; confirmed a corrupt manifest key could not remove or expose another model; confirmed install/read/recovery do not request the network; retained shared VAD data after removing one model on each adapter; detected externally missing OPFS and IndexedDB payloads; injected quota failures after staging, after each artifact write and before commit while preserving the previous valid revision and bytes; and cancelled staged replacements without losing prior installs. A controlled second same-origin browser tab waited on the Web Lock and then observed the complete committed install. The test then removed the adapter's IndexedDB database and OPFS directory, reloaded, and confirmed the model list stayed empty without a network request. This directly deletes the SDK adapter's origin storage records; it does not automate the browser settings UI for clearing unrelated site data.

Quota failures in this run were injected at the adapter boundaries; actual browser quota exhaustion was not forced. Synthetic storage artifacts establish persistence and integrity behavior only. The adapter recomputes content hashes but does not parse TinyASR formats or establish runtime compatibility, and the smoke does not load a model through this storage adapter for inference. The separate Web Worker smoke did run real inference using its pinned candidate fixture. Safari, Firefox and other browsers/OSes were not tested.

## Native model lifecycle validation

On 2026-12-29, `TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke flutter test` passed all 49 root tests on the local macOS arm64 host with the existing local candidate and fixture provisioned. The native model-store smoke loaded a selected recognizer/VAD pair, checked language metadata and that external files were not reported as installed, repeated warmup, rejected unload while leased, unloaded and reloaded the handle, removed its registration, and confirmed the selected files remained. Unit tests also cover ownership rejection, initialization/dispose races, storage failure boundaries, post-commit recovery and concurrent storage instances returning `resourceBusy` without altering another install. The test verifies `runtime.info()` reports the uninitialized native state without starting the worker. Android and iOS consumer build-only checks passed; no emulator or simulator was launched, and runtime/device support remains unverified. Windows and Linux builds and execution remain unverified.

From `example/`, `JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home flutter build apk --debug` built `build/app/outputs/flutter-apk/app-debug.apk` with JDK 17.0.20. `flutter build ios --simulator --debug` built `build/ios/iphonesimulator/Runner.app` with Xcode 27.3. These are build checks only and do not establish native artifact availability, inference, emulator/simulator behavior or physical-device support.

The clean-consumer run also exercised `FlutterASR.model` through the public Web backend in all four release configurations: JavaScript and Dart Wasm at `/` and `/nested/`. `runtime.info()` did not fetch runtime assets or start a worker. Explicit asset load returned English language metadata, rejected a foreign instance's handle, unloaded idempotently and reloaded through warmup. Removal while loaded returned `modelInUse`; after unload and removal, the caller's asset remained available. The private worker then recognized the pinned fixture into 14 segments in each backend. This is browser evidence for the public model lifecycle and private inference only; public transcription remains unimplemented. It applies to Chrome 159.0.8154.113 on macOS 27.3.1 arm64, not Safari, Firefox, another OS or physical devices. `scripts/test_web_runtime_smoke.sh` remains a separate private-worker and browser-storage check.
