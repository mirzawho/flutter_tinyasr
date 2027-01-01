import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/audio/audio_source.dart';
import 'package:flutter_tinyasr/src/audio/pcm_normalizer.dart';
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

    test('cached committed text preserves join markers and old snapshots', () {
      final reducer = TranscriptEventReducer(language: 'en');
      final committed = reducer.apply(
        CommitTranscriptionEvent([_word('Hello')]),
      );
      final partial = reducer.apply(
        PartialTranscriptionEvent(
          open: [_word('world')],
          tail: [
            const TranscriptWord(
              text: '!',
              start: Duration(milliseconds: 300),
              end: Duration(milliseconds: 400),
              join: true,
            ),
          ],
        ),
      );
      expect(committed.text, 'Hello');
      expect(committed.committedText, 'Hello');
      expect(partial.text, 'Hello world!');
      expect(partial.committedText, 'Hello');
      expect(partial.partialText, 'world!');
      expect(partial.words.map((word) => word.text), ['Hello', 'world', '!']);

      final replaced = reducer.apply(
        ReplaceTranscriptionEvent([
          const TranscriptWord(
            text: 'Formatted',
            start: Duration.zero,
            end: Duration(milliseconds: 300),
            join: true,
          ),
        ]),
      );
      expect(replaced.text, 'Formatted');
      expect(replaced.committedText, 'Formatted');
      expect(replaced.partialText, isEmpty);
      expect(committed.words.map((word) => word.text), ['Hello']);
      expect(partial.words.map((word) => word.text), ['Hello', 'world', '!']);
      expect(partial.text, 'Hello world!');
    });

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
        expect(session.sampleCounts, [...List<int>.filled(12, 5120), 2560]);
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

        expect(session.sampleCounts, [5120, 5120, 5120, 640]);
        expect(updates.where((update) => update.isFinal), hasLength(1));
        expect(updates.last.text, isEmpty);
        expect(updates.last.metrics?.audioDuration, const Duration(seconds: 1));
        expect(session.finishCalls, 1);
      },
    );

    test(
      'snapshots accepted input before a producer reuses its buffer',
      () async {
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
              ),
              model: _model(),
              language: 'en',
            );
        final done = updates.drain<void>();
        await inputListening.future;
        input.add(Uint8List(16000 * 2));
        await pushStarted.future;
        final reused = Uint8List(640);
        for (var offset = 1; offset < reused.length; offset += 2) {
          reused[offset] = 0x40;
        }
        input.add(reused);
        reused.fillRange(0, reused.length, 0);
        final inputClosed = input.close();
        releasePush.complete();
        await done;
        await inputClosed;

        expect(session.sampleCounts, [5120, 5120, 5120, 960]);
        expect(
          session.pushedSamples.last.where((sample) => sample > 0.4).length,
          greaterThan(300),
        );
        expect(session.finishCalls, 1);
      },
    );

    test(
      'pauses before the 640-byte queue boundary and resumes losslessly',
      () async {
        final inputListening = Completer<void>();
        var sourcePauseCount = 0;
        final input = StreamController<Uint8List>(
          sync: true,
          onListen: () => inputListening.complete(),
          onPause: () => sourcePauseCount++,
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
        for (var index = 0; index < 100; index++) {
          input.add(Uint8List(640));
        }
        final inputClosed = input.close();
        expect(sourcePauseCount, greaterThan(0));
        releasePush.complete();

        await result;
        await inputClosed;
        expect(session.sampleCounts, [...List<int>.filled(12, 5120), 2560]);
        expect(session.cancelled, isFalse);
        expect(session.finishCalls, 1);
      },
    );

    test(
      'cooperative producer stops at the pause and resumes without loss',
      () async {
        final pushStarted = Completer<void>();
        final releasePush = Completer<void>();
        final session = _FakeLiveSession()
          ..pushStarted = pushStarted
          ..pushGate = releasePush;
        var producedAfterFirstChunk = 0;

        Stream<Uint8List> cooperativeInput() async* {
          yield Uint8List(64000);
          for (var index = 0; index < 100; index++) {
            producedAfterFirstChunk++;
            yield Uint8List(640);
          }
        }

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
                chunks: cooperativeInput(),
                sampleRate: 16000,
                channels: 1,
                encoding: PcmEncoding.s16le,
              ),
              model: _model(),
              language: 'en',
            );
        final result = updates.drain<void>();
        await pushStarted.future;
        expect(producedAfterFirstChunk, 0);
        releasePush.complete();
        await result;

        expect(producedAfterFirstChunk, 100);
        expect(session.sampleCounts, [...List<int>.filled(12, 5120), 2560]);
        expect(session.cancelled, isFalse);
        expect(session.finishCalls, 1);
      },
    );

    test('normalizes one-second stereo chunks at 44.1 and 48 kHz', () async {
      for (final (sampleRate, encoding) in [
        (44100, PcmEncoding.s16le),
        (48000, PcmEncoding.f32le),
      ]) {
        final bytesPerSample = encoding == PcmEncoding.s16le ? 2 : 4;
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
                    chunks: Stream<Uint8List>.value(
                      Uint8List(sampleRate * 2 * bytesPerSample),
                    ),
                    sampleRate: sampleRate,
                    channels: 2,
                    encoding: encoding,
                  ),
                  model: _model(),
                  language: 'en',
                )
                .toList();

        expect(session.sampleCounts, [5120, 5120, 5120, 640]);
        expect(updates.last.metrics?.audioDuration, const Duration(seconds: 1));
      }
    });

    test(
      'rejects a raw PCM input larger than the isolated chunk bound',
      () async {
        final session = _FakeLiveSession();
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
                chunks: Stream<Uint8List>.value(Uint8List(16000 * 2 * 5)),
                sampleRate: 16000,
                channels: 1,
                encoding: PcmEncoding.s16le,
                diagnosticsEnabled: true,
              ),
              model: _model(),
              language: 'en',
            );
        await expectLater(
          updates.drain<void>(),
          throwsA(
            isA<AsrException>()
                .having(
                  (error) => error.diagnostic?.stage,
                  'overflow stage',
                  AsrDiagnosticStage.livePcmInputChunkLimit,
                )
                .having(
                  (error) => error.diagnostic?.limitSamples,
                  'isolated chunk limit',
                  maxOversizedLiveInputChunkSamples,
                ),
          ),
        );
        expect(session.cancelled, isTrue);
        expect(session.finishCalls, 0);
      },
    );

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
                diagnosticsEnabled: true,
              ),
              model: _model(),
              language: 'en',
            );
        final result = stream.toList();
        await inputListening.future;
        input.add(Uint8List(64000));
        await pushStarted.future;
        for (var index = 0; index < 100; index++) {
          input.add(Uint8List(640));
        }
        releasePush.complete();

        await expectLater(
          result,
          throwsA(
            isA<AsrException>()
                .having(
                  (error) => error.code,
                  'code',
                  AsrExceptionCode.bufferOverflow,
                )
                .having(
                  (error) => error.diagnostic?.stage,
                  'overflow stage',
                  AsrDiagnosticStage.livePcmQueue,
                )
                .having(
                  (error) => error.diagnostic?.pendingNormalizedSamples,
                  'pending estimate',
                  31779,
                )
                .having(
                  (error) => error.diagnostic?.inputBytes,
                  'rejected bytes',
                  640,
                )
                .having(
                  (error) => error.diagnostic?.inFlightInputSampleEstimate,
                  'in-flight input estimate',
                  32001,
                )
                .having(
                  (error) => error.diagnostic?.limitSamples,
                  'queue limit',
                  maxNormalizedChunkSamples,
                ),
          ),
        );
        expect(session.cancelled, isTrue);
        expect(session.finishCalls, 0);
        await input.close();
      },
    );

    test(
      'bounds mixed-size broadcast bursts without dropping accepted input',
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
                diagnosticsEnabled: true,
              ),
              model: _model(),
              language: 'en',
            );
        final result = stream.drain<void>();
        await inputListening.future;
        input.add(Uint8List(64000));
        await pushStarted.future;
        const chunkSizes = [320, 1280, 640];
        for (var index = 0; index < 100; index++) {
          input.add(Uint8List(chunkSizes[index % chunkSizes.length]));
        }
        releasePush.complete();

        await expectLater(
          result,
          throwsA(
            isA<AsrException>()
                .having(
                  (error) => error.diagnostic?.stage,
                  'overflow stage',
                  AsrDiagnosticStage.livePcmQueue,
                )
                .having(
                  (error) => error.diagnostic?.pendingNormalizedSamples,
                  'pending estimate',
                  allOf(
                    greaterThan(0),
                    lessThanOrEqualTo(maxNormalizedChunkSamples),
                  ),
                )
                .having(
                  (error) => error.diagnostic?.queueHighWaterSamples,
                  'bounded high water',
                  lessThanOrEqualTo(maxNormalizedChunkSamples),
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
      final inputListening = Completer<void>();
      final input = StreamController<Uint8List>(
        sync: true,
        onListen: () => inputListening.complete(),
        onPause: () => pauseCount++,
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
      expect(input.isPaused, isFalse);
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
        for (var index = 0; index < 20; index++) {
          input.add(Uint8List(640));
        }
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
  final List<List<double>> pushedSamples = [];
  Completer<void>? onStart;
  Completer<void>? pushStarted;
  Completer<void>? pushGate;
  List<TranscriptionEvent> finishEvents = const [];
  bool cancelled = false;
  int finishCalls = 0;

  @override
  Future<List<TranscriptionEvent>> push(Float32List samples) async {
    sampleCounts.add(samples.length);
    pushedSamples.add(samples.toList());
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
