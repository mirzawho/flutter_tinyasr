import 'dart:async';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';

import 'audio/audio_source.dart';
import 'cancellation/cancellation_token.dart';
import 'errors/asr_exception.dart';
import 'language/asr_language.dart';
import 'logs/asr_log_event.dart';
import 'logs/local_asr_log_source.dart';
import 'licensing/license_registry.dart';
import 'model/asr_model.dart';
import 'monitor/asr_snapshot.dart';
import 'runtime/backend_stub.dart'
    if (dart.library.io) 'runtime/native/backend_native.dart'
    if (dart.library.js_interop) 'runtime/web/backend_web.dart'
    as platform;
import 'runtime/backend_factory.dart';
import 'runtime/runtime_backend.dart';
import 'runtime/runtime_info.dart';
import 'transcribe/transcript.dart';

typedef _StreamGuard = Stream<T> Function<T>(
  Stream<T> Function() sourceFactory,
);
typedef _ModelGuard = void Function(AsrModel model);

final class FlutterASR {
  FlutterASR() : _ownerToken = Object() {
    registerFlutterTinyAsrLicenses();
    _logSource = LocalAsrLogSource();
    _diagnostics = AsrDiagnostics(_logSource);
    _backend = createRuntimeBackend(
      platform.createRuntimeBackend,
      _ownerToken,
      _logSource,
    );
    if (!identical(_backend.ownerToken, _ownerToken)) {
      throw StateError('The runtime backend did not retain its owner token.');
    }
    _initializeNamespaces();
  }

  final Object _ownerToken;
  late final LocalAsrLogSource _logSource;
  late final AsrDiagnostics _diagnostics;
  late final RuntimeBackend _backend;
  bool _isDisposing = false;
  Future<void>? _disposeFuture;
  final Set<Future<void> Function()> _streamCancellations = {};

  late final AsrModelNamespace model;
  late final TranscriptionNamespace transcribe;
  late final LanguageNamespace language;
  late final MonitorNamespace monitor;
  late final RuntimeNamespace runtime;
  late final LogsNamespace logs;

  void _initializeNamespaces() {
    model = AsrModelNamespace._(
      _backend.modelStore,
      _ensureActive,
      _ensureModelOwned,
      _diagnostics,
      _backend.kind.name,
    );
    transcribe = TranscriptionNamespace._(
      _backend.transcriber,
      _backend.modelStore,
      _guardStream,
      _ensureModelOwned,
      _diagnostics,
      _backend.kind.name,
    );
    language = LanguageNamespace._(
      _backend.languages,
      _backend.modelStore,
      _ensureActive,
      _ensureModelOwned,
      _diagnostics,
      _backend.kind.name,
    );
    monitor = MonitorNamespace._(
      _backend.metrics,
      _ensureActive,
      _guardStream,
      _ensureModelOwned,
    );
    runtime = RuntimeNamespace._(
      _backend,
      _ensureActive,
      _diagnostics,
      _backend.kind.name,
    );
    logs = LogsNamespace._(_backend.logs, _ensureActive, _guardStream);
  }

  void _ensureActive() {
    if (_isDisposing) {
      throw const AsrException(
        AsrExceptionCode.engineDisposed,
        'This FlutterASR instance is disposing or has been disposed.',
      );
    }
  }

  void _ensureModelOwned(AsrModel model) {
    _ensureActive();
    if (!isAsrModelOwnedBy(model, _ownerToken)) {
      throw const AsrException(
        AsrExceptionCode.modelNotOwned,
        'The model handle belongs to a different FlutterASR instance.',
      );
    }
  }

  Future<void> dispose() => _disposeFuture ??= _dispose();

  Future<void> _dispose() async {
    _isDisposing = true;
    _diagnostics.emit(
      component: AsrLogComponent.lifecycle,
      eventCode: AsrLogEventCode.disposeStarted,
      backend: _backend.kind.name,
    );
    if (_logSource.hasListeners) {
      await Future<void>.delayed(Duration.zero);
    }
    final cancellations = _streamCancellations.toList();
    _streamCancellations.clear();
    try {
      await Future.wait(cancellations.map((cancel) => cancel()));
    } finally {
      try {
        await _backend.dispose();
      } finally {
        await _logSource.close();
      }
    }
  }

