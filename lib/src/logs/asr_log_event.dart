import 'package:flutter/foundation.dart';

enum AsrLogLevel { debug, info, warning, error }

enum AsrLogComponent {
  runtime,
  model,
  transcription,
  language,
  lifecycle,
  diagnostics,
}

/// Stable event identifiers. These values never contain operation data.
enum AsrLogEventCode {
  runtimeInfo,
  runtimeInfoCompleted,
  runtimeInfoFailed,
  runtimeStarting,
  runtimeReady,
  runtimeUnavailable,
  modelLoadStarted,
  modelLoaded,
  modelLoadFailed,
  modelDownloadStarted,
  modelDownloaded,
  modelDownloadFailed,
  modelWarmupStarted,
  modelWarmed,
  modelWarmupFailed,
  modelUnloadStarted,
  modelUnloaded,
  modelUnloadFailed,
  modelRemoveStarted,
  modelRemoved,
  modelRemoveFailed,
  taskStarted,
  taskCompleted,
  taskCancelled,
  taskFailed,
  disposeStarted,
  droppedEvents,
}

@immutable
final class AsrLogEvent {
  const AsrLogEvent({
    required this.timestamp,
    required this.level,
    required this.component,
    required this.eventCode,
    this.operationId,
    this.modelId,
    this.backend,
    this.errorCode,
    this.duration,
    this.droppedCount,
  });

  final DateTime timestamp;
  final AsrLogLevel level;
  final AsrLogComponent component;
  final AsrLogEventCode eventCode;

  /// Backwards-friendly stable name for [eventCode].
  String get event => eventCode.name;

  /// Opaque SDK-generated correlation identifier.
  final String? operationId;

  /// Only identifiers from the pinned public model catalog are included.
  final String? modelId;

  /// A fixed backend kind such as `native` or `web`.
  final String? backend;

  /// A stable SDK error code, never an underlying error message.
  final String? errorCode;

  final Duration? duration;
  final int? droppedCount;
}
