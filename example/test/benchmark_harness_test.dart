import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:cross_file_io/cross_file_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tinyasr_example/benchmark_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  CrossFileIO.registerWith();

  group('benchmark report schema', () {
    test('retains raw samples, nearest-rank p95, and unavailable values', () {
      final series = BenchmarkSeries(
        name: 'file.test',
        samples: [
          const BenchmarkSample(iteration: 0, elapsedMicros: 10),
          const BenchmarkSample(iteration: 1, elapsedMicros: 20),
          const BenchmarkSample(iteration: 2, elapsedMicros: 30),
          const BenchmarkSample(iteration: 3, elapsedMicros: 40),
        ],
      );

      final json = series.toJson();
      final summary = json['summary']! as Map<String, Object?>;
      final firstSample =
          (json['samples']! as List<Object?>).first! as Map<String, Object?>;
      expect(summary['count'], 4);
      expect(summary['medianMicros'], 25);
      expect(summary['p95Micros'], 40);
      expect(firstSample['processingMicros'], isNull);
      expect(firstSample['inferenceMicros'], isNull);
      expect(firstSample['realtimeFactor'], isNull);
    });

    test('report JSON preserves nullable runtime and resource fields', () {
      final report = BenchmarkReport(
        measuredAt: DateTime.utc(2026, 12, 30),
        configuration: const {'sampleCount': 1},
        provenance: const {'sdkCommit': 'test-commit'},
        environment: const {'architecture': 'test-arch'},
        runtimeBefore: const {'apiVersion': null},
        runtimeAfterModelLoad: const {'apiVersion': 10},
        runtimeAfter: const {'apiVersion': 10},
        resourcesBefore: const {'processMemoryBytes': null},
        resourcesAfterModelLoad: const {'processMemoryBytes': 200},
        resourcesAfterLongRecording: const {'processMemoryBytes': 300},
        resourcesAfterFastProducer: const {'activeOperationCount': 0},
        resourcesAfterCancellation: const {'activeOperationCount': 0},
        resourcesAfterFailure: const {'activeOperationCount': 0},
        resourcesAfter: const {'processMemoryBytes': 100},
        resourcesAfterRemoval: const {'trackedModelCount': 0},
        series: [
          BenchmarkSeries(
            name: 'file.transcription.monitoringOff',
            samples: const [
              BenchmarkSample(iteration: 0, elapsedMicros: 100),
              BenchmarkSample(iteration: 1, elapsedMicros: 200),
            ],
          ),
          BenchmarkSeries(
            name: 'file.transcription.monitoringDefaultInterval',
            samples: const [
              BenchmarkSample(iteration: 0, elapsedMicros: 130),
              BenchmarkSample(iteration: 1, elapsedMicros: 210),
            ],
          ),
        ],
      );

      final json =
          jsonDecode(jsonEncode(report.toJson())) as Map<String, dynamic>;
      expect(json['schemaVersion'], 2);
      expect(json['runtime']['before']['apiVersion'], isNull);
      expect(json['resources']['before']['processMemoryBytes'], isNull);
      expect(json['resources']['afterModelLoad']['processMemoryBytes'], 200);
      expect(
        json['resources']['afterLongRecording']['processMemoryBytes'],
        300,
      );
      final overhead =
          json['instrumentationOverhead']['defaultIntervalMonitoring']
              as Map<String, dynamic>;
      expect(overhead['baselineMedianMicros'], 150);
      expect(overhead['instrumentedMedianMicros'], 170);
      expect(overhead['absoluteDeltaMicros'], 20);
      expect(overhead['relativePercent'], closeTo(13.3333333333, 0.0001));
      expect(json['instrumentationOverhead']['logListener'], isNull);
    });

    test('rejects unbounded sample and lifecycle requests', () {
      expect(() => _request(sampleCount: 101), throwsArgumentError);
      expect(() => _request(lifecycleCycles: 1001), throwsArgumentError);
      expect(() => _request(longRecordingRepeats: 101), throwsArgumentError);
    });
  });

  if (Platform.environment['TINYASR_RUN_BENCHMARK'] == '1') {
    test(
      'runs repeatable native workloads from pinned smoke fixtures',
      _runNativeBenchmark,
      timeout: const Timeout(Duration(minutes: 15)),
    );
  }
}