  Stream<T> _guardStream<T>(Stream<T> Function() sourceFactory) {
    StreamSubscription<T>? subscription;
    Future<void> Function()? cancelSource;
    var sourceCompleted = false;
    late final StreamController<T> controller;

    controller = StreamController<T>(
      onListen: () {
        if (_isDisposing) {
          controller.addError(
            const AsrException(
              AsrExceptionCode.engineDisposed,
              'This FlutterASR instance is disposing or has been disposed.',
            ),
          );
          unawaited(controller.close());
          return;
        }

        late final Stream<T> source;
        try {
          source = sourceFactory();
        } catch (error, stackTrace) {
          controller.addError(error, stackTrace);
          unawaited(controller.close());
          return;
        }

        final currentSubscription = source.listen(
          (value) {
            if (!_isDisposing ||
                (value is AsrLogEvent &&
                    value.eventCode == AsrLogEventCode.disposeStarted)) {
              controller.add(value);
            }
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!_isDisposing) controller.addError(error, stackTrace);
          },
          onDone: () {
            sourceCompleted = true;
            final cancel = cancelSource;
            if (cancel != null) _streamCancellations.remove(cancel);
            unawaited(controller.close());
          },
        );
        subscription = currentSubscription;

        Future<void> cancel() async {
          _streamCancellations.remove(cancel);
          await currentSubscription.cancel();
          unawaited(controller.close());
        }

        cancelSource = cancel;
        if (!sourceCompleted) _streamCancellations.add(cancel);
      },
      onPause: () => subscription?.pause(),
      onResume: () => subscription?.resume(),
      onCancel: () async {
        final cancel = cancelSource;
        if (cancel != null) _streamCancellations.remove(cancel);
        await subscription?.cancel();
      },
    );
    return controller.stream;
  }
}

final class AsrModelNamespace {
  AsrModelNamespace._(
    this._store,
    this._ensureActive,
    this._ensureModelOwned,
    this._diagnostics,
    this._backend,
  );

  final ModelStore _store;
  final void Function() _ensureActive;
  final _ModelGuard _ensureModelOwned;
  final AsrDiagnostics _diagnostics;
  final String _backend;

  Future<List<AsrModel>> all() async {
    _ensureActive();
    final models = await _store.all();
    for (final model in models) {
      _ensureModelOwned(model);
    }
    return models;
  }

  Future<AsrModel> get(String id) async {
    _ensureActive();
    final model = await _store.get(id);
    _ensureModelOwned(model);
    return model;
  }

  Future<AsrModel> download(
    String id, {
    Uri? sourceBaseUri,
    DownloadProgressCallback? onProgress,
    CancellationToken? cancellation,
  }) async {
    _ensureActive();
    final model = await _diagnostics.run(
      component: AsrLogComponent.model,
      started: AsrLogEventCode.modelDownloadStarted,
      completed: AsrLogEventCode.modelDownloaded,
      failed: AsrLogEventCode.modelDownloadFailed,
      modelId: safeCatalogModelId(id),
      backend: _backend,
      operation: () => _store.download(
        id,
        sourceBaseUri: sourceBaseUri,
        onProgress: onProgress,
        cancellation: cancellation,
      ),
    );
    _ensureModelOwned(model);
    return model;
  }

  Future<AsrModel> downloadFromUrl(
    Uri uri, {
    required String id,
    required String sha256,
    required String revision,
    required Uri vadUri,
    required String vadSha256,
    Uri? tinylidUri,
    String? tinylidSha256,
    Uri? tinyparUri,
    String? tinyparSha256,
    ModelCompression compression = ModelCompression.none,
    DownloadProgressCallback? onProgress,
    CancellationToken? cancellation,
  }) async {
    _ensureActive();
    final model = await _diagnostics.run(
      component: AsrLogComponent.model,
      started: AsrLogEventCode.modelDownloadStarted,
      completed: AsrLogEventCode.modelDownloaded,
      failed: AsrLogEventCode.modelDownloadFailed,
      backend: _backend,
      operation: () => _store.downloadFromUrl(
        uri,
        id: id,
        sha256: sha256,
        revision: revision,
        vadUri: vadUri,
        vadSha256: vadSha256,
        tinylidUri: tinylidUri,
        tinylidSha256: tinylidSha256,
        tinyparUri: tinyparUri,
        tinyparSha256: tinyparSha256,
        compression: compression,
        onProgress: onProgress,
        cancellation: cancellation,
      ),
    );
    _ensureModelOwned(model);
    return model;
  }

