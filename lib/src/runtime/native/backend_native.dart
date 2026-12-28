import 'dart:io';

import '../runtime_info.dart';
import '../runtime_backend.dart';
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
      );

  static AsrPlatform get _platform => switch (Platform.operatingSystem) {
    'android' => AsrPlatform.android,
    'ios' => AsrPlatform.ios,
    'macos' => AsrPlatform.macos,
    'windows' => AsrPlatform.windows,
    'linux' => AsrPlatform.linux,
    _ => AsrPlatform.unknown,
  };

  final UnavailableRuntimeBackend _fallback;
  NativeWorkerClient? _worker;
  Future<RuntimeInfo>? _infoFuture;
  Future<void>? _disposeFuture;

  @override
  Object get ownerToken => _fallback.ownerToken;

  @override
  ModelStore get modelStore => _fallback.modelStore;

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
    NativeWorkerClient? worker;
    try {
      worker = await NativeWorkerClient.start();
      _worker = worker;
      final apiVersion = await worker.apiVersion();
      if (apiVersion != tinyAsrApiVersion) {
        await worker.dispose();
        _worker = null;
        return RuntimeInfo(
          platform: _platform,
          backend: RuntimeBackendKind.native,
          runtimeAvailable: false,
          apiVersion: apiVersion,
          reason: 'The installed TinyASR library API is incompatible.',
        );
      }
      return RuntimeInfo(
        platform: _platform,
        backend: RuntimeBackendKind.native,
        runtimeAvailable: true,
        apiVersion: apiVersion,
        runtimeVersion: 'TinyASR C API $apiVersion',
        reason: 'The native API is ready; model and transcription services remain unavailable in this SDK stage.',
      );
    } on Object {
      if (worker != null) {
        try {
          await worker.dispose();
        } on Object {
          // Initialization errors have already been reduced to a safe status.
        }
      }
      _worker = null;
      return RuntimeInfo(
        platform: _platform,
        backend: RuntimeBackendKind.native,
        runtimeAvailable: false,
        reason: 'The native TinyASR artifact, required symbols, or API version is unavailable.',
      );
    }
  }

  @override
  Future<void> dispose() => _disposeFuture ??= _dispose();

  Future<void> _dispose() async {
    final info = _infoFuture;
    if (info != null) {
      try {
        await info;
      } on Object {
        // Continue through the normal worker close path.
      }
    }
    await _worker?.dispose();
    await _fallback.dispose();
  }
}