BenchmarkRequest _request({
  int sampleCount = 5,
  int lifecycleCycles = 5,
  int longRecordingRepeats = 0,
}) => BenchmarkRequest(
  sdkCommit: 'test-commit',
  modelRepository: 'example/model',
  modelRevision: 'test-revision',
  modelId: 'benchmark-en-fa-r1',
  recognizer: XFile.fileSystem(path: 'unused-recognizer'),
  vad: XFile.fileSystem(path: 'unused-vad'),
  audio: XFile.fileSystem(path: 'unused-audio'),
  audioLicense: 'CC-BY-4.0',
  modelSource: const {'revision': 'test-revision'},
  runtimeSource: const {'revision': 'test-revision'},
  audioFixture: const {'sha256': 'test-hash'},
  expectedSha256: const {
    'recognizer': 'test-hash',
    'vad': 'test-hash',
    'audio': 'test-hash',
  },
  environment: const {'architecture': 'test'},
  livePcm: () => const Stream<Uint8List>.empty(),
  fastLivePcm: () => const Stream<Uint8List>.empty(),
  sampleCount: sampleCount,
  lifecycleCycles: lifecycleCycles,
  longRecordingRepeats: longRecordingRepeats,
);

Future<void> _runNativeBenchmark() async {
  if (Platform.isAndroid || Platform.isIOS) {
    throw StateError(
      'This benchmark runner currently targets host-native candidates.',
    );
  }
  final smokeDirectory = Platform.environment['TINYASR_SMOKE_DIR'];
  if (smokeDirectory == null || smokeDirectory.isEmpty) {
    throw StateError(
      'TINYASR_SMOKE_DIR must point to provisioned pinned fixtures.',
    );
  }
  final directory = Directory(smokeDirectory);
  final manifest = jsonDecode(
    await File('${directory.path}/benchmark-fixture-manifest.json')
        .readAsString(),
  ) as Map<String, dynamic>;
  final runtime = manifest['runtime'] as Map<String, dynamic>;
  final model = manifest['model'] as Map<String, dynamic>;
  final artifacts = model['artifacts'] as Map<String, dynamic>;
  final audio = manifest['audio'] as Map<String, dynamic>;
  final recognizerMetadata =
      artifacts['recognizer.tzf'] as Map<String, dynamic>;
  final vadMetadata = artifacts['silero_vad.onnx'] as Map<String, dynamic>;
  final recognizer = File('${directory.path}/${recognizerMetadata['file']}');
  final vad = File('${directory.path}/${vadMetadata['file']}');
  final audioFile = File('${directory.path}/${audio['file']}');
  final pcm = _pcm16Mono16Khz(await audioFile.readAsBytes());
  final flutterToolchain = await _flutterToolchain();
  final nativeBuildToolchain = await _nativeBuildToolchain();
  final cpuModel = await _cpuModel();
  final sdkCommit =
      Platform.environment['TINYASR_BENCHMARK_SDK_COMMIT'] ??
      (await _runCommand('git', const ['rev-parse', 'HEAD'])).trim();
  final sampleCount =
      int.tryParse(Platform.environment['TINYASR_BENCHMARK_SAMPLES'] ?? '') ??
      5;
  final lifecycleCycles =
      int.tryParse(
        Platform.environment['TINYASR_BENCHMARK_LIFECYCLE_CYCLES'] ?? '',
      ) ??
      5;
  final modelLoadMode =
      switch (Platform.environment['TINYASR_BENCHMARK_MODEL_SOURCE'] ??
      'file') {
        'file' => BenchmarkModelLoadMode.filePath,
        'bytes' => BenchmarkModelLoadMode.memoryBytes,
        _ => throw StateError('Unsupported benchmark model source mode.'),
      };
  final longRecordingRepeats =
      int.tryParse(
        Platform.environment['TINYASR_BENCHMARK_LONG_RECORDING_REPEATS'] ?? '',
      ) ??
      0;
  final liveChunkBytes =
      int.tryParse(
        Platform.environment['TINYASR_BENCHMARK_LIVE_CHUNK_BYTES'] ?? '',
      ) ??
      640;
  final liveInterval = Duration(
    milliseconds:
        int.tryParse(
          Platform.environment['TINYASR_BENCHMARK_LIVE_INTERVAL_MS'] ?? '',
        ) ??
        20,
  );

  final supportDirectory = await Directory.systemTemp.createTemp(
    'flutter-tinyasr-benchmark-support-',
  );
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(pathProvider, (call) async {
        return supportDirectory.path;
      });
  try {
    final report = await const BenchmarkHarness().run(
      BenchmarkRequest(
        sdkCommit: sdkCommit,
        modelRepository: model['repository'] as String,
        modelRevision: model['revision'] as String,
        modelId: 'benchmark-en-fa-r1',
        recognizer: XFile.fileSystem(path: recognizer.path),
        vad: XFile.fileSystem(path: vad.path),
        audio: XFile.fileSystem(path: audioFile.path),
        audioLicense: audio['license'] as String,
        modelSource: Map<String, Object?>.from(model),
        runtimeSource: Map<String, Object?>.from(runtime),
        audioFixture: Map<String, Object?>.from(audio),
        expectedSha256: {
          'recognizer': recognizerMetadata['installedSha256'] as String,
          'vad': vadMetadata['installedSha256'] as String,
          'audio': audio['sha256'] as String,
        },
        environment: {
          'os': Platform.operatingSystem,
          'osVersion': Platform.operatingSystemVersion,
          'architecture': Abi.current().toString(),
          'cpuModel': cpuModel,
          'runnerOs': Platform.environment['RUNNER_OS'],
          'runnerArchitecture': Platform.environment['RUNNER_ARCH'],
          'dartVersion': Platform.version,
          'flutterToolchain': flutterToolchain,
          'nativeBuildToolchain': nativeBuildToolchain,
          'cgroup': _cgroupContext(),
          'livePcmChunkBytes': liveChunkBytes,
          'livePcmIntervalRequestedMicros': liveInterval.inMicroseconds,
          'livePcmSampleRate': 16000,
          'livePcmChannels': 1,
          'livePcmEncoding': 's16le',
        },
        livePcm: () => _pacedPcm(pcm, liveInterval, liveChunkBytes),
        fastLivePcm: () => _unpacedPcm(pcm, liveChunkBytes),
        modelLoadMode: modelLoadMode,
        sampleCount: sampleCount,
        lifecycleCycles: lifecycleCycles,
        longRecordingRepeats: longRecordingRepeats,
        liveInputChunkInterval: liveInterval,
        livePcmChunkBytes: liveChunkBytes,
      ),
    );
    expect(
      report.resourcesAfterCancellation['activeOperationCount'],
      0,
      reason: 'cancelled stream must leave no active operation',
    );
    expect(
      report.resourcesAfterFastProducer['activeOperationCount'],
      0,
      reason:
          'fast producer completion or overflow must leave no active operation',
    );
    expect(
      report.resourcesAfterFailure['activeOperationCount'],
      0,
      reason: 'rejected malformed audio must leave no active operation',
    );
    for (final snapshot in [
      report.resourcesAfterFastProducer,
      report.resourcesAfterCancellation,
      report.resourcesAfterFailure,
      report.resourcesAfter,
      report.resourcesAfterRemoval,
      ...[report.resourcesAfterLongRecording].whereType<Map<String, Object?>>(),
    ]) {
      final models = snapshot['models']! as List<Object?>;
      expect(
        models.every((entry) {
          final model = entry! as Map<String, Object?>;
          return model['activeSessions'] == 0 && model['isProcessing'] == false;
        }),
        isTrue,
        reason:
            'completed workload snapshots must have no active model session',
      );
    }
    final pacedLive = report.series.singleWhere(
      (item) => item.name == 'live.firstUpdateAndFinalization',
    );
    expect(
      pacedLive.samples,
      hasLength(report.configuration['sampleCount'] as int),
    );
    final cancellations = report.series.singleWhere(
      (item) => item.name == 'live.cancellationSettlement',
    );
    expect(
      cancellations.samples,
      hasLength(report.configuration['lifecycleCycles'] as int),
    );
    expect(
      report.series
          .singleWhere((item) => item.name == 'error.malformedAudio')
          .samples
          .single
          .errorCode,
      'invalidAudio',
    );
    final fastLive = report.series.singleWhere(
      (item) => item.name == 'live.fastProducerRecognition',
    );
    expect(
      fastLive.samples,
      hasLength(report.configuration['sampleCount'] as int),
    );
    expect(
      fastLive.samples.every(
        (sample) => [null, 'bufferOverflow'].contains(sample.errorCode),
      ),
      isTrue,
    );
    final afterLifecycle = report.resourcesAfter['models']! as List<Object?>;
    expect(afterLifecycle, hasLength(1));
    final lifecycleModel = afterLifecycle.single! as Map<String, Object?>;
    expect(lifecycleModel['isLoaded'], isTrue);
    expect(lifecycleModel['activeSessions'], 0);
    final diagnosticSuccessCount = report.series
        .where(
          (item) =>
              item.name == 'live.diagnosticsDisabled' ||
              item.name == 'live.diagnosticsEnabled',
        )
        .expand((item) => item.samples)
        .where((sample) => sample.errorCode == null)
        .length;
    expect(
      lifecycleModel['totalTranscriptions'],
      (report.configuration['sampleCount'] as int) * 4 +
          fastLive.samples.where((sample) => sample.errorCode == null).length +
          (longRecordingRepeats > 0 ? 1 : 0) +
          diagnosticSuccessCount,
      reason: 'only successful file and live operations increment the counter',
    );
    expect(report.resourcesAfterRemoval['trackedModelCount'], 0);
    expect(report.resourcesAfterRemoval['activeOperationCount'], 0);
    final encoded =
        '${const JsonEncoder.withIndent('  ').convert(report.toJson())}\n';
    final outputPath = Platform.environment['TINYASR_BENCHMARK_OUTPUT'];
    if (outputPath == null || outputPath.isEmpty) {
      stdout.writeln(encoded);
    } else {
      final output = File(outputPath);
      if (await output.exists()) {
        throw FileSystemException(
          'Refusing to overwrite an existing report.',
          output.path,
        );
      }
      await output.parent.create(recursive: true);
      await output.writeAsString(encoded, flush: true);
      stdout.writeln('Benchmark JSON written to the configured output file.');
    }

    expect(runtime['apiVersion'], 10);
    expect(report.runtimeBefore['state'], 'notInitialized');
    expect(report.runtimeAfterModelLoad['state'], 'available');
    expect(report.configuration['modelLoadIncludesRuntimeStartup'], isTrue);
    expect(report.provenance['apiVersion'], 10);
    if (Platform.isWindows) {
      final toolchain =
          report.environment['nativeBuildToolchain']! as Map<String, Object?>;
      expect(toolchain['rustc'], startsWith('rustc 1.98.1'));
      expect(toolchain['cargo'], startsWith('cargo 1.98.1'));
      expect(
        toolchain['msvcCompiler'],
        Platform.environment['TINYASR_BENCHMARK_MSVC_TOOLSET_VERSION'],
      );
      expect(
        toolchain['visualStudioInstallVersion'],
        Platform.environment['TINYASR_BENCHMARK_VISUAL_STUDIO_VERSION'],
      );
      expect(
        toolchain['windowsSdkVersion'],
        Platform.environment['TINYASR_BENCHMARK_WINDOWS_SDK_VERSION'],
      );
    }
    expect(report.configuration['modelLoadMode'], modelLoadMode.name);
    expect(report.resourcesAfterModelLoad['trackedModelCount'], 1);
    if (longRecordingRepeats == 0) {
      expect(report.resourcesAfterLongRecording, isNull);
    } else {
      expect(report.resourcesAfterLongRecording, isNotNull);
      expect(report.resourcesAfterLongRecording!['activeOperationCount'], 0);
      final longRecording = report.series.singleWhere(
        (item) => item.name == 'live.longRecording',
      );
      expect(longRecording.samples, hasLength(1));
      expect(longRecording.samples.single.audioMicros, isNotNull);
    }
  } finally {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    await supportDirectory.delete(recursive: true);
  }
}