  Future<AsrModel> load(
    XFile file, {
    required XFile vad,
    String? id,
    CancellationToken? cancellation,
  }) async {
    _ensureActive();
    final model = await _diagnostics.run(
      component: AsrLogComponent.model,
      started: AsrLogEventCode.modelLoadStarted,
      completed: AsrLogEventCode.modelLoaded,
      failed: AsrLogEventCode.modelLoadFailed,
      backend: _backend,
      operation: () =>
          _store.load(file, vad: vad, id: id, cancellation: cancellation),
    );
    _ensureModelOwned(model);
    return model;
  }

  Future<AsrModel> loadFromAsset(
    String assetKey, {
    required String vadAssetKey,
    String? package,
    String? id,
    CancellationToken? cancellation,
  }) async {
    _ensureActive();
    final model = await _diagnostics.run(
      component: AsrLogComponent.model,
      started: AsrLogEventCode.modelLoadStarted,
      completed: AsrLogEventCode.modelLoaded,
      failed: AsrLogEventCode.modelLoadFailed,
      backend: _backend,
      operation: () => _store.loadFromAsset(
        assetKey,
        vadAssetKey: vadAssetKey,
        package: package,
        id: id,
        cancellation: cancellation,
      ),
    );
    _ensureModelOwned(model);
    return model;
  }

  Future<List<AsrModel>> installed() async {
    _ensureActive();
    final models = await _store.installed();
    for (final model in models) {
      _ensureModelOwned(model);
    }
    return models;
  }

  Future<bool> isInstalled(String id) {
    _ensureActive();
    return _store.isInstalled(id);
  }

  Future<void> warmup(AsrModel model, {CancellationToken? cancellation}) {
    _ensureModelOwned(model);
    return _diagnostics.run(
      component: AsrLogComponent.model,
      started: AsrLogEventCode.modelWarmupStarted,
      completed: AsrLogEventCode.modelWarmed,
      failed: AsrLogEventCode.modelWarmupFailed,
      modelId: _safeModelId(model),
      backend: _backend,
      operation: () => _store.warmup(model, cancellation: cancellation),
    );
  }

  Future<void> unload(AsrModel model) {
    _ensureModelOwned(model);
    return _diagnostics.run(
      component: AsrLogComponent.model,
      started: AsrLogEventCode.modelUnloadStarted,
      completed: AsrLogEventCode.modelUnloaded,
      failed: AsrLogEventCode.modelUnloadFailed,
      modelId: _safeModelId(model),
      backend: _backend,
      operation: () => _store.unload(model),
    );
  }

  Future<void> remove(String id) {
    _ensureActive();
    return _diagnostics.run(
      component: AsrLogComponent.model,
      started: AsrLogEventCode.modelRemoveStarted,
      completed: AsrLogEventCode.modelRemoved,
      failed: AsrLogEventCode.modelRemoveFailed,
      modelId: safeCatalogModelId(id),
      backend: _backend,
      operation: () => _store.remove(id),
    );
  }
}

String? _safeModelId(AsrModel model) =>
    model.sourceKind == ModelSourceKind.catalog
    ? safeCatalogModelId(model.id)
    : null;

final class TranscriptionNamespace {
  TranscriptionNamespace._(
    this._backend,
    this._modelStore,
    this._guardStream,
    this._ensureModelOwned,
    this._diagnostics,
    this._backendName,
  );

  final TranscriptionBackend _backend;
  final ModelStore _modelStore;
  final _StreamGuard _guardStream;
  final _ModelGuard _ensureModelOwned;
  final AsrDiagnostics _diagnostics;
  final String _backendName;

  Future<Transcript> _withModelUse(
    AsrModel model,
    Future<Transcript> Function() operation,
  ) async {
    final lease = await _modelStore.acquireForOperation(model);
    try {
      return await operation();
    } finally {
      await lease.release();
    }
  }

