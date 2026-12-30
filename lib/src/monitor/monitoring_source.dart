import 'dart:async';

import '../errors/asr_exception.dart';
import '../logs/local_asr_log_source.dart' show safeCatalogModelId;
import '../model/asr_model.dart';
import '../runtime/runtime_backend.dart';
import '../transcribe/transcript.dart';
import 'asr_snapshot.dart';
import 'cpu_rate_calculator.dart';

/// Keeps live SDK lifecycle details separate from immutable model handles.
final class MonitoringRegistry {
  static const int maxTrackedModels = 128;
  static const int maxTrackedOperations = 128;

  MonitoringRegistry({
    DateTime Function()? wallClock,
    Duration Function()? monotonicClock,
  }) : _wallClock = wallClock ?? _defaultWallClock {
    if (monotonicClock case final clock?) {
      _monotonicClock = clock;
    } else {
      _stopwatch = Stopwatch()..start();
      _monotonicClock = () => _stopwatch!.elapsed;
    }
  }

  static DateTime _defaultWallClock() => DateTime.now().toUtc();

  final DateTime Function() _wallClock;
  late final Duration Function() _monotonicClock;
  Stopwatch? _stopwatch;
  final Map<String, _TrackedModel> _models = {};
  final Map<String, _TrackedOperation> _operations = {};
  int _nextOperationId = 0;
  int _nextTransitionId = 0;
  int _nextOpaqueModelId = 0;
  int _nextPendingModelId = 0;
  int _activeOperationCount = 0;
  bool _modelsTruncated = false;
  bool _operationsTruncated = false;

  bool get modelsTruncated => _modelsTruncated;
  bool get operationsTruncated => _operationsTruncated;

  String newPendingModelId() =>
      '\u0000monitoring-pending-${++_nextPendingModelId}';

  void ensureTracked(AsrModel model) {
    if (_models.containsKey(model.id)) return;
    final reference = _newOpaqueModelId();
    _insertModel(
      model.id,
      _TrackedModel(
        id: _safeModelId(model, reference),
        reference: reference,
        kind: model.kind.name,
      )..diskSizeBytes = model.installedSizeBytes,
    );
  }

  void observe(AsrModel model) {
    ensureTracked(model);
    final tracked = _models[model.id];
    if (tracked == null) return;
    tracked
      ..kind = model.kind.name
      ..diskSizeBytes = model.installedSizeBytes;
    if (model.isLoaded) {
      tracked.isLoaded = true;
      if (tracked.state != ModelLifecycleState.loading &&
          tracked.state != ModelLifecycleState.unloading) {
        tracked.state = ModelLifecycleState.loaded;
      }
      tracked.loadedAt ??= _wallClock();
    } else if (tracked.state != ModelLifecycleState.loading &&
        tracked.state != ModelLifecycleState.unloading &&
        tracked.state != ModelLifecycleState.failed &&
        tracked.activeSessions == 0) {
      tracked.isLoaded = false;
      tracked.state = ModelLifecycleState.idle;
      tracked.loadedAt = null;
    }
  }

  int? beginLoading(AsrModel model) {
    observe(model);
    return beginLoadingById(model.id, kind: model.kind.name);
  }

  int? beginLoadingById(String id, {String kind = 'recognizer'}) {
    var tracked = _models[id];
    if (tracked == null) {
      final transitionId = ++_nextTransitionId;
      final reference = _newOpaqueModelId();
      tracked = _TrackedModel(id: reference, reference: reference, kind: kind);
      tracked
        ..transitionId = transitionId
        ..state = ModelLifecycleState.loading;
      if (!_insertModel(id, tracked)) return null;
      return transitionId;
    }
    if (tracked.isLoaded || tracked.transitionId != null) return null;
    final transitionId = ++_nextTransitionId;
    tracked
      ..transitionId = transitionId
      ..state = ModelLifecycleState.loading;
    return transitionId;
  }

  void failLoadingById(String id, {required int? transitionId}) {
    final tracked = _models[id];
    if (tracked != null &&
        transitionId != null &&
        tracked.transitionId == transitionId &&
        !tracked.isLoaded) {
      tracked
        ..state = ModelLifecycleState.failed
        ..transitionId = null;
    }
  }

