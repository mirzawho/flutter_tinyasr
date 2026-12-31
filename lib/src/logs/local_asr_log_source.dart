import 'dart:async';
import 'dart:collection';

import '../errors/asr_exception.dart';
import '../runtime/runtime_backend.dart' show LogSource;
import 'asr_log_event.dart';

/// In-memory diagnostics with a separate bounded queue for every listener.
/// Events are discarded immediately when no listener exists.
final class LocalAsrLogSource implements LogSource {
  LocalAsrLogSource({this.capacity = 64}) {
    if (capacity < 1) {
      throw ArgumentError.value(capacity, 'capacity', 'must be positive');
    }
  }

  final int capacity;
  final Set<_LogSubscriber> _subscribers = {};
  bool _closed = false;

  bool get hasListeners => _subscribers.isNotEmpty;

  @override
  Stream<AsrLogEvent> stream() => Stream<AsrLogEvent>.multi((controller) {
    final subscriber = _LogSubscriber(controller, capacity, _remove);
    if (_closed) {
      unawaited(controller.close());
      return;
    }
    _subscribers.add(subscriber);
    controller.onCancel = subscriber.cancel;
    controller.onPause = subscriber.pause;
    controller.onResume = subscriber.resume;
  }, isBroadcast: true);

  void emit(AsrLogEvent event) {
    if (_closed || _subscribers.isEmpty) return;
    for (final subscriber in _subscribers.toList(growable: false)) {
      subscriber.add(event);
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final subscribers = _subscribers.toList(growable: false);
    _subscribers.clear();
    for (final subscriber in subscribers) {
      subscriber.close();
    }
  }

  void _remove(_LogSubscriber subscriber) => _subscribers.remove(subscriber);
}

final class _LogSubscriber {
  _LogSubscriber(this.controller, this.capacity, this.onCancel);

  final MultiStreamController<AsrLogEvent> controller;
  final int capacity;
  final void Function(_LogSubscriber) onCancel;
  final Queue<AsrLogEvent> _pending = Queue<AsrLogEvent>();
  int _dropped = 0;
  bool _paused = false;
  bool _closed = false;

  void add(AsrLogEvent event) {
    if (_closed) return;
    if (!_paused && _pending.isEmpty) {
      controller.addSync(event);
      return;
    }

    if (_pending.length >= capacity) {
      final noncritical = _pending.toList().indexWhere(
        (pending) => pending.level != AsrLogLevel.error,
      );
      if (noncritical >= 0) {
        _pending.remove(_pending.elementAt(noncritical));
      } else {
        _pending.removeFirst();
      }
      _dropped++;
    }
    _pending.addLast(event);
    _drain();
  }

  void pause() => _paused = true;

  void resume() {
    _paused = false;
    _drain();
  }

  Future<void> cancel() async {
    if (_closed) return;
    _closed = true;
    _pending.clear();
    onCancel(this);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _pending.clear();
    unawaited(controller.close());
  }

  void _drain() {
    if (_closed || _paused) return;
    if (_dropped > 0) {
      final dropped = _dropped;
      _dropped = 0;
      controller.addSync(
        AsrLogEvent(
          timestamp: DateTime.now().toUtc(),
          level: AsrLogLevel.warning,
          component: AsrLogComponent.diagnostics,
          eventCode: AsrLogEventCode.droppedEvents,
          droppedCount: dropped,
        ),
      );
    }
    while (_pending.isNotEmpty && !_paused && !_closed) {
      controller.addSync(_pending.removeFirst());
    }
  }
}

/// Adds only safe, typed metadata to the local event source.
final class AsrDiagnostics {
  AsrDiagnostics(this._source);

  final LocalAsrLogSource _source;
  int _nextOperation = 0;

  bool get hasListeners => _source.hasListeners;

  String _operationId() =>
      'op-${(++_nextOperation).toString().padLeft(6, '0')}';

  void _emitOverflow({
    required Object error,
    required AsrLogComponent component,
    required String operationId,
    required String? modelId,
    required String? backend,
  }) {
    if (error is! AsrException || error.diagnostic == null) return;
    _source.emit(
      AsrLogEvent.overflow(
        timestamp: DateTime.now().toUtc(),
        component: component,
        operationId: operationId,
        modelId: modelId,
        backend: backend,
        data: error.diagnostic!,
      ),
    );
  }

  void emit({
    required AsrLogComponent component,
    required AsrLogEventCode eventCode,
    AsrLogLevel level = AsrLogLevel.info,
    String? operationId,
    String? modelId,
    String? backend,
    String? errorCode,
    Duration? duration,
  }) {
    if (!_source.hasListeners) return;
    _source.emit(
      AsrLogEvent(
        timestamp: DateTime.now().toUtc(),
        level: level,
        component: component,
        eventCode: eventCode,
        operationId: operationId,
        modelId: modelId,
        backend: backend,
        errorCode: errorCode,
        duration: duration,
      ),
    );
  }

