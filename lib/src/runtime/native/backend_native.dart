import 'dart:io';

import '../../errors/asr_exception.dart';
import '../../logs/asr_log_event.dart';
import '../../logs/local_asr_log_source.dart';
import '../runtime_info.dart';
import '../runtime_backend.dart';
import '../../model/storage/native_model_storage.dart';
import '../../language/pcm_language_backend.dart';
import '../../transcribe/transcription_backend.dart';
import 'native_model_store.dart';
import 'native_worker.dart';

RuntimeBackend createRuntimeBackend(
  Object ownerToken,
  LocalAsrLogSource logs,
) => NativeBootstrapRuntimeBackend(ownerToken, logs);

final class NativeBootstrapRuntimeBackend implements RuntimeBackend {
  NativeBootstrapRuntimeBackend(Object ownerToken, this._logs)
    : _fallback = UnavailableRuntimeBackend(
        RuntimeInfo(
          platform: _platform,
          backend: RuntimeBackendKind.native,
          runtimeAvailable: false,
          state: RuntimeState.notInitialized,
          engineRevision: tinyAsrPinnedRevision,
          pinnedApiVersion: tinyAsrPinnedApiVersion,
          reason: 'The TinyASR native runtime has not been checked yet.',
        ),
        ownerToken: ownerToken,
        logs: _logs,
      ) {
    _modelStore = NativeModelStore(
      ownerToken: ownerToken,
      runtime: NativeWorkerModelRuntime(_ensureWorker),
      storageFactory: NativeModelStorage.open,
    );
  }

  static AsrPlatform get _platform => switch (Platform.operatingSystem) {
    'android' => AsrPlatform.android,
    'ios' => AsrPlatform.ios,
    'macos' => AsrPlatform.macos,
    'windows' => AsrPlatform.windows,
    'linux' => AsrPlatform.linux,
    _ => AsrPlatform.unknown,
  };

  final UnavailableRuntimeBackend _fallback;
  final LocalAsrLogSource _logs;
  late final AsrDiagnostics _diagnostics = AsrDiagnostics(_logs);
  late final NativeModelStore _modelStore;
  late final TranscriptionBackend _transcriber = PcmTranscriptionBackend(
    _modelStore.beginRecognition,
    startLiveSession: _modelStore.beginLiveRecognition,
  );
  late final LanguageBackend _languageBackend = PcmLanguageBackend(_modelStore);
  NativeWorkerClient? _worker;
  Future<NativeWorkerClient>? _workerFuture;
  int? _runtimeApiVersion;
  Object? _workerStartupFailure;
  bool _workerStarting = false;
  Future<void>? _disposeFuture;

  @override
  Object get ownerToken => _fallback.ownerToken;

  @override
  RuntimeBackendKind get kind => RuntimeBackendKind.native;

  @override
  ModelStore get modelStore => _modelStore;

  @override
  TranscriptionBackend get transcriber => _transcriber;

  @override
  LanguageBackend get languages => _languageBackend;

  @override
  MetricsSource get metrics => _fallback.metrics;

  @override
  LogSource get logs => _fallback.logs;

  @override
  Future<RuntimeInfo> getInfo() async => _readInfo();

