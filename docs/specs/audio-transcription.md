# Audio and transcription specification

**Status:** approved core contract; incremental WAV/PCM normalization and one-shot recognition are implemented by issues #20 and #3. Lazy native and browser live PCM recognition, event reduction, bounded buffering and cancellation are implemented by issue #4. Explicit TinyLID detection and one-language `auto` selection are implemented by issue #8. Issue #7 defines compressed format pairs and bounded whole-file decoding; runtime evidence is recorded per platform in [testing](../testing.md).

**Specification version:** 1.0 (design contract).

## Requirements and issues

| Requirement | Issues | Scenarios |
| --- | --- | --- |
| AUDIO-001, TRANS-001 | #20, #3, #8, #10 | AUD-01 through AUD-07 and LANG-01 through LANG-06. |
| LIVE-001 | #4 | AUD-08 through AUD-13. |
| AUDIO-002 | #7 | AUD-14; compressed formats have a separate tested platform matrix. |
| FMT-001 | #9 | FMT-01 and FMT-02. |
| RESULT-001 | #10 | RES-01 through RES-03. |

## Input boundary

`transcribe.fromFile(XFile)` accepts a selected encoded file on all targets when the platform reader supports that container. Native `fromPath(String)` is a native convenience and is unsupported on Web. `fromBytes(Uint8List)` is encoded audio. `fromPcm(Uint8List)` and `stream(Stream<Uint8List>)` are raw PCM. No method guesses PCM as a container or a raw Opus packet as a complete file.

Issue #20 guarantees incremental RIFF/WAVE PCM16 and IEEE float32 little-endian input, plus raw PCM16 and float32 input, on native and Web. Supported input rates are 8,000–192,000 Hz and channel counts are 1–8. WAVE extensible, RF64, RIFX, compressed WAV and multiple `data` chunks are unsupported. WAV parsing validates RIFF/chunk bounds and frame alignment, skips unknown chunks including odd-byte padding, and accepts extension bytes after the base 16-byte `fmt ` fields.

Issue #7 supports these exact compressed container/codec pairs: MP3 audio, AAC-LC in audio-only M4A/ISO BMFF, Opus in Ogg, Opus in WebM, and FLAC. Video tracks, other AAC profiles, other codecs, raw Opus packets and unsupported container/codec combinations fail. File and byte sources are content-sniffed; the optional `fromBytes(format:)` hint must match the detected content. Compressed inputs are complete files, capped at 16 MiB encoded and 60 seconds after decode. The decoder accepts 8,000–192,000 Hz and one or two channels, downmixes to mono float32 at 16 kHz, and preserves source timing within the tested 10 ms tolerance. Longer input is rejected with `bufferOverflow` before recognition. Compressed decoding uses a whole-file buffer, unlike incremental WAV/PCM reads.

Native and Web decoder calls run on their respective worker isolates. Cancellation is checked before and after the synchronous codec call; it does not interrupt a codec call already in progress. The worker waits for the call to settle, releases decoded and encoded buffers, then returns cancellation. `runtime.info()` reports each compressed format as unknown until that format has successfully decoded on the active runtime, supported after a successful decode, and unsupported when the decoder is absent or rejects that format. The static platform evidence and current artifact status are recorded in [compressed audio support](../compressed-audio.md).

## Normalization

Validate container headers, chunk lengths, duration arithmetic, channels, sample rate, PCM frame alignment and finite float values before inference. Float32 values outside [-1, 1], NaN and infinity are rejected. Read long files incrementally in at most 4 KiB source blocks and yield between blocks; normalized blocks are at most 32,000 samples (two seconds). Carry incomplete frames across chunk boundaries. Downmix by arithmetic mean without clipping, then linearly interpolate to mono float32 at 16 kHz in [-1, 1]. This small dependency-free resampler preserves duration and has no anti-aliasing filter; audio quality beyond correctness signals is not benchmarked. Known file/byte duration is derived from validated frame count and source rate; a live PCM stream has unknown duration. No whole-file duplicate buffer is required for long inputs.

Files and bytes are caller-owned and read-only. The SDK may copy bounded chunks needed by a worker but does not mutate or retain source data after the operation settles. Unsupported/malformed input fails with `unsupportedAudioFormat` or `invalidAudio` before native use.

## Recognition contract

