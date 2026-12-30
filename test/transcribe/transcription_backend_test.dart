import 'dart:io';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:cross_file_io/cross_file_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/audio/audio_source.dart';
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/model/asr_model.dart';
import 'package:flutter_tinyasr/src/transcribe/transcript.dart';
import 'package:flutter_tinyasr/src/transcribe/transcription_backend.dart';
import 'package:flutter_tinyasr/src/transcribe/transcription_session.dart';

import '../audio/wav_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  CrossFileIO.registerWith();

  group('PcmTranscriptionBackend', () {
    test('streams encoded WAV incrementally and drains final words', () async {
      final pcm = Uint8List(16000 * 2);
      for (var index = 0; index < 16000; index++) {
        ByteData.sublistView(pcm)
            .setInt16(index * 2, index % 200, Endian.little);
      }
      final wav = makeWave(pcm: pcm);
      final sourceCopy = Uint8List.fromList(wav);
      final session = _RecordingSession();
      String? receivedContext;
      AsrModel? receivedParagraphModel;
      final backend = PcmTranscriptionBackend((
        AsrModel model,
        String language, {
        CancellationToken? cancellation,
        String? context,
        AsrModel? paragraphModel,
      }) async {
        receivedContext = context;
        receivedParagraphModel = paragraphModel;
        return session;
      });
      final progress = <TranscriptionProgress>[];
      final progressAfterFinish = <bool>[];
      final wordBatches = <List<TranscriptWord>>[];

      final transcript = await backend.transcribe(
        EncodedAudioSource(wav, AudioFormat.wav),
        model: _model(),
        language: 'en',
        options: TranscriptionOptions(
          context: 'Audio context',
          paragraphModel: _model(kind: ModelKind.paragraphFormatting),
          onWords: wordBatches.add,
          onProgress: (value) {
            progress.add(value);
            progressAfterFinish.add(session.finished);
          },
        ),
      );

      expect(wav, sourceCopy);
      expect(session.pushedSamples, 16000);
      expect(session.maximumChunkSamples, lessThanOrEqualTo(32000));
      expect(session.finished, isTrue);
      expect(transcript.text, "Can't go.");
      expect(transcript.words, hasLength(4));
      expect(transcript.words[1].join, isTrue);
      expect(transcript.words.last.end, const Duration(milliseconds: 900));
      expect(wordBatches, hasLength(1));
      expect(wordBatches.single, transcript.words);
      expect(
        () => wordBatches.single.add(
          const TranscriptWord(
            text: 'mutate',
            start: Duration.zero,
            end: Duration.zero,
          ),
        ),
        throwsUnsupportedError,
      );
      expect(transcript.audioDuration, const Duration(seconds: 1));
      expect(transcript.language, 'en');
      expect(receivedContext, 'Audio context');
      expect(receivedParagraphModel?.kind, ModelKind.paragraphFormatting);
      expect(transcript.hasSpeech, isNull);
      expect(progress, isNotEmpty);
      expect(progress.last.processedDuration, const Duration(seconds: 1));
      expect(progress.last.totalDuration, const Duration(seconds: 1));
      expect(progress.last.fraction, 1);
      expect(progressAfterFinish.last, isTrue);
    });

    test(
      'reports ready words incrementally and drains final words once',
      () async {
        final session = _RecordingSession()
          ..pushBatches.add([
            const TranscriptWord(
              text: 'first',
              start: Duration.zero,
              end: Duration(milliseconds: 100),
            ),
          ])
          ..finalWords = const [
            TranscriptWord(
              text: 'second',
              start: Duration(milliseconds: 100),
              end: Duration(milliseconds: 200),
            ),
          ];
        final backend = PcmTranscriptionBackend(
          (
            AsrModel model,
            String language, {
            CancellationToken? cancellation,
            String? context,
            AsrModel? paragraphModel,
          }) async => session,
        );
        final batches = <List<TranscriptWord>>[];

        final transcript = await backend.transcribe(
          PcmAudioSource(
            bytes: Uint8List(16000 * 2),
            sampleRate: 16000,
            channels: 1,
            encoding: PcmEncoding.s16le,
          ),
          model: _model(),
          language: 'en',
          options: TranscriptionOptions(onWords: batches.add),
        );

        expect(batches, hasLength(2));
        expect(batches[0].single.text, 'first');
        expect(batches[1].single.text, 'second');
        expect(transcript.words.map((word) => word.text), ['first', 'second']);
        expect(session.finished, isTrue);
      },
    );

    test('bounds transfer chunks for long in-memory PCM', () async {
      final session = _RecordingSession();
      final backend = PcmTranscriptionBackend(
        (
          AsrModel model,
          String language, {
          CancellationToken? cancellation,
          String? context,
          AsrModel? paragraphModel,
        }) async => session,
      );
      final pcm = Uint8List(320000 * 2);

      final transcript = await backend.transcribe(
        PcmAudioSource(
          bytes: pcm,
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.s16le,
        ),
        model: _model(),
        language: 'en',
      );

      expect(session.pushedSamples, 320000);
      expect(session.maximumChunkSamples, lessThanOrEqualTo(32000));
      expect(session.pushCalls, greaterThan(1));
      expect(transcript.audioDuration, const Duration(seconds: 20));
    });

    test('cancels the worker session if a progress callback throws', () async {
      final session = _RecordingSession();
      final backend = PcmTranscriptionBackend(
        (
          AsrModel model,
          String language, {
          CancellationToken? cancellation,
          String? context,
          AsrModel? paragraphModel,
        }) async => session,
      );
      final failure = StateError('progress callback failed');

      await expectLater(
        backend.transcribe(
          PcmAudioSource(
            bytes: Uint8List(16000 * 2),
            sampleRate: 16000,
            channels: 1,
            encoding: PcmEncoding.s16le,
          ),
          model: _model(),
          language: 'en',
          options: TranscriptionOptions(onProgress: (_) => throw failure),
        ),
        throwsA(same(failure)),
      );

      expect(session.finished, isFalse);
      expect(session.cancelled, isTrue);
    });

    test(
      'cancellation while reading input cancels the active session',
      () async {
        final session = _RecordingSession();
        final backend = PcmTranscriptionBackend(
          (
            AsrModel model,
            String language, {
            CancellationToken? cancellation,
            String? context,
            AsrModel? paragraphModel,
          }) async => session,
        );
        final cancellation = CancellationToken();

        await expectLater(
          backend.transcribe(
            PcmStreamAudioSource(
              chunks: Stream<Uint8List>.fromIterable([
                Uint8List(4096),
                Uint8List(4096),
              ]),
              sampleRate: 16000,
              channels: 1,
              encoding: PcmEncoding.s16le,
            ),
            model: _model(),
            language: 'en',
            options: TranscriptionOptions(
              cancellation: cancellation,
              onProgress: (_) => cancellation.cancel(),
            ),
          ),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.cancelled,
            ),
          ),
        );

        expect(session.cancelled, isTrue);
        expect(session.finished, isFalse);
      },
    );

    test(
      'source read errors cancel the session and propagate unchanged',
      () async {
        final session = _RecordingSession();
        final backend = PcmTranscriptionBackend(
          (
            AsrModel model,
            String language, {
            CancellationToken? cancellation,
            String? context,
            AsrModel? paragraphModel,
          }) async => session,
        );
        final failure = StateError('audio source failed');

        await expectLater(
          backend.transcribe(
            PcmStreamAudioSource(
              chunks: _failingPcmStream(failure),
              sampleRate: 16000,
              channels: 1,
              encoding: PcmEncoding.s16le,
            ),
            model: _model(),
            language: 'en',
          ),
          throwsA(same(failure)),
        );

        expect(session.cancelled, isTrue);
        expect(session.finished, isFalse);
      },
    );

    test(
      'rejects a non-recognizer model before opening a worker session',
      () async {
        var sessionStarts = 0;
        final backend = PcmTranscriptionBackend((
          AsrModel model,
          String language, {
          CancellationToken? cancellation,
          String? context,
          AsrModel? paragraphModel,
        }) async {
          sessionStarts++;
          return _RecordingSession();
        });

        await expectLater(
          backend.transcribe(
            PcmAudioSource(
              bytes: Uint8List(2),
              sampleRate: 16000,
              channels: 1,
              encoding: PcmEncoding.s16le,
            ),
            model: _model(kind: ModelKind.languageIdentification),
            language: 'en',
          ),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelIncompatible,
            ),
          ),
        );
        expect(sessionStarts, 0);
      },
    );

    test(
      'rejects incompatible language before opening a worker session',
      () async {
        var sessionStarts = 0;
        final backend = PcmTranscriptionBackend((
          AsrModel model,
          String language, {
          CancellationToken? cancellation,
          String? context,
          AsrModel? paragraphModel,
        }) async {
          sessionStarts++;
          return _RecordingSession();
        });

        await expectLater(
          backend.transcribe(
            PcmAudioSource(
              bytes: Uint8List.fromList([0, 0]),
              sampleRate: 16000,
              channels: 1,
              encoding: PcmEncoding.s16le,
            ),
            model: _model(),
            language: 'fa',
          ),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.unsupportedLanguage,
            ),
          ),
        );
        expect(sessionStarts, 0);
      },
    );

    test(
      'uses the same encoded input path for selected XFile content',
      () async {
        final pcm = Uint8List.fromList([0, 0, 255, 127]);
        final wav = makeWave(pcm: pcm);
        final directory = await Directory.systemTemp.createTemp(
          'tinyasr-transcription-file-',
        );
        final path = '${directory.path}/voice.wav';
        await File(path).writeAsBytes(wav);
        final session = _RecordingSession();
        final backend = PcmTranscriptionBackend(
          (
            AsrModel model,
            String language, {
            CancellationToken? cancellation,
            String? context,
            AsrModel? paragraphModel,
          }) async => session,
        );

        try {
          final transcript = await backend.transcribe(
            FileAudioSource(XFile.fileSystem(path: path)),
            model: _model(),
            language: 'en',
          );

          expect(session.pushedSamples, greaterThan(0));
          expect(transcript.audioDuration, const Duration(microseconds: 125));
        } finally {
          await directory.delete(recursive: true);
        }
      },
    );
  });
}

