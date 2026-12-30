import 'package:flutter/foundation.dart';

/// Language metadata returned by or validated for a selected model.
@immutable
final class AsrLanguageInfo {
  /// Creates language metadata.
  const AsrLanguageInfo({required this.code, required this.name, this.modelId});

  /// Language code accepted by the selected model.
  final String code;

  /// Display name supplied by the model metadata.
  final String name;

  /// ID of the model that supplied this metadata, when known.
  final String? modelId;
}

/// Result of TinyLID language detection for one audio input.
@immutable
final class LanguageDetection {
  /// Creates a language detection result.
  const LanguageDetection({
    required this.language,
    required this.probability,
    required this.hasSpeech,
  });

  /// Detected language code, or null when the language is undetermined.
  final String? language;

  /// Candidate-relative probability reported for [language], when available.
  /// It is not a calibrated confidence value.
  final double? probability;

  /// Whether the backend detected speech, when it can determine that value.
  final bool? hasSpeech;
}