All methods require an instance-owned recognizer `AsrModel` and a `language` value. An explicit code must be compatible with validated model metadata. `language: 'auto'` requires an instance-owned TinyLID `languageModel`; optional `candidates` default to the recognizer's supported codes and must be unique exact codes supported by both the recognizer and LID model. Candidate validation happens before audio subscription or recognition. Missing models never trigger downloads; an unsupported language never silently falls back. First use may warm an already installed model. TinyLID detects once before one recognizer session, so each operation uses exactly one language.

## Automatic language policy

TinyLID receives normalized mono float32 at 16 kHz and inspects no more than 30 seconds. Standalone `language.detect` returns `hasSpeech: false` with null language/probability when the compatible VAD finds no speech. If speech exists but TinyLID cannot select one candidate, language and probability remain null while `hasSpeech` is true. TinyLID probability is relative to the supplied candidate set and is not calibrated. Auto accepts a detected code only when it is in both the candidate set and recognizer metadata and its candidate-relative probability is at least 0.6. This is a fixed SDK decision rule based on the pinned upstream example's final check; it is not a universal confidence claim. No speech, no candidate result or a lower probability returns `languageUndetermined` from auto recognition. A caller that wants exactly one language can pass that code explicitly.

Auto live PCM observes at most the first five seconds of input. If the stream ends before five seconds, it detects from the available prefix; an empty stream returns `languageUndetermined`. After one successful detection, the SDK replays the entire observed prefix and any part of the current chunk beyond the prefix before reading and forwarding later chunks. The recognition session therefore receives each input sample once and in source order. Cancelling the consumer cancels detection and input and waits for owned runtime work to settle.

`fromFile`, `fromPath`, `fromBytes` and `fromPcm` return `Future<Transcript>`. Optional `onWords` receives each non-empty immutable batch of new words in source order, including words emitted by final flush. Optional progress is based on actual processed audio and is monotonic; total duration/fraction is null when unknown. Cancellation is cooperative between decode/native calls. A successful call flushes decoder/recognizer state before returning.

`Transcript` contains text, immutable words and source-relative timestamps, `audioDuration`, `processingDuration`, optional inference and elapsed durations, ratios only when denominators/measurements exist, and nullable `hasSpeech`. `hasSpeech` is true/false only from a reliable backend/VAD indicator. Empty text alone is not proof of no speech. If no reliable signal exists, `hasSpeech` is null. The pinned TinyASR file API used by this implementation does not expose a reliable speech-presence result, so speech and silence may both return `hasSpeech == null`; silence may return an empty successful transcript. No speech, when positively detected by a future reliable signal, is an empty successful result rather than an error.

Do not add per-word confidence unless the pinned runtime provides it. Preserve token joining, punctuation, scripts and raw timestamp semantics; do not normalize arbitrary whitespace. No-transcript logging or path capture is permitted.

## Streaming event and ownership contract

`stream` accepts single-subscription chunks of raw interleaved PCM and starts only on listen. It validates sample rate/channel/encoding, subscribes to input and keeps bounded normalized buffering. It does not own microphone permissions or recorder shutdown.

- `partialText` replaces the prior partial; consumers render `text` as the current complete snapshot rather than concatenating partials.
- Committed words extend `committedText`; final TinyPar formatting may explicitly replace prior committed text when that feature is enabled.
- End-of-utterance is a probabilistic event, not stream completion.
- Normal input completion drains buffered input, flushes native state and emits exactly one `isFinal == true` update.
- Subscription cancellation cancels the input and job, releases resources safely and does not promise a final update.
- Input errors propagate; a failed/cancelled stream has no successful final. No event is emitted after terminal completion.
- Live PCM input is frame-preserving and incrementally normalized. Ordinary source events are limited to approximately one second of normalized audio (16,001 estimated samples, including rounding headroom). A single isolated event up to four seconds is accepted only when no other such event is outstanding; a larger or overlapping oversize event fails with `bufferOverflow`. This bounds the raw event retained by the normalizer while allowing existing multi-second single-event input. The live normalizer emits independent blocks of at most 320 ms/5,120 samples; the private worker request cap remains two seconds/32,000 samples.
- The pending input queue is capped at two seconds/32,000 estimated normalized samples. A cooperative single-subscription source is paused at the high watermark of 15,999 pending samples, which reserves enough room for the largest ordinary next event; it resumes at or below 8,000 pending samples. The currently-normalized raw input chunk is accounted separately and can be at most four seconds; the normalized block and worker staging copy are bounded independently. A broadcast or otherwise noncooperative producer cannot be paused and receives a typed `bufferOverflow` when it exceeds admission. Subscription pause is a request to the source: bytes already buffered by a recorder or another producer remain caller-owned and are outside the SDK bound. A source must stop or report a gap if its capture layer cannot honor pause; the SDK does not claim that pausing a Dart subscription pauses physical capture.
- The PCM format accepts at most 192 kHz, eight channels, and float32. At that maximum, one isolated four-second raw event is 24,576,000 bytes and a two-second pending raw queue is at most 12,288,000 bytes by duration (about 36.9 MB of raw payload references together). Accepted stream chunks are snapshotted into exact-length SDK buffers before queueing, so reusing or mutating an emitted `Uint8List` does not change accepted audio. Automatic language adds a five-second copied detection prefix; its broadcast hold queue remains capped at two seconds. These are payload estimates, not process-RSS limits: source `Uint8List` views can retain a larger backing buffer, recorder/plugin buffers are producer-owned, and runtime/model allocations are separate. The live normalizer owns a 5,122-float reusable buffer (~20.0 KiB) and returns blocks of at most 5,120 floats (~20.0 KiB). The native worker explicitly copies each block into a new `Float32List`, transfers it, materializes it in the worker, then allocates and fills a native float buffer before the C call; the exact transient overlap and TinyASR session allocations are not represented by the raw queue cap.

