import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:crypto/crypto.dart';
import 'package:cross_file/cross_file.dart';
import 'package:cross_file_platform_interface/cross_file_platform_interface.dart';
import 'package:cross_file_web/cross_file_web.dart'
    show WebScopedStorageXFileCreationParams;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';
import 'package:flutter_tinyasr/src/runtime/web/web_runtime_assets.dart';
import 'package:web/web.dart' as web;

const _audioName = 'fleurs_en_test_3529855487992513201.wav';
const _audioSha256 =
    'b15246f0a22a7de701f6a6abd331edc7817ddd8795f3911af5e1c1d51cc77784';
const _audioRevision = '6e1c1eced6e68bb35b1f1d89c56478229201a2f7';
const _audioDatasetRevision = '70bb2e84b976b7e960aa89f1c648e09c59f894dd';
const _recognizerSha256 =
    '35464d05b0f542c898a1194fb7d5abcb99f2743760abcf4dc48934e08a0583c8';
const _vadSha256 =
    'f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31';

void main() {
  runApp(const SizedBox.shrink());
  unawaited(_runBenchmark());
}

Future<void> _runBenchmark() async {
  var stage = 'starting';
  try {
    final backend = const String.fromEnvironment('WEB_SMOKE_BACKEND');
    final sdkCommit = const String.fromEnvironment('WEB_BENCHMARK_SDK_COMMIT');
    final flutterVersion = const String.fromEnvironment(
      'WEB_BENCHMARK_FLUTTER_VERSION',
    );
    final dartVersion = const String.fromEnvironment(
      'WEB_BENCHMARK_DART_VERSION',
    );
    final flutterRevision = const String.fromEnvironment(
      'WEB_BENCHMARK_FLUTTER_REVISION',
    );
    if (backend != 'JavaScript' && backend != 'Dart-Wasm') {
      throw StateError('The browser benchmark backend was not declared.');
    }
    if (sdkCommit.isEmpty) {
      throw StateError('The browser benchmark SDK commit was not declared.');
    }

    final base = Uri.parse(web.document.baseURI);
    final recognizerBytes = await _fetchBytes(
      base.resolve('tinyasr-smoke/recognizer.tzf'),
    );
    final vadBytes = await _fetchBytes(
      base.resolve('tinyasr-smoke/silero_vad.onnx'),
    );
    final wavBytes = await _fetchBytes(
      base.resolve('tinyasr-smoke/$_audioName'),
    );
    _expect(
      _sha256(recognizerBytes) == _recognizerSha256,
      'Recognizer hash mismatch.',
    );
    _expect(_sha256(vadBytes) == _vadSha256, 'VAD hash mismatch.');
    _expect(_sha256(wavBytes) == _audioSha256, 'Audio fixture hash mismatch.');
    final pcmBytes = await _fetchBytes(
      base.resolve('tinyasr-smoke/fleurs_en_f32le.pcm'),
    );
    _expect(
      pcmBytes.isNotEmpty && pcmBytes.lengthInBytes % 4 == 0,
      'Invalid PCM fixture.',
    );

    stage = 'loading runtime assets';
    final assets = await WebRuntimeAssets.load();
    final packageManifest = jsonDecode(
      await rootBundle.loadString(
        'packages/flutter_tinyasr/web/runtime/assets.json',
      ),
    ) as Map<String, Object?>;
    final correspondingSource =
        packageManifest['correspondingSource'] as Map<String, Object?>;
    final upstream = packageManifest['upstream'] as Map<String, Object?>;
    final asr = FlutterASR();
    final input = _webFileFromBytes(wavBytes, _audioName);
    final recognizerFile = _webFileFromBytes(recognizerBytes, 'recognizer.tzf');
    final vadFile = _webFileFromBytes(vadBytes, 'silero_vad.onnx');
    AsrModel? model;
    var modelRemoved = false;
    var modelMayBeLoaded = false;
    try {
      stage = 'reading runtime identity';
      final beforeRuntime = await asr.runtime.info();
      _expect(
        beforeRuntime.state == RuntimeState.notInitialized,
        'Reading browser runtime identity initialized the runtime before model load.',
      );
      final resourcesBefore = await asr.monitor.snapshot();

      final loadWatch = Stopwatch()..start();
      try {
        stage = 'loading memory-backed model';
        model = await asr.model.load(
          recognizerFile.file,
          vad: vadFile.file,
          id: 'browser-benchmark-model',
        );
        modelMayBeLoaded = true;
      } finally {
        try {
          await recognizerFile.file.dispose();
        } finally {
          await vadFile.file.dispose();
        }
      }
      final loadMicros = loadWatch.elapsedMicroseconds;
      stage = 'sampling loaded model';
      final runtimeAfterLoad = await asr.runtime.info();
      final resourcesAfterLoad = await asr.monitor.snapshot(model: model);
      _expect(
        runtimeAfterLoad.runtimeAvailable &&
            runtimeAfterLoad.apiVersion == tinyAsrPinnedApiVersion &&
            runtimeAfterLoad.selectedArtifact == 'tinyasr.wasm',
        'The browser runtime identity did not pass its API check.',
      );
      _expect(
        resourcesAfterLoad.wasmLinearMemoryBytes != null &&
            resourcesAfterLoad.wasmLinearMemoryBytes! > 0 &&
            resourcesAfterLoad.models.single.isLoaded &&
            resourcesAfterLoad.process.memoryBytes == null,
        'Model load or the separate Wasm/process memory fields were incorrect.',
      );

      final warmupWatch = Stopwatch()..start();
      stage = 'warming model';
      await asr.model.warmup(model);
      final warmupMicros = warmupWatch.elapsedMicroseconds;
      final resourcesAfterWarmup = await asr.monitor.snapshot(model: model);

      final probe = _EventLoopProbe()..start();
      late _FileSeries fileOff;
      late _FileSeries fileOn;
      late Map<String, Object?> eventLoop;
      try {
        stage = 'measuring file input with monitoring disabled';
        fileOff = await _measureFileSamples(asr, model, input.file);
        stage = 'measuring file input with monitoring enabled';
        fileOn = await _measureFileSamples(
          asr,
          model,
          input.file,
          monitorInterval: const Duration(seconds: 1),
        );
        _expect(
          fileOn.monitorSamples > 0,
          'Monitoring-on workload did not receive a snapshot.',
        );
      } finally {
        eventLoop = probe.stop();
      }

      stage = 'measuring encoded bytes';
      final bytesWatch = Stopwatch()..start();
      final fromBytes = await asr.transcribe.fromBytes(
        wavBytes,
        model: model,
        language: 'en',
      );
      final fromBytesWallMicros = bytesWatch.elapsedMicroseconds;
      stage = 'measuring raw PCM';
      final pcmWatch = Stopwatch()..start();
      final fromPcm = await asr.transcribe.fromPcm(
        pcmBytes,
        model: model,
        language: 'en',
        sampleRate: 16000,
        channels: 1,
        encoding: PcmEncoding.f32le,
      );
      final fromPcmWallMicros = pcmWatch.elapsedMicroseconds;
      _expect(
        fromBytes.text == fromPcm.text && fromBytes.text.isNotEmpty,
        'Equivalent browser byte and PCM inputs did not match.',
      );

      stage = 'measuring live streaming';
      final liveSamples = <Map<String, Object?>>[];
      final liveWallSamples = <int>[];
      String? liveTranscriptHash;
      for (var sample = 0; sample < 5; sample++) {
        final liveWatch = Stopwatch()..start();
        final live = await asr.transcribe
            .stream(
              _pacedPcmChunks(pcmBytes),
              model: model,
              language: 'en',
              sampleRate: 16000,
              channels: 1,
              encoding: PcmEncoding.f32le,
              lowCpu: true,
            )
            .toList();
        final liveWallMicros = liveWatch.elapsedMicroseconds;
        final finalUpdate = live.where((update) => update.isFinal).single;
        _expect(
          finalUpdate.text.isNotEmpty,
          'Browser live benchmark returned no final text.',
        );
        final currentTranscriptHash = sha256
            .convert(utf8.encode(finalUpdate.text))
            .toString();
        _expect(
          liveTranscriptHash == null ||
              liveTranscriptHash == currentTranscriptHash,
          'Repeated live benchmark transcripts differed.',
        );
        liveTranscriptHash = currentTranscriptHash;
        liveWallSamples.add(liveWallMicros);
        liveSamples.add({
          'wallMicros': liveWallMicros,
          'audioMicros': finalUpdate.metrics?.audioDuration.inMicroseconds,
          'processingMicros':
              finalUpdate.metrics?.processingDuration.inMicroseconds,
          'inferenceMicros':
              finalUpdate.metrics?.inferenceDuration?.inMicroseconds,
          'realtimeFactor': finalUpdate.metrics?.realtimeFactor,
          'updates': live.length,
          'transcriptSha256': currentTranscriptHash,
        });
      }

      final resourcesAfterWorkloads = await asr.monitor.snapshot(model: model);
      _expect(
        resourcesAfterWorkloads.activeOperationCount == 0 &&
            resourcesAfterWorkloads.models.single.activeSessions == 0,
        'Browser benchmark workloads left active SDK state.',
      );
      stage = 'checking cancellation accounting';
      final successfulBeforeCancellation =
          resourcesAfterWorkloads.models.single.totalTranscriptions;
      _expect(
        successfulBeforeCancellation != null,
        'The Web monitoring adapter did not report the successful transcription counter.',
      );
      final cancellation = CancellationToken()..cancel();
      var cancelledAsExpected = false;
      final cancellationWatch = Stopwatch()..start();
      try {
        await asr.transcribe.fromPcm(
          pcmBytes,
          model: model,
          language: 'en',
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.f32le,
          options: TranscriptionOptions(cancellation: cancellation),
        );
      } on AsrException catch (error) {
        if (error.code != AsrExceptionCode.cancelled) rethrow;
        cancelledAsExpected = true;
      }
      final cancellationMicros = cancellationWatch.elapsedMicroseconds;
      _expect(
        cancelledAsExpected,
        'Pre-cancelled browser transcription succeeded.',
      );
      final resourcesAfterCancellation = await asr.monitor.snapshot(
        model: model,
      );
      _expect(
        resourcesAfterCancellation.activeOperationCount == 0 &&
            resourcesAfterCancellation.models.single.activeSessions == 0 &&
            resourcesAfterCancellation.models.single.totalTranscriptions ==
                successfulBeforeCancellation,
        'Cancelled browser work changed success counts or left an active lease.',
      );
      final report = <String, Object?>{
        'schemaVersion': 1,
        'measuredAt': DateTime.now().toUtc().toIso8601String(),
        'sdkCommit': sdkCommit,
        'backend': backend,
        'toolchain': {
          'flutterVersion': flutterVersion,
          'dartVersion': dartVersion,
          'flutterRevision': flutterRevision,
        },
        'environment': {
          'platform': 'web',
          'buildMode': 'release',
          'userAgent': web.window.navigator.userAgent,
          'hardwareConcurrency': web.window.navigator.hardwareConcurrency,
          'effectiveThreads': runtimeAfterLoad.effectiveThreads,
          'browserProcessMemoryBytes': null,
        },
        'runtime': {
          'repository': 'dkaraush/tinyasr',
          'revision': tinyAsrPinnedRevision,
          'pinnedApiVersion': tinyAsrPinnedApiVersion,
          'apiVersion': runtimeAfterLoad.apiVersion,
          'selectedArtifact': runtimeAfterLoad.selectedArtifact,
          'workerBuildId': assets.workerBuildId,
          'workerSha256': assets.workerSha256,
          'wasmSha256': assets.wasmSha256,
          'correspondingSourceSha256': correspondingSource['sha256'],
          'correspondingSourceArtifactSha256':
              correspondingSource['artifactSha256'],
          'upstreamSourceChecksums': upstream['sourceChecksums'],
          'patchInventory': correspondingSource['patchInventory'],
          'stateBeforeLoad': beforeRuntime.state.name,
        },
        'fixtures': {
          'modelRepository': 'dkaraush/tinyasr',
          'modelRevision': tinyAsrPinnedRevision,
          'recognizerPath': 'models/en-fa.tzf.gz',
          'recognizerSha256': _recognizerSha256,
          'recognizerBytes': recognizerBytes.lengthInBytes,
          'vadPath': 'models/silero_vad.onnx.gz',
          'vadSha256': _vadSha256,
          'vadBytes': vadBytes.lengthInBytes,
          'audio': {
            'name': _audioName,
            'sha256': _audioSha256,
            'bytes': wavBytes.lengthInBytes,
            'fixtureRevision': _audioRevision,
            'datasetRevision': _audioDatasetRevision,
            'license': 'CC-BY-4.0',
            'audioDurationMicros': fromBytes.audioDuration.inMicroseconds,
          },
          'pcmSha256': _sha256(pcmBytes),
          'pcmBytes': pcmBytes.lengthInBytes,
        },
        'configuration': {
          'sampleCountPerFileMode': fileOff.samples.length,
          'liveStreamSampleCount': liveSamples.length,
          'fileInput': 'same verified memory-backed XFile',
          'monitorIntervalMicros': 1000000,
          'modelLoadedBeforeWorkloads': true,
          'monitoringComparison':
              'same file input and model, off versus default interval',
          'cancellation':
              'pre-cancelled PCM operation after successful workloads',
          'cancellationSettlementMicros': cancellationMicros,
        },
        'timings': {
          'modelLoadAndRuntimeInitializationMicros': loadMicros,
          'explicitWarmupAfterLoadMicros': warmupMicros,
          'fileMonitoringOff': fileOff.toJson(),
          'fileMonitoringDefaultInterval': fileOn.toJson(),
          'fromBytes': _transcriptTiming(fromBytes, fromBytesWallMicros),
          'fromPcm': _transcriptTiming(fromPcm, fromPcmWallMicros),
          'liveStream': {
            'samples': liveSamples,
            'wallSummary': _summary(liveWallSamples),
          },
          'callerEventLoopSchedulingLag': eventLoop,
        },
        'resources': {
          'before': _resourceJson(resourcesBefore),
          'afterModelLoad': _resourceJson(resourcesAfterLoad),
          'afterWarmup': _resourceJson(resourcesAfterWarmup),
          'afterWorkloads': _resourceJson(resourcesAfterWorkloads),
          'afterCancellation': _resourceJson(resourcesAfterCancellation),
        },
      };
      stage = 'unloading and removing the model';
      await asr.model.unload(model);
      await asr.model.remove(model.id);
      modelRemoved = true;
      final resourcesAfterRemoval = await asr.monitor.snapshot();
      _expect(
        resourcesAfterRemoval.models.isEmpty &&
            resourcesAfterRemoval.activeOperationCount == 0,
        'Browser cleanup left a tracked model or active operation.',
      );
      report['resources'] = {
        ...report['resources']! as Map<String, Object?>,
        'afterRemoval': _resourceJson(resourcesAfterRemoval),
      };
      _status('pass', 'Browser benchmark complete.', report: report);
    } finally {
      try {
        if (!modelRemoved && modelMayBeLoaded) {
          final loaded = model;
          if (loaded != null) await asr.model.unload(loaded);
        }
      } finally {
        try {
          if (!modelRemoved) {
            final loaded = model;
            if (loaded != null) await asr.model.remove(loaded.id);
          }
        } finally {
          try {
            await input.file.dispose();
          } finally {
            await asr.dispose();
          }
        }
      }
    }
  } on Object catch (error) {
    _status(
      'fail',
      'Browser benchmark failed during $stage (${error.runtimeType}): $error',
    );
  }
}