Future<String> _flutterToolchain() async {
  final output = await _runCommand('flutter', const ['--version', '--machine']);
  final json = jsonDecode(output) as Map<String, dynamic>;
  return 'Flutter ${json['frameworkVersion']}; Dart ${json['dartSdkVersion']}; '
      'engine ${json['engineRevision']}';
}

Future<Map<String, String?>> _nativeBuildToolchain() async {
  final commands = <String, List<String>>{
    'rustc': const ['--version'],
    'cargo': const ['--version'],
    if (Platform.isMacOS) 'xcodebuild': const ['-version'],
    if (Platform.isLinux) 'gcc': const ['--version'],
    if (Platform.isWindows) 'msvcCompiler': const ['/Bv'],
  };
  final versions = <String, String?>{};
  for (final entry in commands.entries) {
    try {
      final result = await Process.run(
        entry.key,
        entry.value,
        runInShell: Platform.isWindows,
      );
      versions[entry.key] = result.exitCode == 0
          ? result.stdout.toString().trim().split('\n').take(2).join('; ')
          : null;
    } on Object {
      versions[entry.key] = null;
    }
  }
  if (Platform.isWindows) {
    const environmentFields = {
      'visualStudioInstallVersion': 'TINYASR_BENCHMARK_VISUAL_STUDIO_VERSION',
      'msvcToolset': 'TINYASR_BENCHMARK_MSVC_TOOLSET_VERSION',
      'windowsSdkVersion': 'TINYASR_BENCHMARK_WINDOWS_SDK_VERSION',
    };
    for (final entry in environmentFields.entries) {
      final value = Platform.environment[entry.value];
      if (value != null && value.isNotEmpty) versions[entry.key] = value;
    }
    final msvcToolset =
        Platform.environment['TINYASR_BENCHMARK_MSVC_TOOLSET_VERSION'];
    if (msvcToolset != null && msvcToolset.isNotEmpty) {
      versions['msvcCompiler'] = msvcToolset;
    }
  }
  return versions;
}

