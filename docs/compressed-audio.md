# Compressed audio support

The SDK recognizes only these container/codec pairs:

| Public format | Container and codec | Decoder input constraints |
| --- | --- | --- |
| `AudioFormat.mp3` | MPEG audio with MP3 codec | Complete file, at most 16 MiB |
| `AudioFormat.aacM4a` | Audio-only ISO BMFF/M4A with AAC-LC | Complete file, at most 16 MiB; video tracks are rejected |
| `AudioFormat.opusOgg` | Ogg with Opus | Complete file, at most 16 MiB |
| `AudioFormat.opusWebM` | WebM/Matroska with Opus | Complete file, at most 16 MiB; video tracks are rejected |
| `AudioFormat.flac` | FLAC | Complete file, at most 16 MiB |

The decoder accepts 8,000–192,000 Hz and one or two channels, downmixes to mono float32 at 16 kHz, and limits decoded output to 60 seconds. `fromFile` and `fromPath` sniff container and codec content. `fromBytes` does the same; if its optional `format` hint is provided, a mismatch fails before decoding. Unsupported pairs report `unsupportedAudioFormat`; malformed or truncated files report `invalidAudio`; encoded-size or decoded-duration overflow reports `bufferOverflow`.

Compressed decoding runs in the native or Web worker. Its codec call is synchronous, so cancellation cannot interrupt a call already in progress. The worker waits for completion and frees encoded/output buffers before settling cancellation. WAV and raw PCM retain the existing incremental path. Live compressed streams are not supported.

## Platform evidence

Each supported status below requires successful public-API recognition from MP3, AAC-LC/M4A, Ogg/Opus, WebM/Opus and FLAC byte inputs and file inputs, compared with the source WAV result. Passing Rust decoder tests or a platform build alone is insufficient.

The fixtures must preserve the WAV transcript's word text and join markers, keep each word start/end within 150 ms of the WAV reference, and keep total audio duration within 10 ms. Those tolerances account for codec framing and resampling while catching a decoder that shifts the source timeline.

| Platform/runtime | Artifact and toolchain | MP3 | AAC-LC/M4A | Ogg/Opus | WebM/Opus | FLAC | Evidence |
| --- | --- | --- | --- | --- | --- | --- | --- |
| macOS arm64 | Pinned TinyASR `39021c5`, API 10; Rust 1.98.1; `libtinyasr.dylib` 3,953,856 bytes | Supported | Supported | Supported | Supported | Supported | `test/runtime/native/native_worker_smoke_test.dart`; public `fromFile` and `fromBytes` recognition for all five FLEURS fixtures. |
| Web, Chrome 159 | Pinned TinyASR `39021c5`, API 10; Rust 1.98.1; JavaScript and Dart Wasm; `tinyasr.wasm` 2,278,632 bytes | Supported | Supported | Supported | Supported | Supported | `scripts/test_web_runtime_smoke.sh`; both execution backends passed public `fromFile` and `fromBytes` recognition for all five fixtures. |
| Linux x86_64, Ubuntu 22.04 | Pinned TinyASR `39021c5`, API 10; Rust 1.98.1; GCC 11.4.0 | Supported | Supported | Supported | Supported | Supported | [Hosted candidate run 52718722501](https://github.com/mirzawho/flutter_tinyasr/actions/runs/52718722501); provisioned fixture suite passed public native worker tests for all five formats and both file/byte inputs. |
| Windows x86_64, Server 2022 | Pinned TinyASR `39021c5`, API 10; Rust 1.98.1; MSVC | Supported | Supported | Supported | Supported | Supported | [Hosted candidate run 52718722501](https://github.com/mirzawho/flutter_tinyasr/actions/runs/52718722501); provisioned fixture suite passed public native worker tests for all five formats and both file/byte inputs. |
| Android | Refreshed local Issue #51 candidate built from the pinned runtime with both patches; emulator smoke covered WAV only | Unknown | Unknown | Unknown | Unknown | Unknown | Android 16/API 36 ARM64 emulator passed core WAV/model lifecycle smoke; no compressed decode was run on Android. Physical and 16 KiB-page device results remain open. |
| iOS | Refreshed local Issue #51 candidate built from the pinned runtime with both patches; simulator smoke covered WAV only | Unknown | Unknown | Unknown | Unknown | Unknown | iPhone 17 Pro / iOS 26.5 ARM64 simulator passed core WAV/model lifecycle smoke; no compressed decode was run on iOS. The device IPA is unsigned and physical-device acceptance remains open. |

`RuntimeInfo` keeps each format `unknown` until a successful decode has run on that active runtime. It reports `unsupported` if the decoder export is absent or that runtime rejects the format. This runtime observation does not replace the artifact and platform evidence table. Decoder-enabled inference is verified on macOS arm64, Chrome JavaScript/Dart Wasm, Linux x86_64 Ubuntu 22.04 and Windows x86_64 Server 2022. Android and iOS candidates include the decoder patch but have only passed WAV inference; each compressed format remains unknown there. Other Linux/Windows configurations are also unverified.

Fixtures are short FFmpeg 9.1 derivatives of the pinned Google FLEURS English sample. Their dataset attribution, source revision, exact encode commands and SHA-256 values are recorded in [`test/fixtures/audio/`](../test/fixtures/audio/NOTICE.md) and its `manifest.json`. Decoder design and tradeoffs are documented in [ADR 0005](decisions/0005-compressed-audio-decoder.md).
