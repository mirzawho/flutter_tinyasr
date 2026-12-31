import 'dart:typed_data';

import '../errors/asr_exception.dart';
import '../transcribe/transcript.dart';

const int normalizedPcmSampleRate = 16000;
const int maxNormalizedChunkSamples = 32000;
const int maxLiveInputChunkSamples = normalizedPcmSampleRate + 1;
const int maxOversizedLiveInputChunkSamples = normalizedPcmSampleRate * 4 + 1;
const int livePcmOutputBlockSamples = normalizedPcmSampleRate * 320 ~/ 1000;
const int livePcmQueueHighWaterSamples =
    maxNormalizedChunkSamples - maxLiveInputChunkSamples;
const int livePcmQueueLowWaterSamples = normalizedPcmSampleRate ~/ 2;

/// Validated input metadata for the supported raw PCM and RIFF/WAVE formats.
final class PcmInputFormat {
  factory PcmInputFormat({
    required int sampleRate,
    required int channels,
    required PcmEncoding encoding,
  }) {
    if (sampleRate < 8000 || sampleRate > 192000) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'PCM sample rate must be between 8,000 and 192,000 Hz.',
      );
    }
    if (channels < 1 || channels > 8) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'PCM channel count must be between one and eight.',
      );
    }
    return PcmInputFormat._(
      sampleRate: sampleRate,
      channels: channels,
      encoding: encoding,
    );
  }

  const PcmInputFormat._({
    required this.sampleRate,
    required this.channels,
    required this.encoding,
  });

  final int sampleRate;
  final int channels;
  final PcmEncoding encoding;

  int get bytesPerSample => switch (encoding) {
    PcmEncoding.s16le => 2,
    PcmEncoding.f32le => 4,
  };

  int get frameBytes => bytesPerSample * channels;

  Duration durationForFrames(int frameCount) => Duration(
    microseconds: frameCount * Duration.microsecondsPerSecond ~/ sampleRate,
  );
}

/// Incrementally decodes interleaved PCM, downmixes to mono and linearly
/// resamples to 16 kHz. Returned blocks are independent and do not exceed
/// [maxOutputSamples].
final class PcmNormalizer {
  PcmNormalizer(
    this.format, {
    this.maxOutputSamples = maxNormalizedChunkSamples,
  }) : assert(maxOutputSamples > 0),
       assert(maxOutputSamples <= maxNormalizedChunkSamples),
       outputSampleRate = normalizedPcmSampleRate,
       _output = Float32List(maxOutputSamples + 2),
       _historyLimit =
           (format.sampleRate + normalizedPcmSampleRate - 1) ~/
               normalizedPcmSampleRate +
           2;

  final PcmInputFormat format;
  final int outputSampleRate;
  final int maxOutputSamples;
  final Float32List _output;
  final int _historyLimit;
  final List<double> _history = [];
  Uint8List _partialFrame = Uint8List(0);
  int _historyStartIndex = 0;
  int _outputCount = 0;
  int _sourceFrameCount = 0;
  int _outputFrameCount = 0;
  bool _finished = false;

  int get sourceFrameCount => _sourceFrameCount;
  int get outputFrameCount => _outputFrameCount;
  Duration get sourceDuration => format.durationForFrames(_sourceFrameCount);

