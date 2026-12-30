import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../cancellation/cancellation_token.dart';
import '../model/asr_model.dart';

enum PcmEncoding { s16le, f32le }

/// Container and codec pairs accepted for a complete encoded audio input.
enum AudioFormat { wav, mp3, aacM4a, opusOgg, opusWebM, flac }

enum DownloadPhase { downloading, verifying, extracting, installing }

@immutable
final class TranscriptWord {
  const TranscriptWord({
    required this.text,
    required this.start,
    required this.end,
    this.join = false,
  });

  final String text;
  final Duration start;
  final Duration end;
  final bool join;
}

@immutable
final class TranscriptMetrics {
  const TranscriptMetrics({
    required this.audioDuration,
    required this.processingDuration,
    this.inferenceDuration,
    this.elapsedDuration,
    this.realtimeFactor,
    this.speedMultiplier,
  });

  final Duration audioDuration;
  final Duration processingDuration;
  final Duration? inferenceDuration;
  final Duration? elapsedDuration;
  final double? realtimeFactor;
  final double? speedMultiplier;
}

@immutable
final class Transcript {
  Transcript({
    required this.text,
    required Iterable<TranscriptWord> words,
    required this.audioDuration,
    required this.processingDuration,
    required this.hasSpeech,
    this.language,
    this.metrics,
  }) : words = UnmodifiableListView(List.of(words));

  final String text;
  final UnmodifiableListView<TranscriptWord> words;
  final String? language;
  final bool? hasSpeech;
  final Duration audioDuration;
  final Duration processingDuration;
  final TranscriptMetrics? metrics;
}

@immutable
final class EndOfUtterance {
  const EndOfUtterance({required this.at, required this.probability});

  final Duration at;
  final double probability;
}

@immutable
final class TranscriptUpdate {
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

  final String text;
  final String committedText;
  final String partialText;
  final UnmodifiableListView<TranscriptWord> words;
  final String? language;
  final bool isFinal;
  final EndOfUtterance? endOfUtterance;
  final TranscriptMetrics? metrics;
}

@immutable
final class TranscriptionProgress {
  const TranscriptionProgress({
    required this.processedDuration,
    this.totalDuration,
    this.fraction,
    this.processingDuration,
    this.inferenceDuration,
  });

  final Duration processedDuration;
  final Duration? totalDuration;
  final double? fraction;
  final Duration? processingDuration;
  final Duration? inferenceDuration;
}

typedef TranscriptionProgressCallback = void Function(
  TranscriptionProgress progress,
);

typedef TranscriptionWordsCallback = void Function(List<TranscriptWord> words);

@immutable
final class TranscriptionOptions {
  const TranscriptionOptions({
    this.onWords,
    this.onProgress,
    this.cancellation,
    this.context,
    this.paragraphModel,
  });

  /// Receives each non-empty batch of newly available words in source order.
  final TranscriptionWordsCallback? onWords;
  final TranscriptionProgressCallback? onProgress;
  final CancellationToken? cancellation;

  /// Optional raw text sent to TinyASR as a per-operation context bias.
  final String? context;

  /// Optional instance-owned TinyPar model used for final formatting.
  final AsrModel? paragraphModel;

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

@immutable
final class DownloadProgress {
  const DownloadProgress({
    required this.phase,
    required this.downloadedBytes,
    this.totalBytes,
    this.fraction,
  });

  final DownloadPhase phase;
  final int downloadedBytes;
  final int? totalBytes;
  final double? fraction;
}

typedef DownloadProgressCallback = void Function(DownloadProgress progress);

enum ModelCompression { none, gzip }
