# Changelog

This file records package changes by candidate version. It does not announce a
public release; the package remains unpublished while platform, source and
distribution acceptance gates are open.

## 0.1.0 — Unreleased candidate

- Add one `FlutterASR` entry point with model, transcription, language,
  monitoring, runtime and local diagnostic namespaces.
- Add offline catalog inspection, explicit checksum-verified model downloads,
  custom file/asset/HTTPS model registration, cancellation and safe lifecycle.
- Add file, encoded-byte, raw PCM and live PCM transcription with timed words,
  progress, context bias, optional TinyPar formatting and result export.
- Add explicit TinyLID detection and per-operation automatic language choice.
- Add tested compressed audio decoding for MP3, AAC-LC/M4A, Ogg/Opus,
  WebM/Opus and FLAC on the platform rows recorded in `docs/compressed-audio.md`.
- Add opt-in lifecycle, process and device monitoring with unavailable values
  kept null, plus bounded local diagnostics that omit user content.
- Add private native worker and Web Worker/Wasm execution boundaries and
  corresponding source/notice inventories.
- Record exact platform, runtime, browser and candidate evidence in
  `docs/testing.md`; no six-platform physical-device support claim is implied.
