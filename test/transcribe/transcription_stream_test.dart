import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/audio/audio_source.dart';
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/model/asr_model.dart';
import 'package:flutter_tinyasr/src/transcribe/transcript.dart';
import 'package:flutter_tinyasr/src/transcribe/transcription_backend.dart';
import 'package:flutter_tinyasr/src/transcribe/transcription_events.dart';
import 'package:flutter_tinyasr/src/transcribe/transcription_session.dart';

void main() {
  group('TranscriptEventReducer', () {
    test(
      'replaces partials, appends commits, exposes EOU and final replace',
      () {
        final reducer = TranscriptEventReducer(language: 'en');

        final partial = reducer.apply(
          PartialTranscriptionEvent(
            open: [_word('Hello')],
            tail: [_word('world')],
          ),
        );
        expect(partial.text, 'Hello world');
        expect(partial.partialText, 'Hello world');
        expect(partial.isFinal, isFalse);

        final replacement = reducer.apply(
          PartialTranscriptionEvent(
            open: [_word('Hello')],
            tail: [_word('there')],
          ),
        );
        expect(replacement.text, 'Hello there');
        expect(replacement.words, hasLength(2));

        final eou = reducer.apply(
          const EndOfUtteranceTranscriptionEvent(
            Duration(milliseconds: 900),
            0.75,
          ),
        );
        expect(eou.text, 'Hello there');
        expect(eou.endOfUtterance?.at, const Duration(milliseconds: 900));
        expect(eou.endOfUtterance?.probability, 0.75);

        final commit = reducer.apply(
          CommitTranscriptionEvent([_word('Hello'), _word('there.')]),
        );
        expect(commit.committedText, 'Hello there.');
        expect(commit.partialText, isEmpty);
        expect(commit.endOfUtterance, isNull);

        final replaced = reducer.apply(
          ReplaceTranscriptionEvent([_word('Final'), _word('format.')]),
        );
        expect(replaced.text, 'Final format.');
        expect(replaced.committedText, 'Final format.');

        final formattedWithParagraphs = reducer.apply(
          ReplaceTranscriptionEvent([
            _word('First.'),
            const TranscriptWord(
              text: '\n\n',
              start: Duration.zero,
              end: Duration.zero,
              join: true,
            ),
            const TranscriptWord(
              text: '二つ目。',
              start: Duration(milliseconds: 400),
              end: Duration(milliseconds: 700),
              join: true,
            ),
          ]),
        );
        expect(formattedWithParagraphs.text, 'First.\n\n二つ目。');
        expect(formattedWithParagraphs.words, hasLength(3));
        expect(formattedWithParagraphs.committedText, 'First.\n\n二つ目。');

        final finalUpdate = reducer.finish();
        expect(finalUpdate.isFinal, isTrue);
        expect(finalUpdate.text, 'First.\n\n二つ目。');
        expect(finalUpdate.partialText, isEmpty);
      },
    );

    test('parses join markers and rejects malformed events', () {
      final events = TranscriptionEvent.parseList([
        {
          'type': 'commit',
          'words': [
            {'text': '你好', 'start': 0, 'end': 0.2, 'join': true},
          ],
        },
      ]);
      final reducer = TranscriptEventReducer(language: 'zh');
      expect(reducer.apply(events.single).text, '你好');

      expect(
        () => TranscriptionEvent.parseList([
          {
            'type': 'partial',
            'open': [],
            'tail': [
              {'text': 4},
            ],
          },
        ]),
        throwsA(isA<AsrException>()),
      );
      expect(
        () => TranscriptionEvent.parseList([
          {'type': 'eou', 'at': 1, 'p': 1.5},
        ]),
        throwsA(isA<AsrException>()),
      );
    });
  });

  group('PcmTranscriptionBackend.stream', () {
    test('is cold and single-subscription', () async {
      final inputListening = Completer<void>();
      final input = StreamController<Uint8List>(
        onListen: () => inputListening.complete(),
      );
      final sessionStarted = Completer<void>();
      final session = _FakeLiveSession();
      var starts = 0;
      String? receivedContext;
      AsrModel? receivedParagraphModel;
      final stream =
          _backend((
            model,
            language, {
            required lowCpu,
            context,
            paragraphModel,
          }) async {
            starts++;
            receivedContext = context;
            receivedParagraphModel = paragraphModel;
            sessionStarted.complete();
            return session;
          }).stream(
            PcmStreamAudioSource(
              chunks: input.stream,
              sampleRate: 16000,
              channels: 1,
              encoding: PcmEncoding.s16le,
            ),
            model: _model(),
            language: 'en',
            context: 'Live context',
            paragraphModel: _model(kind: ModelKind.paragraphFormatting),
          );

      expect(starts, 0);
      expect(inputListening.isCompleted, isFalse);
      final subscription = stream.listen((_) {});
      await inputListening.future;
      await sessionStarted.future;
      expect(starts, 1);
      expect(receivedContext, 'Live context');
      expect(receivedParagraphModel?.kind, ModelKind.paragraphFormatting);
      expect(() => stream.listen((_) {}), throwsA(isA<StateError>()));
      await subscription.cancel();
      expect(session.cancelled, isTrue);
      await input.close();
    });

    test(
      'normalizes a long input chunk incrementally and emits one final',
      () async {
        final session = _FakeLiveSession()
          ..pushEvents.addAll([
            [
              PartialTranscriptionEvent(open: [_word('hello')], tail: const []),
            ],
            [const EndOfUtteranceTranscriptionEvent(Duration(seconds: 2), 0.9)],
          ])
          ..finishEvents = [
            CommitTranscriptionEvent([_word('hello'), _word('there.')]),
          ];
        var requestedLowCpu = false;
        final updates =
            await _backend((
                  model,
                  language, {
                  required bool lowCpu,
                  String? context,
                  AsrModel? paragraphModel,
                }) async {
                  requestedLowCpu = lowCpu;
                  return session;
                })
                .stream(
                  PcmStreamAudioSource(
                    chunks: Stream<Uint8List>.value(Uint8List(16000 * 4 * 2)),
                    sampleRate: 16000,
                    channels: 1,
                    encoding: PcmEncoding.s16le,
                  ),
                  model: _model(),
                  language: 'en',
                  lowCpu: true,
                )
                .toList();

        expect(requestedLowCpu, isTrue);
        expect(session.sampleCounts, [32000, 32000]);
        expect(updates.where((update) => update.isFinal), hasLength(1));
        expect(updates.last.isFinal, isTrue);
        expect(updates.last.text, 'hello there.');
        expect(updates.last.metrics?.audioDuration, const Duration(seconds: 4));
        expect(updates.last.metrics?.elapsedDuration, isNotNull);
        expect(session.finishCalls, 1);
        expect(session.cancelled, isFalse);
      },
    );

    test(
      'preserves irregular PCM frame boundaries and finalizes empty events',
      () async {
        final pcm = Uint8List(16000 * 2);
        final session = _FakeLiveSession();
        final updates =
            await _backend(
                  (
                    model,
                    language, {
                    required lowCpu,
                    context,
                    paragraphModel,
                  }) async => session,
                )
                .stream(
                  PcmStreamAudioSource(
                    chunks: Stream<Uint8List>.fromIterable([
                      pcm.sublist(0, 1),
                      pcm.sublist(1, 10000),
                      pcm.sublist(10000, 10003),
                      pcm.sublist(10003),
                    ]),
                    sampleRate: 16000,
                    channels: 1,
                    encoding: PcmEncoding.s16le,
                  ),
                  model: _model(),
                  language: 'en',
                )
                .toList();

        expect(session.sampleCounts, [16000]);
        expect(updates.where((update) => update.isFinal), hasLength(1));
        expect(updates.last.text, isEmpty);
        expect(updates.last.metrics?.audioDuration, const Duration(seconds: 1));
        expect(session.finishCalls, 1);
      },
    );

    test('reports the 640-byte paused-source admission boundary', () async {
      final inputListening = Completer<void>();
      final input = StreamController<Uint8List>(
        sync: true,
        onListen: () => inputListening.complete(),
      );
      final pushStarted = Completer<void>();
      final releasePush = Completer<void>();
      final session = _FakeLiveSession()
        ..pushStarted = pushStarted
        ..pushGate = releasePush;
      final updates =
          _backend(
            (
              model,
              language, {
              required lowCpu,
              context,
              paragraphModel,
            }) async => session,
          ).stream(
            PcmStreamAudioSource(
              chunks: input.stream,
              sampleRate: 16000,
              channels: 1,
              encoding: PcmEncoding.s16le,
              diagnosticsEnabled: true,
            ),
            model: _model(),
            language: 'en',
          );
      final result = updates.drain<void>();
      await inputListening.future;
      input.add(Uint8List(64000));
      await pushStarted.future;
      for (var index = 0; index < 99; index++) {
        input.add(Uint8List(640));
      }
      input.add(Uint8List(640));
      releasePush.complete();

      await expectLater(
        result,
        throwsA(
          isA<AsrException>()
              .having(
                (error) => error.diagnostic?.stage,
                'diagnostic stage',
                AsrDiagnosticStage.livePcmQueue,
              )
              .having(
                (error) => error.diagnostic?.pendingNormalizedSamples,
                'pending samples',
                31779,
              )
              .having(
                (error) => error.diagnostic?.pendingRawBytes,
                'pending raw bytes',
                63360,
              )
              .having(
                (error) => error.diagnostic?.inputBytes,
                'rejected bytes',
                640,
              )
              .having(
                (error) => error.diagnostic?.inFlightSamples,
                'in-flight samples',
                32000,
              )
              .having(
                (error) => error.diagnostic?.inFlightBytes,
                'in-flight bytes',
                64000,
              )
              .having(
                (error) => error.diagnostic?.normalizedSamples,
                'normalized samples',
                32000,
              )
              .having(
                (error) => error.diagnostic?.normalizerStepCount,
                'normalizer step count',
                greaterThan(0),
              )
              .having(
                (error) => error.diagnostic?.normalizerStepTotal,
                'normalizer total wall time',
                isA<Duration>(),
              )
              .having(
                (error) => error.diagnostic?.normalizerStepMax,
                'normalizer maximum wall time',
                isA<Duration>(),
              )
              .having(
                (error) => error.diagnostic?.rejectedSamples,
                'rejected estimate',
                321,
              )
              .having(
                (error) => error.diagnostic?.inFlightDuration,
                'in-flight request wall time',
                isA<Duration>(),
              )
              .having(
                (error) => error.diagnostic?.recentChunkBytes?.length,
                'bounded chunk tail',
                64,
              )
              .having(
                (error) => error.diagnostic?.chunkSizeHistogram?[1],
                '640-byte chunk histogram bucket',
                100,
              )
              .having(
                (error) => error.diagnostic?.chunkSizeHistogram?[7],
                'large chunk histogram bucket',
                1,
              )
              .having(
                (error) => error.diagnostic?.interArrivalHistogram?.fold<int>(
                  0,
                  (sum, count) => sum + count,
                ),
                'observed inter-arrival count',
                100,
              ),
        ),
      );
      expect(session.cancelled, isTrue);
      await input.close();
    });

    test(
      'fails a bursty broadcast source at the normalized queue limit',
      () async {
        final inputListening = Completer<void>();
        final input = StreamController<Uint8List>.broadcast(
          sync: true,
          onListen: () => inputListening.complete(),
        );
        final pushStarted = Completer<void>();
        final releasePush = Completer<void>();
        final session = _FakeLiveSession()
          ..pushStarted = pushStarted
          ..pushGate = releasePush;
        final stream =
            _backend(
              (
                model,
                language, {
                required lowCpu,
                context,
                paragraphModel,
              }) async => session,
            ).stream(
              PcmStreamAudioSource(
                chunks: input.stream,
                sampleRate: 16000,
                channels: 1,
                encoding: PcmEncoding.s16le,
              ),
              model: _model(),
              language: 'en',
            );
        final result = stream.toList();
        await inputListening.future;
        input.add(Uint8List(16000 * 2 * 2));
        await pushStarted.future;
        input.add(Uint8List(16000 * 2 * 1500 ~/ 1000));
        input.add(Uint8List(16000 * 2 * 1500 ~/ 1000));
        releasePush.complete();

        await expectLater(
          result,
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.bufferOverflow,
            ),
          ),
        );
        expect(session.cancelled, isTrue);
        expect(session.finishCalls, 0);
        await input.close();
      },
    );

    test('propagates pause and resume to a pausable input stream', () async {
      var pauseCount = 0;
      var resumeCount = 0;
      final inputListening = Completer<void>();
      final input = StreamController<Uint8List>(
        sync: true,
        onListen: () => inputListening.complete(),
        onPause: () => pauseCount++,
        onResume: () => resumeCount++,
      );
      final pushStarted = Completer<void>();
      final releasePush = Completer<void>();
      final paused = Completer<void>();
      final session = _FakeLiveSession()
        ..pushStarted = pushStarted
        ..pushGate = releasePush
        ..pushEvents.add([
          PartialTranscriptionEvent(open: [_word('hello')], tail: const []),
        ]);
      final stream =
          _backend(
            (
              model,
              language, {
              required lowCpu,
              context,
              paragraphModel,
            }) async => session,
          ).stream(
            PcmStreamAudioSource(
              chunks: input.stream,
              sampleRate: 16000,
              channels: 1,
              encoding: PcmEncoding.s16le,
            ),
            model: _model(),
            language: 'en',
          );
      final done = Completer<void>();
      late StreamSubscription<TranscriptUpdate> subscription;
      subscription = stream.listen((update) {
        if (!update.isFinal) {
          subscription.pause();
          if (!paused.isCompleted) paused.complete();
        }
        if (update.isFinal && !done.isCompleted) done.complete();
      });
      await inputListening.future;
      input.add(Uint8List(16000 * 2 * 2));
      await pushStarted.future;
      input.add(Uint8List(16000));
      releasePush.complete();
      await paused.future;
      expect(pauseCount, 1);
      subscription.resume();
      await input.close();
      await done.future;
      expect(resumeCount, greaterThanOrEqualTo(1));
      await subscription.cancel();
    });

    test(
      'cancellation waits for in-flight work and does not emit a final',
      () async {
        final pushStarted = Completer<void>();
        final releasePush = Completer<void>();
        final session = _FakeLiveSession()
          ..pushStarted = pushStarted
          ..pushGate = releasePush;
        final inputListening = Completer<void>();
        final input = StreamController<Uint8List>(
          sync: true,
          onListen: () => inputListening.complete(),
        );
        final finalUpdates = <TranscriptUpdate>[];
        final stream =
            _backend(
              (
                model,
                language, {
                required lowCpu,
                context,
                paragraphModel,
              }) async => session,
            ).stream(
              PcmStreamAudioSource(
                chunks: input.stream,
                sampleRate: 16000,
                channels: 1,
                encoding: PcmEncoding.s16le,
              ),
              model: _model(),
              language: 'en',
            );
        final subscription = stream.listen(finalUpdates.add);
        await inputListening.future;
        input.add(Uint8List(16000 * 2 * 2));
        await pushStarted.future;
        final cancelling = subscription.cancel();
        releasePush.complete();
        await cancelling;
        expect(session.cancelled, isTrue);
        expect(finalUpdates.where((update) => update.isFinal), isEmpty);
        await input.close();
      },
    );

    test('empty and malformed PCM fail without a successful final', () async {
      for (final source in [
        const PcmStreamAudioSource(
          chunks: Stream<Uint8List>.empty(),
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.s16le,
        ),
        PcmStreamAudioSource(
          chunks: Stream<Uint8List>.value(Uint8List.fromList([0])),
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.s16le,
        ),
      ]) {
        final session = _FakeLiveSession();
        await expectLater(
          _backend(
            (
              model,
              language, {
              required lowCpu,
              context,
              paragraphModel,
            }) async => session,
          ).stream(source, model: _model(), language: 'en').toList(),
          throwsA(isA<AsrException>()),
        );
        expect(session.cancelled, isTrue);
        expect(session.finishCalls, 0);
      }

      final failedSession = _FakeLiveSession();
      await expectLater(
        _backend(
              (
                model,
                language, {
                required lowCpu,
                context,
                paragraphModel,
              }) async => failedSession,
            )
            .stream(
              PcmStreamAudioSource(
                chunks: Stream<Uint8List>.error(StateError('input failed')),
                sampleRate: 16000,
                channels: 1,
                encoding: PcmEncoding.s16le,
              ),
              model: _model(),
              language: 'en',
            )
            .toList(),
        throwsA(isA<StateError>()),
      );
      expect(failedSession.cancelled, isTrue);
      expect(failedSession.finishCalls, 0);
    });
  });
}

