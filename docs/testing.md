# Test matrix and CI evidence

This document separates checks the repository can run on every pull request from platform build, runtime and device evidence owned by later tasks. A passing Dart analysis or Web compilation does not establish native inference or another platform's support.

## Versioned fast-check baseline

The pull-request workflow pins Flutter 3.47.9 (Dart 3.13.7) and the GitHub-hosted `ubuntu-24.04` runner. It initializes checkout as Git SHA-256 because this repository uses 64-character SHA-256 object IDs; without that setting `actions/checkout` initializes SHA-1 and cannot fetch the PR merge ref. It runs on pull requests and pushes to `main`, has read-only `contents: read` permission, disables credential persistence for checkout, cancels obsolete runs for the same change and applies a 30-minute job timeout. Cache entries cover only the Dart package cache and Flutter Web build intermediates. Their exact keys include the OS, architecture where applicable, Flutter/Dart version, dependency locks, package manifests, Web source and upstream lock/schema identity. A cache hit is only an optimization; dependency resolution, tests and both Web builds still execute. Cache misses proceed through those commands, and a failed cache restore cannot mark a check passed. No user files, recordings, credentials or mutable models are cached.

Direct Actions are pinned to immutable commits in `.github/workflows/ci.yml`: `actions/checkout` v4.2.2, `subosito/flutter-action` v2.24.0, `actions/cache` v4.2.4 and `actions/upload-artifact` v4.6.2. The Flutter action's SDK cache is disabled. To update a tool or action, inspect its release notes and source at the proposed full commit, update the pin and documented version together, run the complete local command set, and verify a real workflow run before merging.

| Check group | Runner and target | Commands | Evidence and limits |
| --- | --- | --- | --- |
| Dart format, analysis and tests | Ubuntu 24.04 x64; Flutter 3.47.9 / Dart 3.13.7 | `dart format --set-exit-if-changed lib test integration_test example/lib example/test`; `flutter analyze`; `flutter test` | Formatting, static diagnostics and shared fake-backend/unit contracts. No inference is claimed. |
| Upstream identity | Same runner and toolchain | `python3 -m json.tool native/upstream/tinyasr.lock.json`; `python3 -m json.tool native/upstream/artifact-manifest.schema.json`; `python3 scripts/check_upstream_lock.py`; `python3 scripts/test_upstream_lock.py` | Validates committed lock/schema structure and synthetic mismatch cases. The macOS candidate recipe also validates a fresh pinned checkout, its patch hash/application, and upstream tests. |
| Flutter Web compile | Same runner; normal Web target | From `example/`: `flutter pub get`, `flutter analyze`, `flutter build web` | Compile evidence only. It does not exercise a browser worker or ASR inference. |
| Dart Wasm compile | Same runner; Flutter Web with `--wasm` | From `example/`: `flutter build web --wasm` | Compile evidence only. TinyASR's own Wasm artifact and browser runtime are separate. |
| Native package/build/link | Local macOS arm64 host; Flutter 3.47.9 / Dart 3.13.7; Rust 1.98.1; Xcode 27.3 | `bash scripts/build_macos_candidate.sh <fresh-pinned-tinyasr-checkout>` | Built and bundled a local candidate through Flutter's native assets hook. Android, iOS, Windows, Linux and other macOS architectures remain unverified. |
| Native runtime and clean consumer | Local macOS arm64 host | `python3 scripts/provision_native_smoke_fixture.py --source-dir <fresh-pinned-tinyasr-checkout>`; `TINYASR_SMOKE_DIR=/tmp/flutter_tinyasr_native_smoke flutter test test/runtime/native/native_worker_smoke_test.dart`; `python3 scripts/test_clean_macos_consumer.py` | The opt-in smoke covers real English recognition, ownership/cancellation/disposal and repeated worker load/unload. Its model-store case loads the selected recognizer/VAD through the lifecycle adapter, checks idempotent warmup and active-use protection, unloads/reloads/removes it, and confirms the caller files remain. The clean consumer ran with Cargo absent from `PATH`; this is candidate evidence only and does not qualify a release artifact or device. |
| Runtime inference and physical devices | Per target OS, CPU architecture, model/runtime revision and device | Defined by each platform/runtime issue with a licensed or synthetic test fixture. | Record build, emulator/simulator, browser, runtime inference and physical-device results separately. A device result applies only to its recorded matrix entry. |