Future<_FileSeries> _measureFileSamples(
  FlutterASR asr,
  AsrModel model,
  XFile file, {
  Duration? monitorInterval,
}) async {
  var monitorSamples = 0;
  var monitorSamplingFailed = false;
  final subscription = monitorInterval == null
      ? null
      : asr.monitor
            .stream(interval: monitorInterval, model: model)
            .listen(
              (_) => monitorSamples++,
              onError: (Object _) => monitorSamplingFailed = true,
            );
  final samples = <Map<String, Object?>>[];
  try {
    for (var iteration = 0; iteration < 5; iteration++) {
      final watch = Stopwatch()..start();
      final transcript = await asr.transcribe.fromFile(
        file,
        model: model,
        language: 'en',
      );
      samples.add(_transcriptTiming(transcript, watch.elapsedMicroseconds));
    }
  } finally {
    await subscription?.cancel();
  }
  if (monitorSamplingFailed) {
    throw StateError('The browser monitor stream reported a sampling error.');
  }
  return _FileSeries(samples, monitorSamples);
}

Map<String, Object?> _transcriptTiming(Transcript result, int wallMicros) => {
  'wallMicros': wallMicros,
  'audioMicros': result.audioDuration.inMicroseconds,
  'processingMicros': result.processingDuration.inMicroseconds,
  'inferenceMicros': result.metrics?.inferenceDuration?.inMicroseconds,
  'realtimeFactor': result.metrics?.realtimeFactor,
};

