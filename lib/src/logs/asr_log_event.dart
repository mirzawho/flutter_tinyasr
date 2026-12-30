import 'package:flutter/foundation.dart';

/// Severity assigned to a local SDK log event.
enum AsrLogLevel {
  /// Detailed diagnostic event.
  debug,

  /// Ordinary lifecycle or operation event.
  info,

  /// Recoverable issue or degraded state.
  warning,

  /// Operation or runtime failure.
  error,
}

/// SDK subsystem that emitted a local diagnostic event.
enum AsrLogComponent {
  /// Runtime availability and identity checks.
  runtime,

  /// Model lookup, installation and lifecycle operations.
  model,

  /// One-shot and live recognition operations.
  transcription,

  /// Language metadata and detection operations.
  language,

  /// SDK instance lifecycle operations.
  lifecycle,

  /// Bounded diagnostic stream behavior.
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

/// A bounded, redacted event emitted by the SDK's local log stream.
///
/// Events contain stable codes and timings. They do not contain audio,
/// transcripts, credentials, caller-provided model IDs, or source paths.
@immutable
final class AsrLogEvent {
  /// Creates a diagnostic event.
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

  /// Time at which the event was recorded.
  final DateTime timestamp;

  /// Event severity.
  final AsrLogLevel level;

  /// SDK component that emitted the event.
  final AsrLogComponent component;

  /// Stable event identifier.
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

  /// Operation duration when this event ends a timed operation.
  final Duration? duration;

  /// Number of events omitted before a `droppedEvents` record, when non-null.
  final int? droppedCount;
}
