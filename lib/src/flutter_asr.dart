import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';

import 'audio/audio_source.dart';
import 'audio/pcm_normalizer.dart';
import 'cancellation/cancellation_token.dart';
import 'errors/asr_exception.dart';
import 'language/asr_language.dart';
import 'logs/asr_log_event.dart';
import 'logs/local_asr_log_source.dart';
import 'licensing/license_registry.dart';
import 'model/asr_model.dart';
import 'monitor/asr_snapshot.dart';
import 'monitor/monitoring_source.dart';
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

/// Owns one local TinyASR runtime and its model handles, work, and diagnostics.
///
/// Create one instance for an application service or feature lifetime. Model
/// selection and downloads are explicit; constructing this object does not
/// select or download a model. Call [dispose] when its owner is finished.
final class FlutterASR {
  /// Creates an SDK instance for the current platform.
  FlutterASR() : _ownerToken = Object(), _monitoring = MonitoringRegistry() {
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
    _metrics = LifecycleMetricsSource(
      platform: _backend.metrics,
      models: _backend.modelStore,
      registry: _monitoring,
    );
    _initializeNamespaces();
  }

  final Object _ownerToken;
  final MonitoringRegistry _monitoring;
  late final LifecycleMetricsSource _metrics;
  late final LocalAsrLogSource _logSource;
  late final AsrDiagnostics _diagnostics;
  late final RuntimeBackend _backend;
  bool _isDisposing = false;
  Future<void>? _disposeFuture;
  final Set<Future<void> Function()> _streamCancellations = {};

  /// Explicit catalog, installation, and runtime model lifecycle operations.
  late final AsrModelNamespace model;

  /// File, byte, PCM, and live transcription operations.
  late final TranscriptionNamespace transcribe;

  /// Language metadata and explicit TinyLID detection operations.
  late final LanguageNamespace language;

  /// Opt-in local lifecycle and resource snapshots.
  late final MonitorNamespace monitor;

  /// Runtime identity and capability inspection.
  late final RuntimeNamespace runtime;

  /// Bounded local diagnostic event stream.
  late final LogsNamespace logs;