Map<String, Object?> _resourceJson(AsrSnapshot snapshot) => {
  'trackedModelCount': snapshot.models.length,
  'models': snapshot.models
      .map(
        (model) => {
          'kind': model.kind,
          'isLoaded': model.isLoaded,
          'state': model.state.name,
          'activeSessions': model.activeSessions,
          'totalTranscriptions': model.totalTranscriptions,
        },
      )
      .toList(),
  'activeOperationCount': snapshot.activeOperationCount,
  'activeSessions': snapshot.models.fold<int>(
    0,
    (total, model) => total + model.activeSessions,
  ),
  'wasmLinearMemoryBytes': snapshot.wasmLinearMemoryBytes,
  'browserProcessMemoryBytes': snapshot.process.memoryBytes,
  'modelsTruncated': snapshot.modelsTruncated,
  'operationsTruncated': snapshot.operationsTruncated,
};

String _sha256(Uint8List bytes) => sha256.convert(bytes).toString();

Future<Uint8List> _fetchBytes(Uri uri) async {
  final response = await web.window.fetch(uri.toString().toJS).toDart;
  if (!response.ok) {
    throw StateError('Benchmark fixture request failed (${response.status}).');
  }
  return (await response.arrayBuffer().toDart).toDart.asUint8List();
}

