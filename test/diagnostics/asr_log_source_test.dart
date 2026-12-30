import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/logs/asr_log_event.dart';
import 'package:flutter_tinyasr/src/logs/local_asr_log_source.dart';

void main() {
  test('does not retain events before an opt-in listener subscribes', () async {
    final source = LocalAsrLogSource(capacity: 2);
    source.emit(_event(AsrLogEventCode.runtimeStarting));

    expect(source.hasListeners, isFalse);
    final received = <AsrLogEvent>[];
    final subscription = source.stream().listen(received.add);
    source.emit(_event(AsrLogEventCode.runtimeReady));

    expect(received.map((event) => event.eventCode), [
      AsrLogEventCode.runtimeReady,
    ]);
    await subscription.cancel();
    expect(source.hasListeners, isFalse);
    await source.close();
  });

  test('bounds a paused listener and reports the dropped count', () async {
    final source = LocalAsrLogSource(capacity: 2);
    final received = <AsrLogEvent>[];
    final subscription = source.stream().listen(received.add);
    subscription.pause();

    source.emit(_event(AsrLogEventCode.runtimeStarting));
    source.emit(_event(AsrLogEventCode.runtimeReady));
    source.emit(_event(AsrLogEventCode.runtimeUnavailable));
    expect(received, isEmpty);

    subscription.resume();
    await Future<void>.delayed(Duration.zero);
    expect(received.first.eventCode, AsrLogEventCode.droppedEvents);
    expect(received.first.droppedCount, 1);
    expect(received.map((event) => event.eventCode), [
      AsrLogEventCode.droppedEvents,
      AsrLogEventCode.runtimeReady,
      AsrLogEventCode.runtimeUnavailable,
    ]);

    await subscription.cancel();
    await source.close();
  });

  test('keeps slow subscriber buffers independent', () async {
    final source = LocalAsrLogSource(capacity: 2);
    final fast = <AsrLogEvent>[];
    final slow = <AsrLogEvent>[];
    final slowSubscription = source.stream().listen(slow.add);
    slowSubscription.pause();
    final fastSubscription = source.stream().listen(fast.add);

    source.emit(_event(AsrLogEventCode.runtimeStarting));
    source.emit(_event(AsrLogEventCode.runtimeReady));
    source.emit(_event(AsrLogEventCode.runtimeUnavailable));

    expect(fast.map((event) => event.eventCode), [
      AsrLogEventCode.runtimeStarting,
      AsrLogEventCode.runtimeReady,
      AsrLogEventCode.runtimeUnavailable,
    ]);
    slowSubscription.resume();
    await Future<void>.delayed(Duration.zero);
    expect(slow.first.eventCode, AsrLogEventCode.droppedEvents);
    expect(slow.first.droppedCount, 1);

    await slowSubscription.cancel();
    await fastSubscription.cancel();
    await source.close();
  });

  test(
    'redacts underlying messages and keeps catalog identifiers explicit',
    () async {
      final source = LocalAsrLogSource();
      final diagnostics = AsrDiagnostics(source);
      final received = <AsrLogEvent>[];
      final subscription = source.stream().listen(received.add);

      await expectLater(
        diagnostics.run<void>(
          component: AsrLogComponent.model,
          started: AsrLogEventCode.modelLoadStarted,
          completed: AsrLogEventCode.modelLoaded,
          failed: AsrLogEventCode.modelLoadFailed,
          modelId: safeCatalogModelId('en-fa'),
          operation: () => Future<void>.error(
            const AsrException(
              AsrExceptionCode.invalidModelSource,
              'secret transcript /private/audio.wav https://user:token@example.test',
              cause: 'authorization=hidden',
            ),
          ),
        ),
        throwsA(isA<AsrException>()),
      );

      expect(received, hasLength(2));
      expect(received.first.eventCode, AsrLogEventCode.modelLoadStarted);
      expect(received.last.eventCode, AsrLogEventCode.modelLoadFailed);
      expect(received.last.modelId, 'en-fa');
      expect(received.last.errorCode, 'invalidModelSource');
      expect(received.last.operationId, received.first.operationId);
      expect(received.last.duration, isNotNull);
      expect(
        received.map((event) => event.event).join(' '),
        isNot(contains('secret')),
      );
      expect(safeCatalogModelId('/private/audio.wav'), isNull);
      expect(safeCatalogModelId('custom-authorization=hidden'), isNull);

      await subscription.cancel();
      await source.close();
    },
  );
}

AsrLogEvent _event(AsrLogEventCode code) => AsrLogEvent(
  timestamp: DateTime.utc(2026),
  level: AsrLogLevel.info,
  component: AsrLogComponent.runtime,
  eventCode: code,
);
