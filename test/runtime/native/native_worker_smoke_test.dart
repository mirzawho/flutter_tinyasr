import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:cross_file_io/cross_file_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart'
    show
        AsrSnapshot,
        FlutterASR,
        ModelKind,
        ModelLifecycleState,
        ModelSourceKind;
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/logs/local_asr_log_source.dart';
import 'package:flutter_tinyasr/src/model/storage/native_model_storage.dart';
import 'package:flutter_tinyasr/src/runtime/native/backend_native.dart';
import 'package:flutter_tinyasr/src/runtime/native/native_model_store.dart';
import 'package:flutter_tinyasr/src/runtime/native/native_worker.dart';
import 'package:flutter_tinyasr/src/runtime/runtime_info.dart';
import 'package:flutter_tinyasr/src/transcribe/transcript.dart';
import 'package:flutter_tinyasr/src/transcribe/transcription_events.dart'
    show ReplaceTranscriptionEvent;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  CrossFileIO.registerWith();
  final smokeDirectory = Platform.environment['TINYASR_SMOKE_DIR'];
  final supportedHost =
      Abi.current() == Abi.macosArm64 ||
      Abi.current() == Abi.linuxX64 ||
      Abi.current() == Abi.windowsX64;
  final skipReason = !supportedHost || smokeDirectory == null
      ? 'Requires a provisioned macOS arm64, Linux x86_64, or Windows x86_64 candidate and smoke fixture.'
      : false;
  final expectedPlatform = switch (Abi.current()) {
    Abi.linuxX64 => AsrPlatform.linux,
    Abi.windowsX64 => AsrPlatform.windows,
    _ => AsrPlatform.macos,
  };

  test('pinned native library runs through the worker and settles ownership safely', () async {
    final directory = Directory(smokeDirectory!);
    final recognizer =
        '${directory.path}${Platform.pathSeparator}recognizer.tzf';
    final vad = '${directory.path}${Platform.pathSeparator}silero_vad.onnx';
    final tinypar = await File(
      '${directory.path}${Platform.pathSeparator}tinypar.tpar',
    ).readAsBytes();
    final wav =
        '${directory.path}${Platform.pathSeparator}fleurs_en_test_3529855487992513201.wav';
    final pcm = await _readPcm16Mono16Khz(wav);

    final backend = NativeBootstrapRuntimeBackend(
      Object(),
      LocalAsrLogSource(),
    );
    final runtime = await backend.getInfo();
    expect(runtime.runtimeAvailable, isFalse);
    expect(runtime.platform, expectedPlatform);
    expect(runtime.apiVersion, isNull);
    expect(runtime.reason, contains('does not start a worker'));
    await backend.dispose();

    final worker = await NativeWorkerClient.start();
    final foreignWorker = await NativeWorkerClient.start();
    try {
      expect(await worker.apiVersion(), tinyAsrApiVersion);
      await expectLater(
        worker.loadModel(
          '${directory.path}${Platform.pathSeparator}missing.tzf',
          vad,
        ),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.modelIncompatible,
          ),
        ),
      );

      final loadCancellation = CancellationToken();
      final pendingLoad = worker.loadModel(
        recognizer,
        vad,
        cancellation: loadCancellation,
      );
      final loadCancelled = expectLater(
        pendingLoad,
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.cancelled,
          ),
        ),
      );
      loadCancellation.cancel();
      await loadCancelled;

      for (var cycle = 0; cycle < 2; cycle++) {
        final model = await worker.loadModel(recognizer, vad);
        await expectLater(
          foreignWorker.unloadModel(model),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelNotOwned,
            ),
          ),
        );

        final cancelledBeforeStart = CancellationToken()..cancel();
        await expectLater(
          worker.transcribePcm(
            model,
            'en',
            pcm,
            cancellation: cancelledBeforeStart,
          ),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.cancelled,
            ),
          ),
        );

        if (cycle == 0) {
          await expectLater(
            worker.transcribePcm(model, 'zz', pcm),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.unsupportedLanguage,
              ),
            ),
          );

          var uiTicks = 0;
          final uiTimer = Timer.periodic(
            const Duration(milliseconds: 5),
            (_) => uiTicks++,
          );
          final oneShotPcm = Float32List.fromList(pcm);
          final resultFuture = worker.transcribePcm(model, 'en', oneShotPcm);
          oneShotPcm.fillRange(0, oneShotPcm.length, 0);
          await expectLater(
            worker.unloadModel(model),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.modelInUse,
              ),
            ),
          );
          final events = await resultFuture;
          uiTimer.cancel();
          expect(uiTicks, greaterThan(0));
          expect(events, isNotEmpty);
          final hasRecognizedText = events.any((event) {
            final decoded = jsonDecode(event);
            return decoded is List &&
                decoded.any(
                  (word) =>
                      word is Map<String, dynamic> &&
                      word['text'] is String &&
                      (word['text'] as String).trim().isNotEmpty,
                );
          });
          expect(hasRecognizedText, isTrue);

          final recognition = await worker.beginRecognition(model, 'en');
          await expectLater(
            worker.unloadModel(model),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.modelInUse,
              ),
            ),
          );
          final streamedWords = <TranscriptWord>[];
          final recognitionPcm = Float32List.fromList(pcm);
          for (var start = 0; start < recognitionPcm.length; start += 32000) {
            final end = (start + 32000).clamp(0, recognitionPcm.length);
            final accepted = Float32List.sublistView(
              recognitionPcm,
              start,
              end,
            );
            final pending = recognition.push(accepted);
            accepted.fillRange(0, accepted.length, 0);
            streamedWords.addAll(await pending);
          }
          streamedWords.addAll(await recognition.finish());
          expect(streamedWords, isNotEmpty);
          expect(
            streamedWords.any((word) => word.text.trim().isNotEmpty),
            isTrue,
          );

          await expectLater(
            worker.beginLiveSession(
              model,
              'en',
              lowCpu: false,
              context: 'A malformed formatter must not poison this recognizer',
              paragraphModel: Uint8List.fromList([0, 0, 0]),
            ),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.modelCorrupted,
              ),
            ),
          );

          final cancelledFormattedSession = await worker.beginLiveSession(
            model,
            'en',
            lowCpu: false,
            context: 'Cancel this formatter session before recognition',
            paragraphModel: tinypar,
          );
          await cancelledFormattedSession.cancel();

          final formattedSession = await worker.beginLiveSession(
            model,
            'en',
            lowCpu: false,
            context: 'FLEURS short English speech with a preferred vocabulary',
            paragraphModel: tinypar,
          );
          final livePcm = Float32List.fromList(pcm);
          for (var start = 0; start < livePcm.length; start += 32000) {
            final end = (start + 32000).clamp(0, livePcm.length);
            final accepted = Float32List.sublistView(livePcm, start, end);
            final pending = formattedSession.push(accepted);
            accepted.fillRange(0, accepted.length, 0);
            await pending;
          }
          final formattedEvents = await formattedSession.finish();
          expect(formattedEvents, isNotEmpty);

          final formattedFile = await worker.beginRecognition(
            model,
            'en',
            context: 'FLEURS file transcription with TinyPar formatting',
            paragraphModel: tinypar,
          );
          final formattedFileWords = <TranscriptWord>[];
          for (var start = 0; start < pcm.length; start += 32000) {
            final end = (start + 32000).clamp(0, pcm.length);
            formattedFileWords.addAll(
              await formattedFile.push(
                Float32List.sublistView(pcm, start, end),
              ),
            );
          }
          formattedFileWords.addAll(await formattedFile.finish());
          expect(
            formattedFileWords.any((word) => word.text.trim().isNotEmpty),
            isTrue,
          );

          final unformattedSession = await worker.beginLiveSession(
            model,
            'en',
            lowCpu: false,
            context: 'A different per-session vocabulary hint',
          );
          await unformattedSession.push(Float32List.sublistView(pcm, 0, 32000));
          final unformattedEvents = await unformattedSession.finish();
          expect(
            unformattedEvents.any(
              (event) => event is ReplaceTranscriptionEvent,
            ),
            isFalse,
          );
        } else {
          final cancellation = CancellationToken();
          final recognition = await worker.beginRecognition(model, 'en');
          final active = recognition.push(
            Float32List.sublistView(pcm, 0, 32000),
            cancellation: cancellation,
          );
          final cancelledResult = expectLater(
            active,
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.cancelled,
              ),
            ),
          );
          cancellation.cancel();
          await cancelledResult;
          await recognition.cancel();
        }

        await worker.unloadModel(model);
        await expectLater(
          worker.unloadModel(model),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.sessionClosed,
            ),
          ),
        );
      }

      final model = await worker.loadModel(recognizer, vad);
      final recognition = await worker.beginRecognition(model, 'en');
      final active = recognition.push(Float32List.sublistView(pcm, 0, 32000));
      final dispose = worker.dispose();
      try {
        await active;
      } on AsrException catch (error) {
        expect(error.code, AsrExceptionCode.cancelled);
      }
      await expectLater(
        worker.beginRecognition(model, 'en'),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.engineDisposed,
          ),
        ),
      );
      await dispose;
    } finally {
      await foreignWorker.dispose();
      await worker.dispose();
    }
  }, skip: skipReason);

  test(
    'public transcription recognizes selected file, path, encoded bytes and PCM',
    () async {
      final directory = Directory(smokeDirectory!);
      final recognizer =
          '${directory.path}${Platform.pathSeparator}recognizer.tzf';
      final vad = '${directory.path}${Platform.pathSeparator}silero_vad.onnx';
      final wav =
          '${directory.path}${Platform.pathSeparator}fleurs_en_test_3529855487992513201.wav';
      final persianWav =
          '${directory.path}${Platform.pathSeparator}fleurs_fa_test.wav';
      final wavBytes = await File(wav).readAsBytes();
      final persianWavBytes = await File(persianWav).readAsBytes();
      final pcmBytes = await _readPcm16Mono16KhzBytes(wav);
      final supportDirectory = await Directory.systemTemp.createTemp(
        'tinyasr-transcription-support-',
      );
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProvider, (call) async {
            return supportDirectory.path;
          });
      final asr = FlutterASR();
      try {
        final model = await asr.model.load(
          XFile.fileSystem(path: recognizer),
          vad: XFile.fileSystem(path: vad),
          id: 'public-native-transcription-smoke',
        );
        final runtimeInfo = await asr.runtime.info();
        expect(runtimeInfo.state, RuntimeState.available);
        expect(runtimeInfo.runtimeAvailable, isTrue);
        expect(runtimeInfo.engineRevision, tinyAsrPinnedRevision);
        expect(runtimeInfo.pinnedApiVersion, tinyAsrPinnedApiVersion);
        expect(runtimeInfo.apiVersion, tinyAsrPinnedApiVersion);
        expect(runtimeInfo.selectedArtifact, 'package:flutter_tinyasr/tinyasr');
        expect(runtimeInfo.requestedThreads, isNull);
        expect(runtimeInfo.effectiveThreads, isNull);
        expect(runtimeInfo.recognizerModelStatus, CapabilityStatus.supported);
        expect(runtimeInfo.mp3InputStatus, CapabilityStatus.unknown);
        expect(runtimeInfo.aacM4aInputStatus, CapabilityStatus.unknown);
        expect(runtimeInfo.oggOpusInputStatus, CapabilityStatus.unknown);
        expect(runtimeInfo.webmOpusInputStatus, CapabilityStatus.unknown);
        expect(runtimeInfo.flacInputStatus, CapabilityStatus.unknown);
        expect(model.languages, containsAll(['en', 'fa']));

        final loadedSnapshot = await asr.monitor.snapshot(model: model);
        expect(loadedSnapshot.models.single.state, ModelLifecycleState.loaded);
        expect(loadedSnapshot.models.single.isLoaded, isTrue);
        expect(loadedSnapshot.models.single.activeSessions, 0);
        expect(loadedSnapshot.models.single.loadDuration, isNotNull);
        expect(loadedSnapshot.process.memoryBytes, greaterThan(0));
        expect(loadedSnapshot.process.peakMemoryBytes, greaterThan(0));
        expect(loadedSnapshot.process.cpuTime, isNotNull);
        expect(loadedSnapshot.process.cpuPercent, isNull);
        expect(loadedSnapshot.device.cpuCores, greaterThan(0));
        if (Platform.isLinux || Platform.isAndroid || Platform.isWindows) {
          expect(loadedSnapshot.device.availableMemoryBytes, greaterThan(0));
        } else {
          expect(loadedSnapshot.device.availableMemoryBytes, isNull);
        }
        if (Platform.isIOS) {
          expect(
            loadedSnapshot.device.processMemoryHeadroomBytes,
            anyOf(isNull, greaterThan(0)),
          );
        } else {
          expect(loadedSnapshot.device.processMemoryHeadroomBytes, isNull);
        }

        var nativeMonitorSamples = 0;
        final nativeMonitorSamplesReady = Completer<void>();
        final nativeMonitorSubscription = asr.monitor
            .stream(interval: const Duration(milliseconds: 20))
            .listen((snapshot) {
              nativeMonitorSamples++;
              expect(snapshot.process.memoryBytes, greaterThan(0));
              if (nativeMonitorSamples >= 2 &&
                  !nativeMonitorSamplesReady.isCompleted) {
                nativeMonitorSamplesReady.complete();
              }
            });

        final activeInput = StreamController<Uint8List>();
        final activeSubscription = asr.transcribe
            .stream(
              activeInput.stream,
              model: model,
              language: 'en',
              sampleRate: 16000,
              channels: 1,
            )
            .listen((_) {});
        AsrSnapshot? activeSnapshot;
        final activeDeadline = Stopwatch()..start();
        while (activeDeadline.elapsed < const Duration(seconds: 3)) {
          final snapshot = await asr.monitor.snapshot(model: model);
          if (snapshot.activeOperationCount == 1 &&
              snapshot.models.single.activeSessions == 1) {
            activeSnapshot = snapshot;
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(activeSnapshot, isNotNull);
        await nativeMonitorSamplesReady.future.timeout(
          const Duration(seconds: 3),
        );
        expect(
          activeSnapshot!.activeTranscriptions.single.elapsedDuration,
          isNotNull,
        );
        await nativeMonitorSubscription.cancel();
        final nativeMonitorSamplesAtCancellation = nativeMonitorSamples;
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(nativeMonitorSamples, nativeMonitorSamplesAtCancellation);
        await activeSubscription.cancel();
        await activeInput.close();
        final cancelledSnapshot = await asr.monitor.snapshot(model: model);
        expect(cancelledSnapshot.activeOperationCount, 0);
        expect(cancelledSnapshot.models.single.activeSessions, 0);
        expect(cancelledSnapshot.models.single.totalTranscriptions, 0);

        final progress = <TranscriptionProgress>[];
        final wordBatches = <List<TranscriptWord>>[];
        final fromFileFuture = asr.transcribe.fromFile(
          XFile.fileSystem(path: wav),
          model: model,
          language: 'en',
          options: TranscriptionOptions(
            onWords: wordBatches.add,
            onProgress: progress.add,
          ),
        );
        final recognitionSamples = <AsrSnapshot>[];
        final recognitionSamplesReady = Completer<void>();
        var sampledActiveRecognition = false;
        final recognitionMonitor = asr.monitor
            .stream(interval: const Duration(milliseconds: 20))
            .listen((snapshot) {
              recognitionSamples.add(snapshot);
              if (snapshot.activeOperationCount > 0) {
                sampledActiveRecognition = true;
              }
              if (recognitionSamples.length >= 2 &&
                  !recognitionSamplesReady.isCompleted) {
                recognitionSamplesReady.complete();
              }
            });
        final fromFile = await fromFileFuture;
        await recognitionSamplesReady.future.timeout(
          const Duration(seconds: 3),
        );
        await recognitionMonitor.cancel();
        expect(recognitionSamples.first.sampleInterval, Duration.zero);
        expect(recognitionSamples.first.process.cpuPercent, isNull);
        expect(
          recognitionSamples[1].sampleInterval,
          greaterThan(Duration.zero),
        );
        expect(recognitionSamples[1].process.cpuTime, isNotNull);
        expect(sampledActiveRecognition, isTrue);
        final fromPath = await asr.transcribe.fromPath(
          wav,
          model: model,
          language: 'en',
        );
        final fromBytes = await asr.transcribe.fromBytes(
          wavBytes,
          model: model,
          language: 'en',
        );
        final fromPcm = await asr.transcribe.fromPcm(
          pcmBytes,
          model: model,
          language: 'en',
          sampleRate: 16000,
          channels: 1,
        );
        final liveUpdates = await asr.transcribe
            .stream(
              Stream<Uint8List>.fromIterable([
                for (var offset = 0; offset < pcmBytes.length; offset += 8192)
                  Uint8List.sublistView(
                    pcmBytes,
                    offset,
                    (offset + 8192).clamp(0, pcmBytes.length),
                  ),
              ]),
              model: model,
              language: 'en',
              sampleRate: 16000,
              channels: 1,
              encoding: PcmEncoding.s16le,
              lowCpu: true,
            )
            .toList();

        expect(fromFile.text, isNotEmpty);
        expect(fromPath.text, fromFile.text);
        expect(fromBytes.text, fromFile.text);
        expect(fromPcm.text, fromFile.text);
        expect(liveUpdates, isNotEmpty);
        expect(liveUpdates.where((update) => update.isFinal), hasLength(1));
        expect(liveUpdates.last.isFinal, isTrue);
        expect(
          liveUpdates.last.text.toLowerCase(),
          fromFile.text.toLowerCase(),
        );
        expect(liveUpdates.last.language, 'en');
        expect(_wordIdentity(fromPath.words), _wordIdentity(fromFile.words));
        expect(_wordIdentity(fromBytes.words), _wordIdentity(fromFile.words));
        expect(_wordIdentity(fromPcm.words), _wordIdentity(fromFile.words));
        expect(
          _wordIdentity(wordBatches.expand((batch) => batch).toList()),
          _wordIdentity(fromFile.words),
        );
        expect(progress, isNotEmpty);
        expect(progress.last.fraction, 1);
        expect(fromFile.hasSpeech, isNull);
        final completedSnapshot = await asr.monitor.snapshot(model: model);
        expect(completedSnapshot.activeOperationCount, 0);
        expect(completedSnapshot.models.single.activeSessions, 0);
        expect(completedSnapshot.models.single.totalTranscriptions, 5);
        expect(completedSnapshot.process.memoryBytes, greaterThan(0));
        expect(completedSnapshot.process.cpuTime, isNotNull);
        expect(completedSnapshot.device.cpuCores, greaterThan(0));

        const compressedFixtures = <(AudioFormat, String)>[
          (AudioFormat.mp3, 'fleurs_en_test.mp3'),
          (AudioFormat.aacM4a, 'fleurs_en_test.m4a'),
          (AudioFormat.opusOgg, 'fleurs_en_test.opus.ogg'),
          (AudioFormat.opusWebM, 'fleurs_en_test.opus.webm'),
          (AudioFormat.flac, 'fleurs_en_test.flac'),
        ];
        for (final (format, fileName) in compressedFixtures) {
          final compressedPath =
              '${directory.path}${Platform.pathSeparator}$fileName';
          final compressedBytes = await File(compressedPath).readAsBytes();
          final compressedFromFile = await asr.transcribe.fromFile(
            XFile.fileSystem(path: compressedPath),
            model: model,
            language: 'en',
          );
          final compressedFromPath = await asr.transcribe.fromPath(
            compressedPath,
            model: model,
            language: 'en',
          );
          final compressedFromBytes = await asr.transcribe.fromBytes(
            compressedBytes,
            model: model,
            language: 'en',
            format: format,
          );
          expect(compressedFromPath.text, compressedFromFile.text);
          expect(
            _wordIdentity(compressedFromPath.words),
            _wordIdentity(compressedFromFile.words),
          );
          expect(
            compressedFromFile.text,
            isNotEmpty,
            reason: '$fileName did not produce recognized speech',
          );
          expect(compressedFromBytes.text, compressedFromFile.text);
          expect(
            _wordIdentity(compressedFromBytes.words),
            _wordIdentity(compressedFromFile.words),
          );
          expect(
            (compressedFromFile.audioDuration - fromFile.audioDuration)
                .inMilliseconds
                .abs(),
            lessThanOrEqualTo(10),
            reason: '$fileName duration differs from the WAV reference',
          );
          expect(
            _sameWordIdentityWithinTolerance(
              compressedFromFile.words,
              fromFile.words,
              const Duration(milliseconds: 150),
            ),
            isTrue,
            reason:
                '$fileName word boundaries differ from the WAV reference by more than 150 ms',
          );
          final afterDecode = await asr.runtime.info();
          expect(
            _compressedStatus(afterDecode, format),
            CapabilityStatus.supported,
            reason: '$fileName was decoded on the running native candidate',
          );
        }

        final flacBytes = await File(
          '${directory.path}${Platform.pathSeparator}fleurs_en_test.flac',
        ).readAsBytes();
        final truncatedFlac = Uint8List.sublistView(flacBytes, 0, 16);
        final corruptFlac = Uint8List.fromList(flacBytes)
          ..setRange(5, 8, const [0x7f, 0xff, 0xff]);
        for (final malformed in [truncatedFlac, corruptFlac]) {
          await expectLater(
            asr.transcribe.fromBytes(
              malformed,
              model: model,
              language: 'en',
              format: AudioFormat.flac,
            ),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.invalidAudio,
              ),
            ),
          );
        }
        final malformedFileDirectory = await Directory.systemTemp.createTemp(
          'tinyasr-malformed-audio-',
        );
        try {
          for (var index = 0; index < 2; index++) {
            final malformed = index == 0 ? truncatedFlac : corruptFlac;
            final file = File(
              '${malformedFileDirectory.path}${Platform.pathSeparator}$index.flac',
            );
            await file.writeAsBytes(malformed, flush: true);
            await expectLater(
              asr.transcribe.fromFile(
                XFile.fileSystem(path: file.path),
                model: model,
                language: 'en',
              ),
              throwsA(
                isA<AsrException>().having(
                  (error) => error.code,
                  'code',
                  AsrExceptionCode.invalidAudio,
                ),
              ),
            );
          }
        } finally {
          await malformedFileDirectory.delete(recursive: true);
        }

        final mp3Bytes = await File(
          '${directory.path}${Platform.pathSeparator}fleurs_en_test.mp3',
        ).readAsBytes();
        await expectLater(
          asr.transcribe.fromBytes(
            mp3Bytes,
            model: model,
            language: 'en',
            format: AudioFormat.flac,
          ),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.invalidAudio,
            ),
          ),
        );

        for (final fileName in [
          'reject_three_channel.flac',
          'reject_4khz.flac',
        ]) {
          final unsupported = await File(
            '${directory.path}${Platform.pathSeparator}$fileName',
          ).readAsBytes();
          await expectLater(
            asr.transcribe.fromBytes(
              unsupported,
              model: model,
              language: 'en',
              format: AudioFormat.flac,
            ),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.unsupportedAudioFormat,
              ),
            ),
          );
          await expectLater(
            asr.transcribe.fromFile(
              XFile.fileSystem(
                path: '${directory.path}${Platform.pathSeparator}$fileName',
              ),
              model: model,
              language: 'en',
            ),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.unsupportedAudioFormat,
              ),
            ),
          );
        }

        final persianTranscript = await asr.transcribe.fromBytes(
          persianWavBytes,
          model: model,
          language: 'fa',
        );
        expect(persianTranscript.text, isNotEmpty);
        expect(
          RegExp(r'[\u0600-\u06FF]').hasMatch(persianTranscript.text),
          isTrue,
        );
        expect(persianTranscript.language, 'fa');

        if (Platform.environment['TINYASR_CUSTOM_URL_SMOKE'] == '1') {
          final catalogModel = await asr.model.get('en-fa');
          final recognizerArtifact = catalogModel.artifacts.singleWhere(
            (artifact) => artifact.name == 'recognizer',
          );
          final vadArtifact = catalogModel.artifacts.singleWhere(
            (artifact) => artifact.name == 'vad',
          );
          if (recognizerArtifact.compression != vadArtifact.compression) {
            throw StateError(
              'The pinned custom smoke pair has mixed compression.',
            );
          }
          final custom = await _withRealHttp(
            () => asr.model.downloadFromUrl(
              recognizerArtifact.sourceUri,
              id: 'public-native-custom-url-smoke',
              sha256: recognizerArtifact.sourceSha256,
              revision: 'custom-${catalogModel.revision}',
              vadUri: vadArtifact.sourceUri,
              vadSha256: vadArtifact.sourceSha256,
              compression: recognizerArtifact.compression,
            ),
          );
          expect(custom.sourceKind, ModelSourceKind.customUrl);
          expect(custom.isInstalled, isTrue);
          expect(custom.isLoaded, isFalse);
          await asr.model.warmup(custom);
          final loadedCustom = await asr.model.get(custom.id);
          expect(loadedCustom.languages, contains('en'));
          final customTranscript = await asr.transcribe.fromPcm(
            pcmBytes,
            model: loadedCustom,
            language: 'en',
            sampleRate: 16000,
            channels: 1,
          );
          expect(customTranscript.text, isNotEmpty);
          await asr.model.unload(loadedCustom);
          await asr.model.remove(custom.id);
        }

        if (Platform.environment['TINYASR_LANGUAGE_SMOKE'] == '1') {
          final lidCatalogModel = await asr.model.get('tinylid');
          final lidArtifact = lidCatalogModel.artifacts.singleWhere(
            (artifact) => artifact.name == 'tinylid',
          );
          final lidVadArtifact = lidCatalogModel.artifacts.singleWhere(
            (artifact) => artifact.name == 'vad',
          );
          if (lidArtifact.compression != lidVadArtifact.compression) {
            throw StateError(
              'The pinned TinyLID/VAD pair has mixed compression.',
            );
          }
          final lid = await _withRealHttp(
            () => asr.model.downloadFromUrl(
              lidArtifact.sourceUri,
              id: 'public-native-custom-tinylid-smoke',
              sha256: lidArtifact.sourceSha256,
              revision: 'custom-${lidCatalogModel.revision}',
              vadUri: lidVadArtifact.sourceUri,
              vadSha256: lidVadArtifact.sourceSha256,
              kind: ModelKind.languageIdentification,
              compression: lidArtifact.compression,
            ),
          );
          expect(lid.kind, ModelKind.languageIdentification);
          expect(lid.isLoaded, isFalse);
          await asr.model.warmup(lid);
          final loadedLid = await asr.model.get(lid.id);
          expect(loadedLid.languages, containsAll(['en', 'fa', 'de']));
          final languageInfo = await asr.language.all(model: loadedLid);
          expect(languageInfo.map((item) => item.code), contains('uz'));

          final englishDetection = await asr.language.detect(
            XFile.fileSystem(path: wav),
            model: loadedLid,
            candidates: const ['en', 'fa'],
          );
          final persianDetection = await asr.language.detect(
            XFile.fileSystem(path: persianWav),
            model: loadedLid,
            candidates: const ['en', 'fa'],
          );
          final persianOutsideCandidate = await asr.language.detect(
            XFile.fileSystem(path: persianWav),
            model: loadedLid,
            candidates: const ['en'],
          );
          expect(englishDetection.language, 'en');
          expect(englishDetection.hasSpeech, isTrue);
          expect(persianDetection.language, 'fa');
          expect(persianDetection.hasSpeech, isTrue);
          expect(
            persianOutsideCandidate.language == null ||
                persianOutsideCandidate.language == 'en',
            isTrue,
          );
          expect(
            (persianOutsideCandidate.language == null) ==
                (persianOutsideCandidate.probability == null),
            isTrue,
          );
          expect(persianOutsideCandidate.hasSpeech, isTrue);
          print(
            'NATIVE_TINYLID english=${englishDetection.language}/${englishDetection.probability} '
            'persian_fa_ir=${persianDetection.language}/${persianDetection.probability} '
            'outside_en=${persianOutsideCandidate.language}/${persianOutsideCandidate.probability} '
            'codes=${loadedLid.languages.length}',
          );

          final automaticEnglish = await asr.transcribe.fromFile(
            XFile.fileSystem(path: wav),
            model: model,
            language: 'auto',
            languageModel: loadedLid,
            candidates: const ['en', 'fa'],
          );
          final automaticPersian = await asr.transcribe.fromBytes(
            persianWavBytes,
            model: model,
            language: 'auto',
            languageModel: loadedLid,
            candidates: const ['en', 'fa'],
          );
          expect(automaticEnglish.language, 'en');
          expect(automaticEnglish.text, isNotEmpty);
          expect(automaticPersian.language, 'fa');
          expect(automaticPersian.text, isNotEmpty);
          expect(
            RegExp(r'[\u0600-\u06FF]').hasMatch(automaticPersian.text),
            isTrue,
          );
          final automaticPcm = await asr.transcribe.fromPcm(
            pcmBytes,
            model: model,
            language: 'auto',
            languageModel: loadedLid,
            candidates: const ['en', 'fa'],
            sampleRate: 16000,
            channels: 1,
          );
          expect(automaticPcm.language, 'en');
          final prefixLength = pcmBytes.length < 16000 * 2 * 4
              ? pcmBytes.length
              : 16000 * 2 * 4;
          final shortPcm = Uint8List.sublistView(pcmBytes, 0, prefixLength);
          final automaticLive = await asr.transcribe
              .stream(
                Stream<Uint8List>.fromIterable([
                  for (var start = 0; start < shortPcm.length; start += 8192)
                    Uint8List.sublistView(
                      shortPcm,
                      start,
                      (start + 8192).clamp(0, shortPcm.length),
                    ),
                ]),
                model: model,
                language: 'auto',
                languageModel: loadedLid,
                candidates: const ['en', 'fa'],
                sampleRate: 16000,
                channels: 1,
              )
              .toList();
          expect(automaticLive, isNotEmpty);
          expect(automaticLive.where((update) => update.isFinal), hasLength(1));
          expect(automaticLive.last.language, 'en');
          expect(automaticLive.last.text, isNotEmpty);
          await expectLater(
            () => asr.transcribe.fromPcm(
              pcmBytes,
              model: model,
              language: 'auto',
              languageModel: loadedLid,
              candidates: const ['de'],
              sampleRate: 16000,
              channels: 1,
            ),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.unsupportedLanguage,
              ),
            ),
          );
          await expectLater(
            () => asr.transcribe.fromBytes(
              persianWavBytes,
              model: model,
              language: 'auto',
              languageModel: loadedLid,
              candidates: const ['en'],
            ),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.languageUndetermined,
              ),
            ),
          );
          await expectLater(
            asr.transcribe.fromPcm(
              pcmBytes,
              model: model,
              language: 'auto',
              languageModel: model,
              candidates: const ['en'],
              sampleRate: 16000,
              channels: 1,
            ),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.modelIncompatible,
              ),
            ),
          );
          final silence = Uint8List(16000 * 4);
          final silencePath =
              '${supportDirectory.path}${Platform.pathSeparator}silence.wav';
          await File(silencePath).writeAsBytes(_float32Wav(silence));
          final silentDetection = await asr.language.detect(
            XFile.fileSystem(path: silencePath),
            model: loadedLid,
            candidates: const ['en', 'fa'],
          );
          expect(silentDetection.language, isNull);
          expect(silentDetection.probability, isNull);
          expect(silentDetection.hasSpeech, isFalse);
          await expectLater(
            asr.transcribe.fromPcm(
              silence,
              model: model,
              language: 'auto',
              languageModel: loadedLid,
              candidates: const ['en', 'fa'],
              sampleRate: 16000,
              channels: 1,
              encoding: PcmEncoding.f32le,
            ),
            throwsA(
              isA<AsrException>().having(
                (error) => error.code,
                'code',
                AsrExceptionCode.languageUndetermined,
              ),
            ),
          );
          final afterDetectionError = await asr.transcribe.fromPcm(
            pcmBytes,
            model: model,
            language: 'en',
            sampleRate: 16000,
            channels: 1,
          );
          expect(afterDetectionError.text, isNotEmpty);
          await asr.model.unload(loadedLid);
          await asr.model.remove(loadedLid.id);
        }

        final silentTranscript = await asr.transcribe.fromPcm(
          Uint8List(16000 * 4),
          model: model,
          language: 'en',
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.f32le,
        );
        expect(silentTranscript.text, isEmpty);
        expect(silentTranscript.hasSpeech, isNull);
        final silentLiveUpdates = await asr.transcribe
            .stream(
              Stream<Uint8List>.value(Uint8List(16000 * 2)),
              model: model,
              language: 'en',
              sampleRate: 16000,
              channels: 1,
              encoding: PcmEncoding.s16le,
            )
            .toList();
        expect(
          silentLiveUpdates.where((update) => update.isFinal),
          hasLength(1),
        );
        expect(silentLiveUpdates.last.text, isEmpty);

        final foreign = FlutterASR();
        try {
          expect(
            () => foreign.transcribe.fromBytes(
              wavBytes,
              model: model,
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
        } finally {
          await foreign.dispose();
        }

        final unsupported = CancellationToken()..cancel();
        await expectLater(
          asr.transcribe.fromPcm(
            pcmBytes,
            model: model,
            language: 'en',
            sampleRate: 16000,
            channels: 1,
            options: TranscriptionOptions(cancellation: unsupported),
          ),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.cancelled,
            ),
          ),
        );
        await expectLater(
          asr.transcribe.fromBytes(wavBytes, model: model, language: 'zz'),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.unsupportedLanguage,
            ),
          ),
        );
        await asr.model.unload(model);
        final unloadedSnapshot = await asr.monitor.snapshot(model: model);
        expect(unloadedSnapshot.models.single.isLoaded, isFalse);
        expect(unloadedSnapshot.models.single.state, ModelLifecycleState.idle);
      } finally {
        await asr.dispose();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(pathProvider, null);
        await supportDirectory.delete(recursive: true);
      }
    },
    timeout: Timeout(
      Duration(
        seconds: Platform.environment['TINYASR_CUSTOM_URL_SMOKE'] == '1'
            ? 300
            : 30,
      ),
    ),
    skip: skipReason,
  );

  test(
    'native model store manages real selected sources through safe reuse',
    () async {
      final directory = Directory(smokeDirectory!);
      final managedRoot = await Directory.systemTemp.createTemp(
        'tinyasr-native-store-smoke-',
      );
      CrossFileIO.registerWith();
      final storage = await NativeModelStorage.open(
        root: Directory('${managedRoot.path}/managed'),
      );
      final worker = await NativeWorkerClient.start();
      final store = NativeModelStore(
        ownerToken: Object(),
        runtime: NativeWorkerModelRuntime(() async => worker),
        storageFactory: () async => storage,
      );
      final recognizer =
          '${directory.path}${Platform.pathSeparator}recognizer.tzf';
      final vad = '${directory.path}${Platform.pathSeparator}silero_vad.onnx';
      try {
        final model = await store.load(
          XFile.fileSystem(path: recognizer),
          vad: XFile.fileSystem(path: vad),
          id: 'selected-smoke-model',
        );
        expect(model.isLoaded, isTrue);
        expect(model.isInstalled, isFalse);
        expect(model.languages, contains('en'));
        expect(await store.isInstalled(model.id), isFalse);
        expect(await store.installed(), isEmpty);

        await store.warmup(model);
        expect((await store.get(model.id)).isLoaded, isTrue);
        final lease = await store.acquireForOperation(model);
        await expectLater(
          store.unload(model),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelInUse,
            ),
          ),
        );
        await lease.release();
        await store.unload(model);
        expect((await store.get(model.id)).isLoaded, isFalse);
        await store.warmup(model);
        expect((await store.get(model.id)).isLoaded, isTrue);
        await store.unload(model);
        await store.remove(model.id);
        await expectLater(
          store.get(model.id),
          throwsA(
            isA<AsrException>().having(
              (error) => error.code,
              'code',
              AsrExceptionCode.modelNotInstalled,
            ),
          ),
        );
        expect(await File(recognizer).exists(), isTrue);
        expect(await File(vad).exists(), isTrue);
      } finally {
        await store.dispose();
        await worker.dispose();
        await managedRoot.delete(recursive: true);
      }
    },
    skip: skipReason,
  );
}

