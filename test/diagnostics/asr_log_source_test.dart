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

  test('emits bounded numeric overflow context without user data', () async {
    final source = LocalAsrLogSource(capacity: 4);
    final diagnostics = AsrDiagnostics(source);
    final received = <AsrLogEvent>[];
    final subscription = source.stream().listen(received.add);

    await expectLater(
      diagnostics
          .stream<int>(
            component: AsrLogComponent.transcription,
            sourceFactory: () => Stream<int>.error(
              AsrException(
                AsrExceptionCode.bufferOverflow,
                'private transcript /private/audio.wav',
                diagnostic: const AsrDiagnosticData(
                  stage: AsrDiagnosticStage.livePcmQueue,
                  inputBytes: 640,
                  limitSamples: 32000,
                  pendingRawBytes: 63360,
                  pendingNormalizedSamples: 31779,
                  inFlightBytes: 640,
                  inFlightSamples: 321,
                  inFlightInputSampleEstimate: 16001,
                  acceptedSampleEstimate: 32100,
                  normalizerStepCount: 2,
                  normalizerStepTotal: Duration(microseconds: 30),
                  normalizerStepMax: Duration(microseconds: 20),
                  consumedSamples: 321,
                  queueHighWaterSamples: 31779,
                  interArrival: Duration(milliseconds: 20),
                ),
              ),
            ),
          )
          .drain<void>(),
      throwsA(isA<AsrException>()),
    );

    final overflow = received.singleWhere(
      (event) => event.eventCode == AsrLogEventCode.bufferOverflow,
    );
    expect(overflow.diagnosticStage, AsrDiagnosticStage.livePcmQueue);
    expect(overflow.inputBytes, 640);
    expect(overflow.limitSamples, 32000);
    expect(overflow.pendingRawBytes, 63360);
    expect(overflow.pendingNormalizedSamples, 31779);
    expect(overflow.acceptedSampleEstimate, 32100);
    expect(overflow.normalizerStepCount, 2);
    expect(overflow.normalizerStepTotal, const Duration(microseconds: 30));
    expect(overflow.normalizerStepMax, const Duration(microseconds: 20));
    expect(overflow.inFlightSamples, 321);
    expect(overflow.inFlightInputSampleEstimate, 16001);
    expect(overflow.operationId, isNotNull);
    expect(
      received.map((event) => event.toString()).join(' '),
      isNot(contains('/private/audio.wav')),
    );

    await subscription.cancel();
    await source.close();
  });

  test('reports overflow context from future operations', () async {
    final source = LocalAsrLogSource();
    final diagnostics = AsrDiagnostics(source);
    final received = <AsrLogEvent>[];
    final subscription = source.stream().listen(received.add);

    await expectLater(
      diagnostics.run<void>(
        component: AsrLogComponent.transcription,
        started: AsrLogEventCode.taskStarted,
        completed: AsrLogEventCode.taskCompleted,
        failed: AsrLogEventCode.taskFailed,
        operation: () => Future<void>.error(
          AsrException(
            AsrExceptionCode.bufferOverflow,
            'audio bytes must not appear in event',
            diagnostic: const AsrDiagnosticData(
              stage: AsrDiagnosticStage.encodedInputLimit,
              inputBytes: 16777217,
            ),
          ),
        ),
      ),
      throwsA(isA<AsrException>()),
    );
    expect(received.first.eventCode, AsrLogEventCode.taskStarted);
    final overflow = received.singleWhere(
      (event) => event.eventCode == AsrLogEventCode.bufferOverflow,
    );
    expect(overflow.diagnosticStage, AsrDiagnosticStage.encodedInputLimit);
    expect(overflow.inputBytes, 16777217);
    expect(overflow.operationId, received.first.operationId);

    await subscription.cancel();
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
