import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cross_file/cross_file.dart';
import 'package:cross_file_platform_interface/cross_file_platform_interface.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';

/// Input form used for the measured recognizer and VAD model registration.
enum BenchmarkModelLoadMode { filePath, memoryBytes }

/// Inputs and provenance for one repeatable, caller-provisioned benchmark.
///
/// Model and audio paths stay in the caller. The report stores only their
/// hashes and sizes. [environment] must describe the actual host and toolchain
/// and must not contain device identifiers or private paths.
final class BenchmarkRequest {
  BenchmarkRequest({
    required this.sdkCommit,
    required this.modelRepository,
    required this.modelRevision,
    required this.modelId,
    required this.recognizer,
    required this.vad,
    required this.audio,
    required this.audioLicense,
    required Map<String, Object?> modelSource,
    required Map<String, Object?> runtimeSource,
    required Map<String, Object?> audioFixture,
    required Map<String, String> expectedSha256,
    required Map<String, Object?> environment,
    required this.livePcm,
    required this.fastLivePcm,
    this.modelLoadMode = BenchmarkModelLoadMode.filePath,
    this.language = 'en',
    this.sampleCount = 5,
    this.lifecycleCycles = 5,
    this.longRecordingRepeats = 0,
    this.liveInputChunkInterval = const Duration(milliseconds: 20),
    this.livePcmChunkBytes = 640,
  }) : expectedSha256 = Map.unmodifiable(expectedSha256),
       modelSource = Map.unmodifiable(modelSource),
       runtimeSource = Map.unmodifiable(runtimeSource),
       audioFixture = Map.unmodifiable(audioFixture),
       environment = Map.unmodifiable(environment) {
    if (sampleCount < 1 || sampleCount > 100) {
      throw ArgumentError('Benchmark sample count must be between 1 and 100.');
    }
    if (lifecycleCycles < 1 || lifecycleCycles > 1000) {
      throw ArgumentError(
        'Benchmark lifecycle cycles must be between 1 and 1000.',
      );
    }
    if (longRecordingRepeats < 0 || longRecordingRepeats > 100) {
      throw ArgumentError('Long recording repeats must be between 0 and 100.');
    }
    if (livePcmChunkBytes < 1 || livePcmChunkBytes > 131072) {
      throw ArgumentError('Live PCM chunk bytes must be between 1 and 131072.');
    }
    if (sdkCommit.isEmpty || modelRepository.isEmpty || modelRevision.isEmpty) {
      throw ArgumentError('Benchmark source identities must not be empty.');
    }
  }

  /// Full Flutter TinyASR Git commit under test.
  final String sdkCommit;

  /// Model source repository identifier, without a private URL or path.
  final String modelRepository;

  /// Immutable model source revision.
  final String modelRevision;

  /// Stable, non-private benchmark registration ID.
  final String modelId;

  /// Caller-provisioned recognizer artifact.
  final XFile recognizer;

  /// Caller-provisioned compatible VAD artifact.
  final XFile vad;

  /// Caller-provisioned encoded WAV fixture.
  final XFile audio;

  /// Recorded license expression for the benchmark audio fixture.
  final String audioLicense;

  /// Pinned model source revision, artifact checksums, and license evidence.
  final Map<String, Object?> modelSource;

  /// Pinned runtime source revision, API, source checksums, and local patches.
  final Map<String, Object?> runtimeSource;

  /// Public fixture identity, revision, checksum, attribution, and license.
  final Map<String, Object?> audioFixture;

  /// Expected SHA-256 values keyed by `recognizer`, `vad`, and `audio`.
  final Map<String, String> expectedSha256;

  /// OS, architecture, hardware, and toolchain fields collected by the runner.
  final Map<String, Object?> environment;

  /// Creates a fresh, paced stream of mono s16le PCM at 16 kHz.
  final Stream<Uint8List> Function() livePcm;

  /// Creates the same stream fixture without input pacing.
  final Stream<Uint8List> Function() fastLivePcm;

  /// Whether model-load timing uses selected paths or memory-backed bytes.
  ///
  /// A memory-backed load includes reading both model inputs into memory and
  /// registering them through the same public SDK API.
  final BenchmarkModelLoadMode modelLoadMode;

  /// Explicit language used for each recognition workload.
  final String language;

  /// Repeated one-shot samples for each instrumentation mode.
  final int sampleCount;

  /// Repeated unload and warmup cycles.
  final int lifecycleCycles;

  /// Number of paced fixture repetitions in the optional long live stream.
  /// Zero disables this workload.
  final int longRecordingRepeats;

  /// Pacing interval between live PCM chunks; recorded in the result.
  final Duration liveInputChunkInterval;

  /// Exact source chunk size used by the paced and unpaced live fixtures.
  final int livePcmChunkBytes;
}

/// One measured operation, with unsupported measurements left null.
final class BenchmarkSample {
  const BenchmarkSample({
    required this.iteration,
    required this.elapsedMicros,
    this.audioMicros,
    this.processingMicros,
    this.inferenceMicros,
    this.realtimeFactor,
    this.firstUpdateMicros,
    this.cancelSettleMicros,
    this.errorCode,
    this.diagnosticsEnabled,
    this.diagnosticEventCount,
    this.diagnosticStage,
  });