  void cancelLoadingById(String id, {required int? transitionId}) {
    final tracked = _models[id];
    if (tracked != null &&
        transitionId != null &&
        tracked.transitionId == transitionId &&
        !tracked.isLoaded) {
      tracked
        ..state = ModelLifecycleState.idle
        ..loadedAt = null
        ..transitionId = null;
    }
  }

  void finishLoading(
    AsrModel model,
    Duration duration, {
    int? transitionId,
    String? pendingModelId,
    bool isLoaded = true,
  }) {
    if (pendingModelId != null) {
      final pending = _models[pendingModelId];
      if (pending != null &&
          transitionId != null &&
          pending.transitionId == transitionId) {
        _models.remove(pendingModelId);
        if (!_models.containsKey(model.id)) _models[model.id] = pending;
      }
    }
    final currentTransitionId = _models[model.id]?.transitionId;
    if (currentTransitionId != null && currentTransitionId != transitionId) {
      return;
    }
    observe(model);
    final tracked = _models[model.id];
    if (tracked == null) return;
    tracked
      ..isLoaded = isLoaded
      ..state = isLoaded ? ModelLifecycleState.loaded : ModelLifecycleState.idle
      ..loadedAt = isLoaded ? _wallClock() : null
      ..loadDuration = duration
      ..transitionId = null;
  }

  void failLoading(AsrModel model, {required int? transitionId}) {
    final tracked = _models[model.id];
    if (tracked == null) return;
    if (transitionId != null &&
        tracked.transitionId == transitionId &&
        !tracked.isLoaded) {
      tracked
        ..state = ModelLifecycleState.failed
        ..transitionId = null;
    }
  }

  void cancelLoading(AsrModel model, {required int? transitionId}) {
    final tracked = _models[model.id];
    if (tracked == null) return;
    if (transitionId != null &&
        tracked.transitionId == transitionId &&
        !tracked.isLoaded) {
      tracked
        ..state = ModelLifecycleState.idle
        ..loadedAt = null
        ..transitionId = null;
    }
  }

  int? beginUnloading(AsrModel model) {
    observe(model);
    final tracked = _models[model.id];
    if (tracked == null) return null;
    if (tracked.transitionId != null) return null;
    final transitionId = ++_nextTransitionId;
    tracked
      ..transitionId = transitionId
      ..state = ModelLifecycleState.unloading;
    return transitionId;
  }

  void finishUnloading(AsrModel model, {int? transitionId}) {
    final currentTransitionId = _models[model.id]?.transitionId;
    if (currentTransitionId != null && currentTransitionId != transitionId) {
      return;
    }
    observe(model);
    final tracked = _models[model.id];
    if (tracked == null) return;
    tracked
      ..isLoaded = false
      ..state = ModelLifecycleState.idle
      ..loadedAt = null
      ..transitionId = null;
  }

  void restoreAfterFailedUnloading(
    AsrModel model, {
    required int? transitionId,
  }) {
    if (transitionId == null ||
        _models[model.id]?.transitionId != transitionId) {
      return;
    }
    observe(model);
    final tracked = _models[model.id];
    if (tracked == null) return;
    tracked
      ..state = tracked.isLoaded
          ? ModelLifecycleState.loaded
          : ModelLifecycleState.idle
      ..transitionId = null;
  }

  void removeModel(String id) {
    _models.remove(id);
  }

  Future<ModelUseLease> acquireModelUse(
    ModelStore store,
    AsrModel model,
  ) async {
    ensureTracked(model);
    AsrModel? before;
    try {
      before = await store.get(model.id);
      observe(before);
    } on Object {
      // The store acquisition remains authoritative; monitoring is best effort.
    }
    final shouldLoad = before?.isLoaded != true;
    final loadTimer = Stopwatch()..start();
    final transitionId = shouldLoad
        ? beginLoadingById(model.id, kind: model.kind.name)
        : null;
    try {
      final lease = await store.acquireForOperation(model);
      if (shouldLoad) {
        try {
          final current = await store.get(model.id);
          finishLoading(current, loadTimer.elapsed, transitionId: transitionId);
        } on Object {
          finishLoading(model, loadTimer.elapsed, transitionId: transitionId);
        }
      }
      _beginModelSession(model.id);
      return ModelUseLease(() async {
        try {
          await lease.release();
        } finally {
          _endModelSession(model.id);
        }
      });
    } on Object catch (error) {
      if (shouldLoad && transitionId != null) {
        if (error is AsrException && error.code == AsrExceptionCode.cancelled) {
          cancelLoadingById(model.id, transitionId: transitionId);
        } else {
          failLoadingById(model.id, transitionId: transitionId);
        }
      }
      rethrow;
    } finally {
      loadTimer.stop();
    }
  }

