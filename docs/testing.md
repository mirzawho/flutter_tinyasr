# Test matrix and CI evidence

This document separates checks the repository can run on every pull request from platform build, runtime and device evidence owned by later tasks. A passing Dart analysis or Web compilation does not establish native inference or another platform's support.

## Versioned fast-check baseline

The pull-request workflow pins Flutter 3.47.9 (Dart 3.13.7) and the GitHub-hosted `ubuntu-24.04` runner. It initializes checkout as Git SHA-256 because this repository uses 64-character SHA-256 object IDs; without that setting `actions/checkout` initializes SHA-1 and cannot fetch the PR merge ref. It runs on pull requests and pushes to `main`, has read-only `contents: read` permission, disables credential persistence for checkout, cancels obsolete runs for the same change and applies a 30-minute job timeout. Cache entries cover only the Dart package cache and Flutter Web build intermediates. Their exact keys include the OS, architecture where applicable, Flutter/Dart version, dependency locks, package manifests, Web source and upstream lock/schema identity. A cache hit is only an optimization; dependency resolution, tests and both Web builds still execute. Cache misses proceed through those commands, and a failed cache restore cannot mark a check passed. No user files, recordings, credentials or mutable models are cached.

Direct Actions are pinned to immutable commits in `.github/workflows/ci.yml`: `actions/checkout` v4.2.2, `subosito/flutter-action` v2.24.0, `actions/cache` v4.2.4 and `actions/upload-artifact` v4.6.2. The Flutter action's SDK cache is disabled. To update a tool or action, inspect its release notes and source at the proposed full commit, update the pin and documented version together, run the complete local command set, and verify a real workflow run before merging.

| Check group | Runner and target | Commands | Evidence and limits |
| --- | --- | --- | --- |
| Dart format, analysis and tests | Ubuntu 24.04 x64; Flutter 3.47.9 / Dart 3.13.7 | `dart format --set-exit-if-changed lib test example/lib example/test`; `flutter analyze`; `flutter test` | Formatting, static diagnostics and shared fake-backend/unit contracts. No inference is claimed. |
| Upstream identity | Same runner and toolchain | `python3 -m json.tool native/upstream/tinyasr.lock.json`; `python3 -m json.tool native/upstream/artifact-manifest.schema.json`; `python3 scripts/check_upstream_lock.py`; `python3 scripts/test_upstream_lock.py` | Validates committed lock/schema structure and synthetic mismatch cases. A fresh upstream checkout remains an explicit source-review task until reproducible artifact CI is added. |
| Flutter Web compile | Same runner; normal Web target | From `example/`: `flutter pub get`, `flutter analyze`, `flutter build web` | Compile evidence only. It does not exercise a browser worker or ASR inference. |
| Dart Wasm compile | Same runner; Flutter Web with `--wasm` | From `example/`: `flutter build web --wasm` | Compile evidence only. TinyASR's own Wasm artifact and browser runtime are separate. |
| Native package/build/link | Android, iOS, macOS, Windows and Linux | Added with the corresponding packaging issues after a reviewed native artifact recipe exists. | Until then, mark each platform build/link/runtime row not run; do not add placeholder green jobs. |
| Runtime inference and physical devices | Per target OS, CPU architecture, model/runtime revision and device | Defined by each platform/runtime issue with a licensed or synthetic test fixture. | Record build, emulator/simulator, browser, runtime inference and physical-device results separately. A device result applies only to its recorded matrix entry. |

Every run writes a compact status report for dependency resolution, formatting, analysis, tests, manifest validation and both Web builds. The report contains workflow/run identity, commit, runner/toolchain and step outcomes; it excludes logs, environment values, user content and build products. GitHub Actions retains this report artifact for seven days. A skipped step is recorded as skipped, never passed.

## Local commands

Run these commands from the repository root before opening or updating a pull request:

```sh
flutter pub get
dart format --set-exit-if-changed lib test example/lib example/test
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

Run expensive native artifact builds only when their packaging inputs change or a release candidate needs qualification. Browser/runtime integration belongs to the Web/runtime tasks. Consumer and release qualification belongs to the clean-consumer and release tasks. Never use a test artifact, skipped job or cache hit as proof of platform support.