  /// Zero-based sample index.
  final int iteration;

  /// Monotonic wall time for this named workload.
  final int elapsedMicros;

  /// Audio duration, when a completed operation provides it.
  final int? audioMicros;

  /// Active processing time reported by the backend, when available.
  final int? processingMicros;

  /// Inference time reported by the backend, when available.
  final int? inferenceMicros;

  /// Real-time factor only when the backend provides a valid ratio.
  final double? realtimeFactor;

  /// Monotonic time from live subscription to its first update.
  final int? firstUpdateMicros;

  /// Time from cancellation request until owned stream work settled.
  final int? cancelSettleMicros;

  /// Stable SDK error code for one deliberately failed workload, when any.
  final String? errorCode;

  /// Whether the bounded local diagnostics listener was active for the sample.
  final bool? diagnosticsEnabled;

  /// Count of local overflow diagnostic events observed for the sample.
  final int? diagnosticEventCount;

  /// Stable overflow origin when the sample failed with bufferOverflow.
  final String? diagnosticStage;

  Map<String, Object?> toJson() => {
    'iteration': iteration,
    'elapsedMicros': elapsedMicros,
    'audioMicros': audioMicros,
    'processingMicros': processingMicros,
    'inferenceMicros': inferenceMicros,
    'realtimeFactor': realtimeFactor,
    'firstUpdateMicros': firstUpdateMicros,
    'cancelSettleMicros': cancelSettleMicros,
    'errorCode': errorCode,
    'diagnosticsEnabled': diagnosticsEnabled,
    'diagnosticEventCount': diagnosticEventCount,
    'diagnosticStage': diagnosticStage,
  };
}

/// Raw samples plus a robust descriptive summary for one workload.
final class BenchmarkSeries {
  BenchmarkSeries({
    required this.name,
    required Iterable<BenchmarkSample> samples,
  }) : samples = List.unmodifiable(samples);

  /// Stable workload name.
  final String name;

  /// Raw per-iteration observations in execution order.
  final List<BenchmarkSample> samples;

  Map<String, Object?> toJson() {
    final sorted = samples.map((sample) => sample.elapsedMicros).toList()
      ..sort();
    return {
      'name': name,
      'samples': samples.map((sample) => sample.toJson()).toList(),
      'summary': {
        'count': sorted.length,
        'minMicros': sorted.isEmpty ? null : sorted.first,
        'medianMicros': _median(sorted),
        'p95Micros': _percentile(sorted, 0.95),
        'maxMicros': sorted.isEmpty ? null : sorted.last,
      },
    };
  }
}

/// A versioned machine-readable benchmark run.
final class BenchmarkReport {
  BenchmarkReport({
    required this.measuredAt,
    required this.configuration,
    required this.provenance,
    required this.environment,
    required this.runtimeBefore,
    required this.runtimeAfterModelLoad,
    required this.runtimeAfter,
    required this.resourcesBefore,
    required this.resourcesAfterModelLoad,
    required this.resourcesAfterLongRecording,
    required this.resourcesAfterFastProducer,
    required this.resourcesAfterCancellation,
    required this.resourcesAfterFailure,
    required this.resourcesAfter,
    required this.resourcesAfterRemoval,
    required Iterable<BenchmarkSeries> series,
  }) : series = List.unmodifiable(series);

  /// UTC time at which this report was assembled.
  final DateTime measuredAt;

  /// Sample counts, input pacing, and comparison conditions.
  final Map<String, Object?> configuration;

  /// SDK, upstream, model, fixture, license, and artifact identities.
  final Map<String, Object?> provenance;

  /// Exact host/runtime details supplied by the runner.
  final Map<String, Object?> environment;

  /// Public runtime state before model warmup.
  final Map<String, Object?> runtimeBefore;

  /// Public runtime state after `model.load` and before explicit warmup.
  final Map<String, Object?> runtimeAfterModelLoad;

  /// Public runtime state after warmup and measured workloads.
  final Map<String, Object?> runtimeAfter;

  /// Process/device measurements before measured workloads.
  final Map<String, Object?> resourcesBefore;

  /// Process/device measurements immediately after model registration.
  final Map<String, Object?> resourcesAfterModelLoad;

  /// Measurements after the optional long stream, or null when it was omitted.
  final Map<String, Object?>? resourcesAfterLongRecording;

  /// Lifecycle state after the unpaced producer completed or overflowed.
  final Map<String, Object?> resourcesAfterFastProducer;

  /// Lifecycle state after the cancellation settlement observation.
  final Map<String, Object?> resourcesAfterCancellation;

  /// Lifecycle state after the deliberately invalid audio request.
  final Map<String, Object?> resourcesAfterFailure;

  /// Process/device measurements after measured workloads.
  final Map<String, Object?> resourcesAfter;

  /// Lifecycle state after explicit unload and removal.
  final Map<String, Object?> resourcesAfterRemoval;

  /// Named workload observations.
  final List<BenchmarkSeries> series;

