import 'dart:async';
import 'dart:typed_data';

import '../cancellation/cancellation_token.dart';
import '../errors/asr_exception.dart';
import '../transcribe/transcript.dart';
import 'audio_source.dart';
import 'pcm_normalizer.dart';
import 'path_audio_source_stub.dart'
    if (dart.library.io) 'path_audio_source_io.dart'
    as path_reader;
import 'wav_pcm_reader.dart';

// Keep synchronous decode work short enough to yield between source blocks,
// including when the caller supplies one large byte array or stream event.
const int _maxSourceChunkBytes = 4 * 1024;
const int maxCompressedAudioBytes = 16 * 1024 * 1024;
const int maxCompressedAudioSamples = 16_000 * 60;
const int _maxFormatProbeBytes = 4 * 1024;

typedef EncodedAudioDecoder = Future<Float32List> Function(
  Uint8List encoded, {
  required AudioFormat format,
  CancellationToken? cancellation,
});

/// A single-use, bounded normalized input with original-source timing metadata.
final class NormalizedAudioInput {
  NormalizedAudioInput._({
    required this.sourceFormat,
    required this.sourceDuration,
    required this.samples,
    required Future<void> Function() close,
  }) : _close = close;

  final PcmInputFormat sourceFormat;
  final Duration? sourceDuration;
  final Stream<Float32List> samples;
  final Future<void> Function() _close;
  Future<void>? _closeFuture;

  /// Stops a file reader or the active stream subscription. Safe to repeat.
  Future<void> close() => _closeFuture ??= _close();
}

/// Opens caller-owned audio without changing or retaining its source bytes.
abstract final class AudioInputReader {
  static Future<NormalizedAudioInput> open(
    AudioSource source, {
    CancellationToken? cancellation,
    EncodedAudioDecoder? decodeEncodedAudio,
  }) async {
    if (source is FileAudioSource) {
      return _openDetected(
        source.file.openRead(),
        cancellation: cancellation,
        decodeEncodedAudio: decodeEncodedAudio,
      );
    }
    if (source is PathAudioSource) {
      return _openDetected(
        path_reader.openAudioPath(source.path),
        cancellation: cancellation,
        decodeEncodedAudio: decodeEncodedAudio,
      );
    }
    if (source is EncodedAudioSource) {
      return _openBytes(
        source.bytes,
        formatHint: source.format,
        cancellation: cancellation,
        decodeEncodedAudio: decodeEncodedAudio,
      );
    }
    if (source is PcmAudioSource) {
      final format = PcmInputFormat(
        sampleRate: source.sampleRate,
        channels: source.channels,
        encoding: source.encoding,
      );
      _validateCompletePcm(source.bytes, format);
      return _normalized(
        format,
        Stream<List<int>>.value(source.bytes),
        sourceDuration: format.durationForFrames(
          source.bytes.length ~/ format.frameBytes,
        ),
        cancellation: cancellation,
        closeSource: () async {},
      );
    }
    if (source is PcmStreamAudioSource) {
      final format = PcmInputFormat(
        sampleRate: source.sampleRate,
        channels: source.channels,
        encoding: source.encoding,
      );
      return _normalized(
        format,
        source.chunks,
        sourceDuration: null,
        cancellation: cancellation,
        closeSource: () async {},
      );
    }
    throw const AsrException(
      AsrExceptionCode.unsupportedAudioFormat,
      'This audio source is not supported.',
    );
  }

  static Future<NormalizedAudioInput> _openBytes(
    Uint8List bytes, {
    required AudioFormat? formatHint,
    required CancellationToken? cancellation,
    required EncodedAudioDecoder? decodeEncodedAudio,
  }) async {
    final detected = _detectFormat(bytes);
    _validateFormatHint(formatHint, detected);
    if (detected == AudioFormat.wav) {
      return _openWave(Stream<List<int>>.value(bytes), cancellation);
    }
    if (detected == null) {
      throw const AsrException(
        AsrExceptionCode.unsupportedAudioFormat,
        'The encoded audio container or codec is not supported.',
      );
    }
    return _decodeCompressed(
      bytes,
      format: detected,
      cancellation: cancellation,
      decodeEncodedAudio: decodeEncodedAudio,
    );
  }

