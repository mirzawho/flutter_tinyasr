import 'dart:collection';

import 'package:flutter/foundation.dart';

/// Most recent known lifecycle state for a model registration.
enum ModelLifecycleState {
  /// No active transition is known for the model.
  idle,

  /// Runtime loading is in progress.
  loading,

  /// Runtime handle is loaded.
  loaded,

  /// Runtime unloading is in progress.
  unloading,

  /// The latest load transition failed.
  failed,
}

/// Process-wide measurements exposed by the active native adapter.
///
/// Values are nullable when unsupported or not yet sampled. They describe the
/// process, not an exact per-model allocation.
@immutable
final class ProcessMetrics {
  /// Creates a process metrics snapshot.
  const ProcessMetrics({
    this.memoryBytes,
    this.peakMemoryBytes,
    this.cpuTime,
    this.cpuPercent,
  });

  /// Current resident process memory in bytes, when available.
  final int? memoryBytes;

  /// Process high-watermark memory in bytes, when available.
  final int? peakMemoryBytes;

  /// Accumulated process CPU time, when available.
  final Duration? cpuTime;

  /// Process CPU use as a percentage of one logical core, when measurable.
  ///
  /// A fully occupied logical core is 100%; a multithreaded process may exceed
  /// 100%. The initial or invalid sample is null.
  final double? cpuPercent;
}

/// Device and process-headroom values from supported native platform APIs.
@immutable
final class DeviceMetrics {
  /// Creates a device metrics snapshot.
  const DeviceMetrics({
    this.cpuCores,
    this.thermalState,
    this.isLowPowerMode,
    this.availableMemoryBytes,
    this.processMemoryHeadroomBytes,
  });

  /// Logical processor count, when available.
  final int? cpuCores;

  /// Platform thermal state string, when the platform exposes one.
  final String? thermalState;

  /// Whether low-power mode is enabled, or null when unsupported.
  final bool? isLowPowerMode;

  /// Available device memory in bytes, when available.
  final int? availableMemoryBytes;

  /// Available process memory headroom in bytes, when available.
  final int? processMemoryHeadroomBytes;
}

/// Monitoring state and counters for one model registration.
@immutable
final class ModelSnapshot {
  /// Creates a model monitoring snapshot.
  const ModelSnapshot({
    required this.id,
    required this.kind,
    required this.isLoaded,
    required this.isProcessing,
    required this.activeSessions,
    this.state = ModelLifecycleState.idle,
    this.configuredThreads,
    this.loadedAt,
    this.loadDuration,
    this.diskSizeBytes,
    this.totalTranscriptions,
    this.estimatedMemoryBytes,
    this.memoryEstimateBasis,
  });

  /// Redacted or catalog-safe model identifier.
  final String id;

  /// Model kind name.
  final String kind;

  /// Whether the runtime model is loaded.
  final bool isLoaded;

  /// Whether one or more operations currently use the model.
  final bool isProcessing;

  /// Number of active model-use leases.
  final int activeSessions;

  /// Last known lifecycle state.
  final ModelLifecycleState state;

  /// Configured inference thread count, when known.
  final int? configuredThreads;

  /// Time the current loaded instance became resident, when known.
  final DateTime? loadedAt;

  /// Duration of the most recently completed load, when known.
  final Duration? loadDuration;

  /// Installed artifact size in bytes, when known.
  final int? diskSizeBytes;

  /// Successful transcription count associated with this model, when known.
  final int? totalTranscriptions;

  /// Estimated model memory in bytes, when the backend can provide one.
  final int? estimatedMemoryBytes;

  /// Meaning and scope of [estimatedMemoryBytes], when available.
  final String? memoryEstimateBasis;
}

/// Timing and state for one active or recently completed operation.
@immutable
final class OperationSnapshot {
  /// Creates an operation monitoring snapshot.
  const OperationSnapshot({
    required this.id,
    required this.modelId,
    required this.state,
    required this.startedAt,
    this.language,
    this.progress,
    this.audioDuration,
    this.processedAudioDuration,
    this.processingDuration,
    this.elapsedDuration,
    this.inferenceDuration,
    this.realtimeFactor,
  });

  /// Opaque SDK-generated operation identifier.
  final String id;

  /// Safe model identifier associated with this operation.
  final String modelId;

  /// Current lifecycle state name.
  final String state;

  /// Operation start time.
  final DateTime startedAt;

  /// Requested language code, when known.
  final String? language;

  /// Progress from 0 to 1, when the operation reports a bounded total.
  final double? progress;

  /// Audio duration, when known.
  final Duration? audioDuration;

  /// Audio duration processed so far, when known.
  final Duration? processedAudioDuration;

  /// Elapsed processing wall time, when known.
  final Duration? processingDuration;

  /// Elapsed time since operation start, when known.
  final Duration? elapsedDuration;

  /// Engine-reported inference time, when available.
  final Duration? inferenceDuration;

  /// Processed audio duration divided by processing time, when measurable.
  final double? realtimeFactor;
}

/// Bounded, opt-in snapshot of SDK lifecycle and local resource information.
///
/// Process metrics are not per-model measurements. WebAssembly memory is
/// reported separately from native process RSS. Truncation flags indicate
/// when bounded detail lists omit records.
@immutable
final class AsrSnapshot {
  /// Creates a monitoring snapshot.
  AsrSnapshot({
    required this.timestamp,
    required this.sampleInterval,
    required this.process,
    required this.device,
    required Iterable<ModelSnapshot> models,
    required Iterable<OperationSnapshot> activeTranscriptions,
    this.wasmLinearMemoryBytes,
    this.modelsTruncated = false,
    int? activeOperationCount,
    this.operationsTruncated = false,
  }) : models = UnmodifiableListView(List.of(models)),
       activeTranscriptions = UnmodifiableListView(
         List.of(activeTranscriptions),
       ),
       _reportedActiveOperationCount = activeOperationCount;

  /// Time the snapshot was assembled.
  final DateTime timestamp;

  /// Monotonic time since the preceding stream sample; zero for an on-demand
  /// snapshot and the first sample in a stream.
  final Duration sampleInterval;

  /// Process-wide metrics, where supported.
  final ProcessMetrics process;

  /// Device and process-headroom metrics, where supported.
  final DeviceMetrics device;

  /// Known model records, bounded by the registry.
  final UnmodifiableListView<ModelSnapshot> models;

  /// Active operation details, bounded by the registry.
  final UnmodifiableListView<OperationSnapshot> activeTranscriptions;

  /// WebAssembly linear memory in bytes, separate from process RSS.
  final int? wasmLinearMemoryBytes;

  /// Whether model details have been omitted because the registry is bounded.
  final bool modelsTruncated;

  /// Whether operation detail records have been omitted because they are bounded.
  final bool operationsTruncated;

  final int? _reportedActiveOperationCount;

  /// Exact active-operation count when supplied, even if details were capped.
  int get activeOperationCount =>
      _reportedActiveOperationCount ?? activeTranscriptions.length;
}
