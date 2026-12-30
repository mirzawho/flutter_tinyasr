import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/audio/audio_input_reader.dart';
import 'package:flutter_tinyasr/src/audio/audio_source.dart';
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/transcribe/transcript.dart';

import 'wav_fixture.dart';

void main() {
  group('AudioInputReader', () {
    test(
      'reads native paths without leaking dart:io into shared code',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'tinyasr-audio-',
        );
        final path = '${directory.path}/запись.wav';
        try {
          final pcm = Uint8List.fromList([0, 0, 255, 127]);
          await File(path).writeAsBytes(makeWave(pcm: pcm));
          final input = await AudioInputReader.open(PathAudioSource(path));
          final output = (await input.samples.toList())
              .expand((chunk) => chunk)
              .toList();
          await input.close();

          expect(output, [0, closeTo(32767 / 32768, 1e-7)]);
          expect(input.sourceDuration, const Duration(microseconds: 125));
        } finally {
          await directory.delete(recursive: true);
        }
      },
    );

    test('normalizes full PCM input and preserves caller bytes', () async {
      final pcm = Uint8List.fromList([0, 128, 0, 0, 255, 127, 0, 0]);
      final original = Uint8List.fromList(pcm);
      final input = await AudioInputReader.open(
        PcmAudioSource(
          bytes: pcm,
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.s16le,
        ),
      );
      final output = (await input.samples.toList())
          .expand((chunk) => chunk)
          .toList();
      await input.close();

      expect(output, [-1, 0, closeTo(32767 / 32768, 1e-7), 0]);
      expect(input.sourceDuration, const Duration(microseconds: 250));
      expect(pcm, original);
    });

    test('yields between bounded chunks from one large PCM input', () async {
      final pcm = Uint8List(640 * 1024);
      var timerRan = false;
      Timer.run(() => timerRan = true);
      final input = await AudioInputReader.open(
        PcmAudioSource(
          bytes: pcm,
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.s16le,
        ),
      );
      var outputSamples = 0;
      await for (final chunk in input.samples) {
        outputSamples += chunk.length;
        if (timerRan) break;
      }
      await input.close();

      expect(timerRan, isTrue);
      expect(outputSamples, greaterThan(0));
      expect(outputSamples, lessThan(320000));
    });

    test(
      'streams encoded WAV bytes without copying the caller source',
      () async {
        final wav = makeWave(pcm: Uint8List.fromList([0, 0, 255, 127]));
        final original = Uint8List.fromList(wav);
        final input = await AudioInputReader.open(
          EncodedAudioSource(wav, AudioFormat.wav),
        );
        final samples = (await input.samples.toList())
            .expand((chunk) => chunk)
            .toList();
        await input.close();

        expect(samples, [0, closeTo(32767 / 32768, 1e-7)]);
        expect(wav, original);
      },
    );

    test(
      'sniffs supported compressed containers and preserves encoded bytes',
      () async {
        const fixtures = <String, AudioFormat>{
          'fleurs_en_test.mp3': AudioFormat.mp3,
          'fleurs_en_test.m4a': AudioFormat.aacM4a,
          'fleurs_en_test.opus.ogg': AudioFormat.opusOgg,
          'fleurs_en_test.opus.webm': AudioFormat.opusWebM,
          'fleurs_en_test.flac': AudioFormat.flac,
        };

        for (final entry in fixtures.entries) {
          final bytes = await File('test/fixtures/audio/${entry.key}')
              .readAsBytes();
          final original = Uint8List.fromList(bytes);
          AudioFormat? decodedFormat;
          Uint8List? decodedBytes;
          final input = await AudioInputReader.open(
            EncodedAudioSource(bytes, null),
            decodeEncodedAudio:
                (encoded, {required format, cancellation}) async {
                  decodedFormat = format;
                  decodedBytes = Uint8List.fromList(encoded);
                  return Float32List(16000);
                },
          );
          final samples = (await input.samples.toList())
              .expand((chunk) => chunk)
              .toList();
          await input.close();

          expect(decodedFormat, entry.value, reason: entry.key);
          expect(decodedBytes, original, reason: entry.key);
          expect(bytes, original, reason: entry.key);
          expect(samples, hasLength(16000), reason: entry.key);
          expect(
            input.sourceDuration,
            const Duration(seconds: 1),
            reason: entry.key,
          );
        }
      },
    );

    test('rejects a conflicting hint and oversized compressed input', () async {
      final mp3 = await File('test/fixtures/audio/fleurs_en_test.mp3')
          .readAsBytes();
      await _expectCode(
        () => AudioInputReader.open(
          EncodedAudioSource(mp3, AudioFormat.flac),
          decodeEncodedAudio: (
            encoded, {
            required format,
            cancellation,
          }) async => Float32List(16000),
        ),
        AsrExceptionCode.invalidAudio,
      );

      final oversized = Uint8List(maxCompressedAudioBytes + 1)
        ..setRange(0, 3, const [0x49, 0x44, 0x33]);
      await _expectCode(
        () => AudioInputReader.open(
          EncodedAudioSource(oversized, null),
          decodeEncodedAudio: (
            encoded, {
            required format,
            cancellation,
          }) async => Float32List(16000),
        ),
        AsrExceptionCode.bufferOverflow,
      );
    });

    test('rejects decoder output beyond the sixty second bound', () async {
      final mp3 = await File('test/fixtures/audio/fleurs_en_test.mp3')
          .readAsBytes();
      await _expectCode(
        () => AudioInputReader.open(
          EncodedAudioSource(mp3, null),
          decodeEncodedAudio: (
            encoded, {
            required format,
            cancellation,
          }) async => Float32List(maxCompressedAudioSamples + 1),
        ),
        AsrExceptionCode.bufferOverflow,
      );
    });

    test(
      'does not listen to a PCM stream before normalized input is listened to',
      () async {
        var listenCount = 0;
        final source = StreamController<Uint8List>(
          onListen: () {
            listenCount++;
          },
        );
        final input = await AudioInputReader.open(
          PcmStreamAudioSource(
            chunks: source.stream,
            sampleRate: 16000,
            channels: 1,
            encoding: PcmEncoding.s16le,
          ),
        );
        expect(listenCount, 0);

        final outputFuture = input.samples.toList();
        await Future<void>.delayed(Duration.zero);
        expect(listenCount, 1);
        source
          ..add(Uint8List.fromList([0, 128, 0]))
          ..add(Uint8List.fromList([0, 255, 127]))
          ..close();
        final output = (await outputFuture).expand((chunk) => chunk).toList();

        expect(output, [-1, 0, closeTo(32767 / 32768, 1e-7)]);
        expect(input.sourceDuration, isNull);
        await input.close();
      },
    );

    test('propagates source errors and stops on cancellation', () async {
      final sourceError = StateError('synthetic source failure');
      final errorInput = await AudioInputReader.open(
        PcmStreamAudioSource(
          chunks: Stream<Uint8List>.error(sourceError),
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.s16le,
        ),
      );
      await expectLater(
        errorInput.samples.toList(),
        throwsA(same(sourceError)),
      );
      await errorInput.close();

      var sourceCancelled = false;
      final source = StreamController<Uint8List>(
        onCancel: () {
          sourceCancelled = true;
        },
      );
      final cancellation = CancellationToken();
      final input = await AudioInputReader.open(
        PcmStreamAudioSource(
          chunks: source.stream,
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.s16le,
        ),
        cancellation: cancellation,
      );
      final output = input.samples.toList();
      await Future<void>.delayed(Duration.zero);
      cancellation.cancel();
      await _expectCode(() => output, AsrExceptionCode.cancelled);
      expect(sourceCancelled, isTrue);
      await input.close();
    });

    test('close cancels an active lazy source subscription', () async {
      var sourceCancelled = false;
      final source = StreamController<Uint8List>(
        onCancel: () {
          sourceCancelled = true;
        },
      );
      final input = await AudioInputReader.open(
        PcmStreamAudioSource(
          chunks: source.stream,
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.s16le,
        ),
      );
      final output = input.samples.toList();
      await Future<void>.delayed(Duration.zero);

      await input.close();
      await _expectCode(() => output, AsrExceptionCode.cancelled);
      expect(sourceCancelled, isTrue);
    });

    test('rejects incomplete full-input frames before normalization', () async {
      await _expectCode(
        () => AudioInputReader.open(
          PcmAudioSource(
            bytes: Uint8List.fromList([1]),
            sampleRate: 16000,
            channels: 1,
            encoding: PcmEncoding.s16le,
          ),
        ),
        AsrExceptionCode.invalidAudio,
      );
    });
  });
}

Future<void> _expectCode<T>(
  Future<T> Function() operation,
  AsrExceptionCode code,
) async {
  await expectLater(
    operation(),
    throwsA(isA<AsrException>().having((error) => error.code, 'code', code)),
  );
}