CapabilityStatus _compressedStatus(RuntimeInfo info, AudioFormat format) =>
    switch (format) {
      AudioFormat.mp3 => info.mp3InputStatus,
      AudioFormat.aacM4a => info.aacM4aInputStatus,
      AudioFormat.opusOgg => info.oggOpusInputStatus,
      AudioFormat.opusWebM => info.webmOpusInputStatus,
      AudioFormat.flac => info.flacInputStatus,
      AudioFormat.wav => info.wavInputStatus,
    };

Future<T> _withRealHttp<T>(Future<T> Function() action) async {
  final previousOverrides = HttpOverrides.current;
  HttpOverrides.global = null;
  try {
    return await action();
  } finally {
    HttpOverrides.global = previousOverrides;
  }
}

Future<Float32List> _readPcm16Mono16Khz(String path) async {
  final bytes = await File(path).readAsBytes();
  if (bytes.length < 44 ||
      String.fromCharCodes(bytes.sublist(0, 4)) != 'RIFF' ||
      String.fromCharCodes(bytes.sublist(8, 12)) != 'WAVE') {
    throw const FormatException('The smoke fixture is not a RIFF/WAVE file.');
  }
  final data = ByteData.sublistView(bytes);
  var format = 0;
  var channels = 0;
  var sampleRate = 0;
  var bitsPerSample = 0;
  var sampleBytes = Uint8List(0);
  var offset = 12;
  while (offset + 8 <= bytes.length) {
    final chunkName = String.fromCharCodes(bytes.sublist(offset, offset + 4));
    final chunkLength = data.getUint32(offset + 4, Endian.little);
    final chunkStart = offset + 8;
    final chunkEnd = chunkStart + chunkLength;
    if (chunkEnd > bytes.length) {
      throw const FormatException(
        'The smoke fixture has a truncated WAV chunk.',
      );
    }
    if (chunkName == 'fmt ' && chunkLength >= 16) {
      format = data.getUint16(chunkStart, Endian.little);
      channels = data.getUint16(chunkStart + 2, Endian.little);
      sampleRate = data.getUint32(chunkStart + 4, Endian.little);
      bitsPerSample = data.getUint16(chunkStart + 14, Endian.little);
    } else if (chunkName == 'data') {
      sampleBytes = Uint8List.sublistView(bytes, chunkStart, chunkEnd);
    }
    offset = chunkEnd + (chunkLength.isOdd ? 1 : 0);
  }
  if (format != 1 ||
      channels != 1 ||
      sampleRate != 16000 ||
      bitsPerSample != 16) {
    throw const FormatException(
      'The smoke fixture must be mono 16 kHz PCM16 WAV.',
    );
  }
  if (sampleBytes.isEmpty || sampleBytes.length.isOdd) {
    throw const FormatException(
      'The smoke fixture has no complete PCM frames.',
    );
  }
  final samples = ByteData.sublistView(sampleBytes);
  return Float32List.fromList([
    for (var i = 0; i < sampleBytes.length; i += 2)
      samples.getInt16(i, Endian.little) / 32768,
  ]);
}

