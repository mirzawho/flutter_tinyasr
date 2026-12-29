import '../runtime_info.dart';
import '../runtime_backend.dart';
import '../../transcribe/transcription_backend.dart';
import 'web_model_store.dart';
import 'web_worker_client.dart';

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
  late final TranscriptionBackend _transcriber = PcmTranscriptionBackend(
    _modelStore.beginRecognition,
    startLiveSession: _modelStore.beginLiveRecognition,
  );
  Future<RuntimeInfo>? _infoFuture;
  Future<void>? _disposeFuture;

  @override
  Object get ownerToken => _fallback.ownerToken;

  @override
  ModelStore get modelStore => _modelStore;

  @override
  TranscriptionBackend get transcriber => _transcriber;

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
    return RuntimeInfo(
      platform: AsrPlatform.web,
      backend: RuntimeBackendKind.web,
      runtimeAvailable: true,
      workerApiAvailable: true,
      secureContext: _capabilities.secureContext,
      webAssemblySimd128Available: true,
      // The actual package identity and Wasm C API are checked only after an
      // explicit model warmup; runtime.info() does not fetch package assets.
      reason: 'Web Worker and SIMD128 are available; packaged assets are checked during model warmup.',
    );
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
