import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../cancellation/cancellation_token.dart';
import '../model/asr_model.dart';

/// Sample representation accepted by raw PCM transcription and streaming.
enum PcmEncoding {
  /// Signed 16-bit little-endian PCM.
  s16le,

  /// IEEE 754 float32 little-endian PCM.
  f32le,
}

/// Container and codec pairs accepted for a complete encoded audio input.
enum AudioFormat {
  /// WAV container with a supported PCM encoding.
  wav,

  /// MPEG Audio Layer III.
  mp3,

  /// Audio-only ISO BMFF/M4A containing AAC-LC.
  aacM4a,

  /// Ogg container containing Opus.
  opusOgg,

  /// WebM/Matroska container containing Opus.
  opusWebM,

  /// Free Lossless Audio Codec.
  flac,
}

/// Phase of an explicit catalog or custom-model download.
enum DownloadPhase {
  /// Receiving an artifact from the selected source.
  downloading,

  /// Checking received bytes against the pinned source hash and size.
  verifying,

  /// Expanding a supported compressed artifact.
  extracting,

  /// Committing verified bytes and model metadata to managed storage.
  installing,
}

/// One timed output token from a transcript.
@immutable
final class TranscriptWord {
  /// Creates a transcript word.
  const TranscriptWord({
    required this.text,
    required this.start,
    required this.end,
    this.join = false,
  });

  /// Token text as returned by the runtime.
  final String text;

  /// Start time relative to the source audio.
  final Duration start;

  /// End time relative to the source audio.
  final Duration end;

  /// Whether this token joins directly to the preceding token.
  final bool join;
}

/// Timing measurements returned with a completed or live transcript.
@immutable
final class TranscriptMetrics {
  /// Creates transcript timing measurements.
  const TranscriptMetrics({
    required this.audioDuration,
    required this.processingDuration,
    this.inferenceDuration,
    this.elapsedDuration,
    this.realtimeFactor,
    this.speedMultiplier,
  });

  /// Duration of the source audio.
  final Duration audioDuration;

  /// Wall-clock time spent processing the operation.
  final Duration processingDuration;

  /// Engine-reported inference time, or null when unavailable.
  final Duration? inferenceDuration;

  /// Total measured elapsed time, or null when unavailable.
  final Duration? elapsedDuration;

  /// Audio-duration-to-processing-time ratio, or null when unavailable.
  final double? realtimeFactor;

  /// Audio duration divided by processing time, when available.
  final double? speedMultiplier;
}

/// Completed transcription text, word timings, and nullable measurements.
@immutable
final class Transcript {
  /// Creates a completed transcript.
  Transcript({
    required this.text,
    required Iterable<TranscriptWord> words,
    required this.audioDuration,
    required this.processingDuration,
    required this.hasSpeech,
    this.language,
    this.metrics,
  }) : words = UnmodifiableListView(List.of(words));

  /// Final transcript text.
  final String text;

  /// Timed words in source order.
  final UnmodifiableListView<TranscriptWord> words;

  /// Recognized language code, when returned by the runtime.
  final String? language;

  /// Whether speech was detected, when the runtime can determine it.
  final bool? hasSpeech;

  /// Duration of the source audio.
  final Duration audioDuration;

  /// Wall-clock processing duration.
  final Duration processingDuration;

  /// Additional timing fields, when returned by the backend.
  final TranscriptMetrics? metrics;
}

/// An end-of-utterance observation inside a live session.
@immutable
final class EndOfUtterance {
  /// Creates an end-of-utterance observation.
  const EndOfUtterance({required this.at, required this.probability});

  /// Audio time at which the utterance ended.
  final Duration at;

  /// Backend confidence for the boundary.
  final double probability;
}

/// A complete text snapshot emitted during or after a live recognition session.
@immutable
final class TranscriptUpdate {
  /// Creates a live transcript update.
  TranscriptUpdate({
    required this.text,
    required this.committedText,
    required this.partialText,
    required Iterable<TranscriptWord> words,
    required this.isFinal,
    this.language,
    this.endOfUtterance,
    this.metrics,
  }) : words = UnmodifiableListView(List.of(words));

