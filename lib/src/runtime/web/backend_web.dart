import '../../errors/asr_exception.dart';
import '../../language/pcm_language_backend.dart';
import '../../logs/asr_log_event.dart';
import '../../logs/local_asr_log_source.dart';
import '../../monitor/asr_snapshot.dart';
import '../../model/asr_model.dart';
import '../../transcribe/transcript.dart';
import '../runtime_info.dart';
import '../runtime_backend.dart';
import '../../transcribe/transcription_backend.dart';
import 'web_model_store.dart';
import 'web_worker_client.dart';

RuntimeBackend createRuntimeBackend(
  Object ownerToken,
  LocalAsrLogSource logs,
) => _WebRuntimeBackend(ownerToken, logs, WebWorkerClient.detectCapabilities());

final class _WebRuntimeBackend implements RuntimeBackend {
  _WebRuntimeBackend(this._ownerToken, this._logs, this._capabilities) {
    _fallback = UnavailableRuntimeBackend(
      _readInfo(),
      ownerToken: _ownerToken,
      logs: _logs,
    );
    _modelStore = WebModelStore(
      ownerToken: _ownerToken,
      onRuntimeStarting: _runtimeStarting,
      onRuntimeReady: _runtimeReady,
      onRuntimeFailure: _runtimeFailed,
    );
    _metrics = _WebMetricsSource(_modelStore);
  }

  final Object _ownerToken;
  final LocalAsrLogSource _logs;
  final WebRuntimeCapabilities _capabilities;
  late final UnavailableRuntimeBackend _fallback;
  late final WebModelStore _modelStore;
  late final MetricsSource _metrics;
  late final TranscriptionBackend _transcriber = PcmTranscriptionBackend(
    _modelStore.beginRecognition,
    startLiveSession: _modelStore.beginLiveRecognition,
    decodeEncodedAudio:
        (bytes, {required model, required format, cancellation}) async {
          try {
            final samples = await _modelStore.decodeAudio(
              bytes,
              model: model,
              cancellation: cancellation,
            );
            _verifiedCompressedFormats.add(format);
            _unsupportedCompressedFormats.remove(format);
            return samples;
          } on AsrException catch (error) {
            if (error.code == AsrExceptionCode.unsupportedAudioFormat) {
              _unsupportedCompressedFormats.add(format);
            }
            rethrow;
          }
        },
  );
  late final LanguageBackend _languageBackend = PcmLanguageBackend(_modelStore);
  int? _apiVersion;
  int? _effectiveThreads;
  bool? _compressedAudioDecoderAvailable;
  final Set<AudioFormat> _verifiedCompressedFormats = {};
  final Set<AudioFormat> _unsupportedCompressedFormats = {};
  String? _selectedArtifact;
  String? _startupFailureCode;
  bool _startupAttempted = false;
  bool _startupInProgress = false;
  bool _disposed = false;
  Future<void>? _disposeFuture;
  late final AsrDiagnostics _diagnostics = AsrDiagnostics(_logs);

  @override
  Object get ownerToken => _ownerToken;

  @override
  RuntimeBackendKind get kind => RuntimeBackendKind.web;

  @override
  ModelStore get modelStore => _modelStore;

  @override
  TranscriptionBackend get transcriber => _transcriber;

  @override
  LanguageBackend get languages => _languageBackend;

  @override
  MetricsSource get metrics => _metrics;

  @override
  LogSource get logs => _logs;

  @override
  Future<RuntimeInfo> getInfo() async => _readInfo();

  RuntimeInfo _readInfo() {
    final capabilityFailure =
        !_capabilities.workerAvailable || !_capabilities.simd128Available;
    final available =
        _apiVersion == tinyAsrPinnedApiVersion &&
        _selectedArtifact == 'tinyasr.wasm';
    final state = _disposed
        ? RuntimeState.disposed
        : capabilityFailure
        ? RuntimeState.unavailable
        : available
        ? RuntimeState.available
        : _startupInProgress
        ? RuntimeState.initializing
        : _startupAttempted
        ? RuntimeState.unavailable
        : RuntimeState.notInitialized;
    final workerStatus = _capabilities.workerAvailable
        ? CapabilityStatus.supported
        : CapabilityStatus.unsupported;
    final simdStatus = _capabilities.simd128Available
        ? CapabilityStatus.supported
        : CapabilityStatus.unsupported;
    final readyStatus = available
        ? CapabilityStatus.supported
        : CapabilityStatus.unknown;

    return RuntimeInfo(
      platform: AsrPlatform.web,
      backend: RuntimeBackendKind.web,
      state: state,
      runtimeAvailable: available,
      workerApiAvailable: _capabilities.workerAvailable,
      secureContext: _capabilities.secureContext,
      webAssemblySimd128Available: _capabilities.simd128Available,
      workerApiStatus: workerStatus,
      secureContextStatus: _capabilities.secureContext
          ? CapabilityStatus.supported
          : CapabilityStatus.unsupported,
      webAssemblySimd128Status: simdStatus,
      recognizerModelStatus: readyStatus,
      languageIdentificationModelStatus: readyStatus,
      paragraphFormattingModelStatus: readyStatus,
      wavInputStatus: readyStatus,
      pcmS16LeInputStatus: readyStatus,
      pcmF32LeInputStatus: readyStatus,
      mp3InputStatus: _compressedStatus(readyStatus, AudioFormat.mp3),
      aacM4aInputStatus: _compressedStatus(readyStatus, AudioFormat.aacM4a),
      oggOpusInputStatus: _compressedStatus(readyStatus, AudioFormat.opusOgg),
      webmOpusInputStatus: _compressedStatus(readyStatus, AudioFormat.opusWebM),
      flacInputStatus: _compressedStatus(readyStatus, AudioFormat.flac),
      engineRevision: tinyAsrPinnedRevision,
      pinnedApiVersion: tinyAsrPinnedApiVersion,
      selectedArtifact: _selectedArtifact,
      effectiveThreads: _effectiveThreads,
      apiVersion: _apiVersion,
      runtimeVersion: _apiVersion == null ? null : 'TinyASR C API $_apiVersion',
      reason: switch (state) {
        RuntimeState.available => 'The packaged Web Worker and Wasm artifact passed identity and API checks.',
        RuntimeState.initializing => 'The packaged Web Worker and Wasm artifact are being checked during explicit model warmup.',
        RuntimeState.unavailable =>
          _startupFailureCode == null
              ? _unavailableReason(_capabilities)
              : 'The packaged Web runtime failed its startup check ($_startupFailureCode).',
        RuntimeState.disposed => 'This FlutterASR instance has been disposed.',
        RuntimeState.notInitialized => 'Worker and SIMD capabilities are reported without fetching or starting package assets; the runtime is checked during explicit model warmup.',
      },
    );
  }

