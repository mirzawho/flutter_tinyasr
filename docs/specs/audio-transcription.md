# Audio and transcription specification

**Status:** approved core contract; implementations and format/platform support remain planned.

**Specification version:** 1.0 (design contract).

## Requirements and issues

| Requirement | Issues | Scenarios |
| --- | --- | --- |
| AUDIO-001, TRANS-001 | #20, #3, #10 | AUD-01 through AUD-07. |
| LIVE-001 | #4 | AUD-08 through AUD-13. |
| AUDIO-002 | #7 | AUD-14; compressed formats have a separate tested platform matrix. |
| FMT-001 | #9 | FMT-01 and FMT-02. |
| RESULT-001 | #10 | RES-01 through RES-03. |

## Input boundary

`transcribe.fromFile(XFile)` accepts a selected encoded file on all targets when the platform reader supports that container. Native `fromPath(String)` is a native convenience and is unsupported on Web. `fromBytes(Uint8List)` is encoded audio. `fromPcm(Uint8List)` and `stream(Stream<Uint8List>)` are raw PCM. No method guesses PCM as a container or a raw Opus packet as a complete file.

Initial guaranteed encoded input is validated PCM WAV. Initial raw PCM input is signed 16-bit little-endian; optional float32 little-endian is accepted only when its per-platform implementation is verified. Expanded MP3, AAC/M4A, OGG/Opus and FLAC support belongs to issue #7 and requires explicit tested container, codec and size limits per platform. Never infer support from an OS decoder alone.

## Normalization

Validate container headers, chunk lengths, duration arithmetic, channels, sample rate, PCM frame alignment and finite float values before inference. Read long files incrementally. Carry incomplete frames across chunk boundaries, downmix channels and resample to mono float32 at 16 kHz in [-1, 1]. Keep encoded decoding separate from native live PCM processing. No whole-file duplicate buffer is required for long inputs.

Files and bytes are caller-owned and read-only. The SDK may copy bounded chunks needed by a worker but does not mutate or retain source data after the operation settles. Unsupported/malformed input fails with `unsupportedAudioFormat` or `invalidAudio` before native use.

## Recognition contract

All methods require an instance-owned recognizer `AsrModel` and explicit `language` code. Language must be compatible with validated model metadata. Missing models never trigger downloads; unsupported language never silently falls back. First use may warm an already installed model. One operation selects one language; auto language and TinyLID are separately scoped by issue #8.

`fromFile`, `fromPath`, `fromBytes` and `fromPcm` return `Future<Transcript>`. Optional progress is based on actual processed audio and is monotonic; total duration/fraction is null when unknown. Cancellation is cooperative between decode/native calls. A successful call flushes decoder/recognizer state before returning.

`Transcript` contains text, immutable words and source-relative timestamps, `audioDuration`, `processingDuration`, optional inference and elapsed durations, ratios only when denominators/measurements exist, and nullable `hasSpeech`. `hasSpeech` is true/false only from a reliable backend/VAD indicator. Empty text alone is not proof of no speech. If no reliable signal exists, `hasSpeech` is null. No speech, when positively detected, is an empty successful result rather than an error.

Do not add per-word confidence unless the pinned runtime provides it. Preserve token joining, punctuation, scripts and raw timestamp semantics; do not normalize arbitrary whitespace. No-transcript logging or path capture is permitted.

## Streaming event and ownership contract

`stream` accepts single-subscription chunks of raw interleaved PCM and starts only on listen. It validates sample rate/channel/encoding, subscribes to input and keeps bounded normalized buffering. It does not own microphone permissions or recorder shutdown.

- `partialText` replaces the prior partial; consumers render `text` as the current complete snapshot rather than concatenating partials.
- Committed words extend `committedText`; final TinyPar formatting may explicitly replace prior committed text when that feature is enabled.
- End-of-utterance is a probabilistic event, not stream completion.
- Normal input completion drains buffered input, flushes native state and emits exactly one `isFinal == true` update.
- Subscription cancellation cancels the input and job, releases resources safely and does not promise a final update.
- Input errors propagate; a failed/cancelled stream has no successful final. No event is emitted after terminal completion.
- Pause upstream when the worker cannot accept data. The normalized queue is capped at two seconds/128 KiB. A source that outruns that cap after pause fails with `bufferOverflow` and is cancelled.

## Formatting and result utility increments

Issue #9 owns optional context bias and TinyPar. Context is per operation and cannot mutate or leak into another call. TinyPar is an explicit compatible auxiliary handle attached only to an idle recognizer. Final formatting may replace previously committed text; it never changes the event contract for operations without TinyPar.

Issue #10 owns pure Dart transcript helpers: `toJson()`, `toSrt()`, `toVtt()` and `wordAt(Duration)`. JSON is deterministic and preserves native script/join metadata. SRT/WebVTT use source-relative timestamps, stable cue grouping and escaping. `wordAt` has deterministic half-open interval boundaries and returns no word outside all intervals. Exact grouping and timestamp policy is fixed by #10 before implementation.

- **FMT-01:** context supplied for one operation does not affect a later operation or another model.
- **FMT-02:** TinyPar is explicit, validated and attached only while the recognizer is idle; final replacement is represented as a new snapshot.
- **RES-01:** JSON round-trips the documented result fields and escapes text safely.
- **RES-02:** SRT/WebVTT grouping, timestamp formatting and escaping pass boundary fixtures.
- **RES-03:** `wordAt` returns the correct word at start/end boundaries and null in gaps/outside the transcript.

## Errors and cancellation

Stable audio errors are `unsupportedAudioFormat`, `invalidAudio`, `unsupportedLanguage`, `modelNotInstalled`, `modelCorrupted`, `modelIncompatible`, `cancelled`, `resourceBusy`, `bufferOverflow`, `sessionClosed`, `engineDisposed`, `unsupportedPlatform` and `nativeError`. Do not expose unsafe native pointers, raw model paths or source bytes in exceptions/logs.

## Acceptance scenarios

- **AUD-01:** malformed WAV sizes, truncated chunks and unsupported encodings fail before FFI with `invalidAudio`/`unsupportedAudioFormat`.
- **AUD-02:** PCM16 frame alignment, valid rates/channels and finite float32 values are checked.
- **AUD-03:** `fromBytes` treats input as encoded; raw PCM succeeds only through PCM methods.
- **AUD-04:** long file decoding is incremental and bounded, including incomplete frames split across chunks.
- **AUD-05:** stereo downmix and resampling preserve time and normalized amplitude within tested tolerances.
- **AUD-06:** source file/bytes remain unchanged after success, failure and cancellation.
- **AUD-07:** each operation uses its supplied model/language and rejects incompatible pairs without fallback/download.
- **AUD-08:** stream does no work before listen and allows one subscription.
- **AUD-09:** partial replacement, commit and optional final replacement semantics are stable.
- **AUD-10:** end-of-utterance does not finalize a stream.
- **AUD-11:** normal completion drains and flushes once; exactly one final update is emitted.
- **AUD-12:** cancellation/error release session/input without false final or resource leak.
- **AUD-13:** slow/non-pausable input stays within the stated bound and fails deterministically on overflow.
- **AUD-14:** compressed-format claims are backed by actual container/codec tests on each listed platform.