  Map<String, Object?> toJson() => {
    'schemaVersion': 2,
    'measuredAt': measuredAt.toUtc().toIso8601String(),
    'configuration': configuration,
    'provenance': provenance,
    'environment': environment,
    'runtime': {
      'before': runtimeBefore,
      'afterModelLoad': runtimeAfterModelLoad,
      'after': runtimeAfter,
    },
    'resources': {
      'before': resourcesBefore,
      'afterModelLoad': resourcesAfterModelLoad,
      'afterLongRecording': resourcesAfterLongRecording,
      'afterFastProducer': resourcesAfterFastProducer,
      'afterCancellation': resourcesAfterCancellation,
      'afterFailure': resourcesAfterFailure,
      'afterLifecycleCycles': resourcesAfter,
      'afterRemoval': resourcesAfterRemoval,
    },
    'series': series.map((item) => item.toJson()).toList(),
    'instrumentationOverhead': _overheadComparisons(series),
  };
}

/// Runs identical file workloads with no monitor, the default monitor, and a
/// log listener, plus live latency, cancellation, and lifecycle observations.
final class BenchmarkHarness {
  const BenchmarkHarness();

  /// Runs one complete local-inference benchmark and disposes its SDK instance.
  Future<BenchmarkReport> run(BenchmarkRequest request) async {
    final inputHashes = await _verifiedInputHashes(request);
    final config = request;
    final series = <BenchmarkSeries>[];
    final constructionWatch = Stopwatch()..start();
    final asr = FlutterASR();
    series.add(
      BenchmarkSeries(
        name: 'runtime.instanceConstruction',
        samples: [
          BenchmarkSample(
            iteration: 0,
            elapsedMicros: constructionWatch.elapsedMicroseconds,
          ),
        ],
      ),
    );
    AsrModel? model;
    try {
      Future<List<BenchmarkSample>> measuredFileSamples(
        String probeName,
      ) async {
        final probe = _EventLoopProbe()..start();
        try {
          return await _fileSamples(asr, model!, config);
        } finally {
          series.add(probe.stop(probeName));
        }
      }

      final runtimeBefore = _runtimeJson(await asr.runtime.info());
      final resourcesBefore = _snapshotJson(await asr.monitor.snapshot());

      final registrationWatch = Stopwatch()..start();
      var recognizer = config.recognizer;
      var vad = config.vad;
      _BenchmarkMemoryXFile? memoryRecognizer;
      _BenchmarkMemoryXFile? memoryVad;
      try {
        if (config.modelLoadMode == BenchmarkModelLoadMode.memoryBytes) {
          memoryRecognizer = _BenchmarkMemoryXFile(
            await config.recognizer.readAsBytes(),
            name: await config.recognizer.name() ?? 'recognizer',
          );
          recognizer = memoryRecognizer;
          memoryVad = _BenchmarkMemoryXFile(
            await config.vad.readAsBytes(),
            name: await config.vad.name() ?? 'vad',
          );
          vad = memoryVad;
        }
        model = await asr.model.load(recognizer, vad: vad, id: config.modelId);
      } finally {
        await memoryRecognizer?.dispose();
        await memoryVad?.dispose();
      }
      final runtimeAfterModelLoad = _runtimeJson(await asr.runtime.info());
      final resourcesAfterModelLoad = _snapshotJson(
        await asr.monitor.snapshot(),
      );
      series.add(
        BenchmarkSeries(
          name: 'model.loadAndInitialize',
          samples: [
            BenchmarkSample(
              iteration: 0,
              elapsedMicros: registrationWatch.elapsedMicroseconds,
            ),
          ],
        ),
      );

      final warmupWatch = Stopwatch()..start();
      await asr.model.warmup(model);
      series.add(
        BenchmarkSeries(
          name: 'model.explicitWarmupAfterLoad',
          samples: [
            BenchmarkSample(
              iteration: 0,
              elapsedMicros: warmupWatch.elapsedMicroseconds,
            ),
          ],
        ),
      );

      final unmonitoredFileSamples = await measuredFileSamples(
        'runtime.eventLoopSchedulingLag.monitoringOff',
      );
      series.add(
        BenchmarkSeries(
          name: 'file.transcription.monitoringOff',
          samples: unmonitoredFileSamples,
        ),
      );

      var monitorSnapshotCount = 0;
      Map<String, Object?>? firstMonitorSnapshot;
      Map<String, Object?>? lastMonitorSnapshot;
      final firstMonitorSample = Completer<void>();
      final monitorSubscription = asr.monitor.stream().listen((snapshot) {
        final json = _snapshotJson(snapshot);
        monitorSnapshotCount++;
        firstMonitorSnapshot ??= json;
        lastMonitorSnapshot = json;
        if (!firstMonitorSample.isCompleted) firstMonitorSample.complete();
      });
      await firstMonitorSample.future.timeout(const Duration(seconds: 10));
      late final List<BenchmarkSample> monitoredFileSamples;
      try {
        monitoredFileSamples = await measuredFileSamples(
          'runtime.eventLoopSchedulingLag.monitoringDefaultInterval',
        );
      } finally {
        await monitorSubscription.cancel();
      }
      series.add(
        BenchmarkSeries(
          name: 'file.transcription.monitoringDefaultInterval',
          samples: monitoredFileSamples,
        ),
      );

      var logEventCount = 0;
      final logSubscription = asr.logs.stream().listen((_) => logEventCount++);
      late final List<BenchmarkSample> loggedFileSamples;
      try {
        loggedFileSamples = await measuredFileSamples(
          'runtime.eventLoopSchedulingLag.loggingListener',
        );
      } finally {
        await logSubscription.cancel();
      }
      series.add(
        BenchmarkSeries(
          name: 'file.transcription.loggingListener',
          samples: loggedFileSamples,
        ),
      );

      final liveSamples = <BenchmarkSample>[];
      for (var iteration = 0; iteration < config.sampleCount; iteration++) {
        final liveWatch = Stopwatch()..start();
        int? firstUpdateMicros;
        TranscriptUpdate? finalUpdate;
        await for (final update in asr.transcribe.stream(
          config.livePcm(),
          model: model,
          language: config.language,
        )) {
          firstUpdateMicros ??= liveWatch.elapsedMicroseconds;
          if (update.isFinal) finalUpdate = update;
        }
        final completedUpdate = finalUpdate;
        if (firstUpdateMicros == null || completedUpdate == null) {
          throw StateError(
            'Live benchmark ended without a final transcript update.',
          );
        }
        liveSamples.add(
          BenchmarkSample(
            iteration: iteration,
            elapsedMicros: liveWatch.elapsedMicroseconds,
            audioMicros: completedUpdate.metrics?.audioDuration.inMicroseconds,
            processingMicros:
                completedUpdate.metrics?.processingDuration.inMicroseconds,
            inferenceMicros:
                completedUpdate.metrics?.inferenceDuration?.inMicroseconds,
            realtimeFactor: completedUpdate.metrics?.realtimeFactor,
            firstUpdateMicros: firstUpdateMicros,
          ),
        );
      }
      series.add(
        BenchmarkSeries(
          name: 'live.firstUpdateAndFinalization',
          samples: liveSamples,
        ),
      );

      Map<String, Object?>? resourcesAfterLongRecording;
      if (config.longRecordingRepeats > 0) {
        final longRecordingWatch = Stopwatch()..start();
        int? longFirstUpdateMicros;
        TranscriptUpdate? longFinalUpdate;
        await for (final update in asr.transcribe.stream(
          _repeatPacedPcm(config),
          model: model,
          language: config.language,
        )) {
          longFirstUpdateMicros ??= longRecordingWatch.elapsedMicroseconds;
          if (update.isFinal) longFinalUpdate = update;
        }
        final finalUpdate = longFinalUpdate;
        if (longFirstUpdateMicros == null || finalUpdate == null) {
          throw StateError(
            'Long-recording benchmark ended without a final update.',
          );
        }
        series.add(
          BenchmarkSeries(
            name: 'live.longRecording',
            samples: [
              BenchmarkSample(
                iteration: 0,
                elapsedMicros: longRecordingWatch.elapsedMicroseconds,
                audioMicros: finalUpdate.metrics?.audioDuration.inMicroseconds,
                processingMicros:
                    finalUpdate.metrics?.processingDuration.inMicroseconds,
                inferenceMicros:
                    finalUpdate.metrics?.inferenceDuration?.inMicroseconds,
                realtimeFactor: finalUpdate.metrics?.realtimeFactor,
                firstUpdateMicros: longFirstUpdateMicros,
              ),
            ],
          ),
        );
        resourcesAfterLongRecording = _snapshotJson(
          await asr.monitor.snapshot(),
        );
      }

      final fastLiveSamples = <BenchmarkSample>[];
      Map<String, Object?>? resourcesAfterFastProducer;
      for (var iteration = 0; iteration < config.sampleCount; iteration++) {
        final fastLiveWatch = Stopwatch()..start();
        int? fastFirstUpdateMicros;
        TranscriptUpdate? fastFinalUpdate;
        String? fastLiveErrorCode;
        try {
          await for (final update in asr.transcribe.stream(
            config.fastLivePcm(),
            model: model,
            language: config.language,
          )) {
            fastFirstUpdateMicros ??= fastLiveWatch.elapsedMicroseconds;
            if (update.isFinal) fastFinalUpdate = update;
          }
        } on AsrException catch (error) {
          if (error.code != AsrExceptionCode.bufferOverflow) rethrow;
          fastLiveErrorCode = error.code.name;
        }
        final completedFastUpdate = fastFinalUpdate;
        if (fastLiveErrorCode == null &&
            (completedFastUpdate == null || fastFirstUpdateMicros == null)) {
          throw StateError('Fast live benchmark ended without a final update.');
        }
        fastLiveSamples.add(
          BenchmarkSample(
            iteration: iteration,
            elapsedMicros: fastLiveWatch.elapsedMicroseconds,
            audioMicros:
                completedFastUpdate?.metrics?.audioDuration.inMicroseconds,
            processingMicros:
                completedFastUpdate?.metrics?.processingDuration.inMicroseconds,
            inferenceMicros:
                completedFastUpdate?.metrics?.inferenceDuration?.inMicroseconds,
            realtimeFactor: completedFastUpdate?.metrics?.realtimeFactor,
            firstUpdateMicros: fastFirstUpdateMicros,
            errorCode: fastLiveErrorCode,
          ),
        );
        resourcesAfterFastProducer = _snapshotJson(
          await asr.monitor.snapshot(),
        );
      }
      series.add(
        BenchmarkSeries(
          name: 'live.fastProducerRecognition',
          samples: fastLiveSamples,
        ),
      );

      final cancellationSamples = <BenchmarkSample>[];
      for (var iteration = 0; iteration < config.lifecycleCycles; iteration++) {
        final cancelSubscription = asr.transcribe
            .stream(config.livePcm(), model: model, language: config.language)
            .listen((_) {});
        await Future<void>.delayed(config.liveInputChunkInterval * 2);
        final activeBeforeCancellation = await asr.monitor.snapshot();
        if (activeBeforeCancellation.activeOperationCount < 1) {
          await cancelSubscription.cancel();
          throw StateError(
            'Cancellation workload did not reach an active operation.',
          );
        }
        final cancelWatch = Stopwatch()..start();
        await cancelSubscription.cancel();
        cancellationSamples.add(
          BenchmarkSample(
            iteration: iteration,
            elapsedMicros: cancelWatch.elapsedMicroseconds,
            cancelSettleMicros: cancelWatch.elapsedMicroseconds,
          ),
        );
      }
      series.add(
        BenchmarkSeries(
          name: 'live.cancellationSettlement',
          samples: cancellationSamples,
        ),
      );
      final diagnosticComparisonCount = config.sampleCount.clamp(1, 5);
      final diagnosticsDisabledSamples = <BenchmarkSample>[];
      final diagnosticsEnabledSamples = <BenchmarkSample>[];
      for (
        var iteration = 0;
        iteration < diagnosticComparisonCount;
        iteration++
      ) {
        diagnosticsDisabledSamples.add(
          await _liveDiagnosticSample(
            asr,
            model,
            config,
            iteration: iteration,
            diagnosticsEnabled: false,
          ),
        );
        diagnosticsEnabledSamples.add(
          await _liveDiagnosticSample(
            asr,
            model,
            config,
            iteration: iteration,
            diagnosticsEnabled: true,
          ),
        );
      }
      series
        ..add(
          BenchmarkSeries(
            name: 'live.diagnosticsDisabled',
            samples: diagnosticsDisabledSamples,
          ),
        )
        ..add(
          BenchmarkSeries(
            name: 'live.diagnosticsEnabled',
            samples: diagnosticsEnabledSamples,
          ),
        );
      final resourcesAfterCancellation = _snapshotJson(
        await asr.monitor.snapshot(),
      );

      final malformedAudioWatch = Stopwatch()..start();
      String? malformedAudioCode;
      try {
        await asr.transcribe.fromBytes(
          Uint8List(4),
          model: model,
          language: config.language,
          format: AudioFormat.wav,
        );
      } on AsrException catch (error) {
        if (error.code != AsrExceptionCode.invalidAudio) rethrow;
        malformedAudioCode = error.code.name;
      }
      if (malformedAudioCode == null) {
        throw StateError('Malformed benchmark audio was not rejected.');
      }
      series.add(
        BenchmarkSeries(
          name: 'error.malformedAudio',
          samples: [
            BenchmarkSample(
              iteration: 0,
              elapsedMicros: malformedAudioWatch.elapsedMicroseconds,
              errorCode: malformedAudioCode,
            ),
          ],
        ),
      );
      final resourcesAfterFailure = _snapshotJson(await asr.monitor.snapshot());

      final lifecycleSamples = <BenchmarkSample>[];
      for (var cycle = 0; cycle < config.lifecycleCycles; cycle++) {
        final cycleWatch = Stopwatch()..start();
        await asr.model.unload(model);
        await asr.model.warmup(model);
        lifecycleSamples.add(
          BenchmarkSample(
            iteration: cycle,
            elapsedMicros: cycleWatch.elapsedMicroseconds,
          ),
        );
      }
      series.add(
        BenchmarkSeries(name: 'model.unloadReload', samples: lifecycleSamples),
      );

      final resourcesAfter = _snapshotJson(await asr.monitor.snapshot());
      final runtimeAfter = _runtimeJson(await asr.runtime.info());
      await asr.model.unload(model);
      final removeWatch = Stopwatch()..start();
      await asr.model.remove(model.id);
      final resourcesAfterRemoval = _snapshotJson(await asr.monitor.snapshot());
      series.add(
        BenchmarkSeries(
          name: 'model.removeRegistration',
          samples: [
            BenchmarkSample(
              iteration: 0,
              elapsedMicros: removeWatch.elapsedMicroseconds,
            ),
          ],
        ),
      );
      final disposeWatch = Stopwatch()..start();
      await asr.dispose();
      series.add(
        BenchmarkSeries(
          name: 'runtime.dispose',
          samples: [
            BenchmarkSample(
              iteration: 0,
              elapsedMicros: disposeWatch.elapsedMicroseconds,
            ),
          ],
        ),
      );

      return BenchmarkReport(
        measuredAt: DateTime.now().toUtc(),
        configuration: {
          'sampleCount': config.sampleCount,
          'lifecycleCycles': config.lifecycleCycles,
          'modelLoadMode': config.modelLoadMode.name,
          'longRecordingRepeats': config.longRecordingRepeats,
          'livePcmChunkBytes': config.livePcmChunkBytes,
          'livePcmSampleRate': 16000,
          'livePcmChannels': 1,
          'livePcmEncoding': 's16le',
          'diagnosticsComparisonSamplesPerMode': diagnosticComparisonCount,
          'initialWarmupRuns': 1,
          'modelLoadIncludesRuntimeStartup':
              runtimeBefore['state'] == 'notInitialized' &&
              runtimeAfterModelLoad['state'] == 'available',
          'initialWarmupIncludesRuntimeStartup':
              runtimeAfterModelLoad['state'] != 'available',
          'recognitionSamplesUseWarmModel': true,
          'language': config.language,
          'liveInputChunkIntervalRequestedMicros':
              config.liveInputChunkInterval.inMicroseconds,
          'monitorIntervalMicros': const Duration(seconds: 1).inMicroseconds,
          'eventLoopProbe': {
            'method': 'periodic Timer deadline drift on caller isolate',
            'intervalMicros': _EventLoopProbe.interval.inMicroseconds,
            'maxSamples': _EventLoopProbe.maxSamples,
            'scope':
                'Dart isolate scheduling; does not measure rendered frame time',
          },
          'fileWorkload':
              'same verified WAV, model handle, and explicit language',
          'fastLiveProducer': 'same PCM fixture from an unpaced iterable; bufferOverflow is an expected bounded outcome',
          'longRecording': config.longRecordingRepeats == 0
              ? null
              : 'same paced PCM fixture repeated ${config.longRecordingRepeats} times in one live session',
          'memoryMetricsScope':
              'process and runtime-wide fields; never per-model allocation',
        },
        provenance: {
          'sdkCommit': config.sdkCommit,
          'engineRevision': runtimeAfter['engineRevision'],
          'apiVersion': runtimeAfter['apiVersion'],
          'expectedApiVersion': runtimeAfter['pinnedApiVersion'],
          'modelRepository': config.modelRepository,
          'modelRevision': config.modelRevision,
          'modelSource': config.modelSource,
          'modelIdentity': 'benchmarkModel',
          'runtimeSource': config.runtimeSource,
          'audioFixture': config.audioFixture,
          'audioDurationMicros': _audioDuration(series),
          'artifacts': inputHashes,
          'audioLicense': config.audioLicense,
        },
        environment: {
          ...config.environment,
          'platform': runtimeAfter['platform'],
          'backend': runtimeAfter['backend'],
          'buildMode': _buildMode,
          'effectiveThreads': runtimeAfter['effectiveThreads'],
        },
        runtimeBefore: runtimeBefore,
        runtimeAfterModelLoad: runtimeAfterModelLoad,
        runtimeAfter: runtimeAfter,
        resourcesBefore: resourcesBefore,
        resourcesAfterModelLoad: resourcesAfterModelLoad,
        resourcesAfterLongRecording: resourcesAfterLongRecording,
        resourcesAfterFastProducer:
            resourcesAfterFastProducer ??
            _snapshotJson(await asr.monitor.snapshot()),
        resourcesAfterCancellation: resourcesAfterCancellation,
        resourcesAfterFailure: resourcesAfterFailure,
        resourcesAfter: {
          ...resourcesAfter,
          'monitorSnapshotCount': monitorSnapshotCount,
          'firstMonitorSnapshot': firstMonitorSnapshot,
          'lastMonitorSnapshot': lastMonitorSnapshot,
          'logEventCount': logEventCount,
        },
        resourcesAfterRemoval: resourcesAfterRemoval,
        series: series,
      );
    } finally {
      if (model != null) {
        try {
          await asr.model.unload(model);
        } on Object {
          // Preserve the original benchmark failure while still disposing.
        }
        try {
          await asr.model.remove(model.id);
        } on Object {
          // Dispose below still settles the worker and owned handles.
        }
      }
      await asr.dispose();
    }
  }

