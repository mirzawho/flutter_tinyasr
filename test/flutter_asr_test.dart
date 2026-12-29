import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';
import 'package:flutter_tinyasr/src/audio/audio_source.dart';
import 'package:flutter_tinyasr/src/model/asr_model.dart'
    show createAsrModel, isAsrModelOwnedBy;
import 'package:flutter_tinyasr/src/runtime/backend_factory.dart'
    show createWithRuntimeBackendForTesting;
import 'package:flutter_tinyasr/src/runtime/runtime_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('runtime info and offline catalog listing do not initialize the native worker', () async {
    final supportDirectory = await Directory.systemTemp.createTemp(
      'flutter-tinyasr-catalog-test-',
    );
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (call) async {
          return supportDirectory.path;
        });
    final asr = FlutterASR();

    try {
      final info = await asr.runtime.info();
      expect(info.backend, RuntimeBackendKind.native);
      expect(info.state, RuntimeState.notInitialized);
      expect(info.runtimeAvailable, isFalse);
      expect(info.engineRevision, isNotEmpty);
      expect(info.pinnedApiVersion, 10);
      expect(info.apiVersion, isNull);
      expect(info.effectiveThreads, isNull);
      expect(info.selectedArtifact, isNull);
      expect(info.recognizerModelStatus, CapabilityStatus.unknown);
      expect(
        info.languageIdentificationModelStatus,
        CapabilityStatus.unsupported,
      );
      expect(info.paragraphFormattingModelStatus, CapabilityStatus.unsupported);
      expect(info.reason, contains('does not start a worker'));
      final models = await asr.model.all();
      expect(
        models.map((model) => model.id),
        containsAll(['en-fa', 'fa', 'fr-de']),
      );
      expect(
        models.every((model) => !model.isInstalled && !model.isLoaded),
        isTrue,
      );
      expect((await asr.runtime.info()).apiVersion, isNull);
    } finally {
      await asr.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, null);
      await supportDirectory.delete(recursive: true);
    }
  });

  test(
    'runtime info logs only when a listener is active and disposal is local',
    () async {
      final asr = FlutterASR();
      final events = <AsrLogEvent>[];
      final subscription = asr.logs.stream().listen(events.add);

      await asr.runtime.info();
      await Future<void>.delayed(Duration.zero);
      expect(events.map((event) => event.eventCode), [
        AsrLogEventCode.runtimeInfo,
        AsrLogEventCode.runtimeInfoCompleted,
      ]);
      expect(events.every((event) => event.backend == 'native'), isTrue);
      expect(events.first.operationId, events.last.operationId);

      final disposing = asr.dispose();
      expect(
        () => asr.runtime.info(),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.engineDisposed,
          ),
        ),
      );
      await disposing;
      expect(events.last.eventCode, AsrLogEventCode.disposeStarted);
      await subscription.cancel();
    },
  );

  test(
    'unavailable backend rejects a model-owned transcription honestly',
    () async {
      late UnavailableRuntimeBackend backend;
      final asr = createWithRuntimeBackendForTesting(
        (ownerToken) => backend = UnavailableRuntimeBackend(
          const RuntimeInfo(
            platform: AsrPlatform.unknown,
            backend: RuntimeBackendKind.unavailable,
            runtimeAvailable: false,
          ),
          ownerToken: ownerToken,
        ),
        FlutterASR.new,
      );
      final model = createAsrModel(
        ownerToken: backend.ownerToken,
        id: 'test-model',
        name: 'Test model',
        kind: ModelKind.recognizer,
        sourceKind: ModelSourceKind.catalog,
        languages: const ['en'],
      );

      await expectLater(
        asr.transcribe.fromPcm(
          Uint8List(0),
          model: model,
          language: 'en',
          sampleRate: 16000,
          channels: 1,
        ),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.runtimeUnavailable,
          ),
        ),
      );
      await asr.dispose();
    },
  );

  test('a private fake backend can exercise shared input contracts', () async {
    final transcriber = _FakeTranscriber();
    late _FakeRuntimeBackend backend;
    final asr = createWithRuntimeBackendForTesting(
      (ownerToken) => backend = _FakeRuntimeBackend(transcriber, ownerToken),
      FlutterASR.new,
    );
    final model = createAsrModel(
      ownerToken: backend.ownerToken,
      id: 'test-model',
      name: 'Test model',
      kind: ModelKind.recognizer,
      sourceKind: ModelSourceKind.catalog,
      languages: const ['en'],
    );
    final bytes = Uint8List.fromList([1, 2, 3]);

    final result = await asr.transcribe.fromBytes(
      bytes,
      model: model,
      language: 'en',
      format: AudioFormat.wav,
      options: const TranscriptionOptions(),
    );

    expect(result.text, 'fake result');
    expect(transcriber.lastSource, isA<EncodedAudioSource>());
    final source = transcriber.lastSource! as EncodedAudioSource;
    expect(identical(source.bytes, bytes), isTrue);
    expect(source.format, AudioFormat.wav);
    expect(transcriber.lastModel, same(model));
    expect(transcriber.lastLanguage, 'en');
    await asr.dispose();
  });

  test('public streaming is lazy and remains single-subscription', () async {
    final transcriber = _FakeTranscriber();
    late _FakeRuntimeBackend backend;
    final asr = createWithRuntimeBackendForTesting(
      (ownerToken) => backend = _FakeRuntimeBackend(transcriber, ownerToken),
      FlutterASR.new,
    );
    final model = createAsrModel(
      ownerToken: backend.ownerToken,
      id: 'stream-model',
      name: 'Stream model',
      kind: ModelKind.recognizer,
      sourceKind: ModelSourceKind.catalog,
      languages: const ['en'],
    );
    final updates = asr.transcribe.stream(
      const Stream<Uint8List>.empty(),
      model: model,
      language: 'en',
      lowCpu: true,
    );

    expect(transcriber.streamCalls, 0);
    final completed = updates.toList();
    expect(await completed, isEmpty);
    expect(transcriber.streamCalls, 1);
    expect(transcriber.lastStreamLowCpu, isTrue);
    expect(transcriber.lastSource, isA<PcmStreamAudioSource>());
    expect(() => updates.listen((_) {}), throwsA(isA<StateError>()));
    await asr.dispose();
  });

  test(
    'public transcription pause and resume reach its live backend',
    () async {
      final backendSource = StreamController<TranscriptUpdate>();
      final transcriber = _FakeTranscriber()..liveController = backendSource;
      late _FakeRuntimeBackend backend;
      final asr = createWithRuntimeBackendForTesting(
        (ownerToken) => backend = _FakeRuntimeBackend(transcriber, ownerToken),
        FlutterASR.new,
      );
      final model = createAsrModel(
        ownerToken: backend.ownerToken,
        id: 'stream-model',
        name: 'Stream model',
        kind: ModelKind.recognizer,
        sourceKind: ModelSourceKind.catalog,
        languages: const ['en'],
      );
      final subscription = asr.transcribe
          .stream(const Stream<Uint8List>.empty(), model: model, language: 'en')
          .listen((_) {});

      subscription.pause();
      expect(backendSource.isPaused, isTrue);
      subscription.resume();
      await Future<void>.delayed(Duration.zero);
      expect(backendSource.isPaused, isFalse);

      await subscription.cancel();
      await asr.dispose();
      await backendSource.close();
    },
  );

  test(
    'dispose is idempotent and later calls fail with engineDisposed',
    () async {
      late _FakeRuntimeBackend backend;
      final asr = createWithRuntimeBackendForTesting(
        (ownerToken) =>
            backend = _FakeRuntimeBackend(_FakeTranscriber(), ownerToken),
        FlutterASR.new,
      );

      final firstDispose = asr.dispose();
      final secondDispose = asr.dispose();
      expect(identical(firstDispose, secondDispose), isTrue);
      await firstDispose;
      expect(backend.disposeCalls, 1);
      expect(
        () => asr.runtime.info(),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.engineDisposed,
          ),
        ),
      );
    },
  );

  test(
    'a cold stream listened after disposal fails with engineDisposed',
    () async {
      late _FakeRuntimeBackend backend;
      final asr = createWithRuntimeBackendForTesting(
        (ownerToken) =>
            backend = _FakeRuntimeBackend(_FakeTranscriber(), ownerToken),
        FlutterASR.new,
      );
      final stream = asr.logs.stream();
      expect(backend.fakeLogs.streamCalls, 0);

      await asr.dispose();

      await expectLater(
        stream,
        emitsError(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.engineDisposed,
          ),
        ),
      );
      expect(backend.fakeLogs.streamCalls, 0);
    },
  );

  test('stream pause and resume propagate to its backend source', () async {
    late _FakeRuntimeBackend backend;
    final asr = createWithRuntimeBackendForTesting(
      (ownerToken) =>
          backend = _FakeRuntimeBackend(_FakeTranscriber(), ownerToken),
      FlutterASR.new,
    );
    final subscription = asr.logs.stream().listen((_) {});

    expect(backend.fakeLogs.streamCalls, 1);
    subscription.pause();
    expect(backend.fakeLogs.controller.isPaused, isTrue);
    subscription.resume();
    expect(backend.fakeLogs.controller.isPaused, isFalse);

    await subscription.cancel();
    await asr.dispose();
    await backend.fakeLogs.close();
  });

  test('dispose cancels active streams before disposing the backend', () async {
    late _FakeRuntimeBackend backend;
    final asr = createWithRuntimeBackendForTesting(
      (ownerToken) =>
          backend = _FakeRuntimeBackend(_FakeTranscriber(), ownerToken),
      FlutterASR.new,
    );
    asr.logs.stream().listen((_) {});

    await asr.dispose();

    expect(backend.fakeLogs.cancelCalls, 1);
    expect(backend.disposeCalls, 1);
    await backend.fakeLogs.close();
  });

  test(
    'dispose does not wait for a paused stream listener to resume',
    () async {
      late _FakeRuntimeBackend backend;
      final asr = createWithRuntimeBackendForTesting(
        (ownerToken) =>
            backend = _FakeRuntimeBackend(_FakeTranscriber(), ownerToken),
        FlutterASR.new,
      );
      final done = Completer<void>();
      final subscription = asr.logs.stream().listen(
        (_) {},
        onDone: () => done.complete(),
      );
      subscription.pause();

      await asr.dispose();

      expect(backend.fakeLogs.cancelCalls, 1);
      expect(done.isCompleted, isFalse);
      subscription.resume();
      await done.future;
      await backend.fakeLogs.close();
    },
  );

  test('snapshot collections are immutable', () {
    final ownerToken = Object();
    final model = createAsrModel(
      ownerToken: ownerToken,
      id: 'test-model',
      name: 'Test model',
      kind: ModelKind.recognizer,
      sourceKind: ModelSourceKind.catalog,
      languages: const ['en'],
    );
    final snapshot = AsrSnapshot(
      timestamp: DateTime.utc(2026),
      sampleInterval: const Duration(seconds: 1),
      process: const ProcessMetrics(),
      device: const DeviceMetrics(),
      models: const [],
      activeTranscriptions: const [],
    );

    expect(isAsrModelOwnedBy(model, ownerToken), isTrue);
    expect(isAsrModelOwnedBy(model, Object()), isFalse);
    expect(() => model.languages.add('fa'), throwsUnsupportedError);
    expect(() => snapshot.models.add(_modelSnapshot()), throwsUnsupportedError);
    expect(
      () => snapshot.activeTranscriptions.add(_operationSnapshot()),
      throwsUnsupportedError,
    );
  });

  test(
    'foreign model handles are rejected before reaching a backend',
    () async {
      final firstTranscriber = _FakeTranscriber();
      final secondTranscriber = _FakeTranscriber();
      late _FakeRuntimeBackend firstBackend;
      late _FakeRuntimeBackend secondBackend;
      final firstAsr = createWithRuntimeBackendForTesting(
        (ownerToken) =>
            firstBackend = _FakeRuntimeBackend(firstTranscriber, ownerToken),
        FlutterASR.new,
      );
      final secondAsr = createWithRuntimeBackendForTesting(
        (ownerToken) =>
            secondBackend = _FakeRuntimeBackend(secondTranscriber, ownerToken),
        FlutterASR.new,
      );
      final foreignModel = createAsrModel(
        ownerToken: firstBackend.ownerToken,
        id: 'first-model',
        name: 'First model',
        kind: ModelKind.recognizer,
        sourceKind: ModelSourceKind.selectedFile,
        languages: const ['en'],
      );

      expect(
        () => secondAsr.transcribe.fromBytes(
          Uint8List(0),
          model: foreignModel,
          language: 'en',
        ),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.modelNotOwned,
          ),
        ),
      );
      expect(secondTranscriber.lastSource, isNull);
      expect(
        identical(firstBackend.ownerToken, secondBackend.ownerToken),
        isFalse,
      );
      await firstAsr.dispose();
      await secondAsr.dispose();
    },
  );
}

