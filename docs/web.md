# Web runtime assets and hosting

## Package layout

The package explicitly includes these Flutter assets:

| Package asset | Browser path | Purpose |
| --- | --- | --- |
| `packages/flutter_tinyasr/web/runtime/assets.json` | `assets/packages/flutter_tinyasr/web/runtime/assets.json` | Pinned API, source, worker and artifact identity. |
| `packages/flutter_tinyasr/web/workers/tinyasr_worker.js` | `assets/packages/flutter_tinyasr/web/workers/tinyasr_worker.js` | Same-origin classic worker that owns Wasm memory and C API handles. |
| `packages/flutter_tinyasr/web/runtime/tinyasr.wasm` | `assets/packages/flutter_tinyasr/web/runtime/tinyasr.wasm` | TinyASR API 10, single-thread SIMD128 runtime. |

## Public model lifecycle

The Web backend implements offline `model.all`/`get`, explicit verified
`model.download`, `load`, `loadFromAsset`, `installed`, `isInstalled`,
`warmup`, `unload` and `remove`. It loads explicitly selected
model bytes through the package worker, reports language metadata from the
loaded TinyASR handle, tracks ownership per `FlutterASR` instance and uses the
browser model store for installation state. Loading an external file or
Flutter asset does not install or overwrite it. Removing a loaded model fails
with `modelInUse`; unload is idempotent.

`runtime.info()` reports browser capabilities without fetching the package
manifest or starting a worker. Catalog listing reads a bundled Flutter asset
and makes no network request. `model.download` fetches only after an explicit
call, verifies pinned compressed and installed identities, and writes transfer
chunks to temporary IndexedDB records before atomically installing artifacts.
IndexedDB staging and quota-failure paths have controlled Chrome tests. Browser
fetches to model hosts require that host to allow the app origin with CORS.
Explicit `warmup()` performs package identity and runtime checks. Public
one-shot transcription uses this worker for file, encoded-byte and raw-PCM
inputs. Its one-shot and live PCM public API paths passed on Chrome 159 on
macOS arm64 with Dart JavaScript and Dart Wasm. TinyLID detection and automatic
language selection, TinyPar formatting, context bias, transcript exports, and
monitoring lifecycle paths also have JavaScript/Wasm browser tests recorded in
[`docs/testing.md`](testing.md). The browser evidence is limited to the exact
Chrome/toolchain rows there and does not establish support in other browsers or
platforms.

`WebRuntimeAssets` reads the package manifest through Flutter's asset bundle,
resolves browser URLs from `document.baseURI`, and adds each SHA-256 as a
versioned query parameter. This keeps both resources below an app deployed at
`/` or a path such as `/voice/`. Startup rejects an unexpected upstream/API,
worker build identity, Wasm checksum, response MIME type, or runtime C API.
The worker and Wasm must be on the application origin.

The package manifest is checked against `native/upstream/tinyasr.lock.json`,
the one listed source patch and the checked-in license notice by
`scripts/check_web_assets.py`. Rebuild the candidate from a fresh checkout of
the pinned upstream revision with:

```sh
bash scripts/package_web_candidate.sh "$UPSTREAM_DIR"
```

That command runs the locked source checks, patch validation, upstream Rust
unit/doc tests and the pinned Rust 1.98.1 Wasm build before updating the
candidate and package manifest. The output is an engineering candidate and
does not authorize a release or redistribution.

## Hosting requirements

- Serve the Wasm file as `application/wasm`. A missing, HTML, incompatible or
  checksum-mismatched response fails startup with `runtimeUnavailable`.
- Permit the packaged worker with `worker-src 'self'` and its Wasm fetch with
  `connect-src 'self'`. The tested Flutter/XFile smoke policy adds `blob:` to
  `connect-src` for app-created object URLs and includes
  `script-src 'self' 'wasm-unsafe-eval'` for WebAssembly compilation. Apps
  should merge the sources they need into their own policy and retain their
  other requirements.
- Flutter renderer assets are separate from this SDK package. The clean
  consumer smoke builds with `--no-web-resources-cdn`, which places the
  matching Flutter SDK CanvasKit files under the app base. An app can use
  Flutter's normal CDN arrangement if its CSP permits that source.
- Keep both files under the Flutter app's configured base path. The default
  runtime does not accept a cross-origin worker or Wasm location.
- The artifact is single-threaded and requires WebAssembly SIMD128. It does
  not require `SharedArrayBuffer`, COOP/COEP, or cross-origin isolation. No
  scalar fallback or threaded mode is shipped by this candidate.
- The SDK does not register a service worker, change host headers or reload
  the page. App-owned caching may use the manifest hashes as cache identity.
  The application must arrange its own caches if it wants resources to be
  available during an offline cold launch.
- The package runtime smoke deliberately blocks model-network access and uses
  explicitly supplied local model bytes. A consuming app that fetches a BYOM
  URL must obey that source's CORS policy; the SDK worker does not proxy or
  relax cross-origin rules. Remote model fetching is not part of this package
  asset proof.

After the runtime and explicitly selected model bytes are available, the
inference path performs no model-catalog, audio, transcript or telemetry
requests. That does not make an uncached first load work offline. Browser model
storage and its persistence limits are described in the Web storage section of
the distribution and model specifications.

## Verification scope

`scripts/test_clean_web_consumer.py` exports the committed candidate package,
creates a separate Flutter app, and verifies that Flutter includes the
manifest, worker and Wasm files in its build output. Its full mode runs real
inference from both normal Dart-to-JavaScript and Dart Wasm builds at `/` and a
non-root path under Chrome, with a restrictive same-origin CSP and no
cross-origin isolation. It also checks missing worker, bad MIME, stale worker
identity, Wasm checksum mismatch and runtime lifecycle behavior.

The public Web model lifecycle and private worker inference evidence applies
only to the exact Chrome/macOS/toolchain combination recorded in
`docs/testing.md`. It does not establish Safari, Firefox, mobile browser, other
operating systems or device compatibility. The Issue #3 public transcription
smoke is documented separately in `docs/testing.md`.