  Future<List<BenchmarkSample>> _fileSamples(
    FlutterASR asr,
    AsrModel model,
    BenchmarkRequest request,
  ) async {
    final samples = <BenchmarkSample>[];
    for (var iteration = 0; iteration < request.sampleCount; iteration++) {
      final watch = Stopwatch()..start();
      final transcript = await asr.transcribe.fromFile(
        request.audio,
        model: model,
        language: request.language,
      );
      final metrics = transcript.metrics;
      samples.add(
        BenchmarkSample(
          iteration: iteration,
          elapsedMicros: watch.elapsedMicroseconds,
          audioMicros: transcript.audioDuration.inMicroseconds,
          processingMicros: transcript.processingDuration.inMicroseconds,
          inferenceMicros: metrics?.inferenceDuration?.inMicroseconds,
          realtimeFactor: metrics?.realtimeFactor,
        ),
      );
    }
    return samples;
  }
}

/// Keeps the byte-backed model-load measurement available after cross_file
/// removed its public `XFile.fromData` constructor. This adapter implements
/// the same public XFile read contract without staging inputs to disk first.
final class _BenchmarkMemoryXFile extends XFile {
  // XFile has no public memory-backed constructor in cross_file 0.4.x.
  _BenchmarkMemoryXFile(Uint8List bytes, {required String name})
    // ignore: invalid_use_of_internal_member
    : super(_BenchmarkMemoryPlatformFile(bytes, name));
}

