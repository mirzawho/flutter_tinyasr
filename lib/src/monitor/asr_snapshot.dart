import 'dart:collection';

import 'package:flutter/foundation.dart';

enum ModelLifecycleState { idle, loading, loaded, unloading, failed }

@immutable
final class ProcessMetrics {
  const ProcessMetrics({
    this.memoryBytes,
    this.peakMemoryBytes,
    this.cpuTime,
    this.cpuPercent,
  });

  final int? memoryBytes;
  final int? peakMemoryBytes;
  final Duration? cpuTime;
  final double? cpuPercent;
}

@immutable
final class DeviceMetrics {
  const DeviceMetrics({
    this.cpuCores,
    this.thermalState,
    this.isLowPowerMode,
    this.availableMemoryBytes,
    this.processMemoryHeadroomBytes,
  });

  final int? cpuCores;
  final String? thermalState;
  final bool? isLowPowerMode;
  final int? availableMemoryBytes;
  final int? processMemoryHeadroomBytes;
}

@immutable
final class ModelSnapshot {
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

  final String id;
  final String kind;
  final bool isLoaded;
  final bool isProcessing;
  final int activeSessions;
  final ModelLifecycleState state;
  final int? configuredThreads;
  final DateTime? loadedAt;
  final Duration? loadDuration;
  final int? diskSizeBytes;
  final int? totalTranscriptions;
  final int? estimatedMemoryBytes;
  final String? memoryEstimateBasis;
}

@immutable
final class OperationSnapshot {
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

  final String id;
  final String modelId;
  final String state;
  final DateTime startedAt;
  final String? language;
  final double? progress;
  final Duration? audioDuration;
  final Duration? processedAudioDuration;
  final Duration? processingDuration;
  final Duration? elapsedDuration;
  final Duration? inferenceDuration;
  final double? realtimeFactor;
}

@immutable
final class AsrSnapshot {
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

  final DateTime timestamp;
  final Duration sampleInterval;
  final ProcessMetrics process;
  final DeviceMetrics device;
  final UnmodifiableListView<ModelSnapshot> models;
  final UnmodifiableListView<OperationSnapshot> activeTranscriptions;
  final int? wasmLinearMemoryBytes;

  /// Whether model details have been omitted because the registry is bounded.
  final bool modelsTruncated;

  /// Whether operation detail records have been omitted because they are bounded.
  final bool operationsTruncated;

  final int? _reportedActiveOperationCount;

  int get activeOperationCount =>
      _reportedActiveOperationCount ?? activeTranscriptions.length;
}