Future<String?> _cpuModel() async {
  if (Platform.isLinux) {
    final cpuInfo = await File('/proc/cpuinfo').readAsLines();
    for (final line in cpuInfo) {
      final separator = line.indexOf(':');
      if (separator > 0 &&
          line.substring(0, separator).trim() == 'model name') {
        return line.substring(separator + 1).trim();
      }
    }
  } else if (Platform.isMacOS) {
    return (await _runCommand('sysctl', const [
      '-n',
      'machdep.cpu.brand_string',
    ])).trim();
  } else if (Platform.isWindows) {
    final result = Platform.environment['PROCESSOR_IDENTIFIER'];
    if (result != null && result.isNotEmpty) return result;
  }
  return null;
}

Future<String> _runCommand(String executable, List<String> arguments) async {
  final result = await Process.run(
    executable,
    arguments,
    runInShell: Platform.isWindows,
  );
  if (result.exitCode != 0) {
    throw StateError('$executable ${arguments.join(' ')} failed.');
  }
  return result.stdout.toString();
}

Uint8List _pcm16Mono16Khz(Uint8List wav) {
  if (wav.length < 44 ||
      _ascii(wav, 0, 4) != 'RIFF' ||
      _ascii(wav, 8, 4) != 'WAVE') {
    throw const FormatException('Benchmark input must be a RIFF/WAVE file.');
  }
  final data = ByteData.sublistView(wav);
  var offset = 12;
  int? format;
  int? channels;
  int? sampleRate;
  int? bitsPerSample;
  Uint8List? pcm;
  while (offset + 8 <= wav.length) {
    final chunkName = _ascii(wav, offset, 4);
    final chunkLength = data.getUint32(offset + 4, Endian.little);
    final chunkStart = offset + 8;
    final chunkEnd = chunkStart + chunkLength;
    if (chunkEnd > wav.length) {
      throw const FormatException('Truncated WAV chunk.');
    }
    if (chunkName == 'fmt ' && chunkLength >= 16) {
      format = data.getUint16(chunkStart, Endian.little);
      channels = data.getUint16(chunkStart + 2, Endian.little);
      sampleRate = data.getUint32(chunkStart + 4, Endian.little);
      bitsPerSample = data.getUint16(chunkStart + 14, Endian.little);
    } else if (chunkName == 'data') {
      pcm = Uint8List.sublistView(wav, chunkStart, chunkEnd);
    }
    offset = chunkEnd + (chunkLength.isOdd ? 1 : 0);
  }
  if (format != 1 ||
      channels != 1 ||
      sampleRate != 16000 ||
      bitsPerSample != 16) {
    throw const FormatException('Benchmark WAV must be mono PCM16 at 16 kHz.');
  }
  final result = pcm;
  if (result == null || result.isEmpty || result.length.isOdd) {
    throw const FormatException('Benchmark WAV has no aligned PCM data.');
  }
  return result;
}