final class _BenchmarkMemoryPlatformFile extends PlatformXFile {
  _BenchmarkMemoryPlatformFile(Uint8List bytes, this._name)
    : super(
        PlatformXFileCreationParams(
          uri: 'benchmark-memory://${identityHashCode(bytes)}',
        ),
      ) {
    _bytes = bytes;
  }

  Uint8List? _bytes;
  final String _name;

  @override
  Future<bool> exists() async => _bytes != null;

  @override
  Future<DateTime?> lastModified() async => null;

  @override
  Future<int?> length() async => _bytes?.length;

  @override
  Future<String?> name() async => _name;

  @override
  Stream<Uint8List> openRead([int? start, int? end]) async* {
    final bytes = _requireBytes();
    final first = start ?? 0;
    final last = end ?? bytes.length;
    yield Uint8List.sublistView(bytes, first, last);
  }

  @override
  Future<Uint8List> readAsBytes() async => Uint8List.fromList(_requireBytes());

  @override
  Future<String> readAsString({Encoding encoding = utf8}) async =>
      encoding.decode(_requireBytes());

  @override
  Future<void> dispose() async {
    _bytes = null;
  }

  Uint8List _requireBytes() =>
      _bytes ?? (throw StateError('The benchmark memory XFile was disposed.'));
}

