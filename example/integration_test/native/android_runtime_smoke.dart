import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:cross_file_io/cross_file_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart' show FlutterASR;
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/runtime/native/native_worker.dart';
import 'package:integration_test/integration_test.dart';

const _smokeDirectory = String.fromEnvironment('TINYASR_ANDROID_SMOKE_DIR');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Android loads, recognizes, cancels and safely reuses TinyASR', (
    tester,
  ) async {
    CrossFileIO.registerWith();
    expect(Platform.isAndroid, isTrue);
    expect(_smokeDirectory, isNotEmpty);

    final directory = Directory(_smokeDirectory);
    await _waitForSmokeFixtures(directory);
    final recognizer =
        '${directory.path}${Platform.pathSeparator}مجلد مع فراغات'
        '${Platform.pathSeparator}recognizer.tzf';
    final vad =
        '${directory.path}${Platform.pathSeparator}مجلد مع فراغات'
        '${Platform.pathSeparator}silero_vad.onnx';
    final wav =
        '${directory.path}${Platform.pathSeparator}fleurs_en_test_'
        '3529855487992513201.wav';
    final pcm = await _readPcm16Mono16Khz(wav);
    expect(await File(recognizer).exists(), isTrue);
    expect(await File(vad).exists(), isTrue);

    final worker = await NativeWorkerClient.start();
    final asr = FlutterASR();
    try {
      expect(await worker.apiVersion(), tinyAsrApiVersion);
      final model = await worker.loadModel(recognizer, vad);
      expect(await worker.modelLanguages(model), contains('en'));

      var uiTicks = 0;
      final timer = Timer.periodic(const Duration(milliseconds: 5), (_) {
        uiTicks++;
      });
      final result = worker.transcribePcm(model, 'en', pcm);
      late final List<String> events;
      try {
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
        events = await result;
      } finally {
        timer.cancel();
      }
      expect(uiTicks, greaterThan(0));
      expect(_hasRecognizedText(events), isTrue);

      final cancellation = CancellationToken();
      final active = worker.transcribePcm(
        model,
        'en',
        pcm,
        cancellation: cancellation,
      );
      cancellation.cancel();
      await expectLater(
        active,
        throwsA(
          isA<AsrException>().having(
            (error) => error.code,
            'code',
            AsrExceptionCode.cancelled,
          ),
        ),
      );
      await worker.unloadModel(model);

      final reloaded = await worker.loadModel(recognizer, vad);
      expect(await worker.modelLanguages(reloaded), contains('en'));
      expect(
        _hasRecognizedText(await worker.transcribePcm(reloaded, 'en', pcm)),
        isTrue,
      );
      await worker.unloadModel(reloaded);

      final selectedPathModel = await asr.model.load(
        XFile.fileSystem(path: recognizer),
        vad: XFile.fileSystem(path: vad),
        id: 'android-selected-path',
      );
      final selectedPathTranscript = await asr.transcribe.fromFile(
        XFile.fileSystem(path: wav),
        model: selectedPathModel,
        language: 'en',
      );
      expect(selectedPathTranscript.text.trim(), isNotEmpty);
      await asr.model.warmup(selectedPathModel);
      await asr.model.unload(selectedPathModel);
      await asr.model.remove(selectedPathModel.id);

      final selectedBytesDirectory = await Directory.systemTemp.createTemp(
        'tinyasr-selected-bytes-',
      );
      try {
        final selectedBytesRecognizer = File(
          '${selectedBytesDirectory.path}/selected.tzf',
        );
        final selectedBytesVad = File(
          '${selectedBytesDirectory.path}/selected.onnx',
        );
        await selectedBytesRecognizer.writeAsBytes(
          await File(recognizer).readAsBytes(),
          flush: true,
        );
        await selectedBytesVad.writeAsBytes(
          await File(vad).readAsBytes(),
          flush: true,
        );
        final selectedBytesModel = await asr.model.load(
          XFile.fileSystem(path: selectedBytesRecognizer.path),
          vad: XFile.fileSystem(path: selectedBytesVad.path),
          id: 'android-selected-bytes',
        );
        final selectedBytesTranscript = await asr.transcribe.fromFile(
          XFile.fileSystem(path: wav),
          model: selectedBytesModel,
          language: 'en',
        );
        expect(selectedBytesTranscript.text.trim(), isNotEmpty);
        await asr.model.warmup(selectedBytesModel);
        await asr.model.unload(selectedBytesModel);
        await asr.model.remove(selectedBytesModel.id);
      } finally {
        await selectedBytesDirectory.delete(recursive: true);
      }
    } finally {
      await asr.dispose();
      await worker.dispose();
      await worker.dispose();
    }
  });
}

Future<void> _waitForSmokeFixtures(Directory directory) async {
  final requiredFiles = [
    '${directory.path}${Platform.pathSeparator}مجلد مع فراغات'
        '${Platform.pathSeparator}recognizer.tzf',
    '${directory.path}${Platform.pathSeparator}مجلد مع فراغات'
        '${Platform.pathSeparator}silero_vad.onnx',
    '${directory.path}${Platform.pathSeparator}fleurs_en_test_'
        '3529855487992513201.wav',
  ];
  final deadline = DateTime.now().add(const Duration(minutes: 2));
  while (DateTime.now().isBefore(deadline)) {
    final exists = await Future.wait(
      requiredFiles.map((path) => File(path).exists()),
    );
    if (exists.every((present) => present)) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  throw StateError(
    'Android smoke fixtures were not staged under ${directory.path}.',
  );
}

bool _hasRecognizedText(List<String> events) {
  for (final event in events) {
    final decoded = jsonDecode(event);
    if (decoded is List &&
        decoded.any(
          (word) =>
              word is Map<String, dynamic> &&
              word['text'] is String &&
              (word['text'] as String).trim().isNotEmpty,
        )) {
      return true;
    }
  }
  return false;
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
