import 'package:flutter/foundation.dart';

enum AsrLogLevel { debug, info, warning, error }

@immutable
final class AsrLogEvent {
  const AsrLogEvent({
    required this.timestamp,
    required this.level,
    required this.event,
    this.operationId,
    this.modelId,
    this.backend,
    this.errorCode,
    this.droppedCount,
  });

  final DateTime timestamp;
  final AsrLogLevel level;
  final String event;
  final String? operationId;
  final String? modelId;
  final String? backend;
  final String? errorCode;
  final int? droppedCount;
}