String _ascii(Uint8List bytes, int start, int count) =>
    String.fromCharCodes(bytes.sublist(start, start + count));

Map<String, String?> _cgroupContext() {
  const files = {
    'cpuMax': '/sys/fs/cgroup/cpu.max',
    'cpuStat': '/sys/fs/cgroup/cpu.stat',
    'memoryMax': '/sys/fs/cgroup/memory.max',
    'memoryCurrent': '/sys/fs/cgroup/memory.current',
    'memoryPeak': '/sys/fs/cgroup/memory.peak',
    'memoryEvents': '/sys/fs/cgroup/memory.events',
    'cpuPressure': '/sys/fs/cgroup/cpu.pressure',
    'memoryPressure': '/sys/fs/cgroup/memory.pressure',
  };
  return {
    for (final entry in files.entries)
      entry.key: () {
        try {
          return File(entry.value).readAsStringSync().trim();
        } on FileSystemException {
          return null;
        }
      }(),
  };
}

Stream<Uint8List> _pacedPcm(
  Uint8List pcm,
  Duration interval,
  int chunkBytes,
) async* {
  for (var start = 0; start < pcm.length; start += chunkBytes) {
    final end = (start + chunkBytes).clamp(0, pcm.length).toInt();
    yield Uint8List.sublistView(pcm, start, end);
    await Future<void>.delayed(interval);
  }
}

Stream<Uint8List> _unpacedPcm(Uint8List pcm, int chunkBytes) async* {
  for (var start = 0; start < pcm.length; start += chunkBytes) {
    final end = (start + chunkBytes).clamp(0, pcm.length).toInt();
    yield Uint8List.sublistView(pcm, start, end);
  }
}
