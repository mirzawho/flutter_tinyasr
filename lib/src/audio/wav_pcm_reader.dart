import 'dart:async';
import 'dart:typed_data';

import '../cancellation/cancellation_token.dart';
import '../errors/asr_exception.dart';
import '../transcribe/transcript.dart';
import 'pcm_normalizer.dart';

const int _maxWavePcmChunkBytes = 64 * 1024;
const int _maxWaveSkipBytes = 4 * 1024;

/// A bounded stream of the data bytes from one supported RIFF/WAVE file.
final class WavPcmStream {
  WavPcmStream._({
    required _WaveCursor cursor,
    required this.format,
    required int dataBytes,
    required int remainingRiffBytes,
  }) : _cursor = cursor,
       _dataBytes = dataBytes,
       _remainingRiffBytes = remainingRiffBytes;

  final _WaveCursor _cursor;
  final int _dataBytes;
  int _remainingRiffBytes;
  bool _closed = false;
  late final Stream<Uint8List> pcmBytes = _readPcmBytes();

  final PcmInputFormat format;

  Duration get duration =>
      format.durationForFrames(_dataBytes ~/ format.frameBytes);

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _cursor.close();
  }

  Stream<Uint8List> _readPcmBytes() async* {
    if (_closed) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The WAV byte stream has already been closed.',
      );
    }
    try {
      var remainingDataBytes = _dataBytes;
      final alignedBlockBytes =
          _maxWavePcmChunkBytes ~/ format.frameBytes * format.frameBytes;
      while (remainingDataBytes > 0) {
        final count = remainingDataBytes < alignedBlockBytes
            ? remainingDataBytes
            : alignedBlockBytes;
        final bytes = await _cursor.readExact(count);
        _remainingRiffBytes -= count;
        remainingDataBytes -= count;
        yield bytes;
      }

      if (_dataBytes.isOdd) {
        await _cursor.readExact(1);
        _remainingRiffBytes--;
      }
      await _validateTrailingChunks();
    } finally {
      await close();
    }
  }

  Future<void> _validateTrailingChunks() async {
    while (_remainingRiffBytes > 0) {
      if (_remainingRiffBytes < 8) _invalidWave();
      final header = await _cursor.readExact(8);
      _remainingRiffBytes -= 8;
      final id = _fourCc(header, 0);
      final length = _u32(header, 4);
      final paddedLength = length + (length.isOdd ? 1 : 0);
      if (paddedLength > _remainingRiffBytes) _invalidWave();
      if (id == 'data') {
        throw const AsrException(
          AsrExceptionCode.unsupportedAudioFormat,
          'WAV files with multiple data chunks are not supported.',
        );
      }
      if (id == 'fmt ') {
        _invalidWave();
      }
      await _cursor.skip(paddedLength);
      _remainingRiffBytes -= paddedLength;
    }
  }
}