Stream<Uint8List> _repeatPacedPcm(BenchmarkRequest request) async* {
  for (
    var repetition = 0;
    repetition < request.longRecordingRepeats;
    repetition++
  ) {
    yield* request.livePcm();
  }
}

Future<BenchmarkSample> _liveDiagnosticSample(
  FlutterASR asr,
  AsrModel model,
  BenchmarkRequest config, {
  required int iteration,
  required bool diagnosticsEnabled,
}) async {
  var diagnosticEventCount = 0;
  final logSubscription = diagnosticsEnabled
      ? asr.logs.stream().listen((event) {
          if (event.eventCode == AsrLogEventCode.bufferOverflow) {
            diagnosticEventCount++;
          }
        })
      : null;
  final watch = Stopwatch()..start();
  int? firstUpdateMicros;
  TranscriptUpdate? finalUpdate;
  AsrException? failure;
  try {
    await for (final update in asr.transcribe.stream(
      config.livePcm(),
      model: model,
      language: config.language,
    )) {
      firstUpdateMicros ??= watch.elapsedMicroseconds;
      if (update.isFinal) finalUpdate = update;
    }
  } on AsrException catch (error) {
    if (error.code != AsrExceptionCode.bufferOverflow) rethrow;
    failure = error;
  } finally {
    await logSubscription?.cancel();
  }
  final completed = finalUpdate;
  if (failure == null && (completed == null || firstUpdateMicros == null)) {
    throw StateError(
      'Diagnostic comparison stream ended without a final update.',
    );
  }
  return BenchmarkSample(
    iteration: iteration,
    elapsedMicros: watch.elapsedMicroseconds,
    audioMicros: completed?.metrics?.audioDuration.inMicroseconds,
    processingMicros: completed?.metrics?.processingDuration.inMicroseconds,
    inferenceMicros: completed?.metrics?.inferenceDuration?.inMicroseconds,
    realtimeFactor: completed?.metrics?.realtimeFactor,
    firstUpdateMicros: firstUpdateMicros,
    errorCode: failure?.code.name,
    diagnosticsEnabled: diagnosticsEnabled,
    diagnosticEventCount: diagnosticEventCount,
    diagnosticStage: failure?.diagnostic?.stage.name,
  );
}

