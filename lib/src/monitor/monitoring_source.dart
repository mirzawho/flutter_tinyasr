import 'dart:async';

import '../errors/asr_exception.dart';
import '../model/asr_model.dart';
import '../runtime/runtime_backend.dart';
import '../transcribe/transcript.dart';
import 'asr_snapshot.dart';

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

  void ensureTracked(AsrModel model) {
    final tracked = _models.putIfAbsent(
      model.id,
      () => _TrackedModel(id: model.id, kind: model.kind.name),
    );
    tracked
      ..kind = model.kind.name
      ..diskSizeBytes = model.installedSizeBytes;
    _pruneModels();
  }

  void observe(AsrModel model) {
    ensureTracked(model);
    final tracked = _models[model.id]!;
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
    _pruneModels();
  }

  void beginLoading(AsrModel model) {
    observe(model);
    beginLoadingById(model.id, kind: model.kind.name);
  }

  void beginLoadingById(String id, {String kind = 'recognizer'}) {
    final tracked = _models.putIfAbsent(
      id,
      () => _TrackedModel(id: id, kind: kind),
    );
    if (tracked.isLoaded) return;
    tracked.state = ModelLifecycleState.loading;
    _pruneModels();
  }

  void failLoadingById(String id) {
    final tracked = _models[id];
    if (tracked != null && !tracked.isLoaded) {
      tracked.state = ModelLifecycleState.failed;
    }
  }

  void cancelLoadingById(String id) {
    final tracked = _models[id];
    if (tracked != null && !tracked.isLoaded) {
      tracked
        ..state = ModelLifecycleState.idle
        ..loadedAt = null;
    }
  }

  void finishLoading(AsrModel model, Duration duration) {
    observe(model);
    final tracked = _models[model.id]!;
    tracked
      ..isLoaded = true
      ..state = ModelLifecycleState.loaded
      ..loadedAt = _wallClock()
      ..loadDuration = duration;
  }

  void failLoading(AsrModel model) {
    observe(model);
    final tracked = _models[model.id]!;
    if (!tracked.isLoaded) tracked.state = ModelLifecycleState.failed;
  }

  void cancelLoading(AsrModel model) {
    observe(model);
    final tracked = _models[model.id]!;
    if (!tracked.isLoaded) {
      tracked
        ..state = ModelLifecycleState.idle
        ..loadedAt = null;
    }
  }

  void beginUnloading(AsrModel model) {
    observe(model);
    _models[model.id]!.state = ModelLifecycleState.unloading;
  }

  void finishUnloading(AsrModel model) {
    observe(model);
    final tracked = _models[model.id]!;
    tracked
      ..isLoaded = false
      ..state = ModelLifecycleState.idle
      ..loadedAt = null;
  }

  void restoreAfterFailedUnloading(AsrModel model) {
    observe(model);
    final tracked = _models[model.id]!;
    tracked.state = tracked.isLoaded
        ? ModelLifecycleState.loaded
        : ModelLifecycleState.idle;
  }

  void removeModel(String id) {
    _models.remove(id);
    _operations.removeWhere((_, operation) => operation.modelId == id);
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
    if (shouldLoad) beginLoadingById(model.id, kind: model.kind.name);
    try {
      final lease = await store.acquireForOperation(model);
      if (shouldLoad) {
        try {
          final current = await store.get(model.id);
          finishLoading(current, loadTimer.elapsed);
        } on Object {
          finishLoading(model, loadTimer.elapsed);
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
      if (shouldLoad) {
        if (error is AsrException && error.code == AsrExceptionCode.cancelled) {
          cancelLoadingById(model.id);
        } else {
          failLoadingById(model.id);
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
    observe(model);
    final id = 'op-${(++_nextOperationId).toString().padLeft(6, '0')}';
    if (_operations.length >= maxTrackedOperations) return id;
    _operations[id] = _TrackedOperation(
      id: id,
      modelId: model.id,
      language: language,
      startedAt: _wallClock(),
      startedMicros: _monotonicClock(),
      state: state,
    );
    return id;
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
    if (operation == null || !successful) return;
    final model = _models[operation.modelId];
    if (model != null) model.totalTranscriptions++;
  }

  List<ModelSnapshot> modelSnapshots({String? modelId}) => [
    for (final tracked in _models.values)
      if (modelId == null || tracked.id == modelId)
        ModelSnapshot(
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
        ),
  ];

  List<OperationSnapshot> operationSnapshots({String? modelId}) => [
    for (final operation in _operations.values)
      if (modelId == null || operation.modelId == modelId)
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

  void _pruneModels() {
    while (_models.length > maxTrackedModels) {
      final removable = _models.values.firstWhere(
        (model) =>
            model.activeSessions == 0 &&
            model.state != ModelLifecycleState.loading &&
            model.state != ModelLifecycleState.unloading &&
            !_operations.values.any(
              (operation) => operation.modelId == model.id,
            ),
        orElse: () => _models.values.first,
      );
      if (removable.activeSessions != 0 ||
          removable.state == ModelLifecycleState.loading ||
          removable.state == ModelLifecycleState.unloading ||
          _operations.values.any(
            (operation) => operation.modelId == removable.id,
          )) {
        return;
      }
      _models.remove(removable.id);
    }
  }
}

final class _TrackedModel {
  _TrackedModel({required this.id, required this.kind});

  final String id;
  String kind;
  bool isLoaded = false;
  ModelLifecycleState state = ModelLifecycleState.idle;
  int activeSessions = 0;
  DateTime? loadedAt;
  Duration? loadDuration;
  int? diskSizeBytes;
  int totalTranscriptions = 0;
}

final class _TrackedOperation {
  _TrackedOperation({
    required this.id,
    required this.modelId,
    required this.language,
    required this.startedAt,
    required this.startedMicros,
    required this.state,
  });

  final String id;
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
    if (model != null) _registry.ensureTracked(model);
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
    if (model != null) _registry.ensureTracked(model);
    return Stream<AsrSnapshot>.multi((controller) {
      var cancelled = false;
      var paused = false;
      Timer? timer;
      Future<void>? pending;
      Duration? lastSampleAt;
      final clock = Stopwatch()..start();

      Future<void> sample() async {
        if (cancelled || paused || pending != null) return;
        final now = clock.elapsed;
        final sampleInterval = lastSampleAt == null
            ? Duration.zero
            : now - lastSampleAt!;
        lastSampleAt = now;
        final current = _sample(model, sampleInterval);
        pending = current;
        try {
          final snapshot = await current;
          if (!cancelled && !paused) controller.add(snapshot);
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
    if (model != null) _registry.ensureTracked(model);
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
    );
  }

  Future<List<ModelSnapshot>> _readModels(AsrModel? filter) async {
    final current = _registry.modelSnapshots(modelId: filter?.id);
    for (final snapshot in current) {
      if (snapshot.state == ModelLifecycleState.loading ||
          snapshot.state == ModelLifecycleState.unloading) {
        continue;
      }
      try {
        _registry.observe(await _models.get(snapshot.id));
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