  /// Current full text snapshot, including committed and partial text.
  final String text;

  /// Text committed by the runtime so far.
  final String committedText;

  /// Current provisional text, which may change in a later update.
  final String partialText;

  /// Timed words currently included in [text].
  final UnmodifiableListView<TranscriptWord> words;

  /// Selected language code, when known.
  final String? language;

  /// Whether this is the one successful session-final update.
  final bool isFinal;

  /// Most recent end-of-utterance observation, when available.
  final EndOfUtterance? endOfUtterance;

  /// Timing measurements, when available.
  final TranscriptMetrics? metrics;
}

/// Progress and nullable measurements for a one-shot transcription.
@immutable
final class TranscriptionProgress {
  /// Creates a transcription progress snapshot.
  const TranscriptionProgress({
    required this.processedDuration,
    this.totalDuration,
    this.fraction,
    this.processingDuration,
    this.inferenceDuration,
  });

  /// Source audio duration processed so far.
  final Duration processedDuration;

  /// Total source duration, or null before it is known.
  final Duration? totalDuration;

  /// Fraction from 0 to 1, or null when a reliable total is unavailable.
  final double? fraction;

  /// Wall-clock processing duration, when available.
  final Duration? processingDuration;

  /// Engine-reported inference duration, when available.
  final Duration? inferenceDuration;
}

/// Callback invoked with one-shot transcription progress.
typedef TranscriptionProgressCallback = void Function(
  TranscriptionProgress progress,
);

/// Callback invoked with newly available words in source order.
typedef TranscriptionWordsCallback = void Function(List<TranscriptWord> words);

/// Optional callbacks, cancellation and per-operation recognition settings.
@immutable
final class TranscriptionOptions {
  /// Creates transcription options.
  const TranscriptionOptions({
    this.onWords,
    this.onProgress,
    this.cancellation,
    this.context,
    this.paragraphModel,
  });

  /// Receives each non-empty batch of newly available words in source order.
  final TranscriptionWordsCallback? onWords;

  /// Receives progress snapshots from a supported one-shot backend.
  final TranscriptionProgressCallback? onProgress;

  /// Cooperative cancellation signal for this operation.
  final CancellationToken? cancellation;

  /// Optional raw text sent to TinyASR as a per-operation context bias.
  final String? context;

  /// Optional instance-owned TinyPar model used for final formatting.
  final AsrModel? paragraphModel;

  /// Copies these options while replacing explicitly supplied recognition settings.
  TranscriptionOptions withRecognitionSettings({
    String? context,
    AsrModel? paragraphModel,
  }) => TranscriptionOptions(
    onWords: onWords,
    onProgress: onProgress,
    cancellation: cancellation,
    context: context ?? this.context,
    paragraphModel: paragraphModel ?? this.paragraphModel,
  );
}

/// Progress for an explicit model download.
@immutable
final class DownloadProgress {
  /// Creates a download progress snapshot.
  const DownloadProgress({
    required this.phase,
    required this.downloadedBytes,
    this.totalBytes,
    this.fraction,
  });

  /// Current download, verification, extraction or installation phase.
  final DownloadPhase phase;

  /// Bytes received in the current artifact transfer.
  final int downloadedBytes;

  /// Expected transfer size, when provided by the source.
  final int? totalBytes;

  /// Fraction from 0 to 1, or null when the total is unknown.
  final double? fraction;
}

/// Callback invoked with explicit model-download progress.
typedef DownloadProgressCallback = void Function(DownloadProgress progress);

/// Compression applied to explicitly supplied model artifacts.
enum ModelCompression {
  /// Artifact source bytes are already in the installed representation.
  none,

  /// Artifact source bytes are gzip-compressed.
  gzip,
}