Future<Uint8List> _readPcm16Mono16KhzBytes(String path) async {
  final bytes = await File(path).readAsBytes();
  final data = ByteData.sublistView(bytes);
  if (bytes.length < 44 ||
      String.fromCharCodes(bytes.sublist(0, 4)) != 'RIFF' ||
      String.fromCharCodes(bytes.sublist(8, 12)) != 'WAVE') {
    throw const FormatException('The smoke fixture is not a RIFF/WAVE file.');
  }
  var format = 0;
  var channels = 0;
  var sampleRate = 0;
  var bitsPerSample = 0;
  var sampleBytes = Uint8List(0);
  var offset = 12;
  while (offset + 8 <= bytes.length) {
    final chunkName = String.fromCharCodes(bytes.sublist(offset, offset + 4));
    final chunkLength = data.getUint32(offset + 4, Endian.little);
    final chunkStart = offset + 8;
    final chunkEnd = chunkStart + chunkLength;
    if (chunkEnd > bytes.length) {
      throw const FormatException(
        'The smoke fixture has a truncated WAV chunk.',
      );
    }
    if (chunkName == 'fmt ' && chunkLength >= 16) {
      format = data.getUint16(chunkStart, Endian.little);
      channels = data.getUint16(chunkStart + 2, Endian.little);
      sampleRate = data.getUint32(chunkStart + 4, Endian.little);
      bitsPerSample = data.getUint16(chunkStart + 14, Endian.little);
    } else if (chunkName == 'data') {
      sampleBytes = Uint8List.sublistView(bytes, chunkStart, chunkEnd);
    }
    offset = chunkEnd + (chunkLength.isOdd ? 1 : 0);
  }
  if (format != 1 ||
      channels != 1 ||
      sampleRate != 16000 ||
      bitsPerSample != 16) {
    throw const FormatException(
      'The smoke fixture must be mono 16 kHz PCM16 WAV.',
    );
  }
  if (sampleBytes.isEmpty || sampleBytes.length.isOdd) {
    throw const FormatException(
      'The smoke fixture has no complete PCM frames.',
    );
  }
  return sampleBytes;
}