  static Future<NormalizedAudioInput> _openDetected(
    Stream<List<int>> source, {
    required CancellationToken? cancellation,
    required EncodedAudioDecoder? decodeEncodedAudio,
  }) async {
    final iterator = StreamIterator<List<int>>(source);
    final cancellations = [if (cancellation != null) cancellation];
    final prefixBuilder = BytesBuilder(copy: false);
    Uint8List? remainder;
    try {
      while (prefixBuilder.length < _maxFormatProbeBytes) {
        _throwIfCancelled(cancellations);
        if (!await _moveNext(iterator, cancellations)) break;
        final chunk = iterator.current;
        if (chunk.isEmpty) continue;
        final probeLength = _maxFormatProbeBytes - prefixBuilder.length;
        if (chunk.length <= probeLength) {
          prefixBuilder.add(chunk);
        } else {
          final bytes = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
          prefixBuilder.add(Uint8List.sublistView(bytes, 0, probeLength));
          remainder = Uint8List.sublistView(bytes, probeLength);
        }
        if (remainder != null) break;
      }

      final prefix = prefixBuilder.takeBytes();
      final detected = _detectFormat(prefix);
      final replayed = _replay(prefix, remainder, iterator);
      if (detected == AudioFormat.wav) {
        return await _openWave(replayed, cancellation);
      }
      if (detected == null) {
        throw const AsrException(
          AsrExceptionCode.unsupportedAudioFormat,
          'The encoded audio container or codec is not supported.',
        );
      }
      final encoded = await _readCompressedBytes(replayed, cancellation);
      return await _decodeCompressed(
        encoded,
        format: detected,
        cancellation: cancellation,
        decodeEncodedAudio: decodeEncodedAudio,
      );
    } on Object {
      await iterator.cancel();
      rethrow;
    }
  }

  static Stream<List<int>> _replay(
    Uint8List prefix,
    Uint8List? remainder,
    StreamIterator<List<int>> iterator,
  ) async* {
    try {
      if (prefix.isNotEmpty) yield prefix;
      if (remainder != null && remainder.isNotEmpty) yield remainder;
      while (await iterator.moveNext()) {
        yield iterator.current;
      }
    } finally {
      await iterator.cancel();
    }
  }

  static Future<Uint8List> _readCompressedBytes(
    Stream<List<int>> source,
    CancellationToken? cancellation,
  ) async {
    final bytes = BytesBuilder(copy: false);
    var length = 0;
    await for (final chunk in _boundedChunks(source, [
      if (cancellation != null) cancellation,
    ])) {
      if (length + chunk.length > maxCompressedAudioBytes) {
        throw AsrException(
          AsrExceptionCode.bufferOverflow,
          'Encoded audio is over the 16 MiB complete-file limit.',
          diagnostic: AsrDiagnosticData(
            stage: AsrDiagnosticStage.encodedInputLimit,
            inputBytes: length + chunk.length,
          ),
        );
      }
      bytes.add(chunk);
      length += chunk.length;
    }
    return bytes.takeBytes();
  }

