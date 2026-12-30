# Test matrix and CI evidence

This document separates checks the repository can run on every pull request from platform build, runtime and device evidence owned by later tasks. A passing Dart analysis or Web compilation does not establish native inference or another platform's support.

## Versioned fast-check baseline

The pull-request workflow pins Flutter 3.47.9 (Dart 3.13.7). Its Ubuntu 24.04 job runs formatting, analysis, upstream lock/schema checks and both Web builds. Separate native Ubuntu 22.04 x86_64 and Windows Server 2022 x86_64 jobs build their candidate before running the complete package suite and clean consumer. All jobs use read-only `contents: read` permission, disable checkout credential persistence, cancel obsolete runs for the same change and apply bounded timeouts. Cache entries cover only the Dart package cache and Flutter Web build intermediates. Their exact keys include the OS, architecture where applicable, Flutter/Dart version, dependency locks, package manifests, Web source and upstream lock/schema identity. Cache misses proceed through the same checks, and a failed cache restore cannot mark a check passed. No user files, recordings, credentials or mutable models are cached.

Direct Actions are pinned to immutable commits in `.github/workflows/ci.yml`: `actions/checkout` v4.2.2, `subosito/flutter-action` v2.24.0, `actions/cache` v4.2.4 and `actions/upload-artifact` v4.6.2. The Flutter action's SDK cache is disabled. To update a tool or action, inspect its release notes and source at the proposed full commit, update the pin and documented version together, run the complete local command set, and verify a real workflow run before merging.