  Stream<T> _withModelUseStream<T>(
    AsrModel model,
    Stream<T> Function() sourceFactory,
  ) => Stream<T>.multi((controller) {
    var cancelled = false;
    StreamSubscription<T>? subscription;
    ModelUseLease? lease;

    Future<void> releaseLease() async {
      final current = lease;
      lease = null;
      await current?.release();
    }

    controller.onCancel = () async {
      cancelled = true;
      await subscription?.cancel();
      await releaseLease();
    };
    controller.onPause = () => subscription?.pause();
    controller.onResume = () => subscription?.resume();

    unawaited(() async {
      try {
        lease = await _modelStore.acquireForOperation(model);
        if (cancelled) {
          await releaseLease();
          return;
        }
        subscription = sourceFactory().listen(
          controller.add,
          onError: (Object error, StackTrace stackTrace) {
            if (!cancelled) controller.addError(error, stackTrace);
          },
          onDone: () async {
            try {
              await releaseLease();
              if (!cancelled) await controller.close();
            } on Object catch (error, stackTrace) {
              if (!cancelled) {
                controller.addError(error, stackTrace);
                await controller.close();
              }
            }
          },
          cancelOnError: false,
        );
        if (controller.isPaused) subscription?.pause();
        if (cancelled) await subscription?.cancel();
      } on Object catch (error, stackTrace) {
        await releaseLease();
        if (!cancelled) {
          controller.addError(error, stackTrace);
          await controller.close();
        }
      }
    }());
  }, isBroadcast: false);

