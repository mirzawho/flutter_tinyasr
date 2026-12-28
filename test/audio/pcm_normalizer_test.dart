import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/audio/pcm_normalizer.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/transcribe/transcript.dart';

void main() {
  group('PcmNormalizer', () {
    test('decodes signed PCM16 and finite float32 without changing input', () {
      final pcm16 = _encodeS16([-32768, 0, 32767]);
      final original = Uint8List.fromList(pcm16);
      final decoded16 = _normalize(
        [pcm16],
        PcmInputFormat(
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.s16le,
        ),
      );
      expect(decoded16, hasLength(3));
      expect(decoded16[0], -1);
      expect(decoded16[1], 0);
      expect(decoded16[2], closeTo(32767 / 32768, 1e-7));
      expect(pcm16, original);

      final float32 = _encodeF32([-1, -0.25, 0.5, 1]);
      final decoded32 = _normalize(
        [float32],
        PcmInputFormat(
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.f32le,
        ),
      );
      expect(decoded32, [-1, -0.25, 0.5, 1]);
    });

    test('downmixes interleaved stereo to mono', () {
      final bytes = _encodeF32([-0.5, 0.5, -1, 1, 0.25, 0.75]);
      final normalized = _normalize(
        [bytes],
        PcmInputFormat(
          sampleRate: 16000,
          channels: 2,
          encoding: PcmEncoding.f32le,
        ),
      );

      expect(normalized, [0, 0, 0.5]);
    });

    test('irregular fragments equal whole input at 44.1 and 48 kHz', () {
      for (final sampleRate in [44100, 48000]) {
        final frameCount = sampleRate ~/ 100;
        final values = <double>[];
        for (var frame = 0; frame < frameCount; frame++) {
          final sample = math.sin(2 * math.pi * 440 * frame / sampleRate);
          values
            ..add(sample)
            ..add(sample * 0.5);
        }
        final bytes = _encodeF32(values);
        final format = PcmInputFormat(
          sampleRate: sampleRate,
          channels: 2,
          encoding: PcmEncoding.f32le,
        );
        final whole = _normalize([bytes], format);
        final split = _normalize(_fragment(bytes), format);

        expect(whole, hasLength(160));
        expect(split, hasLength(whole.length));
        for (var index = 0; index < whole.length; index++) {
          expect(split[index], closeTo(whole[index], 1e-7));
        }
        final normalizer = PcmNormalizer(format);
        for (final chunk in _fragment(bytes)) {
          normalizer.add(chunk).toList();
        }
        normalizer.finish().toList();
        expect(normalizer.sourceDuration, const Duration(milliseconds: 10));
      }
    });

    test('flushes the final interpolation tail exactly once', () {
      final normalizer = PcmNormalizer(
        PcmInputFormat(
          sampleRate: 8000,
          channels: 1,
          encoding: PcmEncoding.f32le,
        ),
      );
      final output = <double>[];
      for (final block in normalizer.add(_encodeF32([0, 1]))) {
        output.addAll(block);
      }
      for (final block in normalizer.finish()) {
        output.addAll(block);
      }
      final secondFinish = normalizer.finish().toList();

      expect(output, [0, 0.5, 1, 1]);
      expect(secondFinish, isEmpty);
      expect(normalizer.sourceDuration, const Duration(microseconds: 250));
      expect(normalizer.outputFrameCount, 4);
    });

    test('keeps normalized output blocks within two seconds', () {
      final normalizer = PcmNormalizer(
        PcmInputFormat(
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.s16le,
        ),
      );
      final blocks = <Float32List>[
        ...normalizer.add(_encodeS16(List<int>.filled(100000, 16384))),
        ...normalizer.finish(),
      ];

      expect(blocks, hasLength(4));
      expect(blocks.map((block) => block.length), [32000, 32000, 32000, 4000]);
      expect(
        blocks.every((block) => block.length <= maxNormalizedChunkSamples),
        isTrue,
      );
    });

    test(
      'rejects incomplete frames, invalid formats and out-of-range floats',
      () {
        final pcm16 = PcmNormalizer(
          PcmInputFormat(
            sampleRate: 16000,
            channels: 2,
            encoding: PcmEncoding.s16le,
          ),
        );
        pcm16.add(Uint8List.fromList([0])).toList();
        expect(
          () => pcm16.finish().toList(),
          throwsA(
            isA<AsrException>().having(
              (e) => e.code,
              'code',
              AsrExceptionCode.invalidAudio,
            ),
          ),
        );

        expect(
          () => PcmInputFormat(
            sampleRate: 7999,
            channels: 1,
            encoding: PcmEncoding.s16le,
          ),
          throwsA(isA<AsrException>()),
        );
        expect(
          () => PcmInputFormat(
            sampleRate: 16000,
            channels: 9,
            encoding: PcmEncoding.s16le,
          ),
          throwsA(isA<AsrException>()),
        );
        expect(
          () => _normalize(
            [
              _encodeF32([double.nan]),
            ],
            PcmInputFormat(
              sampleRate: 16000,
              channels: 1,
              encoding: PcmEncoding.f32le,
            ),
          ),
          throwsA(isA<AsrException>()),
        );
        expect(
          () => _normalize(
            [
              _encodeF32([1.01]),
            ],
            PcmInputFormat(
              sampleRate: 16000,
              channels: 1,
              encoding: PcmEncoding.f32le,
            ),
          ),
          throwsA(isA<AsrException>()),
        );
      },
    );
  });
}

List<double> _normalize(List<Uint8List> chunks, PcmInputFormat format) {
  final normalizer = PcmNormalizer(format);
  final output = <double>[];
  for (final chunk in chunks) {
    for (final block in normalizer.add(chunk)) {
      output.addAll(block);
    }
  }
  for (final block in normalizer.finish()) {
    output.addAll(block);
  }
  return output;
}

List<Uint8List> _fragment(Uint8List bytes) {
  const sizes = [1, 3, 11, 2, 7, 5];
  final chunks = <Uint8List>[];
  var offset = 0;
  var index = 0;
  while (offset < bytes.length) {
    final end = math.min(bytes.length, offset + sizes[index++ % sizes.length]);
    chunks.add(Uint8List.sublistView(bytes, offset, end));
    offset = end;
  }
  return chunks;
}

Uint8List _encodeS16(List<int> values) {
  final result = Uint8List(values.length * 2);
  final data = ByteData.sublistView(result);
  for (var index = 0; index < values.length; index++) {
    data.setInt16(index * 2, values[index], Endian.little);
  }
  return result;
}

Uint8List _encodeF32(List<double> values) {
  final result = Uint8List(values.length * 4);
  final data = ByteData.sublistView(result);
  for (var index = 0; index < values.length; index++) {
    data.setFloat32(index * 4, values[index], Endian.little);
  }
  return result;
}