## Formatting and result utility increments

Issue #9 owns optional context bias and TinyPar. Context is passed as the pinned API's description field with title/caption null and score 0 (the upstream default 1.5); it is owned by one file or live session and cannot leak into a later call. TinyPar is an explicit, instance-owned `ModelKind.paragraphFormatting` handle with pinned source revision and compatibility. The worker leases and verifies the artifact, attaches it only while the recognizer is idle, and clears model-level state after completion, cancellation or setup failure. File `onWords` callbacks remain incremental; the returned `Transcript` is authoritative for the complete formatted result. Live final `replace` updates replace the entire committed sequence, including newline tokens and join markers. Consumers render each `TranscriptUpdate.text` as the current snapshot.

Issue #10 owns pure Dart result helpers exposed by `TranscriptResultUtilities`: `toJson()`, `toSrt()`, `toVtt()` and `wordAt(Duration)`. JSON schema version 1 preserves text, nullable language/speech state, exact microsecond durations, timed words, join metadata and nullable metrics; it contains no model handles or source paths. Subtitle export consumes only final `Transcript` snapshots. Cues contain at most two lines of 42 Unicode code points and target six seconds, with boundaries at sentence endings, paragraph markers and pauses of at least 1.5 seconds. A single word stays intact even if it exceeds a line/duration target. Invalid or non-positive word intervals are omitted. Timestamps round to nearest millisecond with carry; a positive interval that rounds to zero is emitted as one millisecond. Cue order is chronological with source-order ties. WebVTT starts with `WEBVTT` and a blank line; SRT numbers cues from one. Both escape `&`, `<` and `>` while preserving Unicode and joining. `wordAt` uses `[start, end)`, returns null outside `[0, audioDuration)`, ignores formatting-only/untimed words, and resolves overlap to the latest start (first source word on equal starts).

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
- **TRANS-01:** equivalent WAV file, encoded-byte and normalized PCM inputs produce the same transcript and timed words for the selected English/Persian model on the verified native and browser candidates; final words are delivered once through `onWords`.
- **AUD-08:** stream does no work before listen and allows one subscription.
- **AUD-09:** partial replacement, commit and optional final replacement semantics are stable.
- **AUD-10:** end-of-utterance does not finalize a stream.
- **AUD-11:** normal completion drains and flushes once; exactly one final update is emitted.
- **AUD-12:** cancellation/error release session/input without false final or resource leak.
- **AUD-13:** slow/non-pausable input stays within the stated bound and fails deterministically on overflow.
- **AUD-14:** compressed-format claims are backed by actual container/codec tests on each listed platform.
- **LANG-01:** `language.all` returns exact catalog or selected-model codes without loading TinyLID or making a network request.
- **LANG-02:** standalone detection accepts only an explicit TinyLID model and returns real candidate-relative code/probability or the documented no-speech result.
- **LANG-03:** auto requires a TinyLID model, validates unique candidate codes against the recognizer before input starts, and opens one recognizer session with the selected code.
- **LANG-04:** silence, an empty/short live stream and speech with no accepted candidate follow the documented `languageUndetermined` policy without a default language.
- **LANG-05:** live auto buffers a five-second maximum prefix, replays prefix and chunk tail exactly once, and cancels input/model work safely.
- **LANG-06:** custom TinyLID and required VAD BYOM load on native and browser; missing or incompatible dependencies fail without an implicit network request.