Every run writes a compact status report for dependency resolution, formatting, analysis, tests, manifest validation and both Web builds. The report contains workflow/run identity, commit, runner/toolchain and step outcomes; it excludes logs, environment values, user content and build products. GitHub Actions retains this report artifact for seven days. A skipped step is recorded as skipped, never passed.

## Local commands

Run these commands from the repository root before opening or updating a pull request:

```sh
flutter pub get
dart format --set-exit-if-changed lib test integration_test example/lib example/test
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

This is private candidate evidence only. Web assets are not yet packaged for clean consumer/subpath deployment (Issue #21); Safari, Firefox, other operating systems/architectures, release artifacts and physical devices were not tested. No scalar fallback or optional acceleration is claimed. The speech fixture is from Google FLEURS and its pinned fixture manifest, CC-BY 4.0; the temporary models are pinned upstream test inputs and remain outside the repository.

## Browser model-storage acceptance smoke

Issue #18 extends the command above with storage checks under the same isolated, temporary Chrome profile. The run used a fresh detached TinyASR checkout at commit `39021c5372df3d311c9968583c60331e03ab097b`; the script validated API 10, all 17 locked source checksums and the one local patch, then passed 32 upstream Rust tests and 2 doctests. `flutter analyze` reported no issues, and `flutter test` passed 34 tests with one pre-existing native worker smoke test skipped because its local fixture/candidate was not provisioned.

On 2026-12-28, Chrome 159.0.8154.113 on macOS arm64 passed the complete browser smoke in both JavaScript and Dart Wasm, with no uncaught browser exceptions. The storage cases exercised OPFS and IndexedDB installations across page reloads; verified ids, source kinds, revisions and artifact bytes; confirmed a corrupt manifest key could not remove or expose another model; confirmed install/read/recovery do not request the network; retained shared VAD data after removing one model on each adapter; detected externally missing OPFS and IndexedDB payloads; injected quota failures after staging, after each artifact write and before commit while preserving the previous valid revision and bytes; and cancelled staged replacements without losing prior installs. A controlled second same-origin browser tab waited on the Web Lock and then observed the complete committed install. The test then removed the adapter's IndexedDB database and OPFS directory, reloaded, and confirmed the model list stayed empty without a network request. This directly deletes the SDK adapter's origin storage records; it does not automate the browser settings UI for clearing unrelated site data.

Quota failures in this run were injected at the adapter boundaries; actual browser quota exhaustion was not forced. Synthetic storage artifacts establish persistence and integrity behavior only. The adapter recomputes content hashes but does not parse TinyASR formats or establish runtime compatibility, and the smoke does not load a model through this storage adapter for inference. The separate Web Worker smoke did run real inference using its pinned candidate fixture. Safari, Firefox and other browsers/OSes were not tested.

## Native model lifecycle validation

On 2026-12-29, `TINYASR_SMOKE_DIR=/private/tmp/flutter_tinyasr_native_smoke flutter test` passed all 49 root tests on the local macOS arm64 host with the existing local candidate and fixture provisioned. The native model-store smoke loaded a selected recognizer/VAD pair, checked language metadata and that external files were not reported as installed, repeated warmup, rejected unload while leased, unloaded and reloaded the handle, removed its registration, and confirmed the selected files remained. Unit tests also cover ownership rejection, initialization/dispose races, storage failure boundaries, post-commit recovery and concurrent storage instances returning `resourceBusy` without altering another install. Android, iOS, Windows and Linux execution remain unverified.

The same day, `scripts/test_web_runtime_smoke.sh /tmp/tinyasr-issue17-source-verify` passed in Chrome 159.0.8154.113 for JavaScript and Dart Wasm: API 10, 32 upstream tests, 2 doctests, 14 transcript segments in each backend and no browser exceptions. This run validates the private worker lifecycle and browser storage adapter. It does not exercise `FlutterASR.model` through the public Web backend; that backend remains unavailable until Issue #21 packages and wires its worker/Wasm resources. This is an explicit limitation of Issue #19's cross-platform acceptance, not browser inference evidence for the public model API.
