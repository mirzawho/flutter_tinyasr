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
    registry.beginLoading(unloaded);
    expect(registry.modelSnapshots().single.state, ModelLifecycleState.loading);
    now = now.add(const Duration(milliseconds: 35));
    registry.finishLoading(loaded, const Duration(milliseconds: 35));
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

    registry.beginLoading(loaded);
    registry.failLoading(loaded);
    expect(registry.modelSnapshots().single.state, ModelLifecycleState.loaded);

    registry
      ..beginLoadingById('failed-model')
      ..failLoadingById('failed-model')
      ..observe(_model(owner, 'failed-model', loaded: false));
    expect(
      registry
          .modelSnapshots()
          .singleWhere((model) => model.id == 'failed-model')
          .state,
      ModelLifecycleState.failed,
    );
    registry.cancelLoadingById('failed-model');
    expect(
      registry
          .modelSnapshots()
          .singleWhere((model) => model.id == 'failed-model')
          .state,
      ModelLifecycleState.idle,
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
    expect(snapshot.models.map((model) => model.id), ['first']);
    expect(snapshot.activeTranscriptions.map((item) => item.modelId), [
      'first',
    ]);
    expect(snapshot.process.memoryBytes, 4096);
    expect(snapshot.device.cpuCores, isNull);
    expect(snapshot.wasmLinearMemoryBytes, isNull);
  });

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
      expect(snapshot.models.single.id, 'native-model');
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

  test('a sampling error is reported without stopping later samples', () async {
    final platform = _FakeMetricsSource()..failNextSnapshot = true;
    final monitor = LifecycleMetricsSource(
      platform: platform,
      models: _FakeModelStore(const []),
      registry: MonitoringRegistry(),
    );
    final firstData = Completer<void>();
    var errors = 0;
    final subscription = monitor
        .stream(interval: const Duration(milliseconds: 5))
        .listen((_) {
          if (!firstData.isCompleted) firstData.complete();
        }, onError: (Object _) => errors++);

    await firstData.future.timeout(const Duration(seconds: 1));
    expect(errors, 1);
    expect(platform.snapshotCalls, greaterThanOrEqualTo(2));
    await subscription.cancel();
  });
}

AsrModel _model(Object owner, String id, {required bool loaded}) =>
    createAsrModel(
      ownerToken: owner,
      id: id,
      name: id,
      kind: ModelKind.recognizer,
      sourceKind: ModelSourceKind.catalog,
      languages: const ['en'],
      isInstalled: true,
      installedSizeBytes: 4096,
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
  bool failNextSnapshot = false;
  AsrException? snapshotError;

  @override
  Future<AsrSnapshot> snapshot({AsrModel? model}) async {
    snapshotCalls++;
    if (snapshotError case final error?) {
      snapshotError = null;
      throw error;
    }
    if (failNextSnapshot) {
      failNextSnapshot = false;
      throw StateError('Test sample failure.');
    }
    return AsrSnapshot(
      timestamp: DateTime.utc(2026),
      sampleInterval: Duration.zero,
      process: const ProcessMetrics(memoryBytes: 4096),
      device: const DeviceMetrics(),
      models: const [],
      activeTranscriptions: const [],
    );
  }

  @override
  Stream<AsrSnapshot> stream({
    Duration interval = const Duration(seconds: 1),
    AsrModel? model,
  }) => const Stream<AsrSnapshot>.empty();
}
