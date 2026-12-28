import 'dart:io';

import '../../errors/asr_exception.dart';
import '../runtime_info.dart';
import '../runtime_backend.dart';
import '../../model/storage/native_model_storage.dart';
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
  NativeWorkerClient? _worker;
  Future<NativeWorkerClient>? _workerFuture;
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
    try {
      final worker = await _ensureWorker();
      final apiVersion = await worker.apiVersion();
      return RuntimeInfo(
        platform: _platform,
        backend: RuntimeBackendKind.native,
        runtimeAvailable: true,
        apiVersion: apiVersion,
        runtimeVersion: 'TinyASR C API $apiVersion',
        reason: 'The native API and model lifecycle are ready; transcription services remain unavailable in this SDK stage.',
      );
    } on Object catch (error) {
      return RuntimeInfo(
        platform: _platform,
        backend: RuntimeBackendKind.native,
        runtimeAvailable: false,
        apiVersion: error is _IncompatibleNativeApi ? error.version : null,
        reason: 'The native TinyASR artifact, required symbols, or API version is unavailable.',
      );
    }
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
    final worker = await NativeWorkerClient.start();
    try {
      final apiVersion = await worker.apiVersion();
      if (apiVersion != tinyAsrApiVersion) {
        await worker.dispose();
        throw _IncompatibleNativeApi(apiVersion);
      }
      _worker = worker;
      return worker;
    } on Object {
      if (!identical(_worker, worker)) {
        try {
          await worker.dispose();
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
    final info = _infoFuture;
    if (info != null) {
      try {
        await info;
      } on Object {
        // Continue through the normal worker close path.
      }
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
