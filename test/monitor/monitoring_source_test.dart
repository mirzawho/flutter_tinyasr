import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';
import 'package:flutter_tinyasr/src/model/asr_model.dart' show createAsrModel;
import 'package:flutter_tinyasr/src/monitor/monitoring_source.dart';
import 'package:flutter_tinyasr/src/runtime/runtime_backend.dart';

void main() {
  test('registry uses fresh lifecycle state and a fake monotonic clock', () {
    final owner = Object();
    final unloaded = _model(owner, 'recognizer', loaded: false);
    final loaded = _model(owner, 'recognizer', loaded: true);
    var now = DateTime.utc(2026);
    var monotonic = Duration.zero;
    final registry = MonitoringRegistry(
      wallClock: () => now,
      monotonicClock: () => monotonic,
    );

    registry.observe(unloaded);
    expect(registry.modelSnapshots().single.state, ModelLifecycleState.idle);
    final loadingTransition = registry.beginLoading(unloaded);
    expect(registry.modelSnapshots().single.state, ModelLifecycleState.loading);
    now = now.add(const Duration(milliseconds: 35));
    registry.finishLoading(
      loaded,
      const Duration(milliseconds: 35),
      transitionId: loadingTransition,
    );
    expect(registry.modelSnapshots().single.isLoaded, isTrue);
    expect(
      registry.modelSnapshots().single.loadDuration,
      const Duration(milliseconds: 35),
    );

    final operationId = registry.beginOperation(loaded, language: 'en');
    monotonic += const Duration(milliseconds: 75);
    registry.updateOperation(
      operationId,
      const TranscriptionProgress(
        processedDuration: Duration(seconds: 2),
        totalDuration: Duration(seconds: 8),
        fraction: 0.25,
        processingDuration: Duration(milliseconds: 60),
        inferenceDuration: Duration(milliseconds: 45),
      ),
    );
    final active = registry.operationSnapshots().single;
    expect(active.startedAt, DateTime.utc(2026, 1, 1, 0, 0, 0, 35));
    expect(active.elapsedDuration, const Duration(milliseconds: 75));
    expect(active.progress, 0.25);
    expect(active.realtimeFactor, 0.03);
    registry.finishOperation(operationId, successful: true);
    expect(registry.operationSnapshots(), isEmpty);
    expect(registry.modelSnapshots().single.totalTranscriptions, 1);

    final alreadyLoadedTransition = registry.beginLoading(loaded);
    registry.failLoading(loaded, transitionId: alreadyLoadedTransition);
    expect(registry.modelSnapshots().single.state, ModelLifecycleState.loaded);

    final failedTransition = registry.beginLoadingById('failed-model');
    registry.failLoadingById('failed-model', transitionId: failedTransition);
    registry..observe(_model(owner, 'failed-model', loaded: false));
    expect(
      registry.modelSnapshots(modelId: 'failed-model').single.state,
      ModelLifecycleState.failed,
    );
    final cancelledTransition = registry.beginLoadingById('failed-model');
    registry.cancelLoadingById(
      'failed-model',
      transitionId: cancelledTransition,
    );
    expect(
      registry.modelSnapshots(modelId: 'failed-model').single.state,
      ModelLifecycleState.idle,
    );
  });

  test('registry caps model records and marks incomplete snapshots', () async {
    final owner = Object();
    final unloadedRegistry = MonitoringRegistry();
    final unloadedModels = [
      for (var index = 0; index <= MonitoringRegistry.maxTrackedModels; index++)
        _model(owner, 'unloaded-$index', loaded: false),
    ];
    for (final model in unloadedModels) {
      unloadedRegistry.observe(model);
    }

    expect(
      unloadedRegistry.modelSnapshots(),
      hasLength(MonitoringRegistry.maxTrackedModels),
    );
    expect(unloadedRegistry.trackedModelKeys().contains('unloaded-0'), isFalse);
    expect(unloadedRegistry.modelsTruncated, isTrue);

    final loadedRegistry = MonitoringRegistry();
    final loadedModels = [
      for (var index = 0; index <= MonitoringRegistry.maxTrackedModels; index++)
        _model(owner, 'loaded-$index', loaded: true),
    ];
    for (final model in loadedModels) {
      loadedRegistry.observe(model);
    }

    expect(
      loadedRegistry.modelSnapshots(),
      hasLength(MonitoringRegistry.maxTrackedModels),
    );
    expect(
      loadedRegistry.modelSnapshots().every((snapshot) => snapshot.isLoaded),
      isTrue,
    );
    expect(loadedRegistry.trackedModelKeys(), contains('loaded-0'));
    expect(
      loadedRegistry.trackedModelKeys(),
      isNot(contains('loaded-${MonitoringRegistry.maxTrackedModels}')),
    );
    expect(loadedRegistry.modelsTruncated, isTrue);

    final loadedBeforeNewHistory = MonitoringRegistry();
    for (var index = 0; index < MonitoringRegistry.maxTrackedModels; index++) {
      loadedBeforeNewHistory.observe(
        _model(owner, 'kept-loaded-$index', loaded: true),
      );
    }
    loadedBeforeNewHistory.observe(
      _model(owner, 'new-unloaded-history', loaded: false),
    );
    expect(
      loadedBeforeNewHistory.modelSnapshots(),
      hasLength(MonitoringRegistry.maxTrackedModels),
    );
    expect(
      loadedBeforeNewHistory.modelSnapshots().every(
        (snapshot) => snapshot.isLoaded,
      ),
      isTrue,
    );
    expect(loadedBeforeNewHistory.modelsTruncated, isTrue);

    final snapshot = await LifecycleMetricsSource(
      platform: _FakeMetricsSource(),
      models: _FakeModelStore(const []),
      registry: loadedRegistry,
    ).snapshot();
    expect(snapshot.models, hasLength(MonitoringRegistry.maxTrackedModels));
    expect(snapshot.modelsTruncated, isTrue);
  });

  test('registry does not throw when all model records are in transition', () {
    final registry = MonitoringRegistry();
    for (var index = 0; index <= MonitoringRegistry.maxTrackedModels; index++) {
      registry.beginLoadingById('transition-$index');
    }

    expect(
      registry.modelSnapshots(),
      hasLength(MonitoringRegistry.maxTrackedModels),
    );
    expect(registry.modelsTruncated, isTrue);
  });

  test(
    'operation details stay bounded while aggregate counts remain exact',
    () async {
      final owner = Object();
      final model = _model(owner, 'many-operations', loaded: true);
      final otherModel = _model(owner, 'overflow-model', loaded: true);
      final registry = MonitoringRegistry();
      final operationIds = [
        for (var index = 0; index < 256; index++)
          registry.beginOperation(model, language: 'en'),
      ];
      final overflowOperationId = registry.beginOperation(
        otherModel,
        language: 'en',
      );
      final monitor = LifecycleMetricsSource(
        platform: _FakeMetricsSource(),
        models: _FakeModelStore([model]),
        registry: registry,
      );

      final active = await monitor.snapshot();
      expect(active.activeOperationCount, operationIds.length + 1);
      expect(
        active.activeTranscriptions,
        hasLength(MonitoringRegistry.maxTrackedOperations),
      );
      expect(active.operationsTruncated, isTrue);
      final filteredOverflow = await monitor.snapshot(model: otherModel);
      expect(filteredOverflow.activeOperationCount, 1);
      expect(filteredOverflow.activeTranscriptions, isEmpty);
      expect(filteredOverflow.operationsTruncated, isTrue);

      for (final id in operationIds) {
        registry.finishOperation(id, successful: true);
      }
      registry.finishOperation(overflowOperationId, successful: true);
      final completed = await monitor.snapshot(model: model);
      expect(completed.activeOperationCount, 0);
      expect(completed.activeTranscriptions, isEmpty);
      expect(completed.models.single.totalTranscriptions, operationIds.length);
      final completedOverflow = await monitor.snapshot(model: otherModel);
      expect(completedOverflow.activeOperationCount, 0);
      expect(completedOverflow.models.single.totalTranscriptions, 1);
    },
  );

  test(
    'monitor snapshots redact caller model IDs and invalid languages',
    () async {
      final owner = Object();
      final secretId =
          'https://user:password@example.invalid/model?token=secret';
      final model = _model(
        owner,
        secretId,
        loaded: true,
        sourceKind: ModelSourceKind.customUrl,
      );
      final registry = MonitoringRegistry()..observe(model);
      final unsafe = registry.beginOperation(
        model,
        language: 'private/path?token=secret',
      );
      final safe = registry.beginOperation(model, language: 'en');
      final monitor = LifecycleMetricsSource(
        platform: _FakeMetricsSource(),
        models: _FakeModelStore([model]),
        registry: registry,
      );

      final snapshot = await monitor.snapshot(model: model);
      final serialized = snapshot.activeTranscriptions
          .map((operation) => '${operation.modelId}:${operation.language}')
          .join('|');
      expect(snapshot.models.single.id, matches(RegExp(r'^model-\d{6}$')));
      expect(snapshot.activeTranscriptions.map((item) => item.id), [
        unsafe.split('|').first,
        safe.split('|').first,
      ]);
      expect(
        snapshot.activeTranscriptions.first.modelId,
        snapshot.models.single.id,
      );
      expect(snapshot.activeTranscriptions.first.language, isNull);
      expect(snapshot.activeTranscriptions.last.language, 'en');
      expect(serialized, isNot(contains('user:password')));
      expect(serialized, isNot(contains('token=secret')));
      expect(serialized, isNot(contains('private/path')));
    },
  );

  test('a replaced model does not inherit an older operation counter', () {
    final owner = Object();
    final original = _model(owner, 'en-fa', loaded: true);
    final registry = MonitoringRegistry()..observe(original);
    final operationId = registry.beginOperation(original, language: 'en');

    registry.removeModel(original.id);
    final replacement = _model(owner, 'en-fa', loaded: true);
    registry.observe(replacement);
    registry.finishOperation(operationId, successful: true);

    expect(registry.activeOperationCount(), 0);
    expect(registry.modelSnapshots().single.id, 'en-fa');
    expect(registry.modelSnapshots().single.totalTranscriptions, 0);
  });

  test('a rejected concurrent load cannot replace its owner transition', () {
    final owner = Object();
    final model = _model(owner, 'concurrent-load', loaded: false);
    final loaded = _model(owner, 'concurrent-load', loaded: true);
    final registry = MonitoringRegistry()..observe(model);

    final firstTransition = registry.beginLoading(model);
    final rejectedTransition = registry.beginLoading(model);
    expect(firstTransition, isNotNull);
    expect(rejectedTransition, isNull);
    registry.failLoading(model, transitionId: rejectedTransition);
    expect(registry.modelSnapshots().single.state, ModelLifecycleState.loading);
    registry.finishLoading(
      loaded,
      const Duration(milliseconds: 1),
      transitionId: rejectedTransition,
    );
    expect(registry.modelSnapshots().single.state, ModelLifecycleState.loading);

    registry.finishLoading(
      loaded,
      const Duration(milliseconds: 10),
      transitionId: firstTransition,
    );
    expect(registry.modelSnapshots().single.state, ModelLifecycleState.loaded);

    final unloadOwner = registry.beginUnloading(loaded);
    expect(unloadOwner, isNotNull);
    expect(registry.beginUnloading(loaded), isNull);
    registry.finishUnloading(loaded);
    expect(
      registry.modelSnapshots().single.state,
      ModelLifecycleState.unloading,
    );
  });

  test('model use distinguishes cancellation from load failure', () async {
    final owner = Object();
    final model = _model(owner, 'cancelled-load', loaded: false);
    final store = _FakeModelStore([model])
      ..acquireError = const AsrException(
        AsrExceptionCode.cancelled,
        'Cancelled while loading.',
      );
    final registry = MonitoringRegistry();

    await expectLater(
      registry.acquireModelUse(store, model),
      throwsA(
        isA<AsrException>().having(
          (error) => error.code,
          'code',
          AsrExceptionCode.cancelled,
        ),
      ),
    );
    expect(registry.modelSnapshots().single.state, ModelLifecycleState.idle);

    store.acquireError = const AsrException(
      AsrExceptionCode.nativeError,
      'Load failed.',
    );
    await expectLater(
      registry.acquireModelUse(store, model),
      throwsA(
        isA<AsrException>().having(
          (error) => error.code,
          'code',
          AsrExceptionCode.nativeError,
        ),
      ),
    );
    expect(registry.modelSnapshots().single.state, ModelLifecycleState.failed);
  });

  test('filtered snapshots retain process-wide measurements', () async {
    final owner = Object();
    final first = _model(owner, 'first', loaded: true);
    final second = _model(owner, 'second', loaded: false);
    final store = _FakeModelStore([first, second]);
    final platform = _FakeMetricsSource();
    final registry = MonitoringRegistry();
    registry
      ..observe(first)
      ..observe(second)
      ..beginOperation(first, language: 'en')
      ..beginOperation(second, language: 'fa');
    final monitor = LifecycleMetricsSource(
      platform: platform,
      models: store,
      registry: registry,
    );

    final snapshot = await monitor.snapshot(model: first);
    expect(snapshot.models.map((model) => model.id), [startsWith('model-')]);
    expect(snapshot.activeTranscriptions.map((item) => item.modelId), [
      startsWith('model-'),
    ]);
    expect(snapshot.process.memoryBytes, 4096);
    expect(snapshot.device.cpuCores, isNull);
    expect(snapshot.wasmLinearMemoryBytes, isNull);
  });

  test(
    'each monitor stream calculates CPU rate over its own sample interval',
    () async {
      final store = _FakeModelStore(const []);
      final platform = _FakeMetricsSource();
      final registry = MonitoringRegistry();
      final monitor = LifecycleMetricsSource(
        platform: platform,
        models: store,
        registry: registry,
      );
      final processClock = Stopwatch()..start();
      platform.processCpuTimeReader = () =>
          Duration(microseconds: processClock.elapsedMicroseconds * 2);

      final samples = <AsrSnapshot>[];
      final secondSample = Completer<void>();
      final subscription = monitor
          .stream(interval: const Duration(milliseconds: 10))
          .listen((snapshot) {
            samples.add(snapshot);
            if (samples.length == 2 && !secondSample.isCompleted) {
              secondSample.complete();
            }
          });
      try {
        await secondSample.future.timeout(const Duration(seconds: 2));
        expect(samples.first.sampleInterval, Duration.zero);
        expect(samples.first.process.cpuPercent, isNull);
        expect(samples[1].sampleInterval, greaterThan(Duration.zero));
        expect(samples[1].process.cpuPercent, closeTo(200, 20));
      } finally {
        await subscription.cancel();
        processClock.stop();
      }
    },
  );

  test(
    'unavailable platform measurements do not hide lifecycle state',
    () async {
      final owner = Object();
      final model = _model(owner, 'native-model', loaded: true);
      final registry = MonitoringRegistry()..observe(model);
      final platform = _FakeMetricsSource()
        ..snapshotError = const AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'No native metrics adapter is available.',
        );
      final monitor = LifecycleMetricsSource(
        platform: platform,
        models: _FakeModelStore([model]),
        registry: registry,
      );

      final snapshot = await monitor.snapshot(model: model);
      expect(snapshot.models.single.id, startsWith('model-'));
      expect(snapshot.process.memoryBytes, isNull);
      expect(snapshot.device.cpuCores, isNull);
    },
  );

  test('a stale model handle cannot replace known lifecycle state', () async {
    final owner = Object();
    final staleLoadedHandle = _model(owner, 'stale-handle', loaded: true);
    final currentUnloadedModel = _model(owner, 'stale-handle', loaded: false);
    final registry = MonitoringRegistry()..observe(currentUnloadedModel);
    final store = _FakeModelStore([currentUnloadedModel])
      ..getError = const AsrException(
        AsrExceptionCode.resourceBusy,
        'The model store is transitioning.',
      );
    final monitor = LifecycleMetricsSource(
      platform: _FakeMetricsSource(),
      models: store,
      registry: registry,
    );

    final snapshot = await monitor.snapshot(model: staleLoadedHandle);
    expect(snapshot.models.single.isLoaded, isFalse);
    expect(snapshot.models.single.state, ModelLifecycleState.idle);
  });

  test('a stale model filter cannot replace current model metadata', () async {
    final owner = Object();
    final current = _model(
      owner,
      'replaced-model',
      loaded: true,
      revision: 'revision-2',
      installedSizeBytes: 8192,
    );
    final stale = _model(
      owner,
      'replaced-model',
      loaded: false,
      revision: 'revision-1',
      installedSizeBytes: 4096,
    );
    final registry = MonitoringRegistry()..observe(current);
    final monitor = LifecycleMetricsSource(
      platform: _FakeMetricsSource(),
      models: _FakeModelStore([current])
        ..getError = const AsrException(
          AsrExceptionCode.resourceBusy,
          'The model store is transitioning.',
        ),
      registry: registry,
    );

    final snapshot = await monitor.snapshot(model: stale);

    expect(snapshot.models.single.id, startsWith('model-'));
    expect(snapshot.models.single.isLoaded, isTrue);
    expect(snapshot.models.single.diskSizeBytes, 8192);
  });

  test('a removed stale filter does not recreate a model snapshot', () async {
    final owner = Object();
    final stale = _model(
      owner,
      'removed-model',
      loaded: true,
      installedSizeBytes: 8192,
    );
    final registry = MonitoringRegistry()..observe(stale);
    registry.removeModel(stale.id);
    final monitor = LifecycleMetricsSource(
      platform: _FakeMetricsSource(),
      models: _FakeModelStore(const [])
        ..getError = const AsrException(
          AsrExceptionCode.modelNotInstalled,
          'The removed model no longer exists.',
        ),
      registry: registry,
    );

    final snapshot = await monitor.snapshot(model: stale);

    expect(snapshot.models, isEmpty);
    expect(snapshot.activeTranscriptions, isEmpty);
  });

  test(
    'a lifecycle transition is observable while the store is busy',
    () async {
      final owner = Object();
      final model = _model(owner, 'loading-model', loaded: false);
      final store = _FakeModelStore([model])
        ..blockedGet = Completer<AsrModel>();
      final registry = MonitoringRegistry()
        ..observe(model)
        ..beginLoading(model);
      final monitor = LifecycleMetricsSource(
        platform: _FakeMetricsSource(),
        models: store,
        registry: registry,
      );

      final snapshot = await monitor.snapshot().timeout(
        const Duration(seconds: 1),
      );
      expect(snapshot.models.single.state, ModelLifecycleState.loading);
      expect(snapshot.models.single.isLoaded, isFalse);
    },
  );

  test('monitor stream is lazy and cancellation stops sampling', () async {
    final owner = Object();
    final model = _model(owner, 'stream-model', loaded: false);
    final store = _FakeModelStore([model]);
    final platform = _FakeMetricsSource();
    final registry = MonitoringRegistry()..observe(model);
    final monitor = LifecycleMetricsSource(
      platform: platform,
      models: store,
      registry: registry,
    );
    final samples = monitor.stream(interval: const Duration(milliseconds: 5));
    expect(platform.snapshotCalls, 0);

    final subscription = samples.listen((_) {});
    await _waitUntil(() => platform.snapshotCalls > 0);
    await subscription.cancel();
    final stoppedAt = platform.snapshotCalls;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(platform.snapshotCalls, stoppedAt);
    expect(() => monitor.stream(interval: Duration.zero), throwsArgumentError);
  });

  test(
    'monitor stream pauses, resumes, and waits for a pending sample on cancel',
    () async {
      final platform = _FakeMetricsSource();
      final pendingSnapshot = Completer<AsrSnapshot>();
      platform.blockNextSnapshot = pendingSnapshot;
      final monitor = LifecycleMetricsSource(
        platform: platform,
        models: _FakeModelStore(const []),
        registry: MonitoringRegistry(),
      );
      final snapshots = <AsrSnapshot>[];
      final subscription = monitor
          .stream(interval: const Duration(milliseconds: 5))
          .listen(snapshots.add);
      await _waitUntil(() => platform.snapshotCalls == 1);

      subscription.pause();
      pendingSnapshot.complete(_emptySnapshot());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(platform.snapshotCalls, 1);
      expect(snapshots, isEmpty);

      subscription.resume();
      await _waitUntil(() => platform.snapshotCalls >= 2);
      await _waitUntil(() => snapshots.isNotEmpty);

      final pendingCancellation = Completer<AsrSnapshot>();
      final beforeBlockedSample = platform.snapshotCalls;
      platform.blockNextSnapshot = pendingCancellation;
      await _waitUntil(() => platform.snapshotCalls > beforeBlockedSample);
      var cancellationFinished = false;
      final cancellation = subscription.cancel().then((_) {
        cancellationFinished = true;
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(cancellationFinished, isFalse);

      pendingCancellation.complete(_emptySnapshot());
      await cancellation;
      final stoppedAt = platform.snapshotCalls;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(platform.snapshotCalls, stoppedAt);
      expect(snapshots, hasLength(1));
    },
  );

  test('a sampling error is reported without stopping later samples', () async {
    final platform = _FakeMetricsSource()..failOnSnapshotCall = 2;
    final processClock = Stopwatch()..start();
    platform.processCpuTimeReader = () =>
        Duration(microseconds: processClock.elapsedMicroseconds * 2);
    final monitor = LifecycleMetricsSource(
      platform: platform,
      models: _FakeModelStore(const []),
      registry: MonitoringRegistry(),
    );
    final data = <AsrSnapshot>[];
    final secondData = Completer<void>();
    var errors = 0;
    final subscription = monitor
        .stream(interval: const Duration(milliseconds: 10))
        .listen((snapshot) {
          data.add(snapshot);
          if (data.length == 2 && !secondData.isCompleted) {
            secondData.complete();
          }
        }, onError: (Object _) => errors++);
    try {
      await secondData.future.timeout(const Duration(seconds: 1));
      expect(errors, 1);
      expect(data.first.process.cpuPercent, isNull);
      expect(
        data[1].sampleInterval,
        greaterThan(const Duration(milliseconds: 10)),
      );
      expect(data[1].process.cpuPercent, closeTo(200, 30));
      expect(platform.snapshotCalls, greaterThanOrEqualTo(3));
    } finally {
      await subscription.cancel();
      processClock.stop();
    }
  });
}

AsrModel _model(
  Object owner,
  String id, {
  required bool loaded,
  ModelSourceKind sourceKind = ModelSourceKind.catalog,
  String? revision,
  int? installedSizeBytes = 4096,
}) => createAsrModel(
  ownerToken: owner,
  id: id,
  name: id,
  kind: ModelKind.recognizer,
  sourceKind: sourceKind,
  languages: const ['en'],
  isInstalled: true,
  revision: revision,
  installedSizeBytes: installedSizeBytes,
  isLoaded: loaded,
);

Future<void> _waitUntil(bool Function() condition) async {
  final timeout = DateTime.now().add(const Duration(seconds: 1));
  while (!condition()) {
    if (DateTime.now().isAfter(timeout)) {
      throw TimeoutException('Condition was not reached.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

final class _FakeModelStore implements ModelStore {
  _FakeModelStore(Iterable<AsrModel> models)
    : _models = {for (final model in models) model.id: model};

  final Map<String, AsrModel> _models;
  Completer<AsrModel>? blockedGet;
  Object? getError;
  Object? acquireError;

  @override
  Future<AsrModel> get(String id) async {
    final error = getError;
    if (error != null) throw error;
    return blockedGet?.future ?? _models[id]!;
  }

  @override
  Future<ModelUseLease> acquireForOperation(AsrModel model) async {
    final error = acquireError;
    if (error != null) throw error;
    return ModelUseLease.noop();
  }

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeMetricsSource implements MetricsSource {
  int snapshotCalls = 0;
  int? failOnSnapshotCall;
  Duration? Function()? processCpuTimeReader;
  bool failNextSnapshot = false;
  AsrException? snapshotError;
  Completer<AsrSnapshot>? blockNextSnapshot;

  @override
  Future<AsrSnapshot> snapshot({AsrModel? model}) async {
    snapshotCalls++;
    final blocked = blockNextSnapshot;
    blockNextSnapshot = null;
    if (blocked != null) return blocked.future;
    if (snapshotError case final error?) {
      snapshotError = null;
      throw error;
    }
    if (failNextSnapshot) {
      failNextSnapshot = false;
      throw StateError('Test sample failure.');
    }
    if (failOnSnapshotCall == snapshotCalls) {
      throw StateError('Test sample failure.');
    }
    final readProcessCpuTime = processCpuTimeReader;
    if (readProcessCpuTime == null) return _emptySnapshot();
    return _emptySnapshot(
      process: ProcessMetrics(
        memoryBytes: 4096,
        cpuTime: readProcessCpuTime(),
        cpuPercent: 999,
      ),
    );
  }

  @override
  Stream<AsrSnapshot> stream({
    Duration interval = const Duration(seconds: 1),
    AsrModel? model,
  }) => const Stream<AsrSnapshot>.empty();
}

AsrSnapshot _emptySnapshot({
  ProcessMetrics process = const ProcessMetrics(memoryBytes: 4096),
}) => AsrSnapshot(
  timestamp: DateTime.utc(2026),
  sampleInterval: Duration.zero,
  process: process,
  device: const DeviceMetrics(),
  models: const [],
  activeTranscriptions: const [],
);