ModelSnapshot _modelSnapshot() => const ModelSnapshot(
  id: 'test-model',
  kind: 'recognizer',
  isLoaded: false,
  isProcessing: false,
  activeSessions: 0,
);

OperationSnapshot _operationSnapshot() => const OperationSnapshot(
  id: 'operation',
  modelId: 'test-model',
  state: 'idle',
);

class _FakeRuntimeBackend extends UnavailableRuntimeBackend {
  _FakeRuntimeBackend(this.fakeTranscriber, Object ownerToken)
    : fakeLogs = _CountingLogSource(),
      super(
        const RuntimeInfo(
          platform: AsrPlatform.unknown,
          backend: RuntimeBackendKind.unavailable,
          runtimeAvailable: false,
        ),
        ownerToken: ownerToken,
      );

  final _FakeTranscriber fakeTranscriber;
  final _CountingLogSource fakeLogs;
  int disposeCalls = 0;

  @override
  TranscriptionBackend get transcriber => fakeTranscriber;

  @override
  LogSource get logs => fakeLogs;

  @override
  Future<void> dispose() async {
    disposeCalls++;
  }
}

class _CountingLogSource implements LogSource {
  _CountingLogSource() {
    controller = StreamController<AsrLogEvent>(
      onCancel: () {
        cancelCalls++;
      },
    );
  }