/// Opens PCM16 or IEEE-float32 little-endian data in a RIFF/WAVE container.
/// Unknown ancillary chunks are skipped, including their required odd padding.
abstract final class WavPcmReader {
  static Future<WavPcmStream> open(
    Stream<List<int>> source, {
    CancellationToken? cancellation,
  }) async {
    final cursor = _WaveCursor(source, cancellation);
    try {
      final header = await cursor.readExact(12);
      if (_fourCc(header, 0) != 'RIFF') {
        throw const AsrException(
          AsrExceptionCode.unsupportedAudioFormat,
          'Only RIFF/WAVE audio is supported.',
        );
      }
      final riffLength = _u32(header, 4);
      if (_fourCc(header, 8) != 'WAVE' || riffLength < 4) _invalidWave();
      var remainingRiffBytes = riffLength - 4;
      PcmInputFormat? format;

      while (remainingRiffBytes > 0) {
        if (remainingRiffBytes < 8) _invalidWave();
        final chunkHeader = await cursor.readExact(8);
        remainingRiffBytes -= 8;
        final chunkId = _fourCc(chunkHeader, 0);
        final chunkLength = _u32(chunkHeader, 4);
        final paddedLength = chunkLength + (chunkLength.isOdd ? 1 : 0);
        if (paddedLength > remainingRiffBytes) _invalidWave();

        if (chunkId == 'fmt ') {
          if (format != null || chunkLength < 16) _invalidWave();
          final fields = await cursor.readExact(16);
          final formatCode = _u16(fields, 0);
          final channels = _u16(fields, 2);
          final sampleRate = _u32(fields, 4);
          final byteRate = _u32(fields, 8);
          final blockAlign = _u16(fields, 12);
          final bitsPerSample = _u16(fields, 14);
          final encoding = switch ((formatCode, bitsPerSample)) {
            (1, 16) => PcmEncoding.s16le,
            (3, 32) => PcmEncoding.f32le,
            _ => throw const AsrException(
              AsrExceptionCode.unsupportedAudioFormat,
              'WAV must contain PCM16 or IEEE float32 audio.',
            ),
          };
          final parsed = PcmInputFormat(
            sampleRate: sampleRate,
            channels: channels,
            encoding: encoding,
          );
          if (blockAlign != parsed.frameBytes ||
              byteRate != sampleRate * parsed.frameBytes) {
            _invalidWave();
          }
          await cursor.skip(chunkLength - 16 + (chunkLength.isOdd ? 1 : 0));
          remainingRiffBytes -= paddedLength;
          format = parsed;
          continue;
        }

        if (chunkId == 'data') {
          final parsed = format;
          if (parsed == null) _invalidWave();
          if (chunkLength == 0 || chunkLength % parsed.frameBytes != 0) {
            _invalidWave();
          }
          return WavPcmStream._(
            cursor: cursor,
            format: parsed,
            dataBytes: chunkLength,
            remainingRiffBytes: remainingRiffBytes,
          );
        }

        await cursor.skip(paddedLength);
        remainingRiffBytes -= paddedLength;
      }
      _invalidWave();
    } on Object {
      await cursor.close();
      rethrow;
    }
  }
}

final class _WaveCursor {
  _WaveCursor(Stream<List<int>> source, this._cancellation)
    : _iterator = StreamIterator<List<int>>(source);

  final StreamIterator<List<int>> _iterator;
  final CancellationToken? _cancellation;
  List<int>? _current;
  int _offset = 0;
  bool _closed = false;

  Future<Uint8List> readExact(int count) async {
    if (count < 0 || _closed) _invalidWave();
    if (_cancellation?.isCancelled ?? false) _throwCancelled();
    final result = Uint8List(count);
    var written = 0;
    while (written < count) {
      if (_cancellation?.isCancelled ?? false) _throwCancelled();
      if (_offset >= (_current?.length ?? 0)) {
        if (!await _moveNext()) _invalidWave();
        _current = _iterator.current;
        _offset = 0;
        if (_current!.isEmpty) continue;
      }
      final current = _current!;
      final available = current.length - _offset;
      final copied = available < count - written ? available : count - written;
      for (var index = 0; index < copied; index++) {
        final byte = current[_offset + index];
        if (byte < 0 || byte > 255) _invalidWave();
        result[written + index] = byte;
      }
      _offset += copied;
      written += copied;
    }
    return result;
  }

  Future<void> skip(int count) async {
    var remaining = count;
    while (remaining > 0) {
      final block = remaining < _maxWaveSkipBytes
          ? remaining
          : _maxWaveSkipBytes;
      await readExact(block);
      remaining -= block;
    }
  }

  Future<bool> _moveNext() async {
    final cancellation = _cancellation;
    if (cancellation == null) return _iterator.moveNext();
    if (cancellation.isCancelled) _throwCancelled();
    final result = await Future.any<(bool, bool)>([
      _iterator.moveNext().then((hasNext) => (false, hasNext)),
      cancellation.whenCancelled.then((_) => (true, false)),
    ]);
    if (result.$1) {
      await close();
      _throwCancelled();
    }
    return result.$2;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _iterator.cancel();
  }
}

String _fourCc(Uint8List bytes, int offset) =>
    String.fromCharCodes(bytes.sublist(offset, offset + 4));

int _u16(Uint8List bytes, int offset) =>
    ByteData.sublistView(bytes).getUint16(offset, Endian.little);

int _u32(Uint8List bytes, int offset) =>
    ByteData.sublistView(bytes).getUint32(offset, Endian.little);

Never _invalidWave() => throw const AsrException(
  AsrExceptionCode.invalidAudio,
  'The WAV container has invalid or truncated RIFF/PCM data.',
);

Never _throwCancelled() => throw const AsrException(
  AsrExceptionCode.cancelled,
  'Audio input reading was cancelled.',
);