Uint8List _float32Wav(Uint8List pcmBytes) {
  if (pcmBytes.isEmpty || pcmBytes.lengthInBytes % 4 != 0) {
    throw StateError('The float32 fixture must contain complete PCM samples.');
  }
  final bytes = Uint8List(44 + pcmBytes.lengthInBytes);
  final data = ByteData.sublistView(bytes);
  bytes.setRange(0, 4, 'RIFF'.codeUnits);
  data.setUint32(4, 36 + pcmBytes.lengthInBytes, Endian.little);
  bytes.setRange(8, 12, 'WAVE'.codeUnits);
  bytes.setRange(12, 16, 'fmt '.codeUnits);
  data
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 3, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, 16000, Endian.little)
    ..setUint32(28, 64000, Endian.little)
    ..setUint16(32, 4, Endian.little)
    ..setUint16(34, 32, Endian.little);
  bytes.setRange(36, 40, 'data'.codeUnits);
  data.setUint32(40, pcmBytes.lengthInBytes, Endian.little);
  bytes.setRange(44, bytes.length, pcmBytes);
  return bytes;
}

List<(String, Duration, Duration, bool)> _wordIdentity(
  List<TranscriptWord> words,
) => words.map((word) => (word.text, word.start, word.end, word.join)).toList();

bool _sameWordIdentityWithinTolerance(
  List<TranscriptWord> left,
  List<TranscriptWord> right,
  Duration tolerance,
) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    final leftWord = left[index];
    final rightWord = right[index];
    if (leftWord.text != rightWord.text ||
        leftWord.join != rightWord.join ||
        (leftWord.start - rightWord.start).inMicroseconds.abs() >
            tolerance.inMicroseconds ||
        (leftWord.end - rightWord.end).inMicroseconds.abs() >
            tolerance.inMicroseconds) {
      return false;
    }
  }
  return true;
}
