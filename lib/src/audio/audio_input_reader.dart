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
  }) async {
    if (source is FileAudioSource) {
      return _openWave(source.file.openRead(), cancellation);
    }
    if (source is PathAudioSource) {
      return _openWave(path_reader.openAudioPath(source.path), cancellation);
    }
    if (source is EncodedAudioSource) {
      if (source.format != null && source.format != AudioFormat.wav) {
        throw const AsrException(
          AsrExceptionCode.unsupportedAudioFormat,
          'Only PCM WAV encoded input is currently supported.',
        );
      }
      return _openWave(Stream<List<int>>.value(source.bytes), cancellation);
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
