import 'dart:collection';

import 'package:flutter/foundation.dart';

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
    this.language,
    this.progress,
    this.audioDuration,
    this.processingDuration,
    this.realtimeFactor,
  });

  final String id;
  final String modelId;
  final String state;
  final String? language;
  final double? progress;
  final Duration? audioDuration;
  final Duration? processingDuration;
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
  }) : models = UnmodifiableListView(List.of(models)),
       activeTranscriptions = UnmodifiableListView(
         List.of(activeTranscriptions),
       );

  final DateTime timestamp;
  final Duration sampleInterval;
  final ProcessMetrics process;
  final DeviceMetrics device;
  final UnmodifiableListView<ModelSnapshot> models;
  final UnmodifiableListView<OperationSnapshot> activeTranscriptions;
  final int? wasmLinearMemoryBytes;
}