AsrModel _model({ModelKind kind = ModelKind.recognizer}) => createAsrModel(
  ownerToken: Object(),
  id: 'test-recognizer',
  name: 'Test recognizer',
  kind: kind,
  sourceKind: ModelSourceKind.selectedFile,
  languages: const ['en'],
);

Stream<Uint8List> _failingPcmStream(Object error) async* {
  yield Uint8List(2);
  throw error;
}

final class _RecordingSession implements TranscriptionSession {
  List<TranscriptWord> finalWords = const [
    TranscriptWord(
      text: 'Can',
      start: Duration(milliseconds: 100),
      end: Duration(milliseconds: 300),
    ),
    TranscriptWord(
      text: "'t",
      start: Duration(milliseconds: 300),
      end: Duration(milliseconds: 400),
      join: true,
    ),
    TranscriptWord(
      text: 'go',
      start: Duration(milliseconds: 500),
      end: Duration(milliseconds: 700),
    ),
    TranscriptWord(
      text: '.',
      start: Duration(milliseconds: 800),
      end: Duration(milliseconds: 900),
      join: true,
    ),
  ];
  final List<List<TranscriptWord>> pushBatches = [];
  int pushedSamples = 0;
  int maximumChunkSamples = 0;
  int pushCalls = 0;
  bool finished = false;
  bool cancelled = false;

  @override
  Future<List<TranscriptWord>> push(
    Float32List samples, {
    CancellationToken? cancellation,
  }) async {
    pushedSamples += samples.length;
    pushCalls++;
    maximumChunkSamples = samples.length > maximumChunkSamples
        ? samples.length
        : maximumChunkSamples;
    return pushCalls <= pushBatches.length
        ? pushBatches[pushCalls - 1]
        : const [];
  }

  @override
  Future<List<TranscriptWord>> finish({CancellationToken? cancellation}) async {
    finished = true;
    return finalWords;
  }

  @override
  Future<void> cancel() async {
    cancelled = true;
  }
}