  String beginOperation(
    AsrModel model, {
    String? language,
    String state = 'initializing',
  }) {
    ensureTracked(model);
    final tracked = _models[model.id];
    final id = 'op-${(++_nextOperationId).toString().padLeft(6, '0')}';
    final modelReference = tracked?.reference ?? _newOpaqueModelId();
    _activeOperationCount++;
    if (tracked != null) tracked.activeOperations++;
    final trackedInDetail = _operations.length < maxTrackedOperations;
    final internalId = '$id|${trackedInDetail ? 'd' : 'o'}|$modelReference';
    if (trackedInDetail) {
      _operations[internalId] = _TrackedOperation(
        id: id,
        modelKey: model.id,
        modelId: tracked?.id ?? modelReference,
        language: _safeLanguage(model, language),
        startedAt: _wallClock(),
        startedMicros: _monotonicClock(),
        state: state,
      );
    } else {
      _operationsTruncated = true;
    }
    return internalId;
  }

  void markOperationActive(String id) {
    final operation = _operations[id];
    if (operation != null) operation.state = 'active';
  }

  void updateOperation(String id, TranscriptionProgress progress) {
    final operation = _operations[id];
    if (operation == null) return;
    operation
      ..progress = progress.fraction
      ..audioDuration = progress.totalDuration
      ..processedAudioDuration = progress.processedDuration
      ..processingDuration = progress.processingDuration
      ..inferenceDuration = progress.inferenceDuration
      ..realtimeFactor =
          progress.processingDuration == null ||
              progress.processedDuration <= Duration.zero
          ? null
          : progress.processingDuration!.inMicroseconds /
                progress.processedDuration.inMicroseconds;
  }

  void finishOperation(String id, {required bool successful}) {
    final operation = _operations.remove(id);
    final parts = id.split('|');
    if (parts.length != 3 || _activeOperationCount == 0) return;
    if (parts[1] == 'd' && operation == null) return;
    final modelReference = parts[2];
    _activeOperationCount--;
    final model = _models.values
        .where((candidate) => candidate.reference == modelReference)
        .firstOrNull;
    if (model != null) {
      if (model.activeOperations > 0) model.activeOperations--;
      if (successful) model.totalTranscriptions++;
    }
  }

  int activeOperationCount({String? modelId}) {
    if (modelId == null) return _activeOperationCount;
    final tracked = _models[modelId];
    if (tracked != null) return tracked.activeOperations;
    return _operations.values
        .where((operation) => operation.modelKey == modelId)
        .length;
  }

  List<ModelSnapshot> modelSnapshots({String? modelId}) => [
    for (final entry in _models.entries)
      if (modelId == null || entry.key == modelId) _modelSnapshot(entry.value),
  ];

  List<String> trackedModelKeys({String? modelId}) => [
    for (final key in _models.keys)
      if ((modelId == null || key == modelId) &&
          _models[key]!.transitionId == null)
        key,
  ];

  ModelSnapshot _modelSnapshot(_TrackedModel tracked) => ModelSnapshot(
    id: tracked.id,
    kind: tracked.kind,
    isLoaded: tracked.isLoaded,
    isProcessing: tracked.activeSessions > 0,
    activeSessions: tracked.activeSessions,
    state: tracked.state,
    loadedAt: tracked.loadedAt,
    loadDuration: tracked.loadDuration,
    diskSizeBytes: tracked.diskSizeBytes,
    totalTranscriptions: tracked.totalTranscriptions,
  );