  /// Adds one byte chunk and yields any complete normalized output blocks.
  Iterable<Float32List> add(Uint8List bytes) sync* {
    if (_finished) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'PCM normalization has already finished.',
      );
    }
    if (bytes.isEmpty) return;

    var offset = 0;
    if (_partialFrame.isNotEmpty) {
      final needed = format.frameBytes - _partialFrame.length;
      final available = bytes.length - offset;
      final copied = available < needed ? available : needed;
      final combined = Uint8List(_partialFrame.length + copied)
        ..setRange(0, _partialFrame.length, _partialFrame)
        ..setRange(
          _partialFrame.length,
          _partialFrame.length + copied,
          bytes,
          0,
        );
      offset += copied;
      if (combined.length < format.frameBytes) {
        _partialFrame = combined;
        return;
      }
      _partialFrame = Uint8List(0);
      _processFrame(ByteData.sublistView(combined), 0);
      while (_outputCount >= maxOutputSamples) {
        yield _takeOutput(maxOutputSamples);
      }
    }

    final remaining = bytes.length - offset;
    final completeLength = remaining - remaining % format.frameBytes;
    if (completeLength > 0) {
      final data = ByteData.view(
        bytes.buffer,
        bytes.offsetInBytes + offset,
        completeLength,
      );
      for (
        var frameOffset = 0;
        frameOffset < completeLength;
        frameOffset += format.frameBytes
      ) {
        _processFrame(data, frameOffset);
        while (_outputCount >= maxOutputSamples) {
          yield _takeOutput(maxOutputSamples);
        }
      }
      offset += completeLength;
    }
    if (offset < bytes.length) {
      _partialFrame = Uint8List.fromList(bytes.sublist(offset));
    }
  }

  /// Finishes once, rejecting incomplete frames and flushing the final sample.
  Iterable<Float32List> finish() sync* {
    if (_finished) return;
    _finished = true;
    if (_partialFrame.isNotEmpty) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'PCM input ended in the middle of an interleaved audio frame.',
      );
    }
    if (_sourceFrameCount == 0) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'PCM input must contain at least one complete audio frame.',
      );
    }

    var expectedOutputCount =
        (_sourceFrameCount * outputSampleRate + format.sampleRate ~/ 2) ~/
        format.sampleRate;
    if (expectedOutputCount == 0) expectedOutputCount = 1;
    while (_outputFrameCount < expectedOutputCount) {
      final positionNumerator = _outputFrameCount * format.sampleRate;
      final leftIndex = positionNumerator ~/ outputSampleRate;
      final fractionNumerator = positionNumerator % outputSampleRate;
      final value = leftIndex >= _sourceFrameCount - 1
          ? _sampleAt(_sourceFrameCount - 1)
          : _interpolate(leftIndex, fractionNumerator);
      _appendOutput(value);
      while (_outputCount >= maxOutputSamples) {
        yield _takeOutput(maxOutputSamples);
      }
    }
    if (_outputCount > 0) yield _takeOutput(_outputCount);
  }

  void _processFrame(ByteData bytes, int offset) {
    var sum = 0.0;
    for (var channel = 0; channel < format.channels; channel++) {
      final sampleOffset = offset + channel * format.bytesPerSample;
      final sample = switch (format.encoding) {
        PcmEncoding.s16le =>
          bytes.getInt16(sampleOffset, Endian.little) / 32768.0,
        PcmEncoding.f32le => bytes.getFloat32(sampleOffset, Endian.little),
      };
      if (!sample.isFinite || sample < -1.0 || sample > 1.0) {
        throw const AsrException(
          AsrExceptionCode.invalidAudio,
          'Float PCM samples must be finite values in [-1, 1].',
        );
      }
      sum += sample;
    }
    final mono = sum / format.channels;
    final sourceIndex = _sourceFrameCount;
    _remember(sourceIndex, mono);
    _sourceFrameCount++;

    final safeOutputCount =
        (_sourceFrameCount * outputSampleRate + format.sampleRate ~/ 2) ~/
        format.sampleRate;
    while (_outputFrameCount < safeOutputCount) {
      final positionNumerator = _outputFrameCount * format.sampleRate;
      final currentPositionNumerator = sourceIndex * outputSampleRate;
      if (positionNumerator > currentPositionNumerator) break;
      final leftIndex = positionNumerator ~/ outputSampleRate;
      final fractionNumerator = positionNumerator % outputSampleRate;
      final value = fractionNumerator == 0
          ? _sampleAt(leftIndex)
          : _interpolate(leftIndex, fractionNumerator);
      _appendOutput(value);
    }
  }

  void _remember(int index, double sample) {
    _history.add(sample);
    if (_history.length > _historyLimit) {
      _history.removeAt(0);
      _historyStartIndex++;
    }
    if (index != _historyStartIndex + _history.length - 1) {
      throw StateError('PCM resampler history lost its input position.');
    }
  }

  double _sampleAt(int index) {
    final offset = index - _historyStartIndex;
    if (offset < 0 || offset >= _history.length) {
      throw StateError('PCM resampler history does not contain sample $index.');
    }
    return _history[offset];
  }

  double _interpolate(int leftIndex, int fractionNumerator) {
    final fraction = fractionNumerator / outputSampleRate;
    final left = _sampleAt(leftIndex);
    final right = _sampleAt(leftIndex + 1);
    return left + (right - left) * fraction;
  }

  void _appendOutput(double value) {
    if (!value.isFinite || value < -1.0 || value > 1.0) {
      throw StateError('Normalized PCM escaped the [-1, 1] range.');
    }
    _output[_outputCount++] = value;
    _outputFrameCount++;
  }

  Float32List _takeOutput(int count) {
    final block = Float32List(count);
    block.setRange(0, count, _output);
    final remaining = _outputCount - count;
    if (remaining > 0) _output.setRange(0, remaining, _output, count);
    _outputCount = remaining;
    return block;
  }
}
