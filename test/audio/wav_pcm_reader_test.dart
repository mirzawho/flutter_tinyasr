import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/audio/wav_pcm_reader.dart';
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/transcribe/transcript.dart';

import 'wav_fixture.dart';

void main() {
  group('WavPcmReader', () {
    test(
      'skips odd ancillary chunks and preserves PCM bytes and duration',
      () async {
        final pcm = Uint8List.fromList([0, 128, 255, 127, 0, 0, 1, 0]);
        final wave = makeWave(
          pcm: pcm,
          chunksBeforeData: [
            waveChunk('JUNK', Uint8List.fromList([1, 2, 3])),
          ],
          chunksAfterData: [
            waveChunk('LIST', Uint8List.fromList([8, 9, 10])),
          ],
        );

        final reader = await WavPcmReader.open(
          Stream.fromIterable(fragment(wave)),
        );
        final decoded = await reader.pcmBytes.toList();

        expect(reader.format.sampleRate, 16000);
        expect(reader.format.channels, 1);
        expect(reader.format.encoding, PcmEncoding.s16le);
        expect(reader.duration, const Duration(microseconds: 250));
        expect(decoded.expand((chunk) => chunk), pcm);
      },
    );

    test('accepts IEEE float32 and additional fmt extension bytes', () async {
      final fmt = Uint8List(18);
      ByteData.sublistView(fmt)
        ..setUint16(0, 3, Endian.little)
        ..setUint16(2, 1, Endian.little)
        ..setUint32(4, 48000, Endian.little)
        ..setUint32(8, 192000, Endian.little)
        ..setUint16(12, 4, Endian.little)
        ..setUint16(14, 32, Endian.little)
        ..setUint16(16, 0, Endian.little);
      final pcm = Uint8List(8)
        ..buffer.asByteData().setFloat32(0, -0.5, Endian.little)
        ..buffer.asByteData().setFloat32(4, 0.75, Endian.little);
      final body = BytesBuilder(copy: false)
        ..add('WAVE'.codeUnits)
        ..add(waveChunk('fmt ', fmt))
        ..add(waveChunk('data', pcm));
      final contents = body.takeBytes();
      final wave = Uint8List(8 + contents.length)
        ..setRange(0, 4, 'RIFF'.codeUnits)
        ..setRange(8, 8 + contents.length, contents);
      ByteData.sublistView(wave).setUint32(4, contents.length, Endian.little);

      final reader = await WavPcmReader.open(Stream.value(wave));
      final decoded = (await reader.pcmBytes.toList()).single;

      expect(reader.format.encoding, PcmEncoding.f32le);
      expect(reader.duration, const Duration(microseconds: 41));
      expect(ByteData.sublistView(decoded).getFloat32(0, Endian.little), -0.5);
      expect(ByteData.sublistView(decoded).getFloat32(4, Endian.little), 0.75);
    });

    test(
      'rejects non-WAVE, unsupported encodings and invalid chunk bounds',
      () async {
        final valid = makeWave(pcm: Uint8List.fromList([0, 0]));
        final nonWave = Uint8List.fromList(valid)
          ..setRange(8, 12, 'AVI '.codeUnits);
        await _expectCode(
          () => WavPcmReader.open(Stream.value(nonWave)),
          AsrExceptionCode.invalidAudio,
        );

        await _expectCode(
          () => WavPcmReader.open(
            Stream.value(
              makeWave(
                pcm: Uint8List.fromList([0, 0, 0]),
                formatCode: 1,
                bitsPerSample: 24,
              ),
            ),
          ),
          AsrExceptionCode.unsupportedAudioFormat,
        );
        await _expectCode(
          () => WavPcmReader.open(
            Stream.value(
              makeWave(pcm: Uint8List.fromList([0, 0]), dataLength: 1000),
            ),
          ),
          AsrExceptionCode.invalidAudio,
        );
      },
    );

    test(
      'rejects truncated payloads, missing format and frame misalignment',
      () async {
        final valid = makeWave(pcm: Uint8List.fromList([0, 0, 1, 0]));
        final truncated = Uint8List.sublistView(valid, 0, valid.length - 2);
        final reader = await WavPcmReader.open(Stream.value(truncated));
        await _expectCode(
          () => reader.pcmBytes.toList(),
          AsrExceptionCode.invalidAudio,
        );

        await _expectCode(
          () => WavPcmReader.open(
            Stream.value(
              makeWave(pcm: Uint8List.fromList([0, 0]), includeFormat: false),
            ),
          ),
          AsrExceptionCode.invalidAudio,
        );
        await _expectCode(
          () => WavPcmReader.open(
            Stream.value(makeWave(pcm: Uint8List.fromList([0, 0, 0]))),
          ),
          AsrExceptionCode.invalidAudio,
        );
      },
    );

    test(
      'cancellation while reading a fragmented header closes its source',
      () async {
        var sourceCancelled = false;
        final source = StreamController<List<int>>(
          onCancel: () {
            sourceCancelled = true;
          },
        );
        final cancellation = CancellationToken();
        final opening = WavPcmReader.open(
          source.stream,
          cancellation: cancellation,
        );
        source.add([0x52]);
        await Future<void>.delayed(Duration.zero);
        cancellation.cancel();

        await _expectCode(() => opening, AsrExceptionCode.cancelled);
        expect(sourceCancelled, isTrue);
      },
    );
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
