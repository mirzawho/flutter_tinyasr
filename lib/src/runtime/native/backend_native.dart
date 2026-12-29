import 'dart:io';

import '../../errors/asr_exception.dart';
import '../runtime_info.dart';
import '../runtime_backend.dart';
import '../../model/storage/native_model_storage.dart';
import '../../transcribe/transcription_backend.dart';
import 'native_model_store.dart';
import 'native_worker.dart';

RuntimeBackend createRuntimeBackend(Object ownerToken) =>
    NativeBootstrapRuntimeBackend(ownerToken);

final class NativeBootstrapRuntimeBackend implements RuntimeBackend {
  NativeBootstrapRuntimeBackend(Object ownerToken)
    : _fallback = UnavailableRuntimeBackend(
        RuntimeInfo(
          platform: _platform,
          backend: RuntimeBackendKind.native,
          runtimeAvailable: false,
          reason: 'The TinyASR native runtime has not been checked yet.',
        ),
        ownerToken: ownerToken,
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
  late final NativeModelStore _modelStore;
  late final TranscriptionBackend _transcriber = PcmTranscriptionBackend(
    _modelStore.beginRecognition,
    startLiveSession: _modelStore.beginLiveRecognition,
  );
  NativeWorkerClient? _worker;
  Future<NativeWorkerClient>? _workerFuture;
  int? _runtimeApiVersion;
  Object? _workerStartupFailure;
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
  Future<RuntimeInfo> getInfo() async => _readInfo();

  RuntimeInfo _readInfo() {
    final apiVersion = _runtimeApiVersion;
    if (apiVersion == null) {
      return RuntimeInfo(
        platform: _platform,
        backend: RuntimeBackendKind.native,
        runtimeAvailable: false,
        reason: _workerStartupFailure == null
            ? 'The native runtime has not been initialized; runtime.info() does not start a worker.'
            : 'The native TinyASR artifact, required symbols, or API version is unavailable.',
      );
    }
    return RuntimeInfo(
      platform: _platform,
      backend: RuntimeBackendKind.native,
      runtimeAvailable: apiVersion == tinyAsrApiVersion,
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
    try {
      worker = await NativeWorkerClient.start();
      final apiVersion = await worker.apiVersion();
      _runtimeApiVersion = apiVersion;
      if (apiVersion != tinyAsrApiVersion) {
        throw _IncompatibleNativeApi(apiVersion);
      }
      _worker = worker;
      return worker;
    } on Object catch (error) {
      _workerStartupFailure = error;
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