  late final StreamController<AsrLogEvent> controller;
  int streamCalls = 0;
  int cancelCalls = 0;

  @override
  Stream<AsrLogEvent> stream() {
    streamCalls++;
    return controller.stream;
  }

  Future<void> close() => controller.close();
}

class _FakeTranscriber implements TranscriptionBackend {
  StreamController<TranscriptUpdate>? liveController;
  AudioSource? lastSource;
  AsrModel? lastModel;
  String? lastLanguage;
  bool? lastStreamLowCpu;
  int streamCalls = 0;

  @override
  Future<Transcript> transcribe(
    AudioSource source, {
    required AsrModel model,
    required String language,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) async {
    lastSource = source;
    lastModel = model;
    lastLanguage = language;
    return Transcript(
      text: 'fake result',
      words: const [],
      audioDuration: Duration.zero,
      processingDuration: Duration.zero,
      hasSpeech: true,
    );
  }

  @override
  Stream<TranscriptUpdate> stream(
    PcmStreamAudioSource source, {
    required AsrModel model,
    required String language,
    bool lowCpu = false,
  }) {
    streamCalls++;
    lastSource = source;
    lastModel = model;
    lastLanguage = language;
    lastStreamLowCpu = lowCpu;
    return liveController?.stream ?? const Stream<TranscriptUpdate>.empty();
  }
}
