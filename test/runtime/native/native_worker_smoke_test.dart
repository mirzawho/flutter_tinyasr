import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:cross_file_io/cross_file_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/model/storage/native_model_storage.dart';
import 'package:flutter_tinyasr/src/runtime/native/backend_native.dart';
import 'package:flutter_tinyasr/src/runtime/native/native_model_store.dart';
import 'package:flutter_tinyasr/src/runtime/native/native_worker.dart';
import 'package:flutter_tinyasr/src/runtime/runtime_info.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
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
    final wav =
        '${directory.path}${Platform.pathSeparator}fleurs_en_test_3529855487992513201.wav';
    final pcm = await _readPcm16Mono16Khz(wav);

    final backend = NativeBootstrapRuntimeBackend(Object());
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
          final resultFuture = worker.transcribePcm(model, 'en', pcm);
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
        } else {
          final cancellation = CancellationToken();
          final active = worker.transcribePcm(
            model,
            'en',
            pcm,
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
      final active = worker.transcribePcm(model, 'en', pcm);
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
      final dispose = worker.dispose();
      await expectLater(
        worker.transcribePcm(model, 'en', pcm),
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.engineDisposed,
          ),
        ),
      );
      await cancelledResult;
      await dispose;
    } finally {
      await foreignWorker.dispose();
      await worker.dispose();
    }
  }, skip: skipReason);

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