PcmTranscriptionBackend _backend(TranscriptionLiveSessionFactory factory) =>
    PcmTranscriptionBackend(
      (model, language, {cancellation, context, paragraphModel}) async =>
          _UnusedFileSession(),
      startLiveSession: factory,
    );

AsrModel _model({ModelKind kind = ModelKind.recognizer}) => createAsrModel(
  ownerToken: Object(),
  id: 'stream-model',
  name: 'Stream model',
  kind: kind,
  sourceKind: ModelSourceKind.selectedFile,
  languages: const ['en'],
);

TranscriptWord _word(String text) => TranscriptWord(
  text: text,
  start: Duration.zero,
  end: const Duration(milliseconds: 200),
);

final class _UnusedFileSession implements TranscriptionSession {
  @override
  Future<void> cancel() async {}

  @override
  Future<List<TranscriptWord>> finish({
    CancellationToken? cancellation,
  }) async => const [];

  @override
  Future<List<TranscriptWord>> push(
    Float32List samples, {
    CancellationToken? cancellation,
  }) async => const [];
}

final class _FakeLiveSession implements LiveTranscriptionSession {
  final List<List<TranscriptionEvent>> pushEvents = [];
  final List<int> sampleCounts = [];
  Completer<void>? onStart;
  Completer<void>? pushStarted;
  Completer<void>? pushGate;
  List<TranscriptionEvent> finishEvents = const [];
  bool cancelled = false;
  int finishCalls = 0;

  @override
  Future<List<TranscriptionEvent>> push(Float32List samples) async {
    sampleCounts.add(samples.length);
    if (sampleCounts.length == 1) {
      if (onStart case final completer?) {
        if (!completer.isCompleted) completer.complete();
      }
      if (pushStarted case final completer?) {
        if (!completer.isCompleted) completer.complete();
      }
    }
    final gate = pushGate;
    if (gate != null) await gate.future;
    final index = sampleCounts.length - 1;
    return index < pushEvents.length ? pushEvents[index] : const [];
  }

  @override
  Future<List<TranscriptionEvent>> finish() async {
    finishCalls++;
    return finishEvents;
  }

  @override
  Future<void> cancel() async {
    cancelled = true;
  }
}