  RuntimeInfo _readInfo() {
    final apiVersion = _runtimeApiVersion;
    final failure = _workerStartupFailure;
    final compatible = apiVersion == tinyAsrApiVersion;
    final state = apiVersion == null
        ? (failure != null
              ? RuntimeState.unavailable
              : _workerStarting
              ? RuntimeState.initializing
              : RuntimeState.notInitialized)
        : (compatible ? RuntimeState.available : RuntimeState.unavailable);
    if (apiVersion == null) {
      return RuntimeInfo(
        platform: _platform,
        backend: RuntimeBackendKind.native,
        runtimeAvailable: false,
        state: state,
        engineRevision: tinyAsrPinnedRevision,
        pinnedApiVersion: tinyAsrPinnedApiVersion,
        recognizerModelStatus: CapabilityStatus.unknown,
        languageIdentificationModelStatus: CapabilityStatus.unknown,
        paragraphFormattingModelStatus: CapabilityStatus.unknown,
        wavInputStatus: CapabilityStatus.unknown,
        pcmS16LeInputStatus: CapabilityStatus.unknown,
        pcmF32LeInputStatus: CapabilityStatus.unknown,
        reason: _workerStartupFailure == null
            ? 'The native runtime has not been initialized; runtime.info() does not start a worker.'
            : 'The native TinyASR artifact, required symbols, or API version is unavailable.',
      );
    }
    return RuntimeInfo(
      platform: _platform,
      backend: RuntimeBackendKind.native,
      runtimeAvailable: compatible,
      state: state,
      engineRevision: tinyAsrPinnedRevision,
      pinnedApiVersion: tinyAsrPinnedApiVersion,
      selectedArtifact: compatible ? 'package:flutter_tinyasr/tinyasr' : null,
      recognizerModelStatus: compatible
          ? CapabilityStatus.supported
          : CapabilityStatus.unsupported,
      languageIdentificationModelStatus: compatible
          ? CapabilityStatus.supported
          : CapabilityStatus.unsupported,
      paragraphFormattingModelStatus: compatible
          ? CapabilityStatus.supported
          : CapabilityStatus.unsupported,
      wavInputStatus: compatible
          ? CapabilityStatus.supported
          : CapabilityStatus.unsupported,
      pcmS16LeInputStatus: compatible
          ? CapabilityStatus.supported
          : CapabilityStatus.unsupported,
      pcmF32LeInputStatus: compatible
          ? CapabilityStatus.supported
          : CapabilityStatus.unsupported,
      apiVersion: apiVersion,
      runtimeVersion: 'TinyASR C API $apiVersion',
      reason: apiVersion == tinyAsrApiVersion
          ? 'The native API, model lifecycle and one-shot transcription path are available; platform coverage is recorded separately.'
          : 'The installed TinyASR library API is incompatible.',
    );
  }

  Future<NativeWorkerClient> _ensureWorker() =>
      _workerFuture ??= _startWorker();

  Future<NativeWorkerClient> _startWorker() async {
    if (_disposeFuture != null) {
      throw const AsrException(
        AsrExceptionCode.engineDisposed,
        'The native runtime is disposing or disposed.',
      );
    }
    NativeWorkerClient? worker;
    _workerStarting = true;
    try {
      _diagnostics.emit(
        component: AsrLogComponent.runtime,
        eventCode: AsrLogEventCode.runtimeStarting,
        backend: RuntimeBackendKind.native.name,
      );
      worker = await NativeWorkerClient.start();
      final apiVersion = await worker.apiVersion();
      _runtimeApiVersion = apiVersion;
      if (apiVersion != tinyAsrApiVersion) {
        throw _IncompatibleNativeApi(apiVersion);
      }
      _worker = worker;
      _workerStarting = false;
      _diagnostics.emit(
        component: AsrLogComponent.runtime,
        eventCode: AsrLogEventCode.runtimeReady,
        backend: RuntimeBackendKind.native.name,
      );
      return worker;
    } on Object catch (error) {
      _workerStarting = false;
      _workerStartupFailure = error;
      _diagnostics.emit(
        component: AsrLogComponent.runtime,
        eventCode: AsrLogEventCode.runtimeUnavailable,
        level: AsrLogLevel.error,
        backend: RuntimeBackendKind.native.name,
        errorCode: error is AsrException
            ? error.code.name
            : 'runtimeUnavailable',
      );
      final failedWorker = worker;
      if (failedWorker != null && !identical(_worker, failedWorker)) {
        try {
          await failedWorker.dispose();
        } on Object {
          // Initialization already failed; do not retain its worker.
        }
      }
      rethrow;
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
    final workerFuture = _workerFuture;
    if (workerFuture != null) {
      try {
        await workerFuture;
      } on Object {
        // An unavailable worker has no native resources left to close.
      }
    }
    try {
      await _worker?.dispose();
    } on Object catch (error) {
      firstFailure ??= error;
    }
    try {
      await _fallback.dispose();
    } on Object catch (error) {
      firstFailure ??= error;
    }
    if (firstFailure != null) throw firstFailure;
  }
}

final class _IncompatibleNativeApi implements Exception {
  const _IncompatibleNativeApi(this.version);

  final int version;
}
