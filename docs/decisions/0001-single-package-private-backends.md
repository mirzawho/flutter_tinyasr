# ADR 0001: One public package with private native and Web backends

- **Status:** accepted by the maintainer in [roadmap issue #12](https://github.com/mirzawho/flutter_tinyasr/issues/12).
- **Date:** 2026-12-28 (specification record; no backend implementation is claimed).

## Decision

Publish one planned Flutter package, `flutter_tinyasr`, with a shared typed `FlutterASR()` API. Keep native FFI and Web Worker/Wasm execution as private backends. Native pointers, worker/session objects and backend-specific imports do not enter public API.

## Context

The accepted product requires Android, iOS, macOS, Windows, Linux and Web from the first release while keeping consumer code small and independent of Rust, FFI details and JavaScript workers. The prior roadmap's staged desktop/Web plan conflicts with that accepted requirement and is superseded.

## Consequences

- Shared namespace methods and value types must have explicit cross-platform availability and error behavior.
- Native worker/FFI and Web Worker/Wasm implementations have distinct packaging and verification tasks.
- Dart native-only imports must be isolated from Web; normal Flutter Web and Dart Wasm need separate evidence.
- No package split or platform deferral is introduced. Packaging hooks and browser storage are still evidence-backed implementation choices owned by later issues.

## Evidence still required

This decision records architecture scope, not successful builds. Issues #11, #17, #18 and #21–#25 establish backend/storage/package evidence; #30–#31 qualify reproducible artifacts and consumers.
