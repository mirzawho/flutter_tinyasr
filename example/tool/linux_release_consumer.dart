import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:cross_file_io/cross_file_io.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart' show FlutterASR;
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/runtime/native/native_worker.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  CrossFileIO.registerWith();
  var status = 0;
  try {
    await _runSmoke();
    stdout.writeln('tinyasr-linux-release-consumer: passed');
  } on Object catch (error) {
    final failureKind = error is AsrException
        ? error.code.name
        : error.runtimeType.toString();
    stderr.writeln('tinyasr-linux-release-consumer: failed ($failureKind)');
    status = 1;
  }
  await stdout.flush();
  await stderr.flush();
  exit(status);
}

Future<void> _runSmoke() async {
  final fixturePath = Platform.environment['TINYASR_SMOKE_DIR'];
  if (fixturePath == null || fixturePath.isEmpty) {
    throw StateError('TINYASR_SMOKE_DIR is required.');
  }
  final recognizer = _join(fixturePath, 'recognizer.tzf');
  final vad = _join(fixturePath, 'silero_vad.onnx');
  final wav = _join(fixturePath, 'fleurs_en_test_3529855487992513201.wav');
  for (final path in [recognizer, vad, wav]) {
    if (!await File(path).exists()) {
      throw StateError('A provisioned local smoke fixture is missing.');
    }
  }

  final asr = FlutterASR();
  NativeWorkerClient? worker;
  try {
    final selectedFile = await asr.model.load(
      XFile.fileSystem(path: recognizer),
      vad: XFile.fileSystem(path: vad),
      id: 'linux-selected-file',
    );
    await asr.model.warmup(selectedFile);
    final runtime = await asr.runtime.info();
    if (!runtime.runtimeAvailable || runtime.apiVersion != tinyAsrApiVersion) {
      throw StateError('The packaged Linux C API did not initialize.');
    }
    await asr.model.unload(selectedFile);
    await asr.model.remove(selectedFile.id);

    final selectedBytes = await asr.model.loadFromAsset(
      'assets/smoke/recognizer.tzf',
      vadAssetKey: 'assets/smoke/silero_vad.onnx',
      id: 'linux-selected-bytes',
    );
    await asr.model.warmup(selectedBytes);
    await asr.model.unload(selectedBytes);
    await asr.model.remove(selectedBytes.id);

    final pcm = await _readPcm16Mono16Khz(wav);
    worker = await NativeWorkerClient.start();
    if (await worker.apiVersion() != tinyAsrApiVersion) {
      throw StateError('The packaged Linux C API version is not 10.');
    }
    final model = await worker.loadModel(recognizer, vad);
    if (!(await worker.modelLanguages(model)).contains('en')) {
      throw StateError('The pinned model did not report English support.');
    }

    var uiTicks = 0;
    final uiTimer = Timer.periodic(const Duration(milliseconds: 5), (_) {
      uiTicks++;
    });
    final inference = worker.transcribePcm(model, 'en', pcm);
    late final List<String> events;
    try {
      try {
        await worker.unloadModel(model);
        throw StateError(
          'Unloading a model during inference unexpectedly succeeded.',
        );
      } on AsrException catch (error) {
        if (error.code != AsrExceptionCode.modelInUse) rethrow;
      }
      events = await inference;
    } finally {
      uiTimer.cancel();
    }
    if (uiTicks == 0 || !_hasRecognizedText(events)) {
      throw StateError('Native inference did not complete responsively.');
    }

    final cancellation = CancellationToken();
    final cancelledInference = worker.transcribePcm(
      model,
      'en',
      pcm,
      cancellation: cancellation,
    );
    cancellation.cancel();
    try {
      await cancelledInference;
      throw StateError('Native inference cancellation unexpectedly completed.');
    } on AsrException catch (error) {
      if (error.code != AsrExceptionCode.cancelled) rethrow;
    }
    await worker.unloadModel(model);

    final reloaded = await worker.loadModel(recognizer, vad);
    final reloadedEvents = await worker.transcribePcm(reloaded, 'en', pcm);
    if (!_hasRecognizedText(reloadedEvents)) {
      throw StateError('Reloaded native model did not recognize speech.');
    }
    await worker.unloadModel(reloaded);
    if (!await File(recognizer).exists() || !await File(vad).exists()) {
      throw StateError('The selected caller files were modified or removed.');
    }
  } finally {
    await asr.dispose();
    await worker?.dispose();
    await worker?.dispose();
  }
}

String _join(String directory, String name) =>
    '$directory${Platform.pathSeparator}$name';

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
      throw const FormatException('The smoke WAV contains a truncated chunk.');
    }
    if (chunkName == 'fmt ') {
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
    throw const FormatException('The smoke WAV must be mono PCM16 at 16 kHz.');
  }
  final samples = ByteData.sublistView(sampleBytes);
  final pcm = Float32List(sampleBytes.length ~/ 2);
  for (var index = 0; index < pcm.length; index++) {
    pcm[index] = samples.getInt16(index * 2, Endian.little) / 32768.0;
  }
  return pcm;
}