  List<OperationSnapshot> operationSnapshots({String? modelId}) => [
    for (final operation in _operations.values)
      if (modelId == null || operation.modelKey == modelId)
        OperationSnapshot(
          id: operation.id,
          modelId: operation.modelId,
          state: operation.state,
          startedAt: operation.startedAt,
          language: operation.language,
          progress: operation.progress,
          audioDuration: operation.audioDuration,
          processedAudioDuration: operation.processedAudioDuration,
          processingDuration: operation.processingDuration,
          elapsedDuration: _monotonicClock() - operation.startedMicros,
          inferenceDuration: operation.inferenceDuration,
          realtimeFactor: operation.realtimeFactor,
        ),
  ];

  String _safeModelId(AsrModel model, String opaqueId) =>
      model.sourceKind == ModelSourceKind.catalog
      ? safeCatalogModelId(model.id) ?? opaqueId
      : opaqueId;

  String? _safeLanguage(AsrModel model, String? language) {
    if (language == null || !model.languages.contains(language)) return null;
    if (!RegExp(r'^[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})?$').hasMatch(language)) {
      return null;
    }
    return language;
  }

  String _newOpaqueModelId() =>
      'model-${(++_nextOpaqueModelId).toString().padLeft(6, '0')}';

  bool _insertModel(String key, _TrackedModel tracked) {
    if (_models.containsKey(key)) return true;
    if (_models.length >= maxTrackedModels) {
      bool eligible(MapEntry<String, _TrackedModel> entry) =>
          entry.value.activeSessions == 0 &&
          entry.value.activeOperations == 0 &&
          entry.value.transitionId == null &&
          !entry.value.isLoaded;

      final removableKey = _models.entries
          .where((entry) => !entry.value.isLoaded && eligible(entry))
          .firstOrNull
          ?.key;
      if (removableKey == null) {
        _modelsTruncated = true;
        return false;
      }
      _modelsTruncated = true;
      _models.remove(removableKey);
    }
    _models[key] = tracked;
    return true;
  }

  void _beginModelSession(String id) {
    final model = _models[id];
    if (model == null) return;
    model.activeSessions++;
  }

  void _endModelSession(String id) {
    final model = _models[id];
    if (model == null || model.activeSessions == 0) return;
    model.activeSessions--;
  }
}

final class _TrackedModel {
  _TrackedModel({
    required this.id,
    required this.reference,
    required this.kind,
  });

  final String id;
  final String reference;
  String kind;
  bool isLoaded = false;
  int? transitionId;
  ModelLifecycleState state = ModelLifecycleState.idle;
  int activeSessions = 0;
  int activeOperations = 0;
  DateTime? loadedAt;
  Duration? loadDuration;
  int? diskSizeBytes;
  int totalTranscriptions = 0;
}

final class _TrackedOperation {
  _TrackedOperation({
    required this.id,
    required this.modelKey,
    required this.modelId,
    required this.language,
    required this.startedAt,
    required this.startedMicros,
    required this.state,
  });

  final String id;
  final String modelKey;
  final String modelId;
  final String? language;
  final DateTime startedAt;
  final Duration startedMicros;
  String state;
  double? progress;
  Duration? audioDuration;
  Duration? processedAudioDuration;
  Duration? processingDuration;
  Duration? inferenceDuration;
  double? realtimeFactor;
}

/// Combines platform measurements with live SDK-owned model/task state.
final class LifecycleMetricsSource implements MetricsSource {
  LifecycleMetricsSource({
    required MetricsSource platform,
    required ModelStore models,
    required MonitoringRegistry registry,
  }) : _platform = platform,
       _models = models,
       _registry = registry;

  final MetricsSource _platform;
  final ModelStore _models;
  final MonitoringRegistry _registry;