  Future<Transcript> fromFile(
    XFile file, {
    required AsrModel model,
    required String language,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) {
    _ensureModelOwned(model);
    return _diagnostics.run(
      component: AsrLogComponent.transcription,
      started: AsrLogEventCode.taskStarted,
      completed: AsrLogEventCode.taskCompleted,
      failed: AsrLogEventCode.taskFailed,
      modelId: _safeModelId(model),
      backend: _backendName,
      operation: () => _withModelUse(
        model,
        () => _backend.transcribe(
          FileAudioSource(file),
          model: model,
          language: language,
          options: options,
        ),
      ),
    );
  }

  Future<Transcript> fromPath(
    String path, {
    required AsrModel model,
    required String language,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) {
    _ensureModelOwned(model);
    return _diagnostics.run(
      component: AsrLogComponent.transcription,
      started: AsrLogEventCode.taskStarted,
      completed: AsrLogEventCode.taskCompleted,
      failed: AsrLogEventCode.taskFailed,
      modelId: _safeModelId(model),
      backend: _backendName,
      operation: () => _withModelUse(
        model,
        () => _backend.transcribe(
          PathAudioSource(path),
          model: model,
          language: language,
          options: options,
        ),
      ),
    );
  }

  Future<Transcript> fromBytes(
    Uint8List encodedAudio, {
    required AsrModel model,
    required String language,
    AudioFormat? format,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) {
    _ensureModelOwned(model);
    return _diagnostics.run(
      component: AsrLogComponent.transcription,
      started: AsrLogEventCode.taskStarted,
      completed: AsrLogEventCode.taskCompleted,
      failed: AsrLogEventCode.taskFailed,
      modelId: _safeModelId(model),
      backend: _backendName,
      operation: () => _withModelUse(
        model,
        () => _backend.transcribe(
          EncodedAudioSource(encodedAudio, format),
          model: model,
          language: language,
          options: options,
        ),
      ),
    );
  }

  Future<Transcript> fromPcm(
    Uint8List pcm, {
    required AsrModel model,
    required String language,
    required int sampleRate,
    required int channels,
    PcmEncoding encoding = PcmEncoding.s16le,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) {
    _ensureModelOwned(model);
    return _diagnostics.run(
      component: AsrLogComponent.transcription,
      started: AsrLogEventCode.taskStarted,
      completed: AsrLogEventCode.taskCompleted,
      failed: AsrLogEventCode.taskFailed,
      modelId: _safeModelId(model),
      backend: _backendName,
      operation: () => _withModelUse(
        model,
        () => _backend.transcribe(
          PcmAudioSource(
            bytes: pcm,
            sampleRate: sampleRate,
            channels: channels,
            encoding: encoding,
          ),
          model: model,
          language: language,
          options: options,
        ),
      ),
    );
  }

  /// Recognizes caller-supplied raw PCM as it arrives.
  ///
  /// Work starts on the first subscription. The application owns audio capture
  /// and microphone permissions; cancel the returned subscription to stop the
  /// SDK's input subscription and live recognition session. Each update's
  /// [TranscriptUpdate.text] is a complete snapshot. Pausable inputs are
  /// backpressured where possible; an unthrottleable producer may fail with
  /// [AsrExceptionCode.bufferOverflow].
  Stream<TranscriptUpdate> stream(
    Stream<Uint8List> pcm, {
    required AsrModel model,
    required String language,
    int sampleRate = 16000,
    int channels = 1,
    PcmEncoding encoding = PcmEncoding.s16le,
    bool lowCpu = false,
  }) {
    _ensureModelOwned(model);
    return _guardStream(
      () => _diagnostics.stream(
        component: AsrLogComponent.transcription,
        modelId: _safeModelId(model),
        backend: _backendName,
        sourceFactory: () => _withModelUseStream(
          model,
          () => _backend.stream(
            PcmStreamAudioSource(
              chunks: pcm,
              sampleRate: sampleRate,
              channels: channels,
              encoding: encoding,
            ),
            model: model,
            language: language,
            lowCpu: lowCpu,
          ),
        ),
      ),
    );
  }
}

final class LanguageNamespace {
  LanguageNamespace._(
    this._backend,
    this._modelStore,
    this._ensureActive,
    this._ensureModelOwned,
    this._diagnostics,
    this._backendName,
  );

  final LanguageBackend _backend;
  final ModelStore _modelStore;
  final void Function() _ensureActive;
  final _ModelGuard _ensureModelOwned;
  final AsrDiagnostics _diagnostics;
  final String _backendName;

  Future<List<AsrLanguageInfo>> all({AsrModel? model}) async {
    if (model == null) {
      _ensureActive();
      return _backend.all();
    }
    _ensureModelOwned(model);
    final lease = await _modelStore.acquireForOperation(model);
    try {
      return await _backend.all(model: model);
    } finally {
      await lease.release();
    }
  }

  Future<LanguageDetection> detect(
    XFile file, {
    required AsrModel model,
    List<String>? candidates,
    CancellationToken? cancellation,
  }) async {
    _ensureModelOwned(model);
    return _diagnostics.run(
      component: AsrLogComponent.language,
      started: AsrLogEventCode.taskStarted,
      completed: AsrLogEventCode.taskCompleted,
      failed: AsrLogEventCode.taskFailed,
      modelId: _safeModelId(model),
      backend: _backendName,
      operation: () async {
        final lease = await _modelStore.acquireForOperation(model);
        try {
          return await _backend.detect(
            file,
            model: model,
            candidates: candidates,
            cancellation: cancellation,
          );
        } finally {
          await lease.release();
        }
      },
    );
  }
}

final class MonitorNamespace {
  MonitorNamespace._(
    this._source,
    this._ensureActive,
    this._guardStream,
    this._ensureModelOwned,
  );

  final MetricsSource _source;
  final void Function() _ensureActive;
  final _StreamGuard _guardStream;
  final _ModelGuard _ensureModelOwned;

  Future<AsrSnapshot> snapshot({AsrModel? model}) {
    if (model == null) {
      _ensureActive();
    } else {
      _ensureModelOwned(model);
    }
    return _source.snapshot(model: model);
  }

  Stream<AsrSnapshot> stream({
    Duration interval = const Duration(seconds: 1),
    AsrModel? model,
  }) {
    if (model == null) {
      _ensureActive();
    } else {
      _ensureModelOwned(model);
    }
    return _guardStream(() => _source.stream(interval: interval, model: model));
  }
}

final class RuntimeNamespace {
  RuntimeNamespace._(
    this._backend,
    this._ensureActive,
    this._diagnostics,
    this._backendName,
  );

  final RuntimeBackend _backend;
  final void Function() _ensureActive;
  final AsrDiagnostics _diagnostics;
  final String _backendName;

  Future<RuntimeInfo> info() {
    _ensureActive();
    return _diagnostics.run(
      component: AsrLogComponent.runtime,
      started: AsrLogEventCode.runtimeInfo,
      completed: AsrLogEventCode.runtimeInfoCompleted,
      failed: AsrLogEventCode.runtimeInfoFailed,
      backend: _backendName,
      operation: _backend.getInfo,
    );
  }
}

final class LogsNamespace {
  LogsNamespace._(this._source, this._ensureActive, this._guardStream);

  final LogSource _source;
  final void Function() _ensureActive;
  final _StreamGuard _guardStream;

  Stream<AsrLogEvent> stream() {
    _ensureActive();
    return _guardStream(_source.stream);
  }
}