  void _initializeNamespaces() {
    model = AsrModelNamespace._(
      _backend.modelStore,
      _ensureActive,
      _ensureModelOwned,
      _diagnostics,
      _backend.kind.name,
      _monitoring,
    );
    transcribe = TranscriptionNamespace._(
      _backend.transcriber,
      _backend.languages,
      _backend.modelStore,
      _guardStream,
      _ensureModelOwned,
      _diagnostics,
      _backend.kind.name,
      _monitoring,
    );
    language = LanguageNamespace._(
      _backend.languages,
      _backend.modelStore,
      _ensureActive,
      _ensureModelOwned,
      _diagnostics,
      _backend.kind.name,
      _monitoring,
    );
    monitor = MonitorNamespace._(
      _metrics,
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

  /// Cancels active streams, waits for backend work, and releases owned state.
  ///
  /// Disposal is idempotent. Calls made after disposal begins fail with
  /// [AsrExceptionCode.engineDisposed].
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

/// Explicit model catalog and model lifecycle operations for one instance.
final class AsrModelNamespace {
  AsrModelNamespace._(
    this._store,
    this._ensureActive,
    this._ensureModelOwned,
    this._diagnostics,
    this._backend,
    this._monitoring,
  );

  final ModelStore _store;
  final void Function() _ensureActive;
  final _ModelGuard _ensureModelOwned;
  final AsrDiagnostics _diagnostics;
  final String _backend;
  final MonitoringRegistry _monitoring;

  /// Returns local catalog metadata without downloading or loading a model.
  Future<List<AsrModel>> all() async {
    _ensureActive();
    final models = await _store.all();
    for (final model in models) {
      _ensureModelOwned(model);
      _monitoring.observe(model);
    }
    return models;
  }

  /// Resolves a registered model or catalog entry by stable [id].
  ///
  /// Catalog metadata may be returned before its model is installed. Installed
  /// bytes are verified when an operation needs them.
  Future<AsrModel> get(String id) async {
    _ensureActive();
    final model = await _store.get(id);
    _ensureModelOwned(model);
    _monitoring.observe(model);
    return model;
  }

  /// Explicitly downloads, verifies, and installs one catalog model.
  ///
  /// This operation does not load the model into runtime memory. Progress
  /// totals may be null when the source does not report a reliable length.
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
    _monitoring.observe(model);
    return model;
  }

  /// Explicitly downloads a custom HTTPS model with caller-pinned identity.
  ///
  /// The recognizer requires a compatible VAD. Source digests and revision
  /// are required; query strings are not retained in model provenance or logs.
  Future<AsrModel> downloadFromUrl(
    Uri uri, {
    required String id,
    required String sha256,
    required String revision,
    Uri? vadUri,
    String? vadSha256,
    ModelKind kind = ModelKind.recognizer,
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
        kind: kind,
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
    _monitoring.observe(model);
    return model;
  }

  /// Registers a model and VAD from caller-selected [XFile](https://pub.dev/documentation/cross_file/0.4.1/cross_file/XFile-class.html) inputs.
  ///
  /// The SDK may stage private copies, but never changes or deletes the
  /// caller's source files. A caller-owned [id] must not collide with another
  /// registered model.
  Future<AsrModel> load(
    XFile file, {
    required XFile vad,
    String? id,
    CancellationToken? cancellation,
  }) async {
    _ensureActive();
    final pendingModelId = id ?? _monitoring.newPendingModelId();
    final transitionId = _monitoring.beginLoadingById(pendingModelId);
    final timer = Stopwatch()..start();
    try {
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
      _monitoring.finishLoading(
        model,
        timer.elapsed,
        transitionId: transitionId,
        pendingModelId: id == null ? pendingModelId : null,
        isLoaded: model.isLoaded,
      );
      return model;
    } on Object catch (error) {
      if (error is AsrException && error.code == AsrExceptionCode.cancelled) {
        _monitoring.cancelLoadingById(
          pendingModelId,
          transitionId: transitionId,
        );
      } else {
        _monitoring.failLoadingById(pendingModelId, transitionId: transitionId);
      }
      rethrow;
    } finally {
      timer.stop();
    }
  }

  /// Registers a model and VAD from explicitly named Flutter assets.
  ///
  /// Asset reads occur only for the supplied keys. The SDK does not download
  /// catalog models as a fallback and does not delete application assets.
  Future<AsrModel> loadFromAsset(
    String assetKey, {
    required String vadAssetKey,
    String? package,
    String? id,
    CancellationToken? cancellation,
  }) async {
    _ensureActive();
    final pendingModelId = id ?? _monitoring.newPendingModelId();
    final transitionId = _monitoring.beginLoadingById(pendingModelId);
    final timer = Stopwatch()..start();
    try {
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
      _monitoring.finishLoading(
        model,
        timer.elapsed,
        transitionId: transitionId,
        pendingModelId: id == null ? pendingModelId : null,
        isLoaded: model.isLoaded,
      );
      return model;
    } on Object catch (error) {
      if (error is AsrException && error.code == AsrExceptionCode.cancelled) {
        _monitoring.cancelLoadingById(
          pendingModelId,
          transitionId: transitionId,
        );
      } else {
        _monitoring.failLoadingById(pendingModelId, transitionId: transitionId);
      }
      rethrow;
    } finally {
      timer.stop();
    }
  }

  /// Lists currently verified models in SDK-managed storage.
  Future<List<AsrModel>> installed() async {
    _ensureActive();
    final models = await _store.installed();
    for (final model in models) {
      _ensureModelOwned(model);
      _monitoring.observe(model);
    }
    return models;
  }

  /// Checks local storage for a verified installation without network access.
  Future<bool> isInstalled(String id) {
    _ensureActive();
    return _store.isInstalled(id);
  }

  /// Loads an installed instance-owned model into runtime memory.
  ///
  /// Does not download missing model bytes. Repeated warmup of the current
  /// matching loaded model is safe.
  Future<void> warmup(AsrModel model, {CancellationToken? cancellation}) async {
    _ensureModelOwned(model);
    final before = await _store.get(model.id);
    _ensureSameModelIdentity(model, before);
    _monitoring.observe(before);
    if (before.isLoaded) return;
    final transitionId = _monitoring.beginLoading(before);
    final timer = Stopwatch()..start();
    try {
      await _diagnostics.run(
        component: AsrLogComponent.model,
        started: AsrLogEventCode.modelWarmupStarted,
        completed: AsrLogEventCode.modelWarmed,
        failed: AsrLogEventCode.modelWarmupFailed,
        modelId: _safeModelId(model),
        backend: _backend,
        operation: () => _store.warmup(model, cancellation: cancellation),
      );
      _monitoring.finishLoading(
        before,
        timer.elapsed,
        transitionId: transitionId,
      );
    } on Object catch (error) {
      if (error is AsrException && error.code == AsrExceptionCode.cancelled) {
        _monitoring.cancelLoading(before, transitionId: transitionId);
      } else {
        _monitoring.failLoading(before, transitionId: transitionId);
      }
      rethrow;
    } finally {
      timer.stop();
    }
  }

  /// Releases a loaded model after its active uses have completed.
  Future<void> unload(AsrModel model) async {
    _ensureModelOwned(model);
    final before = await _store.get(model.id);
    _monitoring.observe(before);
    final transitionId = _monitoring.beginUnloading(before);
    try {
      await _diagnostics.run(
        component: AsrLogComponent.model,
        started: AsrLogEventCode.modelUnloadStarted,
        completed: AsrLogEventCode.modelUnloaded,
        failed: AsrLogEventCode.modelUnloadFailed,
        modelId: _safeModelId(model),
        backend: _backend,
        operation: () => _store.unload(model),
      );
      _monitoring.finishUnloading(model, transitionId: transitionId);
    } on Object {
      AsrModel current = before;
      try {
        current = await _store.get(model.id);
      } on Object {
        // Restore the last known state if the store cannot be read here.
      }
      _monitoring.restoreAfterFailedUnloading(
        current,
        transitionId: transitionId,
      );
      rethrow;
    }
  }

  /// Removes an installed model registration and SDK-owned bytes.
  ///
  /// Removal is rejected while a model is loaded or in use. Caller-owned
  /// original files and application assets are not deleted; shared dependency
  /// artifacts remain while another model refers to them.
  Future<void> remove(String id) async {
    _ensureActive();
    await _diagnostics.run(
      component: AsrLogComponent.model,
      started: AsrLogEventCode.modelRemoveStarted,
      completed: AsrLogEventCode.modelRemoved,
      failed: AsrLogEventCode.modelRemoveFailed,
      modelId: safeCatalogModelId(id),
      backend: _backend,
      operation: () => _store.remove(id),
    );
    _monitoring.removeModel(id);
  }
}

String? _safeModelId(AsrModel model) =>
    model.sourceKind == ModelSourceKind.catalog
    ? safeCatalogModelId(model.id)
    : null;

void _ensureSameModelIdentity(AsrModel requested, AsrModel current) {
  if (requested.revision != current.revision ||
      requested.kind != current.kind ||
      requested.sourceKind != current.sourceKind) {
    throw const AsrException(
      AsrExceptionCode.modelIncompatible,
      'The model handle no longer matches its registered identity.',
    );
  }
}

TranscriptionOptions _withProgress(
  TranscriptionOptions options,
  TranscriptionProgressCallback callback,
) => TranscriptionOptions(
  onWords: options.onWords,
  onProgress: callback,
  cancellation: options.cancellation,
  context: options.context,
  paragraphModel: options.paragraphModel,
);

/// One-shot and streaming recognition operations for one SDK instance.
final class TranscriptionNamespace {
  TranscriptionNamespace._(
    this._backend,
    this._languageBackend,
    this._modelStore,
    this._guardStream,
    this._ensureModelOwned,
    this._diagnostics,
    this._backendName,
    this._monitoring,
  );

  final TranscriptionBackend _backend;
  final LanguageBackend _languageBackend;
  final ModelStore _modelStore;
  final _StreamGuard _guardStream;
  final _ModelGuard _ensureModelOwned;
  final AsrDiagnostics _diagnostics;
  final String _backendName;
  final MonitoringRegistry _monitoring;

  Future<T> _withModelUse<T>(
    AsrModel model,
    Future<T> Function(AsrModel loadedModel) operation,
  ) async {
    final lease = await _monitoring.acquireModelUse(_modelStore, model);
    try {
      final loadedModel = model.isInstalled || model.isLoaded
          ? await _modelStore.get(model.id)
          : model;
      return await operation(loadedModel);
    } finally {
      await lease.release();
    }
  }

  Future<T> _withTranscriptionModelUses<T>(
    AsrModel model,
    AsrModel? paragraphModel,
    Future<T> Function(AsrModel loadedModel, AsrModel? loadedParagraphModel)
    operation,
  ) => _withModelUse(model, (loadedModel) async {
    if (paragraphModel == null) return operation(loadedModel, null);
    final paragraphLease = await _monitoring.acquireModelUse(
      _modelStore,
      paragraphModel,
    );
    try {
      final loadedParagraphModel =
          paragraphModel.isInstalled || paragraphModel.isLoaded
          ? await _modelStore.get(paragraphModel.id)
          : paragraphModel;
      return await operation(loadedModel, loadedParagraphModel);
    } finally {
      await paragraphLease.release();
    }
  });

  void _validateParagraphModel(
    AsrModel recognizer,
    AsrModel? paragraphModel, {
    String? language,
  }) {
    if (paragraphModel == null) return;
    _ensureModelOwned(paragraphModel);
    if (recognizer.kind != ModelKind.recognizer ||
        paragraphModel.kind != ModelKind.paragraphFormatting) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'paragraphModel must be an instance-owned TinyPar model used with a recognizer.',
      );
    }
    if (recognizer.runtimeCompatibility != null &&
        paragraphModel.runtimeCompatibility != null &&
        recognizer.runtimeCompatibility !=
            paragraphModel.runtimeCompatibility) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'The TinyPar model is pinned for a different TinyASR runtime.',
      );
    }
    if (language != null &&
        language != 'auto' &&
        paragraphModel.languages.isNotEmpty &&
        !paragraphModel.languages.contains(language) &&
        !paragraphModel.languages.contains('unk')) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'The TinyPar model does not list the requested recognition language.',
      );
    }
  }

  Future<Transcript> _transcribe(
    AudioSource source, {
    required String monitoringOperationId,
    required AsrModel model,
    required String language,
    AsrModel? languageModel,
    List<String>? candidates,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) async {
    _monitoring.markOperationActive(monitoringOperationId);
    final monitoredOptions = _withProgress(options, (progress) {
      _monitoring.updateOperation(monitoringOperationId, progress);
      options.onProgress?.call(progress);
    });
    return _transcribeImpl(
      source,
      model: model,
      language: language,
      languageModel: languageModel,
      candidates: candidates,
      options: monitoredOptions,
    );
  }

  Future<Transcript> _runMonitoredTranscription(
    AsrModel model,
    String language,
    Future<Transcript> Function(String operationId) run,
  ) async {
    final operationId = _monitoring.beginOperation(
      model,
      language: language == 'auto' ? null : language,
    );
    try {
      final result = await run(operationId);
      _monitoring.finishOperation(operationId, successful: true);
      return result;
    } on Object {
      _monitoring.finishOperation(operationId, successful: false);
      rethrow;
    }
  }

  Future<Transcript> _transcribeImpl(
    AudioSource source, {
    required AsrModel model,
    required String language,
    AsrModel? languageModel,
    List<String>? candidates,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) async {
    if (language != 'auto') {
      if (languageModel != null || candidates != null) {
        throw const AsrException(
          AsrExceptionCode.unsupportedLanguage,
          'A TinyLID model and candidates are only valid with language: auto.',
        );
      }
      return _backend.transcribe(
        source,
        model: model,
        language: language,
        options: options,
      );
    }
    if (model.kind != ModelKind.recognizer) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'Automatic language selection requires a recognizer model.',
      );
    }
    final selectedCandidates = _validateAutoCandidates(model, candidates);
    final lid = languageModel;
    if (lid == null) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'languageModel is required when language is auto.',
      );
    }
    _ensureModelOwned(lid);
    if (lid.kind != ModelKind.languageIdentification) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'languageModel must be a TinyLID model.',
      );
    }
    final detectedLanguage = await _resolveAutoLanguage(
      source,
      recognizer: model,
      languageModel: lid,
      candidates: selectedCandidates,
      cancellation: options.cancellation,
    );
    return _backend.transcribe(
      source,
      model: model,
      language: detectedLanguage,
      options: options,
    );
  }

  Future<String> _resolveAutoLanguage(
    AudioSource source, {
    required AsrModel recognizer,
    required AsrModel languageModel,
    List<String>? candidates,
    CancellationToken? cancellation,
  }) async {
    final selected = _validateAutoCandidates(recognizer, candidates);
    if (selected == null) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'The selected recognizer did not expose language metadata.',
      );
    }
    final lease = await _monitoring.acquireModelUse(_modelStore, languageModel);
    try {
      final loadedLid = await _modelStore.get(languageModel.id);
      if (loadedLid.kind != ModelKind.languageIdentification) {
        throw const AsrException(
          AsrExceptionCode.modelIncompatible,
          'languageModel must be a TinyLID model.',
        );
      }
      final detection = await _languageBackend.detect(
        source,
        model: loadedLid,
        candidates: selected,
        cancellation: cancellation,
      );
      if (cancellation?.isCancelled ?? false) {
        throw const AsrException(
          AsrExceptionCode.cancelled,
          'Language detection was cancelled.',
        );
      }
      final detectedLanguage = detection.language;
      final probability = detection.probability;
      // The pinned TinyASR demo uses 0.6 for its final short-recording check.
      // TinyLID probabilities are candidate-relative and are not calibrated
      // confidence values, so lower results remain explicitly undetermined.
      if (detection.hasSpeech != true ||
          detectedLanguage == null ||
          probability == null ||
          probability < 0.6 ||
          !selected.contains(detectedLanguage) ||
          !recognizer.languages.contains(detectedLanguage)) {
        throw const AsrException(
          AsrExceptionCode.languageUndetermined,
          'TinyLID could not determine a supported language with the documented minimum candidate-relative probability.',
        );
      }
      return detectedLanguage;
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
        lease = await _monitoring.acquireModelUse(_modelStore, model);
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

  /// Transcribes a caller-selected encoded audio [XFile](https://pub.dev/documentation/cross_file/0.4.1/cross_file/XFile-class.html).
  ///
  /// The supported container/codec set depends on the active runtime and is
  /// reported by [RuntimeInfo]. The core guaranteed input is WAV; compressed
  /// formats are documented in `docs/compressed-audio.md` with separate
  /// platform evidence. [model] and [language] are explicit.
  Future<Transcript> fromFile(
    XFile file, {
    required AsrModel model,
    required String language,
    AsrModel? languageModel,
    List<String>? candidates,
    String? context,
    AsrModel? paragraphModel,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) {
    _ensureModelOwned(model);
    final effectiveOptions = options.withRecognitionSettings(
      context: context,
      paragraphModel: paragraphModel,
    );
    _validateParagraphModel(
      model,
      effectiveOptions.paragraphModel,
      language: language,
    );
    final selectedCandidates = language == 'auto'
        ? _validateAutoCandidates(
            model,
            candidates,
            allowUnknownLanguages: true,
          )
        : candidates;
    return _runMonitoredTranscription(
      model,
      language,
      (operationId) => _diagnostics.run(
        component: AsrLogComponent.transcription,
        started: AsrLogEventCode.taskStarted,
        completed: AsrLogEventCode.taskCompleted,
        failed: AsrLogEventCode.taskFailed,
        modelId: _safeModelId(model),
        backend: _backendName,
        operation: () => _withTranscriptionModelUses(
          model,
          effectiveOptions.paragraphModel,
          (loadedModel, loadedParagraphModel) => _transcribe(
            FileAudioSource(file),
            monitoringOperationId: operationId,
            model: loadedModel,
            language: language,
            languageModel: languageModel,
            candidates: selectedCandidates,
            options: effectiveOptions.withRecognitionSettings(
              paragraphModel: loadedParagraphModel,
            ),
          ),
        ),
      ),
    );
  }

  /// Transcribes a local path on platforms that provide a native file system.
  ///
  /// This path-based entry point is unsupported on Web. Use [fromFile] or
  /// [fromBytes] for portable application-owned file selection.
  Future<Transcript> fromPath(
    String path, {
    required AsrModel model,
    required String language,
    AsrModel? languageModel,
    List<String>? candidates,
    String? context,
    AsrModel? paragraphModel,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) {
    _ensureModelOwned(model);
    final effectiveOptions = options.withRecognitionSettings(
      context: context,
      paragraphModel: paragraphModel,
    );
    _validateParagraphModel(
      model,
      effectiveOptions.paragraphModel,
      language: language,
    );
    final selectedCandidates = language == 'auto'
        ? _validateAutoCandidates(
            model,
            candidates,
            allowUnknownLanguages: true,
          )
        : candidates;
    return _runMonitoredTranscription(
      model,
      language,
      (operationId) => _diagnostics.run(
        component: AsrLogComponent.transcription,
        started: AsrLogEventCode.taskStarted,
        completed: AsrLogEventCode.taskCompleted,
        failed: AsrLogEventCode.taskFailed,
        modelId: _safeModelId(model),
        backend: _backendName,
        operation: () => _withTranscriptionModelUses(
          model,
          effectiveOptions.paragraphModel,
          (loadedModel, loadedParagraphModel) => _transcribe(
            PathAudioSource(path),
            monitoringOperationId: operationId,
            model: loadedModel,
            language: language,
            languageModel: languageModel,
            candidates: selectedCandidates,
            options: effectiveOptions.withRecognitionSettings(
              paragraphModel: loadedParagraphModel,
            ),
          ),
        ),
      ),
    );
  }

  /// Transcribes a complete encoded audio container held in memory.
  ///
  /// The optional [format] is a hint and is validated against the input.
  /// Encoded-size and decoded-duration limits apply to compressed formats.
  Future<Transcript> fromBytes(
    Uint8List encodedAudio, {
    required AsrModel model,
    required String language,
    AsrModel? languageModel,
    List<String>? candidates,
    String? context,
    AsrModel? paragraphModel,
    AudioFormat? format,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) {
    _ensureModelOwned(model);
    final effectiveOptions = options.withRecognitionSettings(
      context: context,
      paragraphModel: paragraphModel,
    );
    _validateParagraphModel(
      model,
      effectiveOptions.paragraphModel,
      language: language,
    );
    final selectedCandidates = language == 'auto'
        ? _validateAutoCandidates(
            model,
            candidates,
            allowUnknownLanguages: true,
          )
        : candidates;
    return _runMonitoredTranscription(
      model,
      language,
      (operationId) => _diagnostics.run(
        component: AsrLogComponent.transcription,
        started: AsrLogEventCode.taskStarted,
        completed: AsrLogEventCode.taskCompleted,
        failed: AsrLogEventCode.taskFailed,
        modelId: _safeModelId(model),
        backend: _backendName,
        operation: () => _withTranscriptionModelUses(
          model,
          effectiveOptions.paragraphModel,
          (loadedModel, loadedParagraphModel) => _transcribe(
            EncodedAudioSource(encodedAudio, format),
            monitoringOperationId: operationId,
            model: loadedModel,
            language: language,
            languageModel: languageModel,
            candidates: selectedCandidates,
            options: effectiveOptions.withRecognitionSettings(
              paragraphModel: loadedParagraphModel,
            ),
          ),
        ),
      ),
    );
  }

  /// Transcribes raw PCM bytes with explicit sample format and channel layout.
  ///
  /// PCM bytes are not a WAV container. The defaults are signed PCM16
  /// little-endian, 16 kHz, mono.
  Future<Transcript> fromPcm(
    Uint8List pcm, {
    required AsrModel model,
    required String language,
    AsrModel? languageModel,
    List<String>? candidates,
    String? context,
    AsrModel? paragraphModel,
    required int sampleRate,
    required int channels,
    PcmEncoding encoding = PcmEncoding.s16le,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) {
    _ensureModelOwned(model);
    final effectiveOptions = options.withRecognitionSettings(
      context: context,
      paragraphModel: paragraphModel,
    );
    _validateParagraphModel(
      model,
      effectiveOptions.paragraphModel,
      language: language,
    );
    final selectedCandidates = language == 'auto'
        ? _validateAutoCandidates(
            model,
            candidates,
            allowUnknownLanguages: true,
          )
        : candidates;
    return _runMonitoredTranscription(
      model,
      language,
      (operationId) => _diagnostics.run(
        component: AsrLogComponent.transcription,
        started: AsrLogEventCode.taskStarted,
        completed: AsrLogEventCode.taskCompleted,
        failed: AsrLogEventCode.taskFailed,
        modelId: _safeModelId(model),
        backend: _backendName,
        operation: () => _withTranscriptionModelUses(
          model,
          effectiveOptions.paragraphModel,
          (loadedModel, loadedParagraphModel) => _transcribe(
            PcmAudioSource(
              bytes: pcm,
              sampleRate: sampleRate,
              channels: channels,
              encoding: encoding,
            ),
            monitoringOperationId: operationId,
            model: loadedModel,
            language: language,
            languageModel: languageModel,
            candidates: selectedCandidates,
            options: effectiveOptions.withRecognitionSettings(
              paragraphModel: loadedParagraphModel,
            ),
          ),
        ),
      ),
    );
  }

  /// Recognizes caller-supplied raw PCM as it arrives.
  ///
  /// Work starts on the first subscription. The application owns audio capture
  /// and microphone permissions; cancel the returned subscription to stop the
  /// SDK's input subscription and live recognition session. Each update's
  /// [TranscriptUpdate.text] is a complete snapshot. Ordinary input events are
  /// limited to approximately one second of normalized audio. Live inference
  /// is sent in blocks of at most 320 ms. One isolated event up to four seconds
  /// is accepted when no other such event is outstanding. Larger or overlapping events fail with
  /// [AsrExceptionCode.bufferOverflow]. Pausable inputs use bounded high/low
  /// watermarks; broadcast or unthrottleable producers can fail with the same
  /// typed error rather than silently dropping audio. A paused subscription
  /// does not guarantee that a recorder or plugin has stopped capturing.
  Stream<TranscriptUpdate> stream(
    Stream<Uint8List> pcm, {
    required AsrModel model,
    required String language,
    AsrModel? languageModel,
    List<String>? candidates,
    String? context,
    AsrModel? paragraphModel,
    int sampleRate = 16000,
    int channels = 1,
    PcmEncoding encoding = PcmEncoding.s16le,
    bool lowCpu = false,
  }) {
    _ensureModelOwned(model);
    _validateParagraphModel(model, paragraphModel, language: language);
    if (language != 'auto' && (languageModel != null || candidates != null)) {
      throw const AsrException(
        AsrExceptionCode.unsupportedLanguage,
        'A TinyLID model and candidates are only valid with language: auto.',
      );
    }
    if (language == 'auto') {
      if (model.kind != ModelKind.recognizer) {
        throw const AsrException(
          AsrExceptionCode.modelIncompatible,
          'Automatic language selection requires a recognizer model.',
        );
      }
      if (languageModel == null) {
        throw const AsrException(
          AsrExceptionCode.modelNotInstalled,
          'languageModel is required when language is auto.',
        );
      }
      candidates = _validateAutoCandidates(
        model,
        candidates,
        allowUnknownLanguages: true,
      );
      _ensureModelOwned(languageModel);
      if (languageModel.kind != ModelKind.languageIdentification) {
        throw const AsrException(
          AsrExceptionCode.modelIncompatible,
          'languageModel must be a TinyLID model.',
        );
      }
    }
    return _guardStream(
      () => _diagnostics.stream(
        component: AsrLogComponent.transcription,
        modelId: _safeModelId(model),
        backend: _backendName,
        sourceFactory: () {
          final source = PcmStreamAudioSource(
            chunks: pcm,
            sampleRate: sampleRate,
            channels: channels,
            encoding: encoding,
            diagnosticsListenerActive: () => _diagnostics.hasListeners,
          );
          if (language == 'auto') {
            return _trackTranscriptionStream(
              model,
              null,
              (operationId) => _withOptionalParagraphStreamUse(
                paragraphModel,
                () => _autoStream(
                  source,
                  model: model,
                  languageModel: languageModel!,
                  candidates: candidates,
                  lowCpu: lowCpu,
                  context: context,
                  paragraphModel: paragraphModel,
                  onRecognitionStarting: () =>
                      _monitoring.markOperationActive(operationId),
                ),
              ),
            );
          }
          return _trackTranscriptionStream(
            model,
            language,
            (operationId) => _withModelUseStream(
              model,
              () => _withOptionalParagraphStreamUse(paragraphModel, () {
                _monitoring.markOperationActive(operationId);
                return _backend.stream(
                  source,
                  model: model,
                  language: language,
                  lowCpu: lowCpu,
                  context: context,
                  paragraphModel: paragraphModel,
                );
              }),
            ),
          );
        },
      ),
    );
  }

  Stream<TranscriptUpdate> _trackTranscriptionStream(
    AsrModel model,
    String? language,
    Stream<TranscriptUpdate> Function(String operationId) sourceFactory,
  ) => Stream<TranscriptUpdate>.multi((controller) {
    final operationId = _monitoring.beginOperation(model, language: language);
    StreamSubscription<TranscriptUpdate>? subscription;
    var sawFinal = false;
    var finished = false;

    void finish(bool successful) {
      if (finished) return;
      finished = true;
      _monitoring.finishOperation(operationId, successful: successful);
    }

    controller.onPause = () => subscription?.pause();
    controller.onResume = () => subscription?.resume();
    controller.onCancel = () async {
      await subscription?.cancel();
      finish(false);
    };

    try {
      final source = sourceFactory(operationId);
      subscription = source.listen(
        (update) {
          if (update.isFinal) sawFinal = true;
          controller.add(update);
        },
        onError: (Object error, StackTrace stackTrace) {
          finish(false);
          controller.addError(error, stackTrace);
        },
        onDone: () {
          finish(sawFinal);
          unawaited(controller.close());
        },
        cancelOnError: false,
      );
      if (controller.isPaused) subscription.pause();
    } on Object catch (error, stackTrace) {
      finish(false);
      controller
        ..addError(error, stackTrace)
        ..close();
    }
  }, isBroadcast: false);

  Stream<T> _withOptionalParagraphStreamUse<T>(
    AsrModel? paragraphModel,
    Stream<T> Function() sourceFactory,
  ) => paragraphModel == null
      ? sourceFactory()
      : _withModelUseStream(paragraphModel, sourceFactory);

  Stream<TranscriptUpdate> _autoStream(
    PcmStreamAudioSource source, {
    required AsrModel model,
    required AsrModel languageModel,
    List<String>? candidates,
    required bool lowCpu,
    String? context,
    AsrModel? paragraphModel,
    void Function()? onRecognitionStarting,
  }) => Stream<TranscriptUpdate>.multi((controller) {
    var cancelled = false;
    final broadcastInput = source.chunks.isBroadcast;
    StreamIterator<Uint8List>? iterator;
    StreamSubscription<Uint8List>? inputSubscription;
    StreamSubscription<TranscriptUpdate>? subscription;
    ModelUseLease? recognizerLease;
    final cancellation = CancellationToken();
    final prefixReady = Completer<void>();
    final bufferedBroadcastInput = ListQueue<Uint8List>();
    Completer<void>? bufferedInputChanged;
    late final BytesBuilder prefixBuilder;
    late final PcmInputFormat format;
    var targetBytes = 0;
    var prefixBytes = 0;
    var inputDone = false;
    var bufferedInputSamples = 0;
    Object? inputError;
    StackTrace? inputErrorStack;
    Uint8List? tail;

    void notifyBufferedInput() {
      final changed = bufferedInputChanged;
      bufferedInputChanged = null;
      if (changed != null && !changed.isCompleted) changed.complete();
    }

    int estimateNormalizedSampleCount(int byteCount) {
      final currentFormat = format;
      final inputSamplesPerSecond =
          currentFormat.sampleRate * currentFormat.frameBytes;
      return (byteCount * normalizedPcmSampleRate +
                  inputSamplesPerSecond -
                  1) ~/
              inputSamplesPerSecond +
          1;
    }

    int estimateNormalizedSamples(Uint8List bytes) =>
        estimateNormalizedSampleCount(bytes.length);

    AsrException oversizedInputError(Uint8List bytes) => AsrException(
      AsrExceptionCode.bufferOverflow,
      'A live PCM input chunk exceeded the bounded automatic-language input limit.',
      diagnostic: AsrDiagnosticData(
        stage: AsrDiagnosticStage.autoLanguageInputChunkLimit,
        inputBytes: bytes.length,
        limitSamples: maxOversizedLiveInputChunkSamples,
      ),
    );

    void enqueueBroadcastInput(Uint8List bytes) {
      if (bytes.isEmpty || inputDone || cancelled) return;
      final estimatedSamples = estimateNormalizedSamples(bytes);
      if (bufferedInputSamples + estimatedSamples > maxNormalizedChunkSamples) {
        inputError = AsrException(
          AsrExceptionCode.bufferOverflow,
          'Live PCM exceeded the two-second normalized input queue while TinyLID was detecting language.',
          diagnostic: AsrDiagnosticData(
            stage: AsrDiagnosticStage.autoLanguageHold,
            inputBytes: bytes.length,
            pendingRawBytes:
                prefixBytes +
                bufferedBroadcastInput.fold<int>(
                  0,
                  (sum, chunk) => sum + chunk.length,
                ),
            pendingNormalizedSamples:
                bufferedInputSamples +
                estimateNormalizedSampleCount(prefixBytes),
          ),
        );
        inputErrorStack = StackTrace.current;
        inputDone = true;
        notifyBufferedInput();
        unawaited(inputSubscription?.cancel());
        return;
      }
      bufferedBroadcastInput.addLast(Uint8List.fromList(bytes));
      bufferedInputSamples += estimatedSamples;
      notifyBufferedInput();
    }

    Future<void> releaseRecognizer() async {
      final lease = recognizerLease;
      recognizerLease = null;
      await lease?.release();
    }

    controller.onPause = () => subscription?.pause();
    controller.onResume = () => subscription?.resume();
    controller.onCancel = () async {
      cancelled = true;
      cancellation.cancel();
      if (!prefixReady.isCompleted) prefixReady.complete();
      await inputSubscription?.cancel();
      await iterator?.cancel();
      await subscription?.cancel();
      await releaseRecognizer();
    };

    unawaited(() async {
      try {
        format = PcmInputFormat(
          sampleRate: source.sampleRate,
          channels: source.channels,
          encoding: source.encoding,
        );
        const observationWindow = Duration(seconds: 5);
        targetBytes =
            format.sampleRate * format.frameBytes * observationWindow.inSeconds;
        prefixBuilder = BytesBuilder(copy: true);
        if (broadcastInput) {
          inputSubscription = source.chunks.listen(
            (chunk) {
              if (cancelled || inputDone) return;
              if (estimateNormalizedSamples(chunk) >
                  maxOversizedLiveInputChunkSamples) {
                inputError = oversizedInputError(chunk);
                inputErrorStack = StackTrace.current;
                inputDone = true;
                if (!prefixReady.isCompleted) prefixReady.complete();
                notifyBufferedInput();
                unawaited(inputSubscription?.cancel());
                return;
              }
              if (prefixBytes < targetBytes) {
                final count = (targetBytes - prefixBytes).clamp(
                  0,
                  chunk.length,
                );
                if (count > 0) {
                  prefixBuilder.add(Uint8List.sublistView(chunk, 0, count));
                  prefixBytes += count;
                }
                if (count < chunk.length) {
                  enqueueBroadcastInput(Uint8List.sublistView(chunk, count));
                }
                if (prefixBytes >= targetBytes && !prefixReady.isCompleted) {
                  prefixReady.complete();
                }
                return;
              }
              enqueueBroadcastInput(chunk);
            },
            onError: (Object error, StackTrace stackTrace) {
              if (cancelled || inputDone) return;
              inputError = error;
              inputErrorStack = stackTrace;
              inputDone = true;
              if (!prefixReady.isCompleted) prefixReady.complete();
              notifyBufferedInput();
              unawaited(inputSubscription?.cancel());
            },
            onDone: () {
              inputDone = true;
              if (!prefixReady.isCompleted) prefixReady.complete();
              notifyBufferedInput();
            },
            cancelOnError: false,
          );
        }

        recognizerLease = await _monitoring.acquireModelUse(_modelStore, model);
        final loadedRecognizer = await _modelStore.get(model.id);
        if (cancelled) {
          await releaseRecognizer();
          return;
        }
        final selectedCandidates = _validateAutoCandidates(
          loadedRecognizer,
          candidates,
        );
        if (broadcastInput) {
          await prefixReady.future;
        } else {
          iterator = StreamIterator<Uint8List>(source.chunks);
          while (prefixBytes < targetBytes && await iterator!.moveNext()) {
            if (cancelled) {
              await releaseRecognizer();
              return;
            }
            final sourceChunk = iterator!.current;
            if (estimateNormalizedSamples(sourceChunk) >
                maxOversizedLiveInputChunkSamples) {
              Error.throwWithStackTrace(
                oversizedInputError(sourceChunk),
                StackTrace.current,
              );
            }
            final chunk = Uint8List.fromList(sourceChunk);
            final count = (targetBytes - prefixBytes).clamp(0, chunk.length);
            if (count > 0) {
              prefixBuilder.add(Uint8List.sublistView(chunk, 0, count));
              prefixBytes += count;
            }
            if (count < chunk.length) {
              tail = Uint8List.sublistView(chunk, count);
            }
          }
        }
        if (cancelled) {
          await releaseRecognizer();
          return;
        }
        if (prefixBytes == 0) {
          if (inputError != null) {
            Error.throwWithStackTrace(
              inputError!,
              inputErrorStack ?? StackTrace.current,
            );
          }
          throw const AsrException(
            AsrExceptionCode.languageUndetermined,
            'The live stream ended before it supplied audio for language detection.',
          );
        }
        final prefix = prefixBuilder.takeBytes();
        final detectedLanguage = await _resolveAutoLanguage(
          PcmAudioSource(
            bytes: prefix,
            sampleRate: source.sampleRate,
            channels: source.channels,
            encoding: source.encoding,
          ),
          recognizer: loadedRecognizer,
          languageModel: languageModel,
          candidates: selectedCandidates,
          cancellation: cancellation,
        );
        if (inputError is AsrException &&
            (inputError as AsrException).code ==
                AsrExceptionCode.bufferOverflow) {
          Error.throwWithStackTrace(
            inputError!,
            inputErrorStack ?? StackTrace.current,
          );
        }
        if (cancelled) {
          await releaseRecognizer();
          return;
        }

        Stream<Uint8List> replay() async* {
          try {
            for (var start = 0; start < prefix.length; start += 4096) {
              if (cancelled) return;
              final end = (start + 4096).clamp(0, prefix.length);
              yield Uint8List.sublistView(prefix, start, end);
            }
            if (broadcastInput) {
              while (!cancelled) {
                if (bufferedBroadcastInput.isNotEmpty) {
                  final chunk = bufferedBroadcastInput.removeFirst();
                  bufferedInputSamples -= estimateNormalizedSamples(chunk);
                  notifyBufferedInput();
                  for (var start = 0; start < chunk.length; start += 4096) {
                    if (cancelled) return;
                    final end = (start + 4096).clamp(0, chunk.length);
                    yield Uint8List.sublistView(chunk, start, end);
                  }
                  continue;
                }
                if (inputDone) {
                  final failure = inputError;
                  if (failure != null) {
                    Error.throwWithStackTrace(
                      failure,
                      inputErrorStack ?? StackTrace.current,
                    );
                  }
                  break;
                }
                bufferedInputChanged ??= Completer<void>();
                await bufferedInputChanged!.future;
              }
            } else {
              final trailing = tail;
              if (trailing != null) {
                for (var start = 0; start < trailing.length; start += 4096) {
                  if (cancelled) return;
                  final end = (start + 4096).clamp(0, trailing.length);
                  yield Uint8List.sublistView(trailing, start, end);
                }
              }
              while (!cancelled && await iterator!.moveNext()) {
                final sourceChunk = iterator!.current;
                if (estimateNormalizedSamples(sourceChunk) >
                    maxOversizedLiveInputChunkSamples) {
                  Error.throwWithStackTrace(
                    oversizedInputError(sourceChunk),
                    StackTrace.current,
                  );
                }
                final chunk = Uint8List.fromList(sourceChunk);
                for (var start = 0; start < chunk.length; start += 4096) {
                  if (cancelled) return;
                  final end = (start + 4096).clamp(0, chunk.length);
                  yield Uint8List.sublistView(chunk, start, end);
                }
              }
            }
          } finally {
            await iterator?.cancel();
          }
        }

        onRecognitionStarting?.call();
        subscription = _backend
            .stream(
              PcmStreamAudioSource(
                chunks: replay(),
                sampleRate: source.sampleRate,
                channels: source.channels,
                encoding: source.encoding,
              ),
              model: loadedRecognizer,
              language: detectedLanguage,
              lowCpu: lowCpu,
              context: context,
              paragraphModel: paragraphModel,
            )
            .listen(
              controller.add,
              onError: (Object error, StackTrace stackTrace) {
                if (!cancelled) controller.addError(error, stackTrace);
              },
              onDone: () async {
                try {
                  await releaseRecognizer();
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
      } on Object catch (error, stackTrace) {
        inputDone = true;
        notifyBufferedInput();
        await inputSubscription?.cancel();
        await iterator?.cancel();
        await releaseRecognizer();
        if (!cancelled) {
          controller.addError(error, stackTrace);
          await controller.close();
        }
      }
    }());
  }, isBroadcast: false);
}

List<String>? _validateAutoCandidates(
  AsrModel recognizer,
  List<String>? candidates, {
  bool allowUnknownLanguages = false,
}) {
  final supportedLanguages = recognizer.languages;
  if (supportedLanguages.isEmpty &&
      candidates == null &&
      allowUnknownLanguages) {
    return null;
  }
  final selected = List<String>.unmodifiable(candidates ?? supportedLanguages);
  if (selected.isEmpty ||
      selected.any((code) => code.trim().isEmpty || code.trim() != code) ||
      selected.toSet().length != selected.length ||
      (!allowUnknownLanguages &&
          selected.any((code) => !supportedLanguages.contains(code))) ||
      (allowUnknownLanguages &&
          supportedLanguages.isNotEmpty &&
          selected.any((code) => !supportedLanguages.contains(code)))) {
    throw const AsrException(
      AsrExceptionCode.unsupportedLanguage,
      'Automatic language candidates must be unique exact language codes supported by the selected recognizer.',
    );
  }
  return selected;
}

/// Validated language metadata and TinyLID operations for one SDK instance.
final class LanguageNamespace {
  LanguageNamespace._(
    this._backend,
    this._modelStore,
    this._ensureActive,
    this._ensureModelOwned,
    this._diagnostics,
    this._backendName,
    this._monitoring,
  );

  final LanguageBackend _backend;
  final ModelStore _modelStore;
  final void Function() _ensureActive;
  final _ModelGuard _ensureModelOwned;
  final AsrDiagnostics _diagnostics;
  final String _backendName;
  final MonitoringRegistry _monitoring;

  /// Lists recognized language metadata globally or for [model].
  ///
  /// Supply a model to obtain metadata validated for that handle. TinyPar does
  /// not expose recognition language metadata.
  Future<List<AsrLanguageInfo>> all({AsrModel? model}) async {
    if (model == null) {
      _ensureActive();
      return _backend.all();
    }
    _ensureModelOwned(model);
    if (model.kind == ModelKind.paragraphFormatting) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'Language metadata is not available for a TinyPar model.',
      );
    }
    return _backend.all(model: await _modelStore.get(model.id));
  }

  /// Detects a language from a selected audio [XFile](https://pub.dev/documentation/cross_file/0.4.1/cross_file/XFile-class.html) using a TinyLID model.
  ///
  /// Detection is an explicit local operation. It does not select or download
  /// a model automatically; nullable output remains unavailable when the
  /// backend cannot determine it.
  Future<LanguageDetection> detect(
    XFile file, {
    required AsrModel model,
    List<String>? candidates,
    CancellationToken? cancellation,
  }) async {
    _ensureModelOwned(model);
    if (model.kind != ModelKind.languageIdentification) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'Language detection requires a TinyLID model.',
      );
    }
    final selectedCandidates = candidates == null
        ? null
        : List<String>.unmodifiable(candidates);
    return _diagnostics.run(
      component: AsrLogComponent.language,
      started: AsrLogEventCode.taskStarted,
      completed: AsrLogEventCode.taskCompleted,
      failed: AsrLogEventCode.taskFailed,
      modelId: _safeModelId(model),
      backend: _backendName,
      operation: () async {
        final lease = await _monitoring.acquireModelUse(_modelStore, model);
        try {
          final loadedModel = await _modelStore.get(model.id);
          return await _backend.detect(
            FileAudioSource(file),
            model: loadedModel,
            candidates: selectedCandidates,
            cancellation: cancellation,
          );
        } finally {
          await lease.release();
        }
      },
    );
  }
}

/// Opt-in local monitoring snapshots and sampling streams.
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

  /// Reads one lifecycle and resource snapshot.
  ///
  /// Sampling is on demand. Unsupported platform measurements are null, and
  /// process values are not exact per-model measurements.
  Future<AsrSnapshot> snapshot({AsrModel? model}) {
    if (model == null) {
      _ensureActive();
    } else {
      _ensureModelOwned(model);
    }
    return _source.snapshot(model: model);
  }

  /// Samples snapshots at [interval] until the subscription is cancelled.
  ///
  /// The default interval is one second. Sampling stops when there are no
  /// active subscriptions. [model] filters model details while process-wide
  /// values remain process-wide.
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

/// Runtime identity and current-platform capability information.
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

  /// Reads runtime identity and any capabilities verified so far.
  ///
  /// It does not select or download a model. Unknown capability values remain
  /// unknown until the runtime can verify them.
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

/// Bounded, local, redacted diagnostic events for one SDK instance.
final class LogsNamespace {
  LogsNamespace._(this._source, this._ensureActive, this._guardStream);

  final LogSource _source;
  final void Function() _ensureActive;
  final _StreamGuard _guardStream;

  /// Streams local diagnostic events until the subscription is cancelled.
  ///
  /// Events omit audio, transcript content, credentials, private source paths,
  /// and caller-provided model identifiers.
  Stream<AsrLogEvent> stream() {
    _ensureActive();
    return _guardStream(_source.stream);
  }
}