  @override
  Future<AsrSnapshot> snapshot({AsrModel? model}) async {
    final platform = await _readPlatformMetrics();
    final modelSnapshots = await _readModels(model);
    return AsrSnapshot(
      timestamp: DateTime.now().toUtc(),
      sampleInterval: Duration.zero,
      process: platform.process,
      device: platform.device,
      models: modelSnapshots,
      activeTranscriptions: _registry.operationSnapshots(modelId: model?.id),
      wasmLinearMemoryBytes: platform.wasmLinearMemoryBytes,
      modelsTruncated: _registry.modelsTruncated,
      activeOperationCount: _registry.activeOperationCount(modelId: model?.id),
      operationsTruncated: _registry.operationsTruncated,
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
    return Stream<AsrSnapshot>.multi((controller) {
      var cancelled = false;
      var paused = false;
      Timer? timer;
      Future<void>? pending;
      Duration? lastSampleAt;
      final clock = Stopwatch()..start();
      final cpuRate = CpuRateCalculator();

      Future<void> sample() async {
        if (cancelled || paused || pending != null) return;
        final now = clock.elapsed;
        final sampleInterval = lastSampleAt == null
            ? Duration.zero
            : now - lastSampleAt!;
        final current = _sample(model, sampleInterval);
        pending = current;
        try {
          final snapshot = await current;
          if (!cancelled && !paused) {
            lastSampleAt = now;
            controller.add(
              AsrSnapshot(
                timestamp: snapshot.timestamp,
                sampleInterval: snapshot.sampleInterval,
                process: ProcessMetrics(
                  memoryBytes: snapshot.process.memoryBytes,
                  peakMemoryBytes: snapshot.process.peakMemoryBytes,
                  cpuTime: snapshot.process.cpuTime,
                  cpuPercent: cpuRate.addSample(
                    cpuTime: snapshot.process.cpuTime,
                    monotonicTime: now,
                  ),
                ),
                device: snapshot.device,
                models: snapshot.models,
                activeTranscriptions: snapshot.activeTranscriptions,
                wasmLinearMemoryBytes: snapshot.wasmLinearMemoryBytes,
                modelsTruncated: snapshot.modelsTruncated,
                activeOperationCount: snapshot.activeOperationCount,
                operationsTruncated: snapshot.operationsTruncated,
              ),
            );
          }
        } on Object catch (error, stackTrace) {
          if (!cancelled && !paused) controller.addError(error, stackTrace);
        } finally {
          if (identical(pending, current)) pending = null;
        }
      }

      void startTimer() {
        if (cancelled || paused || timer != null) return;
        timer = Timer.periodic(interval, (_) => unawaited(sample()));
      }

      startTimer();
      unawaited(sample());
      controller
        ..onPause = () {
          paused = true;
          timer?.cancel();
          timer = null;
        }
        ..onResume = () {
          paused = false;
          startTimer();
        }
        ..onCancel = () async {
          cancelled = true;
          timer?.cancel();
          timer = null;
          await pending;
        };
    }, isBroadcast: false);
  }

  Future<AsrSnapshot> _sample(AsrModel? model, Duration interval) async {
    final platform = await _readPlatformMetrics();
    final modelSnapshots = await _readModels(model);
    return AsrSnapshot(
      timestamp: DateTime.now().toUtc(),
      sampleInterval: interval,
      process: platform.process,
      device: platform.device,
      models: modelSnapshots,
      activeTranscriptions: _registry.operationSnapshots(modelId: model?.id),
      wasmLinearMemoryBytes: platform.wasmLinearMemoryBytes,
      modelsTruncated: _registry.modelsTruncated,
      activeOperationCount: _registry.activeOperationCount(modelId: model?.id),
      operationsTruncated: _registry.operationsTruncated,
    );
  }

  Future<List<ModelSnapshot>> _readModels(AsrModel? filter) async {
    final current = _registry.modelSnapshots(modelId: filter?.id);
    if (filter != null && current.isEmpty) {
      try {
        _registry.observe(await _models.get(filter.id));
      } on Object {
        // A stale filter cannot supply current model state when the store is busy.
      }
    }
    for (final key in _registry.trackedModelKeys(modelId: filter?.id)) {
      try {
        _registry.observe(await _models.get(key));
      } on Object {
        // A concurrent lifecycle transition can temporarily make get busy.
      }
    }
    return _registry.modelSnapshots(modelId: filter?.id);
  }

  Future<AsrSnapshot> _readPlatformMetrics() async {
    try {
      return await _platform.snapshot();
    } on AsrException catch (error) {
      if (error.code != AsrExceptionCode.runtimeUnavailable) rethrow;
      return AsrSnapshot(
        timestamp: DateTime.now().toUtc(),
        sampleInterval: Duration.zero,
        process: const ProcessMetrics(),
        device: const DeviceMetrics(),
        models: const [],
        activeTranscriptions: const [],
      );
    }
  }
}