_BenchmarkWebFile _webFileFromBytes(Uint8List bytes, String name) {
  final file = web.File(<web.BlobPart>[bytes.toJS].toJS, name);
  final params = WebScopedStorageXFileCreationParams.fromBlob(file);
  return _BenchmarkWebFile(_BenchmarkXFile(PlatformScopedStorageXFile(params)));
}

void _expect(bool condition, String reason) {
  if (!condition) throw StateError(reason);
}

void _status(String status, String details, {Map<String, Object?>? report}) {
  final root = web.document.documentElement;
  root?.setAttribute('data-tinyasr-smoke', status);
  if (report != null) {
    root?.setAttribute('data-tinyasr-benchmark', jsonEncode(report));
  }
  if (web.document.body case final body?) body.textContent = details;
}

final class _BenchmarkXFile extends XFile {
  // ignore: invalid_use_of_internal_member
  _BenchmarkXFile(super.platform);
}

final class _BenchmarkWebFile {
  const _BenchmarkWebFile(this.file);

  final XFile file;
}

final class _FileSeries {
  const _FileSeries(this.samples, this.monitorSamples);

  final List<Map<String, Object?>> samples;
  final int monitorSamples;

  Map<String, Object?> toJson() => {
    'samples': samples,
    'summary': _summary(
      samples.map((sample) => sample['wallMicros']! as int).toList(),
    ),
    'monitorSamples': monitorSamples,
  };
}