  CapabilityStatus _compressedStatus(
    CapabilityStatus readiness,
    AudioFormat format,
  ) {
    if (readiness == CapabilityStatus.unknown) return CapabilityStatus.unknown;
    if (_compressedAudioDecoderAvailable != true) {
      return CapabilityStatus.unsupported;
    }
    if (_verifiedCompressedFormats.contains(format)) {
      return CapabilityStatus.supported;
    }
    if (_unsupportedCompressedFormats.contains(format)) {
      return CapabilityStatus.unsupported;
    }
    return CapabilityStatus.unknown;
  }

  void _runtimeStarting() {
    _startupAttempted = true;
    _startupInProgress = true;
    _diagnostics.emit(
      component: AsrLogComponent.runtime,
      eventCode: AsrLogEventCode.runtimeStarting,
      backend: RuntimeBackendKind.web.name,
    );
  }

  void _runtimeReady(WebWorkerClient worker) {
    _startupInProgress = false;
    _apiVersion = worker.apiVersion;
    _effectiveThreads = worker.effectiveThreads;
    _compressedAudioDecoderAvailable = worker.compressedAudioDecoderAvailable;
    _selectedArtifact = worker.artifact;
    _startupFailureCode = null;
    _diagnostics.emit(
      component: AsrLogComponent.runtime,
      eventCode: AsrLogEventCode.runtimeReady,
      backend: RuntimeBackendKind.web.name,
    );
  }

  void _runtimeFailed(Object error) {
    _startupAttempted = true;
    _startupInProgress = false;
    if (_apiVersion != tinyAsrPinnedApiVersion ||
        _selectedArtifact != 'tinyasr.wasm') {
      _startupFailureCode = error is AsrException
          ? error.code.name
          : 'runtimeUnavailable';
      _apiVersion = null;
      _effectiveThreads = null;
      _selectedArtifact = null;
    }
    _diagnostics.emit(
      component: AsrLogComponent.runtime,
      eventCode: AsrLogEventCode.runtimeUnavailable,
      level: AsrLogLevel.error,
      backend: RuntimeBackendKind.web.name,
      errorCode: _startupFailureCode,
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
    _disposed = true;
    try {
      await _fallback.dispose();
    } on Object catch (error) {
      firstFailure ??= error;
    }
    if (firstFailure != null) throw firstFailure;
  }
}

final class _WebMetricsSource implements MetricsSource {
  _WebMetricsSource(this._models);

  final WebModelStore _models;

  @override
  Future<AsrSnapshot> snapshot({AsrModel? model}) async {
    return AsrSnapshot(
      timestamp: DateTime.now().toUtc(),
      sampleInterval: Duration.zero,
      process: const ProcessMetrics(),
      device: const DeviceMetrics(),
      models: const [],
      activeTranscriptions: const [],
      wasmLinearMemoryBytes: await _models.readWasmLinearMemoryBytes(),
    );
  }

  @override
  Stream<AsrSnapshot> stream({
    Duration interval = const Duration(seconds: 1),
    AsrModel? model,
  }) {
    if (interval <= Duration.zero) {
      throw ArgumentError.value(interval, 'interval', 'must be positive');
    }
    final clock = Stopwatch()..start();
    var previous = Duration.zero;
    return Stream<Duration>.periodic(interval, (_) {
      final now = clock.elapsed;
      final sampleInterval = now - previous;
      previous = now;
      return sampleInterval;
    }).asyncMap((sampleInterval) async {
      final snapshot = await this.snapshot(model: model);
      return AsrSnapshot(
        timestamp: snapshot.timestamp,
        sampleInterval: sampleInterval,
        process: snapshot.process,
        device: snapshot.device,
        models: snapshot.models,
        activeTranscriptions: snapshot.activeTranscriptions,
        wasmLinearMemoryBytes: snapshot.wasmLinearMemoryBytes,
      );
    });
  }
}

String _unavailableReason(WebRuntimeCapabilities capabilities) {
  if (!capabilities.workerAvailable) {
    return 'Dedicated Web Workers are unavailable in this browser.';
  }
  if (!capabilities.simd128Available) {
    return 'The pinned TinyASR Wasm artifact requires SIMD128.';
  }
  return 'The packaged Web runtime failed its startup check.';
}