| Check group | Runner and target | Commands | Evidence and limits |
| --- | --- | --- | --- |
| Dart format and analysis | Ubuntu 24.04 x64; Flutter 3.47.9 / Dart 3.13.7 | `dart format --set-exit-if-changed lib test integration_test example/lib example/test example/tool example/integration_test`; `flutter analyze` | Format and static analysis passed on the hosted workflow. |
| Complete package and native runtime tests | Ubuntu 22.04 x86_64; Flutter 3.47.9 / Dart 3.13.7; candidate and pinned fixtures provisioned | `TINYASR_SMOKE_DIR=<fixture-dir> flutter test` | 49 tests passed, including both native worker/model-store tests with real inference, cancellation, ownership and reload. |
| Upstream identity | Ubuntu 24.04 lock structure plus a fresh Ubuntu 22.04 candidate checkout | `python3 -m json.tool native/upstream/tinyasr.lock.json`; `python3 -m json.tool native/upstream/artifact-manifest.schema.json`; `python3 scripts/check_upstream_lock.py`; `python3 scripts/test_upstream_lock.py`; `python3 scripts/check_upstream_lock.py --source-dir <fresh-pinned-checkout>` | Validates committed lock/schema structure and synthetic mismatch cases. The fresh checkout verifies TinyASR `39021c5372df3d311c9968583c60331e03ab097b`, API 10, 17 source checksums and one local patch; upstream tests report 33 passed plus 2 doctests. |
| Flutter Web compile | Same runner; normal Web target | From `example/`: `flutter pub get`, `flutter analyze`, `flutter build web` | Compile evidence only. It does not exercise a browser worker or ASR inference. |
| Dart Wasm compile | Same runner; Flutter Web with `--wasm` | From `example/`: `flutter build web --wasm` | Compile evidence only. TinyASR's own Wasm artifact and browser runtime are separate. |
| Native package/build/link | Local macOS arm64 host; Flutter 3.47.9 / Dart 3.13.7; Rust 1.98.1; Xcode 27.3; Android NDK 28.2.13676358 | `bash scripts/build_macos_candidate.sh <fresh-pinned-tinyasr-checkout>`; `bash scripts/build_android_candidate.sh <fresh-pinned-tinyasr-checkout>` | Built and bundled local macOS arm64 and Android arm64-v8a/x86_64 candidates through Flutter's native assets hook. The Apple recipe remains in open PR #46. These are candidate builds, not physical-device acceptance or a complete native distribution matrix; Windows and Linux qualification are recorded below. |
| Linux candidate and consumer | Native GitHub-hosted Ubuntu 22.04 x86_64; glibc 2.35; Flutter 3.47.9 / Dart 3.13.7; Rust/Cargo 1.98.1; GCC 11.4.0; GNU binutils 2.38 | Workflow run [52426000234](https://github.com/mirzawho/flutter_tinyasr/actions/runs/52426000234): build candidate; provision the pinned fixture; `TINYASR_SMOKE_DIR=<fixture-dir> flutter test`; `TINYASR_SMOKE_DIR=<fixture-dir> python3 scripts/test_linux_clean_consumer.py` | Passed on native x86_64. TinyASR revision `39021c5372df3d311c9968583c60331e03ab097b`, API 10, 17 source checksums, one patch; 33 upstream tests and 2 doctests; candidate SHA-256 `195db90789d7d31847d784939194016afd48db2d50dacf8dfc171c2fba30a9d8`. The ELF needs `libm.so.6`, `libgcc_s.so.1`, `libc.so.6` and the standard x86_64 loader; its maximum GLIBC symbol is `GLIBC_2.34`; 39 C API exports passed. The full Flutter suite passed 49 tests. A Cargo-free release consumer passed with the bundle relocated to a Unicode/space path, read-only installation, another working directory, XDG user cache paths, file and asset model loading, real English inference, cancellation, model-in-use protection, unload/reload and disposal. Missing library, missing/corrupt/wrong-architecture/wrong-target candidate checks passed. Evidence applies only to Ubuntu 22.04 x86_64; no other Linux distribution or architecture is claimed. |
| Windows x86_64 candidate and consumer | Native GitHub-hosted Windows Server 2022 Datacenter build 20348 x86_64; Flutter 3.47.9 / Dart 3.13.7; Rust/Cargo 1.98.1; Visual Studio 17.14.37930.15; MSVC 14.44.35207; Windows SDK 10.0.26100.0 | Workflow run [52445192132](https://github.com/mirzawho/flutter_tinyasr/actions/runs/52445192132): fresh upstream checkout and candidate build; provision pinned fixture; `flutter test`; `python scripts/test_windows_clean_consumer.py` | Passed. TinyASR revision `39021c5372df3d311c9968583c60331e03ab097b`, API 10, 17 source checksums and one local patch; 33 upstream tests and 2 doctests. Candidate SHA-256 `5d86196fc29d8caa108ab7efec769859855f4e1a3105c2babf28c97b9c6a0131`, all 39 exports verified; direct DLL dependencies are `api-ms-win-core-synch-l1-2-0.dll`, `KERNEL32.dll` and `ntdll.dll`. The full Flutter suite passed 49 tests. A Cargo-free fresh Flutter consumer passed from a relocated Unicode/space path and a different working directory, including read-only bundle execution, a synthetic per-user model-cache install/read/remove, file and asset model loading, real inference, cancellation and repeated lifecycle calls; missing-library and wrong/corrupt candidate rejection checks passed. This establishes only the tested Server 2022 x86_64 environment; Windows client minimum, ARM64 and physical-device evidence remain unverified. |
| Android/iOS candidate inference (Issue #51) | Local macOS arm64 host; Flutter 3.47.9 / Dart 3.13.7; JDK 17; Android NDK 28.2.13676358; Xcode/iOS SDK 27.3 | Refreshed candidates combine Example PR #53 head `cf60a1c`, PR #45 head `44d7627` or PR #46 head `9165c07`, and main `9290413`; exact artifacts and hashes are in [the Issue #51 handoff](https://github.com/mirzawho/flutter_tinyasr/issues/51#issuecomment-8237726259). | Cargo-free Android ARM64 APK and unsigned iOS ARM64 IPA were built. Android ARM64/x86_64 native ELFs passed 16 KiB alignment inspection. Android 16/API 36 ARM64 emulator and iPhone 17 Pro/iOS 26.5 ARM64 simulator passed core WAV model load, inference, cancellation, reload and cleanup smoke. Physical-device acceptance remains open; no 16 KiB-page runtime is claimed. |
| Native runtime and clean consumer | Local macOS arm64 host | `python3 scripts/provision_native_smoke_fixture.py --source-dir <fresh-pinned-tinyasr-checkout>`; `TINYASR_SMOKE_DIR=/tmp/flutter_tinyasr_native_smoke flutter test test/runtime/native/native_worker_smoke_test.dart`; `python3 scripts/test_clean_macos_consumer.py` | The opt-in smoke covers real English recognition, ownership/cancellation/disposal and repeated worker load/unload. Its model-store case loads the selected recognizer/VAD through the lifecycle adapter, checks idempotent warmup and active-use protection, unloads/reloads/removes it, and confirms the caller files remain. The clean consumer ran with Cargo absent from `PATH`; this is candidate evidence only and does not qualify a release artifact or device. |
| Runtime inference and physical devices | Per target OS, CPU architecture, model/runtime revision and device | Defined by each platform/runtime issue with a licensed or synthetic test fixture. | Record build, emulator/simulator, browser, runtime inference and physical-device results separately. A device result applies only to its recorded matrix entry. |

## Android ARM64 and x86_64 candidate (Issue #22)

The recipe consumes a checkout matching `native/upstream/tinyasr.lock.json`, checks API 10, all 17 locked upstream source checksums and both recorded patches, runs the upstream tests, and builds Rust/Cargo 1.98.1 release libraries with Android NDK `28.2.13676358` for `aarch64-linux-android` and `x86_64-linux-android`. It links only the `tinyasr_*` C exports, checks their presence, requires every ELF LOAD segment to use at least 16 KiB alignment, and writes SHA-256 sidecars. Flutter's hook verifies each checksum and reports unsupported Android ABIs. The candidate minimum Android API is 24, matching Flutter 3.47.9's default Android project floor and the NDK link API used by this recipe. Runtime evidence is from API 36 only; API 24 runtime compatibility has not been tested. Artifact outputs are ignored under `native/artifacts/`.

On 2026-12-30, source validation passed for TinyASR commit `39021c5372df3d311c9968583c60331e03ab097b`, API 10, 17 source checksums and both patches. The updated recipe passed 38 upstream unit tests and 2 doctests and built both ABIs. SHA-256 values are `5b8db3f9f6abadf2b0a5fe411a49346e2c358cf24216dcf5e6254794d5b7fe08` (arm64-v8a) and `a2a08b4a441c66ca41e00306922aec5ffaa982198aed7887ce1d4a2bf864d93f` (x86_64). Both ELF files had four LOAD segments aligned to `0x4000`; required C exports and dynamic dependencies were inspected.

With Cargo removed from the consumer `PATH`, Flutter 3.47.9 built a release APK and AAB after synchronizing the PR branch with current main and rebuilding the candidates with both locked patches. The APK SHA-256 is `988c3f807432649e75a05d6c430dbcb02d50a84c1f65134de866c272a93b3b7d`; AAB SHA-256 is `edc1d3715e57ffc6355c9a680e734c8ddeac5ef8bee1f7d0081e2724bf040904`. The APK and AAB-derived universal APK passed `zipalign -c -P 16 4`, report `sdkVersion: 24`, list only `arm64-v8a` and `x86_64`, contain TinyASR libraries matching the rebuilt candidate hashes above, and do not request `RECORD_AUDIO`. The universal APK SHA-256 is `4fc5cffc648e83224bcbf2bfc1ebc9ab6e6576728399f68b50fed1d59c10a7d3`. These local release builds use the debug signing key and are not production-signed or authorized for distribution.

After the final candidate rebuild, `TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke bash scripts/test_android_runtime_smoke.sh /private/tmp/flutter_tinyasr_native_smoke emulator-5554` passed on Android 16 / API 36 Google APIs ARM64 emulator `emulator-5554`; `adb shell getconf PAGE_SIZE` returned `4096`. The command ran with Cargo removed from `PATH`. It loaded API 10 and licensed local model/VAD/audio fixtures, recognized non-empty English output through both the native worker and public `FlutterASR.transcribe.fromFile` API, observed UI timer progress, rejected unload during active use, cancelled a request, unloaded/reloaded and recognized again, exercised public model loading from selected paths and model files copied from byte content, and disposed twice. Fixtures were staged under the app's private files directory, including a Unicode directory name with spaces. The manifest had no `RECORD_AUDIO` permission. A negative build check confirmed `android-arm` fails with the supported-ABI diagnostic.

This establishes build and runtime evidence only for the recorded ARM64 4 KiB emulator. It does not establish a physical-device run, x86_64 emulator run, 16 KiB page-size runtime or release authorization. No additional Android system image was installed. Issue #22 remains open for its hardware and page-size acceptance requirements.

For a reproducible local run, provision the pinned smoke fixture using the native fixture procedure above, then:

```sh
bash scripts/build_android_candidate.sh "$UPSTREAM_DIR"
cd example
flutter pub get
flutter build apk --release --target-platform android-arm64,android-x64
flutter build appbundle --release --target-platform android-arm64,android-x64
```

From `example/`, run `JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home bash ../scripts/test_android_runtime_smoke.sh /tmp/flutter_tinyasr_native_smoke emulator-5554`. Check the emulator's page size separately with `adb -s emulator-5554 shell getconf PAGE_SIZE`; do not infer 16 KiB support from a 4 KiB result. The test assets remain outside Git.

Each workflow job writes a compact status report for its own dependency, format, analysis, test, manifest, native or Web outcomes. The report contains workflow/run identity, commit, runner/toolchain and step outcomes; it excludes logs, environment values, user content and build products. GitHub Actions retains these reports for seven days. A skipped step is recorded as skipped, never passed.

## Local commands

Run these commands from the repository root before opening or updating a pull request:

```sh
flutter pub get
dart format --set-exit-if-changed lib test integration_test example/lib example/test example/tool example/integration_test
flutter analyze
dart doc --output /tmp/flutter_tinyasr-api --validate-links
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

The workflow runs the format, analysis and Web commands in named Ubuntu 24.04 steps. On Ubuntu 22.04, it first builds the native candidate and provisions fixtures, then runs the complete test suite and the independent release consumer. Generated plugin registrants are recreated by `flutter pub get`; caches, build directories, device outputs and downloaded models are not CI artifacts.

On macOS without the optional native fixture, local `flutter test` skips the two opt-in native worker tests. On Linux, build the candidate and provision the fixture first; the hosted full-suite run then executes those cases instead of skipping them.

## Model catalog and download validation (Issue #2)

On 2026-12-29, `python3 scripts/check_upstream_lock.py --source-dir /tmp/tinyasr-issue17-source-verify` validated TinyASR commit `39021c5372df3d311c9968583c60331e03ab097b`, C API 10, all 17 locked source checksums and the one local patch. `python3 scripts/test_upstream_lock.py` passed 23 tests. The pinned model repository `checkpoints/manifest.json` was fetched from revision `fd84d0d9d53869464859e521b7e783ddae89f056`; its SHA-256 matched the catalog. All five catalog artifacts represented in that manifest matched their `runtime_sha256`; the VAD is separately pinned and verified from its real artifact response. The four pinned model configuration files matched their catalog metadata hashes.

`flutter analyze` reported no issues. `flutter test --reporter expanded` passed 65 tests and skipped four: two native runtime cases without a provisioned native candidate, the optional fixture-backed VAD test and the network smoke unless explicitly enabled. With the provisioned local macOS arm64 candidate fixture, `TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke flutter test --reporter expanded` passed 67 tests and skipped those two optional VAD tests. `flutter test --platform chrome test/model/web_catalog_download_test.dart` passed five Chrome tests using IndexedDB storage, including stale auxiliary revision inspection, partial-install repair, distinct mirror handling, revision replacement, shared VAD reuse, eviction detection and simulated quota failure. The exact pinned VAD was downloaded over HTTPS with
`TINYASR_CATALOG_NETWORK_SMOKE=1 flutter test --reporter expanded --plain-name 'downloads one pinned VAD artifact from its HTTPS source' test/model/model_artifact_downloader_test.dart`; its compressed and installed identities matched and the SDK temporary file was removed. The ordinary suite does not fetch model artifacts.

From `example/`, both `flutter build web` and `flutter build web --wasm` passed. These are compile checks only; Chrome tests establish the browser persistence behavior, not live browser CORS for every app origin or public inference. Network model downloads require the artifact host's CORS policy. The downloader persists incoming chunks, then reads a complete compressed artifact into memory before bounded decompression and install; large-model peak memory remains a known implementation limit.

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

## Native process and device metrics (Issue #28)

The native adapter reports `ProcessInfo` current and peak RSS, logical processor count, and process CPU time from POSIX `clock_gettime(CLOCK_PROCESS_CPUTIME_ID)` or Windows `GetProcessTimes`. Linux and Android system available memory comes from `/proc/meminfo` `MemAvailable`; Windows uses `GlobalMemoryStatusEx`. iOS process headroom uses `os_proc_available_memory()` when present; its documented zero result is treated as unavailable because it means either no app limit or an already exceeded limit. macOS system available memory, Android process headroom, thermal state and low-power state remain null. Measurements are process-wide, sampling is on demand, and streams stop their sampler on cancellation.

| Target | Evidence and result | Limit |
| --- | --- | --- |
| macOS 27.3.1 arm64 | `TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke flutter test --no-pub --plain-name 'public transcription recognizes selected file, path, encoded bytes and PCM' test/runtime/native/native_worker_smoke_test.dart` passed. The native worker performed real English inference while the test sampled process metrics and lifecycle state through a monitor stream, then cancelled the stream and verified no later samples. `TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke flutter test --no-pub --reporter expanded` passed 160 tests with 2 optional VAD/network skips; the updated native smoke case was rerun separately and passed after the later sampling-error timing fix. | Does not establish other macOS architectures or a release artifact. System available memory, thermal and low-power state remain null. |
| iOS Simulator 26.5, iPhone 17 Pro | Clean Flutter consumer `flutter run --no-pub --device-id 59C9A2B0-96D5-4F03-9C2E-7B7068E8DBBE` reported current RSS 286,294,016 bytes, peak RSS 287,260,672 bytes, process CPU time 813,744 microseconds, first CPU rate null, second rate about 28.5%, and 8 logical processors. `availableMemory` and `processHeadroom` were null. | Metrics-only simulator run; no native inference. Simulator returns zero for `os_proc_available_memory()`, which is correctly represented as unavailable. No physical iPhone result. |
| Android ARM64 | Clean Flutter consumer `JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home PATH=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home/bin flutter build apk --debug --no-pub` passed on macOS arm64 with Flutter 3.47.9 and JDK 17. | Build only. The Android emulator could not start because the host lacked disk space; no Android runtime or physical-device metrics result is claimed. |
| Linux x86_64 | Hosted run [52761192831](https://github.com/mirzawho/flutter_tinyasr/actions/runs/52761192831): Ubuntu 22.04, Flutter 3.47.9 / Dart 3.13.7, Rust/Cargo 1.98.1. Candidate build/inspection, pinned fixture setup, full package/native runtime tests, relocated no-Cargo consumer and diff check passed. The native integration test exercised RSS/peak, process CPU time/rate, logical processors and `/proc/meminfo` available memory. | Ubuntu 22.04 x86_64 only. |
| Windows x86_64 | Hosted run [52761192831](https://github.com/mirzawho/flutter_tinyasr/actions/runs/52761192831): Windows Server 2022, Flutter 3.47.9 / Dart 3.13.7, Rust/Cargo 1.98.1, MSVC 14.44.35207, Windows SDK 10.0.26100.0. Candidate build/inspection, pinned fixture setup, full package/native runtime tests, relocated no-Cargo consumer and diff check passed. The native integration test exercised RSS/peak, process CPU time/rate, logical processors and `GlobalMemoryStatusEx`. | Server 2022 x86_64 only. |

The temporary consumer uses the package path under test and contains no model, audio fixture or user data. Its normal `flutter build web --no-pub` and `flutter build web --wasm --no-pub` builds also passed after enabling the generated Web target. These are compatibility compile checks; they do not establish native metrics in a browser.

## Public transcription validation (Issue #3)

On 2026-12-29, the local macOS arm64 candidate passed the public transcription smoke with TinyASR `39021c5372df3d311c9968583c60331e03ab097b` and API 10:

```sh
python3 scripts/provision_native_smoke_fixture.py --source-dir "$UPSTREAM_DIR"
TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke \
  flutter test --reporter expanded --plain-name \
  'public transcription recognizes selected file, path, encoded bytes and PCM' \
  test/runtime/native/native_worker_smoke_test.dart
```

The public native test used the pinned English/Persian `en-fa` model. English FLEURS WAV file, native path, encoded bytes and PCM produced the same text and timed words; the Persian FLEURS sample returned non-empty Persian text for `fa`. The test also checked incremental immutable word batches, completed progress, unsupported language, foreign-instance ownership, cancellation and repeated work. One second of zero PCM returned empty text with `hasSpeech == null`.

After the final implementation changes, `TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke flutter test --reporter expanded` passed 77 tests and skipped two optional VAD-fixture and HTTPS-download tests.

The same acceptance path passed in Chrome 159.0.8154.113 on macOS 27.3.1 arm64 for both Dart JavaScript and Dart Wasm:

```sh
TINYASR_WEB_SMOKE_FIXTURE_DIR=/private/tmp/flutter_tinyasr_native_smoke \
  bash scripts/test_web_runtime_smoke.sh "$UPSTREAM_DIR"
```

In both browser backends, English and Persian file/encoded-byte/PCM variants returned matching results; the bilingual model listed `en` and `fa`; callbacks, cancellation, ownership, model reload/removal, silence, final drain and worker failure boundaries passed. The runner validated the pinned source/API/checksum/patch inventory, passed 32 upstream Rust tests and 2 doctests, and rebuilt the single-thread SIMD128 Wasm candidate with SHA-256 `3a58f41bfa75513888c2fa9bdf9ac58f7ea09a0aa954794105e0cc0120ac44df`. Chrome reported API 10, one thread, 14 English segments and Wasm linear memory growth from 1,179,648 to 86,048,768 bytes. Both runs used plain HTTP without COOP/COEP and had no service worker or uncaught browser exception.

These are candidate proofs for macOS arm64 and one Chrome/macOS environment only. They do not establish native Android, iOS, Linux, Windows, other desktop architectures, Safari, Firefox, mobile browser or physical-device support. The pinned English FLEURS fixture SHA-256 is `b15246f0a22a7de701f6a6abd331edc7817ddd8795f3911af5e1c1d51cc77784`. The Persian FLEURS sample `test/10039392309700583023.wav`, fetched from Google FLEURS revision `70bb2e84b976b7e960aa89f1c648e09c59f894dd`, has SHA-256 `392a5bb8819cdc1c056ccd2e5d7edf19acdb6092fc6e2cd0a48b0843c21a619d`. Both FLEURS sources are CC-BY 4.0; the speech fixtures and model files remain in `/tmp`, outside Git. The upstream file API does not expose a reliable speech-presence signal, so the public result reports `hasSpeech == null` for both speech and silence rather than inferring silence from empty text.

## Web Worker and Wasm candidate smoke

The local Web smoke validates the pinned `web/wasm` wrapper and patch inventory, builds a single-thread SIMD128 TinyASR candidate, then tests both the public transcription API and private `WebWorkerClient` against actual model/VAD bytes and licensed English/Persian FLEURS speech in Flutter Dart-to-JavaScript and Dart Wasm builds. Its temporary assets stay under ignored `example/build/web/tinyasr-smoke/`; fixture files are verified against the hashes in `scripts/provision_native_smoke_fixture.py` and are never committed. The runner serves plain HTTP without COOP/COEP and disables Flutter PWA generation so this check can prove the SDK does not register a service worker.

```sh
scripts/test_web_runtime_smoke.sh "$UPSTREAM_DIR"
```

The runner uses Chrome from `CHROME_BIN` or `/Applications/Google Chrome.app/Contents/MacOS/Google Chrome`; it requires Rust/Cargo 1.98.1, Node.js with built-in WebSocket support, and `ffmpeg`. `TINYASR_WEB_SMOKE_FIXTURE_DIR` and `TINYASR_WEB_SMOKE_PORT` can select an existing verified fixture directory or a free local HTTP port. It performs JS syntax checks, pinned source/API/checksum/patch validation, upstream Cargo unit and doc tests, a Cargo Wasm build, both Flutter Web builds and real browser inference. The 2026-12-29 run passed both Dart backends: API 10, one effective thread, 14 English segments in the private worker, and linear memory grew from 1,179,648 to 86,048,768 bytes during model load. The public API smoke also checked equivalent English/Persian inputs, incremental immutable word batches, completed progress and empty-silence handling. The harness exercised model unload/reload, idempotent disposal, stale/foreign handles, cancellation, single-operation admission, caller-buffer preservation, SIMD rejection, worker startup failure, crash and malformed reply; it observed UI timer progress, no cross-origin isolation, no service-worker registration and no resource request during model load or recognition. TinyASR Wasm SHA-256 was `3a58f41bfa75513888c2fa9bdf9ac58f7ea09a0aa954794105e0cc0120ac44df`.

This is private candidate evidence only. The runner uses the repository example and manually stages the worker and Wasm into its smoke directory; it does not prove package asset delivery or subpath hosting. Issue #21's separate clean-consumer procedure below covers that boundary. Safari, Firefox, other operating systems/architectures, release artifacts and physical devices were not tested. No scalar fallback or optional acceleration is claimed. Speech fixtures are from Google FLEURS and CC-BY 4.0; the temporary models are pinned upstream test inputs and remain outside the repository.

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
At that earlier checkpoint, the isolated publish dry-run was not a current
publishability result: the component-license decision had not yet been made.
Issue #54 later records the accepted component scope and current isolated
package-inventory results. Nothing was published.

## Browser model-storage acceptance smoke

Issue #18 extends the command above with storage checks under the same isolated, temporary Chrome profile. The run used a fresh detached TinyASR checkout at commit `39021c5372df3d311c9968583c60331e03ab097b`; the script validated API 10, all 17 locked source checksums and the one local patch, then passed 32 upstream Rust tests and 2 doctests. `flutter analyze` reported no issues, and `flutter test` passed 34 tests with one pre-existing native worker smoke test skipped because its local fixture/candidate was not provisioned.

On 2026-12-28, Chrome 159.0.8154.113 on macOS arm64 passed the complete browser smoke in both JavaScript and Dart Wasm, with no uncaught browser exceptions. The storage cases exercised OPFS and IndexedDB installations across page reloads; verified ids, source kinds, revisions and artifact bytes; confirmed a corrupt manifest key could not remove or expose another model; confirmed install/read/recovery do not request the network; retained shared VAD data after removing one model on each adapter; detected externally missing OPFS and IndexedDB payloads; injected quota failures after staging, after each artifact write and before commit while preserving the previous valid revision and bytes; and cancelled staged replacements without losing prior installs. A controlled second same-origin browser tab waited on the Web Lock and then observed the complete committed install. The test then removed the adapter's IndexedDB database and OPFS directory, reloaded, and confirmed the model list stayed empty without a network request. This directly deletes the SDK adapter's origin storage records; it does not automate the browser settings UI for clearing unrelated site data.

Quota failures in this run were injected at the adapter boundaries; actual browser quota exhaustion was not forced. Synthetic storage artifacts establish persistence and integrity behavior only. The adapter recomputes content hashes but does not parse TinyASR formats or establish runtime compatibility, and the smoke does not load a model through this storage adapter for inference. The separate Web Worker smoke did run real inference using its pinned candidate fixture. Safari, Firefox and other browsers/OSes were not tested.

## Native model lifecycle validation

On 2026-12-29, `TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke flutter test` passed all 49 root tests on the local macOS arm64 host with the existing local candidate and fixture provisioned. The native model-store smoke loaded a selected recognizer/VAD pair, checked language metadata and that external files were not reported as installed, repeated warmup, rejected unload while leased, unloaded and reloaded the handle, removed its registration, and confirmed the selected files remained. Unit tests also cover ownership rejection, initialization/dispose races, storage failure boundaries, post-commit recovery and concurrent storage instances returning `resourceBusy` without altering another install. The test verifies `runtime.info()` reports the uninitialized native state without starting the worker. Android and iOS consumer build-only checks passed; no emulator or simulator was launched, and runtime/device support remains unverified. Linux runtime evidence is recorded in the platform matrix above; Windows remains unverified.

From `example/`, `JAVA_HOME=/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home flutter build apk --debug` built `build/app/outputs/flutter-apk/app-debug.apk` with JDK 17.0.20. `flutter build ios --simulator --debug` built `build/ios/iphonesimulator/Runner.app` with Xcode 27.3. These are build checks only and do not establish native artifact availability, inference, emulator/simulator behavior or physical-device support.

The clean-consumer run also exercised `FlutterASR.model` through the public Web backend in all four release configurations: JavaScript and Dart Wasm at `/` and `/nested/`. `runtime.info()` did not fetch runtime assets or start a worker. Explicit asset load returned English language metadata, rejected a foreign instance's handle, unloaded idempotently and reloaded through warmup. Removal while loaded returned `modelInUse`; after unload and removal, the caller's asset remained available. The private worker then recognized the pinned fixture into 14 segments in each backend. This is browser evidence for the public model lifecycle and private inference. Public transcription is separately validated for Issue #3 below; this clean-consumer run does not include that public API path. It applies to Chrome 159.0.8154.113 on macOS 27.3.1 arm64, not Safari, Firefox, another OS or physical devices. `scripts/test_web_runtime_smoke.sh` remains a separate candidate run for public transcription, the private worker and browser-storage checks.

## Live PCM streaming validation (Issue #4)

The focused unit coverage exercises a cold, single-subscription public stream; lazy session startup; irregular PCM frame boundaries; partial replacement, commit, EOU and final replacement; empty event output; exact single-final behavior; malformed input; non-pausable broadcast overflow; pause/resume; cancellation during an in-flight call; and source errors. The model-use lease remains held for the complete stream and is released on completion, error or cancellation. The native and browser implementations use the pinned TinyASR session API, and each recognition push is at most 32,000 normalized float samples.

On 2026-12-29, `flutter analyze` reported no issues and the full root command `TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke flutter test --reporter expanded` passed 88 tests with two optional tests skipped. `TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke flutter test --reporter expanded test/runtime/native/native_worker_smoke_test.dart` passed all three native smoke tests on macOS 27.3.1 arm64, including actual English FLEURS live inference and an empty final for one second of zero PCM. No microphone or recorder dependency was used.

Both browser backends passed actual public live inference in Chrome 159.0.8154.113 on macOS 27.3.1 arm64, including the English speech fixture and one second of zero PCM:

```sh
UPSTREAM_DIR=/tmp/tinyasr-issue17-source-verify
TINYASR_WEB_SMOKE_BACKEND=JavaScript \
TINYASR_WEB_SMOKE_FIXTURE_DIR=/private/tmp/flutter_tinyasr_native_smoke \
  bash scripts/test_web_runtime_smoke.sh "$UPSTREAM_DIR"
TINYASR_WEB_SMOKE_BACKEND=Dart-Wasm \
TINYASR_WEB_SMOKE_FIXTURE_DIR=/private/tmp/flutter_tinyasr_native_smoke \
  bash scripts/test_web_runtime_smoke.sh "$UPSTREAM_DIR"
```

The JavaScript backend passed in the combined run and again in a JavaScript-only rerun; the combined run's Wasm phase reached its 180-second browser-smoke timeout without a browser exception. A Wasm-only rerun then passed, with API 10, one effective thread, 14 English segments, Wasm memory from 1,179,648 to 86,048,768 bytes, and no COOP/COEP or service worker. The rerunnable backend selector is `TINYASR_WEB_SMOKE_BACKEND=both|JavaScript|Dart-Wasm`; the default runs both.

The script checked fresh pinned source `39021c5372df3d311c9968583c60331e03ab097b`, API 10, all 17 locked source checksums and the one local patch, then passed 32 upstream Rust tests and two doctests. Its Wasm candidate SHA-256 was `3a58f41bfa75513888c2fa9bdf9ac58f7ea09a0aa954794105e0cc0120ac44df`; `python3 scripts/check_web_assets.py`, worker JavaScript syntax, shell syntax and `git diff --check` passed. These runtime results apply to the recorded macOS arm64 host and Chrome 159 only; Android/iOS device, other native OSes, other browsers and physical-device behavior remain unverified.

Manual integration uses a recorder-owned PCM stream, explicit model and language, and the correct sample rate/channel/encoding. Render each `TranscriptUpdate.text` as the current snapshot, allow normal source completion to deliver one final update, then repeat and cancel the subscription. The SDK cancels only its input subscription and recognition session; the application remains responsible for microphone permission and recorder shutdown.

## Component licensing and source inventory (Issue #54)

On 2026-12-29, the current candidate passed `dart format --set-exit-if-changed lib test integration_test example/lib example/test example/tool`, `flutter analyze`, and `flutter test`: 91 tests passed and 5 were skipped because the default run did not provision native/model fixtures or enable the network smoke. With `/private/tmp/flutter_tinyasr_native_smoke` provisioned, `TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke flutter test test/runtime/native/native_worker_smoke_test.dart --reporter expanded` passed all 3 native worker and inference tests on macOS arm64.

`dart pub deps --json` matched all 71 license records in `docs/licensing/pub-dependencies.json`. `python3 scripts/check_license_inventory.py --pub-deps-json <file>` verified the actual hosted package and Flutter SDK license text hashes, required package assets, the pinned GPL text, exact App Store permission text, and the intentionally unresolved Silero VAD source revision. `python3 scripts/test_package_tinyasr_corresponding_source.py` passed seven negative cases for wrong artifact identity, missing patch, missing upstream source, missing notice, unreviewed archive paths, an unreviewed bundle member, and an injected model payload.

The Web runtime is pinned to TinyASR `39021c5372df3d311c9968583c60331e03ab097b`, API 10, all 17 locked source checksums, and one local patch. Its current Wasm SHA-256 is `3ff6c831269dc690bf3c40f8902cc961b9200942f281eaee00e74e314baa682b`; the corresponding-source ZIP SHA-256 is `44d73ae0d4baf47dbaae2820494614006668fc7c980fa0c39524df3c2f9f882e` (2,057,896 bytes). `python3 scripts/check_web_assets.py` verifies the artifact/source binding and full runtime/build source inventory. The matching hosted upstream build ran 39 Rust tests and 2 doctests. `python3 scripts/test_clean_web_consumer.py --build-only` built the exact package at `/` and `/nested/` with normal JavaScript and Dart Wasm; each output contained the license/notice files and the source ZIP whose checksum matched its Wasm manifest. This was a build and asset check, not a browser inference run.

The available ignored macOS arm64 candidate SHA-256 is `83af2f8834c3efc441d67d1ea2342513177f04e0952e7886b67b4823d61016ba`. Its source ZIP SHA-256 is `150fe6e26e3d50816813530df939cd4c2eca0144ecdfbcb2c2791a57a0133dac` (275,923 bytes); the clean macOS consumer validates the full bundle and passed with Cargo absent from its `PATH`. The real native smoke above exercised the candidate. macOS, Linux and Windows candidate build recipes now create the matching target bundle beside each library; this host did not run the Linux or Windows build scripts. This does not qualify iOS, Android, other architectures, signed release outputs, or the missing exact upstream source revision for the VAD ONNX artifact.

The isolated `dart pub publish --dry-run --ignore-warnings` candidate inventory completed successfully without changing repository `publish_to: none` or publishing. Pub reports three non-fatal package-layout recommendations: declare a homepage/repository field, use singular `doc/`, and add a `CHANGELOG.md`. The existing plural `docs/` directory remains the project documentation source; no release is authorized by this check.

## Runtime artifact pipeline (Issue #30)

The immutable candidate packager binds each runtime to the pinned TinyASR revision, API 10, wrapper source identity, target, toolchain, build recipe, exact source archive and complete notice inventory. Its verifier checks every source-file checksum, runtime size/hash, notice bytes, exact payload paths and the adjacent candidate ZIP SHA-256 sidecar. Regression tests reject wrong targets, altered runtime or corresponding source, missing or changed notices, extra payload files and sidecar mismatches. The artifact manifest supports the repository's 64-character SHA-256 commit IDs while retaining the upstream's 40-character SHA-1 IDs.

On 2026-12-30, `python3 scripts/test_upstream_lock.py` passed 23 tests, `python3 scripts/test_package_tinyasr_corresponding_source.py` passed 7 tests, and `python3 scripts/test_package_runtime_candidate.py` passed 11 tests. Python compilation, JSON parsing, workflow YAML parsing and `git diff --check` also passed. The clean Web consumer lock fixture resolved with `flutter pub get --enforce-lockfile`; its local path dependency is fixed to the sibling package. The candidate verifier also binds each candidate platform and target triple to the corresponding-source target; exact-head hosted validation is recorded in PR #64.

With Flutter 3.47.9, Chrome 159.0.8154.113 and the pinned smoke fixtures, the local macOS clean consumer passed actual JavaScript and Dart-Wasm inference at `/` and `/nested/`. The smoke exercised model load/warmup/unload, snapshots and a monitoring stream during successful file and live recognition, cancellation, compressed inputs, language checks and cleanup. Each backend returned 14 English segments; formatted and unformatted live snapshots were both 78 characters and matched for this fixture. Web Wasm memory moved from 1,310,720 to 86,179,840 bytes. Cargo, rustc and rustup were absent from the consumer subprocess PATH.

Hosted run [52782527368](https://github.com/mirzawho/flutter_tinyasr/actions/runs/52782527368) also passed the clean consumer on Linux x86_64 with HeadlessChrome 158.0.0.0 for JavaScript and Dart Wasm at `/` and `/nested/`. All four real-inference sessions returned 14 English segments and exercised model lifecycle, file and live recognition, monitoring, cancellation, compressed audio, language checks and cleanup. Wasm memory moved from 1,310,720 to 86,179,840 bytes; no COOP/COEP headers or service worker were required. This run was on PR head `8845b59c1547fb0bb98670f601d77c1a88e0f4b56d89345dae68e49a734bd80b`; the exact-head target-binding check is recorded in PR #64.

Hosted run 52782527368 also uploaded Linux x86_64, Windows x86_64 and Web candidate ZIPs with separate adjacent SHA-256 files; all three downloaded ZIPs passed the standalone archive verifier against their expected target, exact corresponding source, complete notice inventory and sidecar checksum. This partial candidate matrix does not cover Android, iOS or macOS. GitHub candidate artifacts are separate per target, run ID and attempt and retained for 30 days. They are review evidence rather than durable release storage. No release or publication is authorized by these checks.

## BYOM custom model sources (Issue #26)

On 2026-12-29, `flutter analyze --no-pub` passed with no issues and `flutter test --no-pub --reporter expanded` passed 96 tests; five were skipped for the fixture or network opt-ins. The focused downloader/native store suite passed 19 tests with two opt-in skips, including memory-backed `XFile` staging, asset loading, original-source preservation, custom artifact integrity/provenance, collision rejection, and no implicit warmup. The Chrome Web model store suite passed all six tests.

With the pinned macOS arm64 candidate and `/private/tmp/flutter_tinyasr_native_smoke`, `TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke TINYASR_CUSTOM_URL_SMOKE=1 flutter test --no-pub test/runtime/native/native_worker_smoke_test.dart --reporter expanded` passed all three native smoke tests. The public custom URL flow downloaded the pinned recognizer and VAD, verified their hashes and formats, warmed the installed model, transcribed public PCM input, then unloaded and removed it.

`flutter pub get --offline` in `example/` resolved the locked browser build dependencies. Then `PATH="/usr/local/bin:/opt/homebrew/bin:$PATH" TINYASR_WEB_CUSTOM_URL_SMOKE=true bash scripts/test_web_runtime_smoke.sh /Users/mirza/.codex/worktrees/flutter_tinyasr/upstream-issue27` checked fresh upstream TinyASR `39021c5372df3d311c9968583c60331e03ab097b`, API 10, all 17 locked source checksums and the one local patch; its upstream suite passed 32 tests and two doctests. Chrome 159 passed both JavaScript and Dart Wasm smoke runs. Each run installed the pinned recognizer/VAD from a temporary HTTPS CDN that returns CORS headers, verified hashes, warmed and transcribed 14 English segments through the public API, and unloaded and removed the custom model. This controlled CDN check validates the browser contract; the Hugging Face resolver redirect itself does not grant CORS to the smoke page, so browser downloads require a CORS-enabled source URL. Native smoke used the pinned Hugging Face URLs directly.

## Language identification and automatic selection (Issue #8)

On 2026-12-30, `dart format --set-exit-if-changed lib test integration_test example/lib example/test`, `flutter analyze --no-pub`, and `flutter test --no-pub` passed. The full root suite passed 103 tests and skipped five opt-in cases: three native worker cases without the opt-in fixture and two artifact fixture/network cases. Unit coverage includes candidate validation before stream subscription, loading custom recognizer language metadata before one-shot and live candidate validation, exact single replay across the five-second prefix boundary, input cancellation while detection is pending, a bounded two-second queue for broadcast input during detection, and local failure for an incomplete TinyLID/VAD installation without a download attempt.

The opt-in native run passed all three worker smoke tests on macOS 27.3.1 arm64 with the pinned TinyASR candidate and provisioned fixtures:

```sh
TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke \
TINYASR_LANGUAGE_SMOKE=1 \
  flutter test --no-pub test/runtime/native/native_worker_smoke_test.dart
```

TinyLID listed 79 language codes. Its real English FLEURS input returned `en` with candidate-relative probability `0.841`; the Persian regional fixture `fa_ir` returned the general TinyLID code `fa` with probability `0.979`. When Persian audio was tested against only the English candidate, the score was `0.00125` and auto selection rejected it. The smoke also covered no-speech silence, file/bytes/PCM/live automatic selection, an ASR-unsupported candidate, wrong model kind and later explicit recognition. TinyLID probabilities are candidate-relative and are not calibrated confidence values; no regional `fa_ir` result is claimed.

The Web custom-model and language smoke passed in Chrome 159 on macOS 27.3.1 arm64 for both Dart JavaScript and Dart Wasm. Final post-review runs used separate backend invocations and fresh local ports:

```sh
PATH=/Users/mirza/.cargo/bin:/Users/mirza/.codex/packages/standalone/releases/0.180.0-aarch64-apple-darwin/codex-path:/opt/homebrew/bin:/usr/local/bin:/Volumes/NVME/Android/flutter/bin:/usr/bin:/bin:/usr/sbin:/sbin TINYASR_WEB_CUSTOM_URL_SMOKE=true TINYASR_WEB_SMOKE_BACKEND=JavaScript TINYASR_WEB_SMOKE_PORT=8875 TINYASR_WEB_SMOKE_CDN_PORT=8876 scripts/test_web_runtime_smoke.sh /Users/mirza/.codex/worktrees/flutter_tinyasr/upstream-issue27
PATH=/Users/mirza/.cargo/bin:/Users/mirza/.codex/packages/standalone/releases/0.180.0-aarch64-apple-darwin/codex-path:/opt/homebrew/bin:/usr/local/bin:/Volumes/NVME/Android/flutter/bin:/usr/bin:/bin:/usr/sbin:/sbin TINYASR_WEB_CUSTOM_URL_SMOKE=true TINYASR_WEB_SMOKE_BACKEND=Dart-Wasm TINYASR_WEB_SMOKE_PORT=8975 TINYASR_WEB_SMOKE_CDN_PORT=8976 scripts/test_web_runtime_smoke.sh /Users/mirza/.codex/worktrees/flutter_tinyasr/upstream-issue27
```

The runner rechecked upstream commit `39021c5372df3d311c9968583c60331e03ab097b`, C API 10, all 17 locked source checksums and the one local patch; upstream validation passed 32 tests and 2 doctests. Both browser backends passed actual TinyLID-backed auto recognition, candidate rejection, silence and later explicit recognition. `python3 scripts/check_web_assets.py` passed. These results cover the recorded macOS arm64 host and Chrome only; Android/iOS device inference, other native platforms, Safari, Firefox and physical devices remain unverified.

`flutter test --no-pub --platform chrome test/model/web_catalog_download_test.dart --reporter compact` passed eight browser storage tests, including an uninstalled catalog TinyPar failing with `modelNotInstalled` before worker initialization and a TinyLID installation missing VAD failing with `modelCorrupted` before worker initialization with zero network requests.

## Context bias and TinyPar formatting (Issue #9)

The Issue #9 candidate passed `dart format --set-exit-if-changed lib test integration_test example/lib example/test`, `flutter analyze --no-pub`, and `flutter test --no-pub`: 106 tests passed and 5 optional tests were skipped. A focused public API test confirmed that a missing TinyPar model returns `modelNotInstalled`, releases the recognizer lease, and allows a subsequent unformatted transcription. The transcript reducer tests cover final replacement, paragraph/newline markers, multilingual spacing and full-snapshot output without duplicate words.

With `/private/tmp/flutter_tinyasr_native_smoke` provisioned, `TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke flutter test --no-pub test/runtime/native/native_worker_smoke_test.dart --reporter expanded` passed all three native smoke tests on macOS arm64. The real worker accepted context and pinned TinyPar bytes, returned `modelCorrupted` for a malformed formatter, then completed a formatted session and a later unformatted session on the same recognizer.

`PATH=/opt/homebrew/bin:$PATH scripts/test_web_runtime_smoke.sh /Users/mirza/.codex/worktrees/flutter_tinyasr/upstream-issue27` passed the fresh-checkout validation, 32 upstream Rust tests, 2 doctests, and both Chrome 159 browser runs (JavaScript and Dart Wasm). The pinned TinyASR revision is `39021c5372df3d311c9968583c60331e03ab097b`, API 10, with all 17 source checksums and one local patch verified. Both browser runs used the pinned English FLEURS fixture and the `tinypar` model revision `tinyasr:39021c5372df3d311c9968583c60331e03ab097b:models:fd84d0d9d53869464859e521b7e783ddae89f056:tinypar` (installed SHA-256 `0a1d94dd4580a67ba3a38946ff66681e2640bf02e411604410a12b6103896ac9`). Each exercised context plus real TinyPar on live and file paths, confirmed malformed TinyPar returns `modelCorrupted`, cancelled a formatted session, then completed valid formatted and later unformatted sessions on the same recognizer. Both returned 78-character formatted and unformatted live snapshots that were identical; TinyPar emitted no final Replace event for this short fixture. The reducer unit tests separately verify actual full-sequence replacement with paragraph/newline and multilingual spacing markers. Each browser reported 14 recognition segments, one effective thread, Wasm memory from 1,179,648 to 86,048,768 bytes, no COOP/COEP or service worker, and no uncaught exceptions. The identical short-fixture output is the observed result and does not establish an accuracy difference. These results are for Chrome 159 on the recorded macOS arm64 host; Android/iOS device behavior and other browsers remain unverified.

From `example/`, `flutter build web --no-pub` and `flutter build web --no-pub --wasm` both completed. These are consumer build checks, not mobile device tests. The standard example build emitted Flutter's existing Cupertino icon font notice; the build still succeeded.

## Transcript result exports (Issue #10)

On 2026-12-30, `dart format --set-exit-if-changed lib test integration_test example/lib example/test` passed with no changes. `flutter analyze --no-pub` passed for the package and for `example/`. The full package command `flutter test --no-pub --reporter compact` passed 116 tests and skipped five optional fixture/network tests. The focused result suite covers schema version 1 JSON, exact microsecond values and nullable metrics; SRT and WebVTT with English, Persian, punctuation, paragraph markers, joining and combining Unicode; empty output; 100-hour timestamp carry; cue line/duration/pause boundaries; invalid and sub-millisecond intervals; markup escaping; gaps, overlaps and half-open lookup; final replacement output; and source immutability.

`flutter test --no-pub --platform chrome test/transcribe/transcript_exports_test.dart test/transcribe/transcript_exports_browser_test.dart --reporter compact` passed all eleven tests in Chrome. The browser case supplied the generated VTT through a real `HTMLTrackElement` and verified that Chrome parsed two cues with the expected text and source-relative times. `git diff --check` passed. This validates the pure formatter in native Dart and Chrome; no mobile device behavior is involved or claimed.

## Open Android, Apple and interactive-app candidates (2026-12-30)

- **Android, PR #45 head `44d7627`.** ARM64 and x86_64 native candidates and Android packages were built. Exact-head hosted run [52808045246](https://github.com/mirzawho/flutter_tinyasr/actions/runs/52808045246) passed Flutter, Linux x86_64, Web/Wasm and Windows x86_64 checks. A local ARM64 API 36 Google APIs AVD passed public selected-file inference, cancellation, reload and disposal through the Android candidate. The AVD reports 4 KiB pages. No physical-device result, x86_64 emulator run, or 16 KiB runtime result is claimed; Issue #22 remains open.
- **Apple, PR #46 head `9165c07`.** Device ARM64 and simulator libraries were built against a main commit older than current `c2f6c66`. The iPhone 17 Pro / iOS 26.5 Simulator app launched, but no inference was run. Refresh this candidate from current main before using it for acceptance. No physical iPhone result is claimed; Issue #23 remains open.
- **Interactive test app, PR #53 head `a9ff223`.** The existing app branch now includes current main `c2f6c66`. Local `flutter test --no-pub --reporter compact` passed 157 package tests with 5 optional fixture/network skips. The Example analysis, widget test, normal Web build and Dart-Wasm build passed on the synchronized worktree. Exact-head hosted run [52810636242](https://github.com/mirzawho/flutter_tinyasr/actions/runs/52810636242) passed Flutter, Linux x86_64, Web/Wasm and Windows x86_64 checks. Previously produced device APK/IPA files predate this synchronized head and are not current candidates. The maintainer's physical-device usability acceptance is still pending in Issue #51.
- **macOS pipeline, PR #65 head `1e1c105`.** Local Xcode 27.3 candidate, native tests, corresponding-source package and Cargo-free consumer checks passed as recorded in PR #65. The latest hosted macOS job was cancelled before it executed workflow steps; GitHub reported no runner name and no steps. Other jobs in run [52794794147](https://github.com/mirzawho/flutter_tinyasr/actions/runs/52794794147) passed. This does not count as a hosted macOS pass.

These are candidate and verification records, not merged release qualification. Keep physical-device, architecture, minimum-OS, 16 KiB, hosted-runner and source-distribution cells separate until their exact acceptance evidence exists.