  Future<T> run<T>({
    required AsrLogComponent component,
    required AsrLogEventCode started,
    required AsrLogEventCode completed,
    required AsrLogEventCode failed,
    required Future<T> Function() operation,
    String? modelId,
    String? backend,
  }) async {
    if (!_source.hasListeners) return operation();
    final operationId = _operationId();
    final stopwatch = Stopwatch()..start();
    emit(
      component: component,
      eventCode: started,
      operationId: operationId,
      modelId: modelId,
      backend: backend,
    );
    try {
      final value = await operation();
      emit(
        component: component,
        eventCode: completed,
        operationId: operationId,
        modelId: modelId,
        backend: backend,
        duration: stopwatch.elapsed,
      );
      return value;
    } on Object catch (error) {
      _emitOverflow(
        error: error,
        component: component,
        operationId: operationId,
        modelId: modelId,
        backend: backend,
      );
      final cancelled =
          error is AsrException && error.code == AsrExceptionCode.cancelled;
      emit(
        component: component,
        eventCode: cancelled ? AsrLogEventCode.taskCancelled : failed,
        level: cancelled ? AsrLogLevel.info : AsrLogLevel.error,
        operationId: operationId,
        modelId: modelId,
        backend: backend,
        errorCode: error is AsrException ? error.code.name : 'unexpected_error',
        duration: stopwatch.elapsed,
      );
      rethrow;
    }
  }

  Stream<T> stream<T>({
    required AsrLogComponent component,
    required Stream<T> Function() sourceFactory,
    String? modelId,
    String? backend,
  }) => Stream<T>.multi((controller) {
    if (!_source.hasListeners) {
      StreamSubscription<T>? unloggedSubscription;
      try {
        unloggedSubscription = sourceFactory().listen(
          controller.add,
          onError: controller.addError,
          onDone: controller.close,
        );
      } on Object catch (error, stackTrace) {
        controller.addError(error, stackTrace);
        unawaited(controller.close());
      }
      controller.onCancel = () => unloggedSubscription?.cancel();
      controller.onPause = () => unloggedSubscription?.pause();
      controller.onResume = () => unloggedSubscription?.resume();
      return;
    }

    final operationId = _operationId();
    final stopwatch = Stopwatch()..start();
    emit(
      component: component,
      eventCode: AsrLogEventCode.taskStarted,
      operationId: operationId,
      modelId: modelId,
      backend: backend,
    );
    StreamSubscription<T>? subscription;
    var ended = false;

    void logFailure(Object error) {
      if (ended) return;
      ended = true;
      final cancelled =
          error is AsrException && error.code == AsrExceptionCode.cancelled;
      _emitOverflow(
        error: error,
        component: component,
        operationId: operationId,
        modelId: modelId,
        backend: backend,
      );
      emit(
        component: component,
        eventCode: cancelled
            ? AsrLogEventCode.taskCancelled
            : AsrLogEventCode.taskFailed,
        level: cancelled ? AsrLogLevel.info : AsrLogLevel.error,
        operationId: operationId,
        modelId: modelId,
        backend: backend,
        errorCode: error is AsrException ? error.code.name : 'unexpected_error',
        duration: stopwatch.elapsed,
      );
    }

    try {
      subscription = sourceFactory().listen(
        controller.add,
        onError: (Object error, StackTrace stackTrace) {
          logFailure(error);
          controller.addError(error, stackTrace);
        },
        onDone: () {
          if (!ended) {
            ended = true;
            emit(
              component: component,
              eventCode: AsrLogEventCode.taskCompleted,
              operationId: operationId,
              modelId: modelId,
              backend: backend,
              duration: stopwatch.elapsed,
            );
          }
          unawaited(controller.close());
        },
      );
    } on Object catch (error, stackTrace) {
      logFailure(error);
      controller.addError(error, stackTrace);
      unawaited(controller.close());
    }

    controller.onPause = () => subscription?.pause();
    controller.onResume = () => subscription?.resume();
    controller.onCancel = () async {
      if (!ended) {
        ended = true;
        emit(
          component: component,
          eventCode: AsrLogEventCode.taskCancelled,
          operationId: operationId,
          modelId: modelId,
          backend: backend,
          duration: stopwatch.elapsed,
        );
      }
      await subscription?.cancel();
    };
  }, isBroadcast: false);
}

String? safeCatalogModelId(String? value) => switch (value) {
  'en-fa' || 'fa' || 'fr-de' || 'tinylid' || 'tinypar' => value,
  _ => null,
};
