# ADR 0005: Decode a bounded set of compressed audio formats

**Status:** accepted for Issue #7; platform claims remain tied to the evidence in [compressed audio support](../compressed-audio.md).

## Decision

Use pinned, pure Rust Symphonia `0.6.1` with `symphonia-opus` `0.1.3` behind the existing TinyASR C API worker boundary. Enable only AAC, FLAC, ISO BMFF, Matroska/WebM, MP3 and Ogg features, plus the separate Opus decoder. Accept MP3, AAC-LC audio-only M4A, Ogg/Opus, WebM/Opus and FLAC. Reject other codec/container pairs and any video track.

The C function receives one complete encoded byte slice and returns an allocated mono float32 buffer at 16 kHz. Dart frees the Rust buffer in a `finally` path on both native and Web workers. Encoded input is limited to 16 MiB, decoded output to 60 seconds, sample rates to 8–192 kHz and channel counts to one or two. The decoder checks declared duration before allocating where metadata allows and checks output size while decoding. Cancellation is cooperative around the synchronous decode call; a call already in progress is allowed to finish before its output is discarded and memory is released.

File and byte sources use content sniffing with an optional checked format hint. Compressed formats are whole-file inputs; WAV and raw PCM keep their existing incremental behavior. The decoder is a preprocessing step and does not change `FlutterASR` ownership, model, language or transcription APIs.

## Alternatives

| Option | Benefits | Costs for this package |
| --- | --- | --- |
| Platform decoders | Existing native implementations may be fast and integrated with each OS. | Different format coverage and behavior across Android, Apple, Windows and Linux; Web needs a separate path. Separate native APIs and channel/timing behavior would make the public platform matrix difficult to keep consistent. |
| FFmpeg | Broad container and codec coverage with mature parsing. | Much larger and broader than the required audio-only formats; adds platform-specific builds and distribution work, plus LGPL/GPL configuration and notice obligations. A Web build adds another large Wasm dependency. |
| Symphonia plus a pure Rust Opus decoder | One Rust path can be built for native and Wasm; feature flags select the needed demuxers/codecs; Cargo locks and source archives can be pinned and packaged. | Whole-file input and a synchronous decoder; MPL-2.0 notices and source are required; the Wasm artifact grows. |

## License and source

`0002-compressed-audio-decoder.patch` pins the direct crate versions and includes the root and Web Cargo lockfiles. `native/upstream/rust-dependencies.json` records every locked registry crate, its license expression and the lock checksum. Corresponding-source bundles include all 26 exact `.crate` archives and verify them against those checksums. The MPL-2.0 text is bundled and registered with Flutter's license registry. `symphonia-opus` includes attributed excerpts from IETF RFC 6716, 7845 and 8251 under IETF TLP 5 section 3.c; the complete crate archive preserves its attribution text.

## Validation and size

The required platform matrix is in [compressed audio support](../compressed-audio.md). Each `supported` entry needs real decode-and-recognize inference from each listed container/codec on that platform, through both byte and file APIs, compared with the same WAV source. A compile-only build does not qualify a format. The FLEURS-derived fixtures, provenance, FFmpeg commands and SHA-256 values are in `test/fixtures/audio/`.

The existing Web Wasm artifact was 877,668 bytes. The fresh pinned decoder candidate is 2,278,632 bytes, an increase of 1,400,964 bytes. The packaged corresponding-source archive is 2,057,225 bytes. The macOS arm64 dynamic library is 3,953,856 bytes. The tested artifact revisions, API version, browser version and format evidence are recorded in the platform matrix. Android and iOS remain unverified; Linux evidence is limited to Ubuntu 22.04 x86_64 and Windows evidence to Server 2022 x86_64.

The decode path is whole-file, not streaming: it admits at most 16 MiB of encoded input and returns at most 3,840,000 bytes (60 seconds of mono float32 at 16 kHz). At the output limit, the C boundary has both its output buffer and the Rust result vector during the copy, so those controlled buffers total about 24.5 MB including the encoded buffer. This excludes the caller/worker input copy, codec internals and allocator overhead; the limit is a bound, not a measured peak-RSS result.