Future<Map<String, Object?>> _verifiedInputHashes(
  BenchmarkRequest request,
) async {
  final inputs = <String, XFile>{
    'recognizer': request.recognizer,
    'vad': request.vad,
    'audio': request.audio,
  };
  final hashes = <String, Object?>{};
  for (final entry in inputs.entries) {
    final digestSink = _DigestSink();
    final hashSink = sha256.startChunkedConversion(digestSink);
    var size = 0;
    await for (final chunk in entry.value.openRead()) {
      hashSink.add(chunk);
      size += chunk.length;
    }
    hashSink.close();
    final digest = digestSink.value?.toString();
    if (digest == null || digest != request.expectedSha256[entry.key]) {
      throw StateError(
        'Benchmark ${entry.key} SHA-256 does not match its pin.',
      );
    }
    hashes[entry.key] = {'sha256': digest, 'sizeBytes': size};
  }
  return hashes;
}

final class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest value) => this.value = value;

  @override
  void close() {}
}

Map<String, Object?> _runtimeJson(RuntimeInfo info) => {
  'platform': info.platform.name,
  'backend': info.backend.name,
  'state': info.state.name,
  'runtimeAvailable': info.runtimeAvailable,
  'engineRevision': info.engineRevision,
  'pinnedApiVersion': info.pinnedApiVersion,
  'apiVersion': info.apiVersion,
  'runtimeVersion': info.runtimeVersion,
  'selectedArtifact': info.selectedArtifact,
  'effectiveThreads': info.effectiveThreads,
  'reason': info.reason,
};

