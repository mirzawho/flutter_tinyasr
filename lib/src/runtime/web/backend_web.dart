import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../../audio/audio_source.dart';
import '../../errors/asr_exception.dart';
import '../../model/asr_model.dart';
import '../runtime_info.dart';
import '../runtime_backend.dart';
import '../../transcribe/transcript.dart';

RuntimeBackend createRuntimeBackend(Object ownerToken) =>
    UnavailableRuntimeBackend(
      RuntimeInfo(
        platform: AsrPlatform.web,
        backend: RuntimeBackendKind.web,
        runtimeAvailable: false,
        workerApiAvailable: null,
        secureContext: web.window.isSecureContext.toDart,
        reason: 'Web TinyASR and worker assets are not packaged yet.',
      ),
      ownerToken: ownerToken,
      transcriber: _WebBootstrapTranscriptionBackend(),
    );

final class _WebBootstrapTranscriptionBackend implements TranscriptionBackend {
  @override
  Future<Transcript> transcribe(
    AudioSource source, {
    required AsrModel model,
    required String language,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) async {
    if (source is PathAudioSource) {
      throw const AsrException(
        AsrExceptionCode.unsupportedPlatform,
        'Transcription from a native file path is unavailable on Web.',
      );
    }
    throw const AsrException(
      AsrExceptionCode.runtimeUnavailable,
      'The Web TinyASR runtime is not packaged yet.',
    );
  }

  @override
  Stream<TranscriptUpdate> stream(
    PcmStreamAudioSource source, {
    required AsrModel model,
    required String language,
  }) => Stream<TranscriptUpdate>.error(
    const AsrException(
      AsrExceptionCode.runtimeUnavailable,
      'The Web TinyASR runtime is not packaged yet.',
    ),
  );
}
