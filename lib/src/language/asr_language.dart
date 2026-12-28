import 'package:flutter/foundation.dart';

@immutable
final class AsrLanguageInfo {
  const AsrLanguageInfo({required this.code, required this.name, this.modelId});

  final String code;
  final String name;
  final String? modelId;
}

@immutable
final class LanguageDetection {
  const LanguageDetection({
    required this.language,
    required this.probability,
    required this.hasSpeech,
  });

  final String? language;
  final double? probability;
  final bool? hasSpeech;
}
