import '../../audio/audio_source.dart';
import '../../errors/asr_exception.dart';
import '../../model/asr_model.dart';
import '../runtime_info.dart';
import '../runtime_backend.dart';
import '../../transcribe/transcript.dart';
import 'web_worker_client.dart';

RuntimeBackend createRuntimeBackend(Object ownerToken) {
  final capabilities = WebWorkerClient.detectCapabilities();
  return UnavailableRuntimeBackend(
    RuntimeInfo(
      platform: AsrPlatform.web,
      backend: RuntimeBackendKind.web,
      runtimeAvailable: false,
      workerApiAvailable: capabilities.workerAvailable,
      secureContext: capabilities.secureContext,
      webAssemblySimd128Available: capabilities.simd128Available,
      reason: _unavailableReason(capabilities),
    ),
    ownerToken: ownerToken,
    transcriber: _WebBootstrapTranscriptionBackend(),
  );
}

String _unavailableReason(WebRuntimeCapabilities capabilities) {
  if (!capabilities.workerAvailable) {
    return 'Dedicated Web Workers are unavailable in this browser.';
  }
  if (!capabilities.simd128Available) {
    return 'The pinned TinyASR Wasm artifact requires SIMD128.';
  }
  return 'TinyASR Web Worker and Wasm assets are not packaged yet.';
}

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
