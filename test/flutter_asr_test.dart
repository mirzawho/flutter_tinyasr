import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:cross_file_io/cross_file_io.dart';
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
      expect(info.languageIdentificationModelStatus, CapabilityStatus.unknown);
      expect(info.paragraphFormattingModelStatus, CapabilityStatus.unknown);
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

  test('context and TinyPar are forwarded as per-operation settings', () async {
    final transcriber = _FakeTranscriber();
    late _FakeRuntimeBackend backend;
    final asr = createWithRuntimeBackendForTesting(
      (ownerToken) => backend = _FakeRuntimeBackend(transcriber, ownerToken),
      FlutterASR.new,
    );
    final compatibility =
        'tinyasr-api-$tinyAsrPinnedApiVersion@$tinyAsrPinnedRevision';
    final model = createAsrModel(
      ownerToken: backend.ownerToken,
      id: 'test-model',
      name: 'Test model',
      kind: ModelKind.recognizer,
      sourceKind: ModelSourceKind.catalog,
      languages: const ['en'],
      runtimeCompatibility: compatibility,
    );
    final paragraphModel = createAsrModel(
      ownerToken: backend.ownerToken,
      id: 'tinypar',
      name: 'TinyPar',
      kind: ModelKind.paragraphFormatting,
      sourceKind: ModelSourceKind.catalog,
      languages: const ['unk'],
      runtimeCompatibility: compatibility,
    );

    try {
      await asr.transcribe.fromBytes(
        Uint8List.fromList([1, 2, 3]),
        model: model,
        language: 'en',
        context: 'A domain specific name',
        paragraphModel: paragraphModel,
      );
      expect(transcriber.lastOptions?.context, 'A domain specific name');
      expect(transcriber.lastOptions?.paragraphModel, same(paragraphModel));

      final wrongKind = createAsrModel(
        ownerToken: backend.ownerToken,
        id: 'wrong-kind',
        name: 'Recognizer, not TinyPar',
        kind: ModelKind.recognizer,
        sourceKind: ModelSourceKind.catalog,
        languages: const ['en'],
        runtimeCompatibility: compatibility,
      );
      expect(
        () => asr.transcribe.fromBytes(
          Uint8List.fromList([1, 2, 3]),
          model: model,
          language: 'en',
          paragraphModel: wrongKind,
        ),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.modelIncompatible,
          ),
        ),
      );
      final incompatible = createAsrModel(
        ownerToken: backend.ownerToken,
        id: 'different-tinypar',
        name: 'Different TinyPar',
        kind: ModelKind.paragraphFormatting,
        sourceKind: ModelSourceKind.catalog,
        languages: const ['unk'],
        runtimeCompatibility: 'tinyasr-api-9@old-revision',
      );
      expect(
        () => asr.transcribe.fromBytes(
          Uint8List.fromList([1, 2, 3]),
          model: model,
          language: 'en',
          paragraphModel: incompatible,
        ),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.modelIncompatible,
          ),
        ),
      );

      final updates = asr.transcribe.stream(
        const Stream<Uint8List>.empty(),
        model: model,
        language: 'en',
        context: 'Another operation',
        paragraphModel: paragraphModel,
      );
      await updates.drain<void>();
      expect(transcriber.lastContext, 'Another operation');
      expect(transcriber.lastParagraphModel, same(paragraphModel));
    } finally {
      await asr.dispose();
    }
  });

  test(
    'a missing TinyPar fails typed and releases the recognizer lease',
    () async {
      late _AutoModelStore store;
      late _FakeTranscriber transcriber;
      late AsrModel recognizer;
      late AsrModel paragraphModel;
      final asr = createWithRuntimeBackendForTesting((ownerToken) {
        recognizer = createAsrModel(
          ownerToken: ownerToken,
          id: 'installed-recognizer',
          name: 'Installed recognizer',
          kind: ModelKind.recognizer,
          sourceKind: ModelSourceKind.customUrl,
          languages: const ['en'],
          isInstalled: true,
          isLoaded: true,
        );
        paragraphModel = createAsrModel(
          ownerToken: ownerToken,
          id: 'missing-tinypar',
          name: 'Missing TinyPar',
          kind: ModelKind.paragraphFormatting,
          sourceKind: ModelSourceKind.customUrl,
          languages: const ['unk'],
          isInstalled: true,
        );
        store = _AutoModelStore({recognizer.id: recognizer});
        transcriber = _FakeTranscriber();
        return _AutoRuntimeBackend(
          ownerToken,
          store,
          transcriber,
          _FixedLanguageBackend(),
        );
      }, FlutterASR.new);

      try {
        await expectLater(
          asr.transcribe.fromPcm(
            Uint8List.fromList([0, 0]),
            model: recognizer,
            language: 'en',
            sampleRate: 16000,
            channels: 1,
            paragraphModel: paragraphModel,
          ),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelNotInstalled,
            ),
          ),
        );
        expect(store.activeLeases, 0);
        expect(transcriber.lastModel, isNull);

        final result = await asr.transcribe.fromPcm(
          Uint8List.fromList([0, 0]),
          model: recognizer,
          language: 'en',
          sampleRate: 16000,
          channels: 1,
        );
        expect(result.text, 'fake result');
        expect(store.activeLeases, 0);
      } finally {
        await asr.dispose();
      }
    },
  );

  test(
    'auto streaming validates candidates before listening to audio',
    () async {
      late _FakeRuntimeBackend backend;
      final asr = createWithRuntimeBackendForTesting(
        (ownerToken) =>
            backend = _FakeRuntimeBackend(_FakeTranscriber(), ownerToken),
        FlutterASR.new,
      );
      final model = createAsrModel(
        ownerToken: backend.ownerToken,
        id: 'recognizer',
        name: 'Recognizer',
        kind: ModelKind.recognizer,
        sourceKind: ModelSourceKind.catalog,
        languages: const ['en', 'fa'],
      );
      final languageModel = createAsrModel(
        ownerToken: backend.ownerToken,
        id: 'tinylid',
        name: 'TinyLID',
        kind: ModelKind.languageIdentification,
        sourceKind: ModelSourceKind.customUrl,
        languages: const ['en', 'fa', 'de'],
      );
      var listened = false;
      final input = Stream<Uint8List>.multi((controller) {
        listened = true;
        controller.close();
      });

      expect(
        () => asr.transcribe.stream(
          input,
          model: model,
          language: 'auto',
          languageModel: languageModel,
          candidates: const ['de'],
        ),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.unsupportedLanguage,
          ),
        ),
      );
      expect(listened, isFalse);
      await asr.dispose();
    },
  );

  test(
    'auto recognition loads custom recognizer languages before validation',
    () async {
      late AsrModel recognizer;
      late AsrModel languageModel;
      final transcriber = _FakeTranscriber();
      final asr = createWithRuntimeBackendForTesting((token) {
        recognizer = createAsrModel(
          ownerToken: token,
          id: 'custom-recognizer',
          name: 'Custom recognizer',
          kind: ModelKind.recognizer,
          sourceKind: ModelSourceKind.customUrl,
          languages: const [],
          isInstalled: true,
        );
        final loadedRecognizer = createAsrModel(
          ownerToken: token,
          id: recognizer.id,
          name: 'Custom recognizer',
          kind: ModelKind.recognizer,
          sourceKind: ModelSourceKind.customUrl,
          languages: const ['en', 'fa'],
          isInstalled: true,
          isLoaded: true,
        );
        languageModel = createAsrModel(
          ownerToken: token,
          id: 'tinylid',
          name: 'TinyLID',
          kind: ModelKind.languageIdentification,
          sourceKind: ModelSourceKind.customUrl,
          languages: const [],
          isInstalled: true,
        );
        final loadedLanguageModel = createAsrModel(
          ownerToken: token,
          id: languageModel.id,
          name: 'TinyLID',
          kind: ModelKind.languageIdentification,
          sourceKind: ModelSourceKind.customUrl,
          languages: const ['en', 'fa', 'de'],
          isInstalled: true,
          isLoaded: true,
        );
        return _AutoRuntimeBackend(
          token,
          _AutoModelStore({
            recognizer.id: loadedRecognizer,
            languageModel.id: loadedLanguageModel,
          }),
          transcriber,
          _FixedLanguageBackend(),
        );
      }, FlutterASR.new);

      try {
        final transcript = await asr.transcribe.fromPcm(
          Uint8List.fromList([0, 0]),
          model: recognizer,
          language: 'auto',
          languageModel: languageModel,
          candidates: const ['en'],
          sampleRate: 16000,
          channels: 1,
        );

        expect(transcript.text, 'fake result');
        expect(transcriber.lastLanguage, 'en');
        expect(
          (await asr.language.all(model: languageModel))
              .map((item) => item.code),
          containsAll(['en', 'fa', 'de']),
        );
      } finally {
        await asr.dispose();
      }
    },
  );

  test(
    'auto live detection loads custom recognizer languages before validation',
    () async {
      late AsrModel recognizer;
      late AsrModel languageModel;
      final transcriber = _CapturingAutoTranscriber();
      final languages = _FixedLanguageBackend();
      final asr = createWithRuntimeBackendForTesting((token) {
        recognizer = createAsrModel(
          ownerToken: token,
          id: 'custom-live-recognizer',
          name: 'Custom live recognizer',
          kind: ModelKind.recognizer,
          sourceKind: ModelSourceKind.customUrl,
          languages: const [],
          isInstalled: true,
        );
        languageModel = createAsrModel(
          ownerToken: token,
          id: 'custom-live-tinylid',
          name: 'Custom TinyLID',
          kind: ModelKind.languageIdentification,
          sourceKind: ModelSourceKind.customUrl,
          languages: const [],
          isInstalled: true,
        );
        final loadedRecognizer = createAsrModel(
          ownerToken: token,
          id: recognizer.id,
          name: recognizer.name,
          kind: recognizer.kind,
          sourceKind: recognizer.sourceKind,
          languages: const ['en', 'fa'],
          isInstalled: true,
          isLoaded: true,
        );
        final loadedLanguageModel = createAsrModel(
          ownerToken: token,
          id: languageModel.id,
          name: languageModel.name,
          kind: languageModel.kind,
          sourceKind: languageModel.sourceKind,
          languages: const ['en', 'fa', 'de'],
          isInstalled: true,
          isLoaded: true,
        );
        return _AutoRuntimeBackend(
          token,
          _AutoModelStore({
            recognizer.id: loadedRecognizer,
            languageModel.id: loadedLanguageModel,
          }),
          transcriber,
          languages,
        );
      }, FlutterASR.new);
      final pcm = Uint8List(16000 * 2 * 6);

      try {
        final updates = await asr.transcribe
            .stream(
              Stream<Uint8List>.fromIterable([
                Uint8List.sublistView(pcm, 0, pcm.length ~/ 2),
                Uint8List.sublistView(pcm, pcm.length ~/ 2),
              ]),
              model: recognizer,
              language: 'auto',
              languageModel: languageModel,
              candidates: const ['en'],
            )
            .toList();

        expect(updates, isEmpty);
        expect(languages.detectCalls, 1);
        expect(transcriber.lastLanguage, 'en');
        expect(transcriber.receivedBytes, orderedEquals(pcm));
      } finally {
        await asr.dispose();
      }
    },
  );

  test('auto live detection replays every sample exactly once', () async {
    late AsrModel recognizer;
    late AsrModel languageModel;
    final transcriber = _CapturingAutoTranscriber();
    final languages = _FixedLanguageBackend();
    final asr = createWithRuntimeBackendForTesting((token) {
      recognizer = createAsrModel(
        ownerToken: token,
        id: 'recognizer',
        name: 'Recognizer',
        kind: ModelKind.recognizer,
        sourceKind: ModelSourceKind.catalog,
        languages: const ['en', 'fa'],
        isLoaded: true,
      );
      languageModel = createAsrModel(
        ownerToken: token,
        id: 'tinylid',
        name: 'TinyLID',
        kind: ModelKind.languageIdentification,
        sourceKind: ModelSourceKind.customUrl,
        languages: const ['en', 'fa', 'de'],
        isLoaded: true,
      );
      return _AutoRuntimeBackend(
        token,
        _AutoModelStore({
          recognizer.id: recognizer,
          languageModel.id: languageModel,
        }),
        transcriber,
        languages,
      );
    }, FlutterASR.new);
    final pcm = Uint8List.fromList(
      List<int>.generate(8000 * 2 * 6, (index) => index % 251),
    );
    final input = StreamController<Uint8List>.broadcast(sync: true);

    try {
      final result = asr.transcribe
          .stream(
            input.stream,
            model: recognizer,
            language: 'auto',
            languageModel: languageModel,
            sampleRate: 8000,
            channels: 1,
          )
          .toList();
      input.add(Uint8List.sublistView(pcm, 0, pcm.length ~/ 2));
      input.add(Uint8List.sublistView(pcm, pcm.length ~/ 2));
      await input.close();
      final updates = await result;

      expect(updates, isEmpty);
      expect(languages.detectCalls, 1);
      expect(transcriber.streamCalls, 1);
      expect(transcriber.lastLanguage, 'en');
      expect(transcriber.receivedBytes, orderedEquals(pcm));
    } finally {
      await input.close();
      await asr.dispose();
    }
  });

  test(
    'auto live cancellation stops input while detection is pending',
    () async {
      late AsrModel recognizer;
      late AsrModel languageModel;
      final transcriber = _CapturingAutoTranscriber();
      final languages = _BlockingLanguageBackend();
      final asr = createWithRuntimeBackendForTesting((token) {
        recognizer = createAsrModel(
          ownerToken: token,
          id: 'recognizer',
          name: 'Recognizer',
          kind: ModelKind.recognizer,
          sourceKind: ModelSourceKind.catalog,
          languages: const ['en', 'fa'],
          isLoaded: true,
        );
        languageModel = createAsrModel(
          ownerToken: token,
          id: 'tinylid',
          name: 'TinyLID',
          kind: ModelKind.languageIdentification,
          sourceKind: ModelSourceKind.customUrl,
          languages: const ['en', 'fa', 'de'],
          isLoaded: true,
        );
        return _AutoRuntimeBackend(
          token,
          _AutoModelStore({
            recognizer.id: recognizer,
            languageModel.id: languageModel,
          }),
          transcriber,
          languages,
        );
      }, FlutterASR.new);
      final inputCancelled = Completer<void>();
      final input = StreamController<Uint8List>(
        onCancel: () {
          if (!inputCancelled.isCompleted) inputCancelled.complete();
        },
      );

      try {
        final subscription = asr.transcribe
            .stream(
              input.stream,
              model: recognizer,
              language: 'auto',
              languageModel: languageModel,
              sampleRate: 8000,
              channels: 1,
            )
            .listen((_) {});
        for (var index = 0; index < 5; index++) {
          input.add(Uint8List(8000 * 2));
        }
        await languages.detectStarted.future;

        await subscription.cancel();
        await inputCancelled.future;
        expect(languages.cancellation?.isCancelled, isTrue);
        expect(transcriber.streamCalls, 0);

        languages.result.complete(
          const LanguageDetection(
            language: 'en',
            probability: 0.9,
            hasSpeech: true,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(transcriber.streamCalls, 0);
      } finally {
        await input.close();
        await asr.dispose();
      }
    },
  );

  test('auto live broadcast detection has a bounded input queue', () async {
    late AsrModel recognizer;
    late AsrModel languageModel;
    final transcriber = _CapturingAutoTranscriber();
    final languages = _BlockingLanguageBackend();
    final asr = createWithRuntimeBackendForTesting((token) {
      recognizer = createAsrModel(
        ownerToken: token,
        id: 'recognizer',
        name: 'Recognizer',
        kind: ModelKind.recognizer,
        sourceKind: ModelSourceKind.catalog,
        languages: const ['en', 'fa'],
        isLoaded: true,
      );
      languageModel = createAsrModel(
        ownerToken: token,
        id: 'tinylid',
        name: 'TinyLID',
        kind: ModelKind.languageIdentification,
        sourceKind: ModelSourceKind.customUrl,
        languages: const ['en', 'fa', 'de'],
        isLoaded: true,
      );
      return _AutoRuntimeBackend(
        token,
        _AutoModelStore({
          recognizer.id: recognizer,
          languageModel.id: languageModel,
        }),
        transcriber,
        languages,
      );
    }, FlutterASR.new);
    final input = StreamController<Uint8List>.broadcast(sync: true);
    final streamError = Completer<Object>();
    final streamDone = Completer<void>();

    try {
      final subscription = asr.transcribe
          .stream(
            input.stream,
            model: recognizer,
            language: 'auto',
            languageModel: languageModel,
            sampleRate: 8000,
            channels: 1,
          )
          .listen(
            (_) {},
            onError: (Object error, StackTrace _) {
              if (!streamError.isCompleted) streamError.complete(error);
            },
            onDone: () {
              if (!streamDone.isCompleted) streamDone.complete();
            },
          );
      for (var index = 0; index < 5; index++) {
        input.add(Uint8List(8000 * 2));
      }
      await languages.detectStarted.future;
      input.add(Uint8List(8000 * 2 * 3));
      languages.result.complete(
        const LanguageDetection(
          language: 'en',
          probability: 0.9,
          hasSpeech: true,
        ),
      );

      final error = await streamError.future.timeout(
        const Duration(seconds: 5),
      );
      await streamDone.future.timeout(const Duration(seconds: 5));
      expect(
        error,
        isA<AsrException>()
            .having(
              (value) => value.code,
              'code',
              AsrExceptionCode.bufferOverflow,
            )
            .having(
              (value) => value.diagnostic?.stage,
              'diagnostic stage',
              AsrDiagnosticStage.autoLanguageHold,
            )
            .having(
              (value) => value.diagnostic?.pendingRawBytes,
              'held prefix bytes',
              80000,
            )
            .having(
              (value) => value.diagnostic?.pendingNormalizedSamples,
              'held prefix samples',
              80001,
            ),
      );
      expect(transcriber.streamCalls, 0);
      await subscription.cancel();
    } finally {
      await input.close();
      await asr.dispose();
    }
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

  test('monitor snapshots follow live model and transcription state', () async {
    final transcriber = _BlockingMonitoringTranscriber();
    late _AutoRuntimeBackend backend;
    late _MonitoringModelStore store;
    final asr = createWithRuntimeBackendForTesting((ownerToken) {
      store = _MonitoringModelStore(ownerToken);
      backend = _AutoRuntimeBackend(
        ownerToken,
        store,
        transcriber,
        _FixedLanguageBackend(),
      );
      return backend;
    }, FlutterASR.new);
    final model = createAsrModel(
      ownerToken: backend.ownerToken,
      id: 'monitor-model',
      name: 'Monitor model',
      kind: ModelKind.recognizer,
      sourceKind: ModelSourceKind.catalog,
      languages: const ['en'],
      isInstalled: true,
      installedSizeBytes: 4096,
    );
    store.register(model);

    final transcription = asr.transcribe.fromBytes(
      Uint8List(0),
      model: model,
      language: 'en',
    );
    await transcriber.started.future;

    final snapshot = await asr.monitor.snapshot();
    expect(snapshot.activeOperationCount, 1);
    expect(snapshot.activeTranscriptions.single.modelId, startsWith('model-'));
    expect(snapshot.activeTranscriptions.single.language, 'en');
    expect(snapshot.activeTranscriptions.single.progress, 0.25);
    expect(
      snapshot.activeTranscriptions.single.processedAudioDuration,
      const Duration(seconds: 1),
    );
    expect(
      snapshot.activeTranscriptions.single.processingDuration,
      const Duration(milliseconds: 20),
    );
    expect(
      snapshot.activeTranscriptions.single.inferenceDuration,
      const Duration(milliseconds: 10),
    );
    expect(snapshot.activeTranscriptions.single.elapsedDuration, isNotNull);
    expect(snapshot.models.single.isLoaded, isTrue);
    expect(snapshot.models.single.isProcessing, isTrue);
    expect(snapshot.models.single.activeSessions, 1);
    expect(snapshot.models.single.loadDuration, isNotNull);
    expect(snapshot.models.single.diskSizeBytes, 4096);
    expect(snapshot.process.memoryBytes, isNull);
    expect(snapshot.device.cpuCores, isNull);

    transcriber.result.complete(
      Transcript(
        text: 'sample',
        words: const [],
        audioDuration: const Duration(seconds: 4),
        processingDuration: const Duration(milliseconds: 20),
        hasSpeech: true,
      ),
    );
    await transcription;
    final completed = await asr.monitor.snapshot(model: model);
    expect(completed.activeOperationCount, 0);
    expect(completed.models.single.activeSessions, 0);
    expect(completed.models.single.totalTranscriptions, 1);

    await asr.model.unload(model);
    final unloaded = await asr.monitor.snapshot(model: model);
    expect(unloaded.models.single.isLoaded, isFalse);
    expect(unloaded.models.single.state, ModelLifecycleState.idle);
    await asr.dispose();
    expect(
      () => asr.monitor.snapshot(),
      throwsA(
        isA<AsrException>().having(
          (error) => error.code,
          'code',
          AsrExceptionCode.engineDisposed,
        ),
      ),
    );
  });

  test(
    'warmup rejects a stale revision when the current model is loaded',
    () async {
      late _AutoRuntimeBackend backend;
      late _MonitoringModelStore store;
      final asr = createWithRuntimeBackendForTesting((ownerToken) {
        store = _MonitoringModelStore(ownerToken);
        backend = _AutoRuntimeBackend(
          ownerToken,
          store,
          _FakeTranscriber(),
          _FixedLanguageBackend(),
        );
        return backend;
      }, FlutterASR.new);
      final stale = createAsrModel(
        ownerToken: backend.ownerToken,
        id: 'replaced-monitor-model',
        name: 'Old model revision',
        kind: ModelKind.recognizer,
        sourceKind: ModelSourceKind.catalog,
        languages: const ['en'],
        revision: 'revision-1',
        isInstalled: true,
      );
      final current = createAsrModel(
        ownerToken: backend.ownerToken,
        id: stale.id,
        name: 'Current model revision',
        kind: ModelKind.recognizer,
        sourceKind: ModelSourceKind.catalog,
        languages: const ['en'],
        revision: 'revision-2',
        isInstalled: true,
        isLoaded: true,
      );
      store.register(current);

      await expectLater(
        asr.model.warmup(stale),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.modelIncompatible,
          ),
        ),
      );
      await asr.dispose();
    },
  );

  test('a rejected concurrent warmup keeps the active loading state', () async {
    late _AutoRuntimeBackend backend;
    late _MonitoringModelStore store;
    final asr = createWithRuntimeBackendForTesting((ownerToken) {
      store = _MonitoringModelStore(ownerToken);
      backend = _AutoRuntimeBackend(
        ownerToken,
        store,
        _FakeTranscriber(),
        _FixedLanguageBackend(),
      );
      return backend;
    }, FlutterASR.new);
    final model = createAsrModel(
      ownerToken: backend.ownerToken,
      id: 'concurrent-monitor-warmup',
      name: 'Concurrent monitor warmup',
      kind: ModelKind.recognizer,
      sourceKind: ModelSourceKind.catalog,
      languages: const ['en'],
      isInstalled: true,
    );
    store.register(model);
    final warmupGate = Completer<void>();
    store.warmupGate = warmupGate;
    store.warmupStarted = Completer<void>();

    final first = asr.model.warmup(model);
    final second = asr.model.warmup(model);
    await store.warmupStarted!.future;
    await expectLater(
      second,
      throwsA(
        isA<AsrException>().having(
          (error) => error.code,
          'code',
          AsrExceptionCode.resourceBusy,
        ),
      ),
    );
    final during = await asr.monitor.snapshot(model: model);
    expect(during.models.single.state, ModelLifecycleState.loading);

    warmupGate.complete();
    await first;
    final settled = await asr.monitor.snapshot(model: model);
    expect(settled.models.single.state, ModelLifecycleState.loaded);
    await asr.dispose();
  });

  test(
    'a rejected concurrent unload cannot restore an active transition',
    () async {
      late _AutoRuntimeBackend backend;
      late _MonitoringModelStore store;
      final asr = createWithRuntimeBackendForTesting((ownerToken) {
        store = _MonitoringModelStore(ownerToken);
        backend = _AutoRuntimeBackend(
          ownerToken,
          store,
          _FakeTranscriber(),
          _FixedLanguageBackend(),
        );
        return backend;
      }, FlutterASR.new);
      final model = createAsrModel(
        ownerToken: backend.ownerToken,
        id: 'concurrent-monitor-unload',
        name: 'Concurrent monitor unload',
        kind: ModelKind.recognizer,
        sourceKind: ModelSourceKind.catalog,
        languages: const ['en'],
        isInstalled: true,
        isLoaded: true,
      );
      store.register(model);
      final unloadGate = Completer<void>();
      store.unloadGate = unloadGate;
      store.unloadStarted = Completer<void>();

      final first = asr.model.unload(model);
      final second = asr.model.unload(model);
      await store.unloadStarted!.future;
      await expectLater(
        second,
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.resourceBusy,
          ),
        ),
      );
      final during = await asr.monitor.snapshot(model: model);
      expect(during.models.single.state, ModelLifecycleState.unloading);

      unloadGate.complete();
      await first;
      final settled = await asr.monitor.snapshot(model: model);
      expect(settled.models.single.state, ModelLifecycleState.idle);
      await asr.dispose();
    },
  );

  test(
    'loads without caller IDs expose pending and terminal lifecycle states',
    () async {
      CrossFileIO.registerWith();
      late _AutoRuntimeBackend backend;
      late _MonitoringModelStore store;
      final asr = createWithRuntimeBackendForTesting((ownerToken) {
        store = _MonitoringModelStore(ownerToken);
        backend = _AutoRuntimeBackend(
          ownerToken,
          store,
          _FakeTranscriber(),
          _FixedLanguageBackend(),
        );
        return backend;
      }, FlutterASR.new);
      final sensitiveModel = createAsrModel(
        ownerToken: backend.ownerToken,
        id: 'https://user:password@example.invalid/model?token=secret',
        name: 'Selected model',
        kind: ModelKind.recognizer,
        sourceKind: ModelSourceKind.selectedFile,
        languages: const ['en'],
        isInstalled: true,
      );
      final loadGate = Completer<void>();
      store.loadResult = sensitiveModel;
      store.loadGate = loadGate;
      store.loadStarted = Completer<void>();

      final loading = asr.model.load(
        XFile.fileSystem(path: 'model.bin'),
        vad: XFile.fileSystem(path: 'vad.bin'),
      );
      await store.loadStarted!.future;
      final loadingSnapshot = await asr.monitor.snapshot();
      final temporaryId = loadingSnapshot.models.single.id;
      expect(loadingSnapshot.models.single.state, ModelLifecycleState.loading);
      expect(temporaryId, startsWith('model-'));
      expect(temporaryId, isNot(contains('password')));

      loadGate.complete();
      final returned = await loading;
      final registeredSnapshot = await asr.monitor.snapshot(model: returned);
      expect(registeredSnapshot.models.single.id, temporaryId);
      expect(registeredSnapshot.models.single.state, ModelLifecycleState.idle);

      store
        ..loadGate = null
        ..loadError = const AsrException(
          AsrExceptionCode.nativeError,
          'Test load failed.',
        )
        ..loadStarted = Completer<void>();
      await expectLater(
        asr.model.load(
          XFile.fileSystem(path: 'failed.bin'),
          vad: XFile.fileSystem(path: 'vad.bin'),
        ),
        throwsA(isA<AsrException>()),
      );
      await store.loadStarted!.future;
      final failedSnapshot = await asr.monitor.snapshot();
      expect(
        failedSnapshot.models.any(
          (model) => model.state == ModelLifecycleState.failed,
        ),
        isTrue,
      );

      final beforeCancelled = failedSnapshot.models
          .map((model) => model.id)
          .toSet();
      store
        ..loadError = const AsrException(
          AsrExceptionCode.cancelled,
          'Test load cancelled.',
        )
        ..loadStarted = Completer<void>();
      await expectLater(
        asr.model.load(
          XFile.fileSystem(path: 'cancelled.bin'),
          vad: XFile.fileSystem(path: 'vad.bin'),
        ),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.cancelled,
          ),
        ),
      );
      await store.loadStarted!.future;
      final cancelledSnapshot = await asr.monitor.snapshot();
      final cancelledModel = cancelledSnapshot.models.firstWhere(
        (model) => !beforeCancelled.contains(model.id),
      );
      expect(cancelledModel.state, ModelLifecycleState.idle);
      await asr.dispose();
    },
  );

  test(
    'asset loads without caller IDs expose pending lifecycle state',
    () async {
      late _AutoRuntimeBackend backend;
      late _MonitoringModelStore store;
      final asr = createWithRuntimeBackendForTesting((ownerToken) {
        store = _MonitoringModelStore(ownerToken);
        backend = _AutoRuntimeBackend(
          ownerToken,
          store,
          _FakeTranscriber(),
          _FixedLanguageBackend(),
        );
        return backend;
      }, FlutterASR.new);
      final model = createAsrModel(
        ownerToken: backend.ownerToken,
        id: 'asset-load-no-id',
        name: 'Asset load model',
        kind: ModelKind.recognizer,
        sourceKind: ModelSourceKind.asset,
        languages: const ['en'],
        isInstalled: true,
      );
      final loadGate = Completer<void>();
      store
        ..loadResult = model
        ..loadGate = loadGate
        ..loadStarted = Completer<void>();

      final loading = asr.model.loadFromAsset(
        'models/recognizer.tzf',
        vadAssetKey: 'models/vad.onnx',
      );
      await store.loadStarted!.future;
      final pending = await asr.monitor.snapshot();
      final pendingId = pending.models.single.id;
      expect(pending.models.single.state, ModelLifecycleState.loading);
      expect(pendingId, startsWith('model-'));

      loadGate.complete();
      final returned = await loading;
      final settled = await asr.monitor.snapshot(model: returned);
      expect(settled.models.single.id, pendingId);
      expect(settled.models.single.state, ModelLifecycleState.idle);
      await asr.dispose();
    },
  );

  test(
    'monitor counts successful live streams once and not cancelled streams',
    () async {
      final transcriber = _FakeTranscriber();
      late _AutoRuntimeBackend backend;
      late _MonitoringModelStore store;
      final asr = createWithRuntimeBackendForTesting((ownerToken) {
        store = _MonitoringModelStore(ownerToken);
        backend = _AutoRuntimeBackend(
          ownerToken,
          store,
          transcriber,
          _FixedLanguageBackend(),
        );
        return backend;
      }, FlutterASR.new);
      final model = createAsrModel(
        ownerToken: backend.ownerToken,
        id: 'monitor-live-counter',
        name: 'Monitor live counter',
        kind: ModelKind.recognizer,
        sourceKind: ModelSourceKind.catalog,
        languages: const ['en'],
        isInstalled: true,
      );
      store.register(model);

      final completedInput = StreamController<TranscriptUpdate>();
      transcriber.liveController = completedInput;
      final completed = Completer<void>();
      asr.transcribe
          .stream(const Stream<Uint8List>.empty(), model: model, language: 'en')
          .listen((_) {}, onDone: completed.complete);
      await _waitUntil(() => store.activeLeases == 1);
      final active = await asr.monitor.snapshot(model: model);
      expect(active.activeOperationCount, 1);
      expect(active.models.single.totalTranscriptions, 0);

      completedInput.add(
        TranscriptUpdate(
          text: 'done',
          committedText: 'done',
          partialText: '',
          words: const [],
          isFinal: true,
          language: 'en',
        ),
      );
      await completedInput.close();
      await completed.future;

      final cancelledInput = StreamController<TranscriptUpdate>();
      transcriber.liveController = cancelledInput;
      final cancelled = asr.transcribe
          .stream(const Stream<Uint8List>.empty(), model: model, language: 'en')
          .listen((_) {});
      await _waitUntil(() => store.activeLeases == 1);
      await cancelled.cancel();
      await cancelledInput.close();

      final settled = await asr.monitor.snapshot(model: model);
      expect(settled.activeOperationCount, 0);
      expect(settled.models.single.activeSessions, 0);
      expect(settled.models.single.totalTranscriptions, 1);
      await asr.dispose();
    },
  );

  test(
    'live operation remains initializing until model admission completes',
    () async {
      final transcriber = _FakeTranscriber();
      late _AutoRuntimeBackend backend;
      late _MonitoringModelStore store;
      final asr = createWithRuntimeBackendForTesting((ownerToken) {
        store = _MonitoringModelStore(ownerToken);
        backend = _AutoRuntimeBackend(
          ownerToken,
          store,
          transcriber,
          _FixedLanguageBackend(),
        );
        return backend;
      }, FlutterASR.new);
      final model = createAsrModel(
        ownerToken: backend.ownerToken,
        id: 'monitor-admission-state',
        name: 'Monitor admission state',
        kind: ModelKind.recognizer,
        sourceKind: ModelSourceKind.catalog,
        languages: const ['en'],
        isInstalled: true,
      );
      store.register(model);
      final admissionGate = Completer<void>();
      store.acquireGate = admissionGate;
      store.acquireStarted = Completer<void>();
      final liveInput = StreamController<TranscriptUpdate>();
      transcriber.liveController = liveInput;

      final subscription = asr.transcribe
          .stream(const Stream<Uint8List>.empty(), model: model, language: 'en')
          .listen((_) {});
      await store.acquireStarted!.future;
      final initializing = await asr.monitor.snapshot(model: model);
      expect(initializing.activeTranscriptions.single.state, 'initializing');

      admissionGate.complete();
      await _waitUntil(() => transcriber.streamCalls == 1);
      final active = await asr.monitor.snapshot(model: model);
      expect(active.activeTranscriptions.single.state, 'active');

      await subscription.cancel();
      await liveInput.close();
      await asr.dispose();
    },
  );

  test('monitor removes cancelled operations without counting them', () async {
    final transcriber = _BlockingMonitoringTranscriber();
    late _AutoRuntimeBackend backend;
    late _MonitoringModelStore store;
    final asr = createWithRuntimeBackendForTesting((ownerToken) {
      store = _MonitoringModelStore(ownerToken);
      backend = _AutoRuntimeBackend(
        ownerToken,
        store,
        transcriber,
        _FixedLanguageBackend(),
      );
      return backend;
    }, FlutterASR.new);
    final model = createAsrModel(
      ownerToken: backend.ownerToken,
      id: 'cancelled-monitor-model',
      name: 'Cancelled monitor model',
      kind: ModelKind.recognizer,
      sourceKind: ModelSourceKind.catalog,
      languages: const ['en'],
      isInstalled: true,
    );
    store.register(model);
    final cancellation = CancellationToken();
    final transcription = asr.transcribe.fromBytes(
      Uint8List(0),
      model: model,
      language: 'en',
      options: TranscriptionOptions(cancellation: cancellation),
    );
    await transcriber.started.future;
    cancellation.cancel();
    transcriber.result.completeError(
      const AsrException(AsrExceptionCode.cancelled, 'Cancelled.'),
    );
    await expectLater(
      transcription,
      throwsA(
        isA<AsrException>().having(
          (error) => error.code,
          'code',
          AsrExceptionCode.cancelled,
        ),
      ),
    );
    final snapshot = await asr.monitor.snapshot();
    expect(snapshot.activeOperationCount, 0);
    expect(snapshot.models.single.totalTranscriptions, 0);
    await asr.dispose();
  });

  test('monitor streams stop sampling on cancel and dispose', () async {
    late _AutoRuntimeBackend backend;
    final asr = createWithRuntimeBackendForTesting((ownerToken) {
      final store = _MonitoringModelStore(ownerToken);
      return backend = _AutoRuntimeBackend(
        ownerToken,
        store,
        _FakeTranscriber(),
        _FixedLanguageBackend(),
      );
    }, FlutterASR.new);
    final metrics = backend.metrics as _EmptyMetricsSource;

    for (var index = 0; index < 2; index++) {
      final subscription = asr.monitor
          .stream(interval: const Duration(milliseconds: 5))
          .listen((_) {});
      await _waitUntil(() => metrics.snapshotCalls > index);
      await subscription.cancel();
      final stoppedAt = metrics.snapshotCalls;
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(metrics.snapshotCalls, stoppedAt);
    }

    final done = Completer<void>();
    asr.monitor
        .stream(interval: const Duration(milliseconds: 5))
        .listen((_) {}, onDone: done.complete);
    await _waitUntil(() => metrics.snapshotCalls >= 3);
    await asr.dispose();
    await done.future.timeout(const Duration(seconds: 1));
    final stoppedAt = metrics.snapshotCalls;
    await Future<void>.delayed(const Duration(milliseconds: 15));
    expect(metrics.snapshotCalls, stoppedAt);
  });

  test('a monitor sampling error does not interrupt transcription', () async {
    late _AutoRuntimeBackend backend;
    late _MonitoringModelStore store;
    final asr = createWithRuntimeBackendForTesting((ownerToken) {
      store = _MonitoringModelStore(ownerToken);
      return backend = _AutoRuntimeBackend(
        ownerToken,
        store,
        _FakeTranscriber(),
        _FixedLanguageBackend(),
      );
    }, FlutterASR.new);
    (backend.metrics as _EmptyMetricsSource).snapshotError = const AsrException(
      AsrExceptionCode.nativeError,
      'Test metrics adapter failed.',
    );
    final model = createAsrModel(
      ownerToken: backend.ownerToken,
      id: 'monitor-error-model',
      name: 'Monitor error model',
      kind: ModelKind.recognizer,
      sourceKind: ModelSourceKind.catalog,
      languages: const ['en'],
      isInstalled: true,
    );
    store.register(model);
    final samplingError = Completer<Object>();
    final subscription = asr.monitor
        .stream(interval: const Duration(milliseconds: 5))
        .listen(
          (_) {},
          onError: (Object error) => samplingError.complete(error),
        );

    expect(await samplingError.future, isA<AsrException>());
    final transcript = await asr.transcribe.fromBytes(
      Uint8List(0),
      model: model,
      language: 'en',
    );
    expect(transcript.text, 'fake result');

    await subscription.cancel();
    await asr.dispose();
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

Future<void> _waitUntil(bool Function() condition) async {
  final timeout = DateTime.now().add(const Duration(seconds: 1));
  while (!condition()) {
    if (DateTime.now().isAfter(timeout)) {
      throw TimeoutException('Condition was not reached.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

ModelSnapshot _modelSnapshot() => const ModelSnapshot(
  id: 'test-model',
  kind: 'recognizer',
  isLoaded: false,
  isProcessing: false,
  activeSessions: 0,
);

OperationSnapshot _operationSnapshot() => OperationSnapshot(
  id: 'operation',
  modelId: 'test-model',
  state: 'idle',
  startedAt: DateTime.utc(2026),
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

final class _AutoRuntimeBackend implements RuntimeBackend {
  _AutoRuntimeBackend(
    this.ownerToken,
    this.modelStore,
    this.transcriber,
    this.languages,
  ) : logs = _CountingLogSource();

  @override
  final Object ownerToken;
  @override
  final ModelStore modelStore;
  @override
  final TranscriptionBackend transcriber;
  @override
  final LanguageBackend languages;
  @override
  final MetricsSource metrics = _EmptyMetricsSource();
  @override
  final LogSource logs;
  @override
  RuntimeBackendKind get kind => RuntimeBackendKind.unavailable;

  @override
  Future<RuntimeInfo> getInfo() async => const RuntimeInfo(
    platform: AsrPlatform.unknown,
    backend: RuntimeBackendKind.unavailable,
    runtimeAvailable: false,
  );

  @override
  Future<void> dispose() async {
    await modelStore.dispose();
    unawaited((logs as _CountingLogSource).close());
  }
}

final class _AutoModelStore extends ModelStore {
  _AutoModelStore(this._models);

  final Map<String, AsrModel> _models;
  int activeLeases = 0;

  @override
  Future<AsrModel> get(String id) async {
    final model = _models[id];
    if (model == null) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The test model was not registered.',
      );
    }
    return model;
  }

  @override
  Future<ModelUseLease> acquireForOperation(AsrModel model) async {
    if (!_models.containsKey(model.id)) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The test model was not registered.',
      );
    }
    activeLeases++;
    return ModelUseLease(() async => activeLeases--);
  }

  @override
  Future<List<AsrModel>> all() async => List.unmodifiable(_models.values);

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _MonitoringModelStore extends ModelStore {
  _MonitoringModelStore(this.ownerToken);

  final Object ownerToken;
  final Map<String, AsrModel> _models = {};
  int activeLeases = 0;
  bool _lifecycleBusy = false;
  Completer<void>? warmupGate;
  Completer<void>? warmupStarted;
  Completer<void>? unloadGate;
  Completer<void>? unloadStarted;
  Completer<void>? acquireGate;
  Completer<void>? acquireStarted;
  Completer<void>? loadGate;
  Completer<void>? loadStarted;
  Object? loadError;
  AsrModel? loadResult;

  void register(AsrModel model) => _models[model.id] = model;

  @override
  Future<AsrModel> get(String id) async {
    if (_lifecycleBusy) {
      throw const AsrException(
        AsrExceptionCode.resourceBusy,
        'The monitoring test store is transitioning.',
      );
    }
    final model = _models[id];
    if (model == null) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The monitoring test model was not registered.',
      );
    }
    return model;
  }

  @override
  Future<void> warmup(AsrModel model, {CancellationToken? cancellation}) =>
      _runLifecycleTransition(() async {
        warmupStarted?.complete();
        await warmupGate?.future;
        _models[model.id] = _copy(_models[model.id]!, isLoaded: true);
      });

  @override
  Future<AsrModel> load(
    XFile file, {
    required XFile vad,
    String? id,
    CancellationToken? cancellation,
  }) => _completeLoad();

  @override
  Future<AsrModel> loadFromAsset(
    String assetKey, {
    required String vadAssetKey,
    String? package,
    String? id,
    CancellationToken? cancellation,
  }) => _completeLoad();

  Future<AsrModel> _completeLoad() async {
    loadStarted?.complete();
    await loadGate?.future;
    if (loadError case final error?) throw error;
    final model = loadResult!;
    _models[model.id] = _copy(model, isLoaded: false);
    return _models[model.id]!;
  }

  @override
  Future<ModelUseLease> acquireForOperation(AsrModel model) async {
    if (acquireGate case final gate?) {
      acquireStarted?.complete();
      await gate.future;
    }
    _models[model.id] = _copy(_models[model.id]!, isLoaded: true);
    activeLeases++;
    return ModelUseLease(() async => activeLeases--);
  }

  @override
  Future<void> unload(AsrModel model) => _runLifecycleTransition(() async {
    unloadStarted?.complete();
    await unloadGate?.future;
    _models[model.id] = _copy(_models[model.id]!, isLoaded: false);
  });

  Future<void> _runLifecycleTransition(
    Future<void> Function() operation,
  ) async {
    if (_lifecycleBusy) {
      throw const AsrException(
        AsrExceptionCode.resourceBusy,
        'The monitoring test store is transitioning.',
      );
    }
    _lifecycleBusy = true;
    try {
      await operation();
    } finally {
      _lifecycleBusy = false;
    }
  }

  @override
  Future<List<AsrModel>> all() async => List.unmodifiable(_models.values);

  @override
  Future<List<AsrModel>> installed() async =>
      List.unmodifiable(_models.values.where((model) => model.isInstalled));

  @override
  Future<void> dispose() async {}

  AsrModel _copy(AsrModel model, {required bool isLoaded}) => createAsrModel(
    ownerToken: ownerToken,
    id: model.id,
    name: model.name,
    kind: model.kind,
    sourceKind: model.sourceKind,
    languages: model.languages,
    runtimeCompatibility: model.runtimeCompatibility,
    revision: model.revision,
    sha256: model.sha256,
    downloadSizeBytes: model.downloadSizeBytes,
    installedSizeBytes: model.installedSizeBytes,
    artifacts: model.artifacts,
    isInstalled: model.isInstalled,
    isLoaded: isLoaded,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FixedLanguageBackend implements LanguageBackend {
  int detectCalls = 0;

  @override
  Future<List<AsrLanguageInfo>> all({AsrModel? model}) async =>
      List.unmodifiable([
        for (final code in model?.languages ?? const <String>[])
          AsrLanguageInfo(code: code, name: code, modelId: model!.id),
      ]);

  @override
  Future<LanguageDetection> detect(
    AudioSource source, {
    required AsrModel model,
    List<String>? candidates,
    CancellationToken? cancellation,
  }) async {
    detectCalls++;
    return const LanguageDetection(
      language: 'en',
      probability: 0.9,
      hasSpeech: true,
    );
  }
}

final class _BlockingLanguageBackend implements LanguageBackend {
  final Completer<void> detectStarted = Completer<void>();
  final Completer<LanguageDetection> result = Completer<LanguageDetection>();
  CancellationToken? cancellation;

  @override
  Future<List<AsrLanguageInfo>> all({AsrModel? model}) async => const [];

  @override
  Future<LanguageDetection> detect(
    AudioSource source, {
    required AsrModel model,
    List<String>? candidates,
    CancellationToken? cancellation,
  }) {
    this.cancellation = cancellation;
    if (!detectStarted.isCompleted) detectStarted.complete();
    return result.future;
  }
}

final class _CapturingAutoTranscriber implements TranscriptionBackend {
  int streamCalls = 0;
  String? lastLanguage;
  Uint8List? receivedBytes;

  @override
  Future<Transcript> transcribe(
    AudioSource source, {
    required AsrModel model,
    required String language,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) async => throw UnsupportedError('One-shot transcription is not used.');

  @override
  Stream<TranscriptUpdate> stream(
    PcmStreamAudioSource source, {
    required AsrModel model,
    required String language,
    bool lowCpu = false,
    String? context,
    AsrModel? paragraphModel,
  }) async* {
    streamCalls++;
    lastLanguage = language;
    final received = BytesBuilder(copy: false);
    await for (final chunk in source.chunks) {
      received.add(chunk);
    }
    receivedBytes = received.takeBytes();
    yield* const Stream<TranscriptUpdate>.empty();
  }
}

final class _EmptyMetricsSource implements MetricsSource {
  int snapshotCalls = 0;
  Object? snapshotError;

  @override
  Future<AsrSnapshot> snapshot({AsrModel? model}) async {
    snapshotCalls++;
    final error = snapshotError;
    if (error != null) {
      snapshotError = null;
      throw error;
    }
    return AsrSnapshot(
      timestamp: DateTime.utc(2026),
      sampleInterval: Duration.zero,
      process: const ProcessMetrics(),
      device: const DeviceMetrics(),
      models: const [],
      activeTranscriptions: const [],
    );
  }

  @override
  Stream<AsrSnapshot> stream({
    Duration interval = const Duration(seconds: 1),
    AsrModel? model,
  }) => const Stream<AsrSnapshot>.empty();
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
  TranscriptionOptions? lastOptions;
  String? lastContext;
  AsrModel? lastParagraphModel;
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
    lastOptions = options;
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
    String? context,
    AsrModel? paragraphModel,
  }) {
    streamCalls++;
    lastSource = source;
    lastModel = model;
    lastLanguage = language;
    lastStreamLowCpu = lowCpu;
    lastContext = context;
    lastParagraphModel = paragraphModel;
    return liveController?.stream ?? const Stream<TranscriptUpdate>.empty();
  }
}

final class _BlockingMonitoringTranscriber implements TranscriptionBackend {
  final Completer<void> started = Completer<void>();
  final Completer<Transcript> result = Completer<Transcript>();

  @override
  Future<Transcript> transcribe(
    AudioSource source, {
    required AsrModel model,
    required String language,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) {
    options.onProgress?.call(
      const TranscriptionProgress(
        processedDuration: Duration(seconds: 1),
        totalDuration: Duration(seconds: 4),
        fraction: 0.25,
        processingDuration: Duration(milliseconds: 20),
        inferenceDuration: Duration(milliseconds: 10),
      ),
    );
    if (!started.isCompleted) started.complete();
    return result.future;
  }

  @override
  Stream<TranscriptUpdate> stream(
    PcmStreamAudioSource source, {
    required AsrModel model,
    required String language,
    bool lowCpu = false,
    String? context,
    AsrModel? paragraphModel,
  }) => const Stream<TranscriptUpdate>.empty();
}
