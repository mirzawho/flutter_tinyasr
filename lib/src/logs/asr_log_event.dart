import '../errors/asr_exception.dart'
    show AsrDiagnosticData, AsrDiagnosticStage;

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
  bufferOverflow,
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
    this.diagnosticStage,
    this.inputBytes,
    this.limitSamples,
    this.pendingRawBytes,
    this.pendingNormalizedSamples,
    this.inFlightBytes,
    this.inFlightSamples,
    this.inFlightInputSampleEstimate,
    this.acceptedSampleEstimate,
    this.consumedSamples,
    this.queueHighWaterSamples,
    this.interArrival,
    this.inFlightDuration,
    this.completedPushCount,
    this.completedPushTotal,
    this.completedPushMax,
    this.normalizerStepCount,
    this.normalizerStepTotal,
    this.normalizerStepMax,
    this.normalizedSamples,
    this.rejectedSamples,
    this.pauseCount,
    this.resumeCount,
    this.recentChunkBytes,
    this.chunkSizeHistogram,
    this.interArrivalHistogram,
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

  /// Stable originating stage for a bounded overflow diagnostic.
  final AsrDiagnosticStage? diagnosticStage;

  /// Safe numeric queue/input context. These fields never contain user data.
  final int? inputBytes;
  final int? limitSamples;
  final int? pendingRawBytes;

  /// Queue-admission estimate of normalized samples still pending.
  final int? pendingNormalizedSamples;

  /// Raw bytes in the request currently in flight.
  final int? inFlightBytes;

  /// Actual normalized samples in the request currently in flight.
  final int? inFlightSamples;
  final int? inFlightInputSampleEstimate;

  /// Queue-admission estimate accepted so far.
  final int? acceptedSampleEstimate;

  /// Actual normalized samples whose native push completed.
  final int? consumedSamples;

  /// High-water mark of estimated normalized pending samples.
  final int? queueHighWaterSamples;

  /// Interval between recent source chunk arrivals.
  final Duration? interArrival;

  /// In-flight request wall duration, not CPU time.
  final Duration? inFlightDuration;

  /// Completed native push request count, total wall duration, and maximum.
  final int? completedPushCount;
  final Duration? completedPushTotal;
  final Duration? completedPushMax;

  /// Count, total wall duration, and maximum of normalizer iterator steps.
  final int? normalizerStepCount;
  final Duration? normalizerStepTotal;
  final Duration? normalizerStepMax;

  /// Actual samples produced by normalization and admission estimate rejected.
  final int? normalizedSamples;
  final int? rejectedSamples;
  final int? pauseCount;
  final int? resumeCount;
  final List<int>? recentChunkBytes;
  final List<int>? chunkSizeHistogram;
  final List<int>? interArrivalHistogram;

  /// Compatibility helper for constructing a typed event from safe details.
  static AsrLogEvent overflow({
    required DateTime timestamp,
    required AsrLogComponent component,
    required String operationId,
    required String? modelId,
    required String? backend,
    required AsrDiagnosticData data,
  }) => AsrLogEvent(
    timestamp: timestamp,
    level: AsrLogLevel.error,
    component: component,
    eventCode: AsrLogEventCode.bufferOverflow,
    operationId: operationId,
    modelId: modelId,
    backend: backend,
    errorCode: 'bufferOverflow',
    diagnosticStage: data.stage,
    inputBytes: data.inputBytes,
    limitSamples: data.limitSamples,
    pendingRawBytes: data.pendingRawBytes,
    pendingNormalizedSamples: data.pendingNormalizedSamples,
    inFlightBytes: data.inFlightBytes,
    inFlightSamples: data.inFlightSamples,
    inFlightInputSampleEstimate: data.inFlightInputSampleEstimate,
    acceptedSampleEstimate: data.acceptedSampleEstimate,
    consumedSamples: data.consumedSamples,
    queueHighWaterSamples: data.queueHighWaterSamples,
    interArrival: data.interArrival,
    inFlightDuration: data.inFlightDuration,
    completedPushCount: data.completedPushCount,
    completedPushTotal: data.completedPushTotal,
    completedPushMax: data.completedPushMax,
    normalizerStepCount: data.normalizerStepCount,
    normalizerStepTotal: data.normalizerStepTotal,
    normalizerStepMax: data.normalizerStepMax,
    normalizedSamples: data.normalizedSamples,
    rejectedSamples: data.rejectedSamples,
    pauseCount: data.pauseCount,
    resumeCount: data.resumeCount,
    recentChunkBytes: data.recentChunkBytes,
    chunkSizeHistogram: data.chunkSizeHistogram,
    interArrivalHistogram: data.interArrivalHistogram,
  );
}