Map<String, Object?> _snapshotJson(AsrSnapshot snapshot) => {
  'timestamp': snapshot.timestamp.toUtc().toIso8601String(),
  'trackedModelCount': snapshot.models.length,
  'modelsTruncated': snapshot.modelsTruncated,
  'models': [
    for (final model in snapshot.models)
      {
        'kind': model.kind,
        'state': model.state.name,
        'isLoaded': model.isLoaded,
        'isProcessing': model.isProcessing,
        'activeSessions': model.activeSessions,
        'totalTranscriptions': model.totalTranscriptions,
      },
  ],
  'activeOperationCount': snapshot.activeOperationCount,
  'operationsTruncated': snapshot.operationsTruncated,
  'processMemoryBytes': snapshot.process.memoryBytes,
  'peakProcessMemoryBytes': snapshot.process.peakMemoryBytes,
  'processCpuMicros': snapshot.process.cpuTime?.inMicroseconds,
  'processCpuPercent': snapshot.process.cpuPercent,
  'logicalCpuCount': snapshot.device.cpuCores,
  'availableDeviceMemoryBytes': snapshot.device.availableMemoryBytes,
  'processMemoryHeadroomBytes': snapshot.device.processMemoryHeadroomBytes,
  'wasmLinearMemoryBytes': snapshot.wasmLinearMemoryBytes,
};

const String _buildMode = 'flutter-test';

int? _audioDuration(List<BenchmarkSeries> series) {
  for (final item in series) {
    if (item.name == 'file.transcription.monitoringOff' &&
        item.samples.isNotEmpty) {
      return item.samples.first.audioMicros;
    }
  }
  return null;
}

/// Observes caller-isolate scheduling while an inference workload is active.
/// This reports event-loop delay rather than claiming rendered frame time.
final class _EventLoopProbe {
  static const interval = Duration(milliseconds: 16);
  static const maxSamples = 10000;

  final Stopwatch _watch = Stopwatch();
  final List<int> _delays = [];
  Timer? _timer;
  int _nextDeadlineMicros = interval.inMicroseconds;

  void start() {
    _watch.start();
    _timer = Timer.periodic(interval, (_) {
      if (_delays.length >= maxSamples) return;
      final elapsed = _watch.elapsedMicroseconds;
      final delay = (elapsed - _nextDeadlineMicros).clamp(0, 1 << 62).toInt();
      _delays.add(delay);
      _nextDeadlineMicros += interval.inMicroseconds;
    });
  }

  BenchmarkSeries stop(String name) {
    _timer?.cancel();
    _timer = null;
    return BenchmarkSeries(
      name: name,
      samples: [
        for (var index = 0; index < _delays.length; index++)
          BenchmarkSample(iteration: index, elapsedMicros: _delays[index]),
      ],
    );
  }
}

double? _median(List<int> sorted) {
  if (sorted.isEmpty) return null;
  final middle = sorted.length ~/ 2;
  if (sorted.length.isOdd) return sorted[middle].toDouble();
  return (sorted[middle - 1] + sorted[middle]) / 2;
}

int? _percentile(List<int> sorted, double percentile) {
  if (sorted.isEmpty) return null;
  final index = (sorted.length * percentile).ceil() - 1;
  return sorted[index.clamp(0, sorted.length - 1).toInt()];
}

Map<String, Object?> _overheadComparisons(List<BenchmarkSeries> series) {
  Map<String, Object?>? overhead(String instrumentedName) {
    BenchmarkSeries? find(String name) {
      for (final item in series) {
        if (item.name == name) return item;
      }
      return null;
    }

    final baseline = find('file.transcription.monitoringOff');
    final instrumented = find(instrumentedName);
    if (baseline == null || instrumented == null) return null;
    final baselineMedian = _median(
      baseline.samples.map((sample) => sample.elapsedMicros).toList()..sort(),
    );
    final instrumentedMedian = _median(
      instrumented.samples.map((sample) => sample.elapsedMicros).toList()
        ..sort(),
    );
    if (baselineMedian == null ||
        baselineMedian <= 0 ||
        instrumentedMedian == null) {
      return null;
    }
    return {
      'baselineMedianMicros': baselineMedian,
      'instrumentedMedianMicros': instrumentedMedian,
      'absoluteDeltaMicros': instrumentedMedian - baselineMedian,
      'relativePercent':
          ((instrumentedMedian - baselineMedian) / baselineMedian) * 100,
    };
  }

  return {
    'defaultIntervalMonitoring': overhead(
      'file.transcription.monitoringDefaultInterval',
    ),
    'logListener': overhead('file.transcription.loggingListener'),
  };
}
