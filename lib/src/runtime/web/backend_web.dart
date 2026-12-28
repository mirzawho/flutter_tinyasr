import '../../audio/audio_source.dart';
import '../../errors/asr_exception.dart';
import '../../model/asr_model.dart';
import '../runtime_info.dart';
import '../runtime_backend.dart';
import '../../transcribe/transcript.dart';
import 'web_model_store.dart';
import 'web_worker_client.dart';
import 'web_runtime_assets.dart';

RuntimeBackend createRuntimeBackend(Object ownerToken) {
  final capabilities = WebWorkerClient.detectCapabilities();
  final fallback = UnavailableRuntimeBackend(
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
  return _WebRuntimeBackend(
    fallback,
    WebModelStore(ownerToken: ownerToken),
    capabilities,
  );
}

String _unavailableReason(WebRuntimeCapabilities capabilities) {
  if (!capabilities.workerAvailable) {
    return 'Dedicated Web Workers are unavailable in this browser.';
  }
  if (!capabilities.simd128Available) {
    return 'The pinned TinyASR Wasm artifact requires SIMD128.';
  }
  return 'Packaged runtime assets are checked when the Web model is warmed.';
}

final class _WebRuntimeBackend implements RuntimeBackend {
  _WebRuntimeBackend(this._fallback, this._modelStore, this._capabilities);

  final UnavailableRuntimeBackend _fallback;
  final WebModelStore _modelStore;
  final WebRuntimeCapabilities _capabilities;
  Future<RuntimeInfo>? _infoFuture;
  Future<void>? _disposeFuture;

  @override
  Object get ownerToken => _fallback.ownerToken;

  @override
  ModelStore get modelStore => _modelStore;

  @override
  TranscriptionBackend get transcriber => _fallback.transcriber;

  @override
  LanguageBackend get languages => _fallback.languages;

  @override
  MetricsSource get metrics => _fallback.metrics;

  @override
  LogSource get logs => _fallback.logs;

  @override
  Future<RuntimeInfo> getInfo() => _infoFuture ??= _readInfo();

  Future<RuntimeInfo> _readInfo() async {
    if (!_capabilities.workerAvailable || !_capabilities.simd128Available) {
      return _fallback.getInfo();
    }
    try {
      await WebRuntimeAssets.load();
      return RuntimeInfo(
        platform: AsrPlatform.web,
        backend: RuntimeBackendKind.web,
        runtimeAvailable: true,
        workerApiAvailable: true,
        secureContext: _capabilities.secureContext,
        webAssemblySimd128Available: true,
        // The package manifest pins API 10; the actual Wasm API is checked by
        // worker startup on the first explicit model warmup.
        reason: 'Packaged TinyASR Web assets are available; the Wasm API is checked during model warmup.',
      );
    } on Object catch (error) {
      return RuntimeInfo(
        platform: AsrPlatform.web,
        backend: RuntimeBackendKind.web,
        runtimeAvailable: false,
        workerApiAvailable: true,
        secureContext: _capabilities.secureContext,
        webAssemblySimd128Available: true,
        reason:
            'The packaged TinyASR Web asset manifest is unavailable or invalid ($error).',
      );
    }
  }

  @override
  Future<void> dispose() => _disposeFuture ??= _dispose();

  Future<void> _dispose() async {
    Object? firstFailure;
    try {
      await _modelStore.dispose();
    } on Object catch (error) {
      firstFailure = error;
    }
    try {
      await _fallback.dispose();
    } on Object catch (error) {
      firstFailure ??= error;
    }
    if (firstFailure != null) throw firstFailure;
  }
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
