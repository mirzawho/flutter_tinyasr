# Flutter TinyASR test app checklist

Record the device model, OS version, app candidate identity, model ID, language,
and test outcome. Do not put user audio or transcript text in GitHub comments,
CI output, or public diagnostics. The in-app report intentionally omits content.

## Model library

- [ ] On a clean install with networking disabled, open **Models**. Confirm that
  every catalog row appears, including auxiliary model kinds, without starting
  a worker or requesting a download.
- [ ] Search by model name, ID, and language. Check **All**, **Recognizers**,
  **Auxiliary**, and **Installed** filters and inspect revision, language,
  artifact, compatibility, size, and source metadata.
- [ ] With networking enabled, explicitly download a recognizer. Observe actual
  byte and phase progress, cancel a transfer, retry it, and verify installed
  state. The app must not download on launch or selection.
- [ ] Select an installed recognizer and a language from its returned metadata.
  Load it, confirm loaded and installed are shown separately, unload it, confirm
  removal is disabled while loaded, then remove it after confirmation and
  download it again.
- [ ] Download and remove an auxiliary entry. Verify it is not offered as an
  inference recognizer. Removing one model must preserve shared files used by
  another installed model.

## Custom HTTPS model import

- [ ] Open **Models** and confirm no custom source is fetched before the form is submitted.
- [ ] Import a maintainer-approved recognizer with its matching VAD, immutable revision, and independently verified SHA-256 values. Confirm actual download progress, installation, and an error/retry path.
- [ ] Try an HTTP URL, URL with embedded credentials, malformed digest, and invalid ID. Confirm validation blocks submission.
- [ ] Select the imported model, enter its documented language code, and transcribe a licensed supported fixture. Confirm no language is guessed from missing catalog metadata.
- [ ] Remove the model after unloading it. Confirm source files outside SDK-managed storage are unaffected.

## File transcription

- [ ] After a successful recognition, open **Export transcript**, copy JSON,
  SubRip, and WebVTT in turn, and paste each into a local text editor. Confirm
  JSON retains the schema version and timed words, SRT has numbered cues, and
  WebVTT begins with its required header. Use each Save action and verify the
  selected local destination contains the expected bytes. Cancel a Save As
  dialog and confirm the app does not report a successful save. Confirm export
  is unavailable before recognition, after clearing, and while a new operation
  is replacing the previous result. No export content is sent to a remote
  service.
- [ ] Choose a tester-provided English WAV and Persian WAV supported by the SDK
  (PCM16 or float32). Confirm name, size, duration when present, model/language,
  progress, editable transcript, and copy action.
- [ ] Cancel the picker, retry with a valid file, then choose a malformed WAV.
  Confirm cancellation is quiet and malformed input shows an error without a
  successful result.
- [ ] Start a longer transcription and cancel it. Retry and confirm the new
  result is not mixed with the cancelled run.
- [ ] Confirm unsupported compressed formats are not presented as supported.

## Record, then transcribe

- [ ] Deny microphone access at the first prompt. Confirm no capture starts,
  then enable access in system settings and retry.
- [ ] Record personal speech, observe the elapsed timer, stop, and explicitly
  transcribe. Repeat, discard one take, then record and transcribe another.
- [ ] Confirm input is PCM16, 16 kHz, mono; the capture limit is displayed; and
  the operating system no longer shows microphone use after stopping or
  backgrounding the app.

## Live transcription

- [ ] Start a new live session and speak long enough to see both current partial
  and committed text before stopping.
- [ ] Observe an end-of-utterance marker and verify it does not claim the session
  has ended. Stop and finalize; confirm one final transcript update.
- [ ] Repeat and cancel a session. Cancellation must not claim a final result.
  Repeat again and check for duplicated words or stale text.
- [ ] Background the app during capture. Confirm the microphone and session stop
  safely and the app reports that no final result was created.

## Layout and diagnostics

- [ ] Check the workflows on a small phone viewport and inspect Persian and
  mixed-direction transcript text.
- [ ] Open **Diagnostics**. Verify runtime inspection does not load a model or
  claim inference success. Review the capability statuses and confirm unknown
  fields remain unavailable.
- [ ] Refresh one monitoring snapshot. Confirm process RSS/CPU are labeled
  process-wide, device/headroom fields stay separate, model allocations are
  described as estimates, and WebAssembly memory is not presented as process
  RSS. Use the model filter and confirm it narrows model/task details only.
- [ ] Start the monitoring stream and observe timestamped samples. Stop it and
  confirm samples stop; leave Diagnostics while active and confirm the
  subscription is cancelled.
- [ ] Start SDK log capture, perform an explicit model operation, and verify
  only stable component/event/error codes appear. Stop capture and clear the
  bounded event list. Copy the report and confirm it omits audio, transcript,
  credentials, and private source paths.
- [ ] Record simulator/emulator observations separately from physical device
  observations. An emulator or simulator does not satisfy physical-device
  acceptance.

Native fixture smoke tests are supplementary and use the exact candidate scripts
and local fixture paths listed in the matching build handoff. They do not replace
testing the three workflows above with tester-selected audio and speech.

## Advanced recognition

- [ ] In any recognition workflow, expand **Advanced recognition**. Confirm that
  TinyLID auto-language is unavailable until an auxiliary TinyLID model is
  explicitly installed from **Models**; opening the app or the panel must not
  download it.
- [ ] Install TinyLID, return to a recognition workflow, select the installed
  TinyLID model and enable automatic language. Run English and Persian inputs
  whose languages are supported by the selected recognizer. Confirm the result
  shows the selected language. Automatic selection chooses one language before
  recognition; it does not promise code switching.
- [ ] Enter optional context words and run the same audio with context enabled
  and cleared. Confirm the app reports normal processing and does not include
  context text in diagnostics or the copied diagnostic report.
- [ ] Install TinyPar and choose it under **Paragraph formatting**. Run an
  input, then turn formatting off and repeat. Confirm the selected TinyPar is
  only used for that operation and remains an explicitly managed model.
- [ ] Remove an auxiliary model from **Models**. Confirm automatic selection
  is disabled when TinyLID is no longer installed and formatting remains off
  when TinyPar is removed; no stale model ID is used by a later operation.