  static Future<NormalizedAudioInput> _decodeCompressed(
    Uint8List bytes, {
    required AudioFormat format,
    required CancellationToken? cancellation,
    required EncodedAudioDecoder? decodeEncodedAudio,
  }) async {
    if (bytes.isEmpty) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'Encoded audio must contain at least one byte.',
      );
    }
    if (bytes.length > maxCompressedAudioBytes) {
      throw AsrException(
        AsrExceptionCode.bufferOverflow,
        'Encoded audio is over the 16 MiB complete-file limit.',
        diagnostic: AsrDiagnosticData(
          stage: AsrDiagnosticStage.encodedInputLimit,
          inputBytes: bytes.length,
        ),
      );
    }
    _throwIfCancelled([if (cancellation != null) cancellation]);
    final decoder = decodeEncodedAudio;
    if (decoder == null) {
      throw const AsrException(
        AsrExceptionCode.unsupportedAudioFormat,
        'Compressed audio decoding is unavailable on this runtime.',
      );
    }
    final samples = await decoder(
      bytes,
      format: format,
      cancellation: cancellation,
    );
    _throwIfCancelled([if (cancellation != null) cancellation]);
    if (samples.isEmpty) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'The encoded audio decoder returned no samples.',
      );
    }
    if (samples.length > maxCompressedAudioSamples) {
      throw AsrException(
        AsrExceptionCode.bufferOverflow,
        'Decoded audio is over the 60 second complete-file limit.',
        diagnostic: AsrDiagnosticData(
          stage: AsrDiagnosticStage.decodedInputLimit,
          inputBytes: samples.length * 4,
        ),
      );
    }
    for (final sample in samples) {
      if (!sample.isFinite || sample < -1 || sample > 1) {
        throw const AsrException(
          AsrExceptionCode.invalidAudio,
          'The encoded audio decoder returned invalid normalized PCM.',
        );
      }
    }

    final closeToken = CancellationToken();
    final normalizedFormat = PcmInputFormat(
      sampleRate: normalizedPcmSampleRate,
      channels: 1,
      encoding: PcmEncoding.f32le,
    );
    return NormalizedAudioInput._(
      sourceFormat: normalizedFormat,
      sourceDuration: normalizedFormat.durationForFrames(samples.length),
      samples: _decodedChunks(samples, cancellation, closeToken),
      close: () async => closeToken.cancel(),
    );
  }

  static Stream<Float32List> _decodedChunks(
    Float32List samples,
    CancellationToken? cancellation,
    CancellationToken closeToken,
  ) async* {
    for (
      var start = 0;
      start < samples.length;
      start += maxNormalizedChunkSamples
    ) {
      _throwIfCancelled([if (cancellation != null) cancellation, closeToken]);
      final end = (start + maxNormalizedChunkSamples < samples.length)
          ? start + maxNormalizedChunkSamples
          : samples.length;
      yield Float32List.sublistView(samples, start, end);
      await Future<void>.delayed(Duration.zero);
    }
  }

  static Future<NormalizedAudioInput> _openWave(
    Stream<List<int>> source,
    CancellationToken? cancellation,
  ) async {
    final wave = await WavPcmReader.open(source, cancellation: cancellation);
    return _normalized(
      wave.format,
      wave.pcmBytes,
      sourceDuration: wave.duration,
      cancellation: cancellation,
      closeSource: wave.close,
    );
  }

  static NormalizedAudioInput _normalized(
    PcmInputFormat format,
    Stream<List<int>> source, {
    required Duration? sourceDuration,
    required CancellationToken? cancellation,
    required Future<void> Function() closeSource,
  }) {
    final closeToken = CancellationToken();
    return NormalizedAudioInput._(
      sourceFormat: format,
      sourceDuration: sourceDuration,
      samples: _normalize(
        source,
        format,
        cancellation: cancellation,
        closeToken: closeToken,
        closeSource: closeSource,
      ),
      close: () async {
        closeToken.cancel();
        await closeSource();
      },
    );
  }

  static Stream<Float32List> _normalize(
    Stream<List<int>> source,
    PcmInputFormat format, {
    required CancellationToken? cancellation,
    required CancellationToken closeToken,
    required Future<void> Function() closeSource,
  }) async* {
    final normalizer = PcmNormalizer(format);
    try {
      await for (final bytes in _boundedChunks(source, [
        if (cancellation != null) cancellation,
        closeToken,
      ])) {
        for (final output in normalizer.add(bytes)) {
          yield output;
        }
        await Future<void>.delayed(Duration.zero);
      }
      _throwIfCancelled([if (cancellation != null) cancellation, closeToken]);
      for (final output in normalizer.finish()) {
        yield output;
      }
    } finally {
      await closeSource();
    }
  }

  static Stream<Uint8List> _boundedChunks(
    Stream<List<int>> source,
    List<CancellationToken> cancellations,
  ) async* {
    final iterator = StreamIterator<List<int>>(source);
    try {
      while (true) {
        _throwIfCancelled(cancellations);
        final hasNext = await _moveNext(iterator, cancellations);
        if (!hasNext) break;
        final bytes = iterator.current;
        var start = 0;
        while (start < bytes.length) {
          _throwIfCancelled(cancellations);
          final end = start + _maxSourceChunkBytes < bytes.length
              ? start + _maxSourceChunkBytes
              : bytes.length;
          if (bytes is Uint8List) {
            yield Uint8List.sublistView(bytes, start, end);
          } else {
            yield Uint8List.fromList(bytes.sublist(start, end));
          }
          start = end;
        }
      }
    } finally {
      await iterator.cancel();
    }
  }

  static Future<bool> _moveNext(
    StreamIterator<List<int>> iterator,
    List<CancellationToken> cancellations,
  ) async {
    if (cancellations.isEmpty) return iterator.moveNext();
    _throwIfCancelled(cancellations);
    final result = await Future.any<(bool, bool)>([
      iterator.moveNext().then((hasNext) => (false, hasNext)),
      for (final cancellation in cancellations)
        cancellation.whenCancelled.then((_) => (true, false)),
    ]);
    if (result.$1) {
      await iterator.cancel();
      _throwInputCancelled();
    }
    return result.$2;
  }

  static void _validateFormatHint(AudioFormat? hint, AudioFormat? detected) {
    if (hint != null && hint != detected) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'The encoded audio content does not match its format hint.',
      );
    }
  }

  static AudioFormat? _detectFormat(Uint8List bytes) {
    if (bytes.length >= 12 &&
        _matches(bytes, 0, const [0x52, 0x49, 0x46, 0x46]) &&
        _matches(bytes, 8, const [0x57, 0x41, 0x56, 0x45])) {
      return AudioFormat.wav;
    }
    if (_matches(bytes, 0, const [0x66, 0x4c, 0x61, 0x43])) {
      return AudioFormat.flac;
    }
    if (_matches(bytes, 0, const [0x49, 0x44, 0x33]) ||
        (bytes.length >= 2 && bytes[0] == 0xff && (bytes[1] & 0xe0) == 0xe0)) {
      return AudioFormat.mp3;
    }
    if (_matches(bytes, 0, const [0x4f, 0x67, 0x67, 0x53]) &&
        _contains(bytes, const [
          0x4f,
          0x70,
          0x75,
          0x73,
          0x48,
          0x65,
          0x61,
          0x64,
        ])) {
      return AudioFormat.opusOgg;
    }
    if (_matches(bytes, 0, const [0x1a, 0x45, 0xdf, 0xa3]) &&
        _contains(bytes, const [0x41, 0x5f, 0x4f, 0x50, 0x55, 0x53])) {
      return AudioFormat.opusWebM;
    }
    if (bytes.length >= 8 &&
        _matches(bytes, 4, const [0x66, 0x74, 0x79, 0x70])) {
      return AudioFormat.aacM4a;
    }
    return null;
  }

  static bool _matches(Uint8List bytes, int offset, List<int> expected) {
    if (offset < 0 || bytes.length - offset < expected.length) return false;
    for (var index = 0; index < expected.length; index++) {
      if (bytes[offset + index] != expected[index]) return false;
    }
    return true;
  }

  static bool _contains(Uint8List bytes, List<int> sequence) {
    if (sequence.isEmpty || sequence.length > bytes.length) return false;
    for (var offset = 0; offset <= bytes.length - sequence.length; offset++) {
      if (_matches(bytes, offset, sequence)) return true;
    }
    return false;
  }

  static void _validateCompletePcm(Uint8List bytes, PcmInputFormat format) {
    if (bytes.isEmpty || bytes.length % format.frameBytes != 0) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'PCM input must contain complete interleaved audio frames.',
      );
    }
  }
}

void _throwIfCancelled(List<CancellationToken> cancellations) {
  if (cancellations.any((cancellation) => cancellation.isCancelled)) {
    _throwInputCancelled();
  }
}

Never _throwInputCancelled() => throw const AsrException(
  AsrExceptionCode.cancelled,
  'Audio input reading was cancelled.',
);