Map<String, Object?> _summary(List<int> values) {
  final sorted = List<int>.of(values)..sort();
  final middle = sorted.length ~/ 2;
  final median = sorted.length.isOdd
      ? sorted[middle].toDouble()
      : (sorted[middle - 1] + sorted[middle]) / 2;
  final p95 = sorted[(sorted.length * 0.95).ceil() - 1];
  return {
    'count': sorted.length,
    'minMicros': sorted.first,
    'medianMicros': median,
    'p95Micros': p95,
    'maxMicros': sorted.last,
  };
}

final class _EventLoopProbe {
  static const _intervalMicros = 16000;

  final Stopwatch _watch = Stopwatch();
  final List<int> _delays = [];
  Timer? _timer;
  int _deadlineMicros = _intervalMicros;

  void start() {
    _watch.start();
    _timer = Timer.periodic(const Duration(microseconds: _intervalMicros), (_) {
      _delays.add(
        (_watch.elapsedMicroseconds - _deadlineMicros)
            .clamp(0, 1 << 62)
            .toInt(),
      );
      _deadlineMicros += _intervalMicros;
    });
  }

  Map<String, Object?> stop() {
    _timer?.cancel();
    _timer = null;
    return {
      'method': 'caller isolate periodic Timer deadline drift',
      'intervalMicros': _intervalMicros,
      'scope': 'Dart isolate scheduling; not rendered frame time',
      'samples': _delays,
      'summary': _delays.isEmpty ? null : _summary(_delays),
    };
  }
}

Stream<Uint8List> _pacedPcmChunks(Uint8List pcmBytes) async* {
  const chunkBytes = 3200; // 50 ms at 16 kHz, mono, float32.
  for (var start = 0; start < pcmBytes.length; start += chunkBytes) {
    final end = (start + chunkBytes).clamp(0, pcmBytes.length);
    yield Uint8List.sublistView(pcmBytes, start, end);
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}
