import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart' show FlutterASR;
import 'package:flutter_tinyasr/src/audio/audio_input_reader.dart';
import 'package:flutter_tinyasr/src/audio/audio_source.dart';
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/runtime/web/web_worker_client.dart';
import 'package:flutter_tinyasr/src/transcribe/transcript.dart'
    show PcmEncoding;
import 'package:web/web.dart' as web;

void main() {
  runApp(const SizedBox.shrink());
  unawaited(_runSmoke());
}

Future<void> _runSmoke() async {
  _status('running', 'Preparing browser runtime smoke test.');
  try {
    final capabilities = WebWorkerClient.detectCapabilities();
    _expect(
      capabilities.workerAvailable,
      'Dedicated worker API is unavailable.',
    );
    _expect(capabilities.simd128Available, 'Baseline SIMD128 is unavailable.');
    _expect(
      !web.window.crossOriginIsolated,
      'Smoke server unexpectedly enabled cross-origin isolation.',
    );
    _expect(
      web.window.navigator.serviceWorker.controller == null,
      'A service worker controlled the smoke page.',
    );
    final serviceWorkerRegistrations = await web.window.navigator.serviceWorker
        .getRegistrations()
        .toDart;
    _expect(
      serviceWorkerRegistrations.toDart.isEmpty,
      'The smoke page registered a service worker.',
    );
    await _runAudioInputSmoke();

    final asr = FlutterASR();
    final resourcesBeforeInfo = web.window.performance
        .getEntriesByType('resource')
        .length;
    final info = await asr.runtime.info();
    _expect(
      info.platform.name == 'web',
      'runtime.info() reported a non-Web platform.',
    );
    _expect(
      !info.runtimeAvailable,
      'runtime.info() claimed un-packaged assets are available.',
    );
    _expect(
      info.workerApiAvailable == true,
      'runtime.info() did not report the Worker API.',
    );
    _expect(
      info.webAssemblySimd128Available == true,
      'runtime.info() did not report baseline SIMD128.',
    );
    _expect(
      info.effectiveThreads == null && info.apiVersion == null,
      'runtime.info() reported an unverified runtime value.',
    );
    _expect(
      web.window.performance.getEntriesByType('resource').length ==
          resourcesBeforeInfo,
      'runtime.info() started a worker or fetched an artifact.',
    );
    await asr.dispose();

    final base = Uri.base;
    final workerUrl = base.resolve('tinyasr-smoke/tinyasr_worker.js');
    final wasmUrl = base.resolve('tinyasr-smoke/tinyasr.wasm');
    await _expectCode(
      () => WebWorkerClient.start(
        workerUrl: base.resolve('tinyasr-smoke/missing_worker.js'),
        wasmUrl: wasmUrl,
        capabilitiesForTesting: const WebRuntimeCapabilities(
          workerAvailable: true,
          simd128Available: false,
          secureContext: false,
        ),
      ),
      AsrExceptionCode.unsupportedPlatform,
    );
    final recognizer = await _fetchBytes(
      base.resolve('tinyasr-smoke/recognizer.tzf'),
    );
    final vad = await _fetchBytes(
      base.resolve('tinyasr-smoke/silero_vad.onnx'),
    );
    final pcmBytes = await _fetchBytes(
      base.resolve('tinyasr-smoke/fleurs_en_f32le.pcm'),
    );
    _expect(
      pcmBytes.lengthInBytes % 4 == 0,
      'PCM fixture byte length is not divisible by four.',
    );
    final pcm = Float32List.view(
      pcmBytes.buffer,
      pcmBytes.offsetInBytes,
      pcmBytes.lengthInBytes ~/ 4,
    );
    final recognizerLength = recognizer.length;
    final recognizerFirst = recognizer.first;
    final recognizerLast = recognizer.last;
    final vadLength = vad.length;
    final vadFirst = vad.first;
    final pcmLength = pcm.length;
    final pcmFirst = pcm.first;
    final pcmLast = pcm.last;

    final client = await WebWorkerClient.start(
      workerUrl: workerUrl,
      wasmUrl: wasmUrl,
    );
    final initialMemory = client.initialWasmMemoryBytesForSmoke;
    _expect(
      initialMemory != null && initialMemory > 0,
      'Wasm memory size was not reported.',
    );
    final resourceCountBeforeLoad = web.window.performance
        .getEntriesByType('resource')
        .length;
    final model = await client.loadModel(recognizer, vad);
    final loadedMemory = client.wasmMemoryBytesAfterLoadForSmoke;
    _expect(
      loadedMemory != null && loadedMemory > initialMemory!,
      'The model load did not grow Wasm memory; memory-view refresh was not exercised.',
    );
    _expect(
      recognizer.length == recognizerLength,
      'Recognizer input was detached.',
    );
    _expect(
      recognizer.first == recognizerFirst && recognizer.last == recognizerLast,
      'Recognizer input changed.',
    );
    _expect(
      vad.length == vadLength && vad.first == vadFirst,
      'VAD input changed or was detached.',
    );
    _expect(
      web.window.performance.getEntriesByType('resource').length ==
          resourceCountBeforeLoad,
      'Loading the explicitly supplied model triggered a network request.',
    );

    final foreignClient = await WebWorkerClient.start(
      workerUrl: workerUrl,
      wasmUrl: wasmUrl,
    );
    await _expectCode(
      () => foreignClient.unloadModel(model),
      AsrExceptionCode.modelNotOwned,
    );
    await foreignClient.dispose();
    await foreignClient.dispose();

    final cancellation = CancellationToken();
    Timer(const Duration(milliseconds: 10), cancellation.cancel);
    await _expectCode(
      () => client.recognizePcm(model, 'en', pcm, cancellation: cancellation),
      AsrExceptionCode.cancelled,
    );

    var uiTicks = 0;
    final timer = web.window.setInterval(
      (() {
        uiTicks++;
      }).toJS,
      null,
      10,
    );
    final resourceCountBeforeRecognition = web.window.performance
        .getEntriesByType('resource')
        .length;
    final activeRecognition = client.recognizePcm(model, 'en', pcm);
    await _expectCode(
      () => client.recognizePcm(model, 'en', pcm),
      AsrExceptionCode.resourceBusy,
    );
    final segments = await activeRecognition;
    web.window.clearInterval(timer);
    _expect(
      segments.isNotEmpty,
      'TinyASR returned no segments for the licensed speech fixture.',
    );
    _expect(
      segments.any((segment) => segment.text.trim().isNotEmpty),
      'TinyASR returned only empty segments.',
    );
    _expect(
      uiTicks > 0,
      'The UI isolate did not service its timer during inference.',
    );
    _expect(
      pcm.length == pcmLength && pcm.first == pcmFirst && pcm.last == pcmLast,
      'PCM input changed or was detached.',
    );
    _expect(
      web.window.performance.getEntriesByType('resource').length ==
          resourceCountBeforeRecognition,
      'Recognition triggered a network request.',
    );

    await client.unloadModel(model);
    await _expectCode(
      () => client.recognizePcm(model, 'en', pcm),
      AsrExceptionCode.sessionClosed,
    );
    final reloaded = await client.loadModel(recognizer, vad);
    await client.unloadModel(reloaded);
    await client.dispose();
    await client.dispose();
    await _expectCode(
      () => client.loadModel(recognizer, vad),
      AsrExceptionCode.engineDisposed,
    );

    await _expectCode(
      () => WebWorkerClient.start(
        workerUrl: base.resolve('tinyasr-smoke/missing_worker.js'),
        wasmUrl: wasmUrl,
      ),
      AsrExceptionCode.runtimeUnavailable,
    );
    await _expectFault(base, 'crash');
    await _expectFault(base, 'invalid-reply');

    _status(
      'pass',
      'Dart backend=${const String.fromEnvironment('WEB_SMOKE_BACKEND')}; '
          'Chrome=${web.window.navigator.userAgent}; TinyASR API=10; '
          'threads=1; Wasm memory $initialMemory->$loadedMemory bytes; '
          'segments=${segments.length}; no COOP/COEP; no service worker.',
    );
  } on Object catch (error, stack) {
    _status('fail', '$error\n$stack');
  }
}

Future<void> _runAudioInputSmoke() async {
  final wavBytes = _pcm16MonoWav([-32768, 32767]);
  final blobUrl = web.URL.createObjectURL(
    web.Blob(<JSUint8Array>[wavBytes.toJS].toJS),
  );
  final file = XFile.scopedStorage(uri: blobUrl);
  try {
    final input = await AudioInputReader.open(FileAudioSource(file));
    final samples = (await input.samples.toList())
        .expand((chunk) => chunk)
        .toList();
    await input.close();
    _expect(
      input.sourceDuration == const Duration(microseconds: 125),
      'Web XFile duration was not preserved.',
    );
    _expect(
      samples.length == 2 && samples.first == -1,
      'Web XFile PCM was not normalized.',
    );
    _expect(
      (samples.last - (32767 / 32768)).abs() < 1e-7,
      'Web XFile PCM16 range changed.',
    );
  } finally {
    await file.dispose();
    web.URL.revokeObjectURL(blobUrl);
  }

  final floatBlobUrl = web.URL.createObjectURL(
    web.Blob(
      <JSUint8Array>[
        _float32MonoWav([-0.5, 0.75]).toJS,
      ].toJS,
    ),
  );
  final floatFile = XFile.scopedStorage(uri: floatBlobUrl);
  try {
    final input = await AudioInputReader.open(FileAudioSource(floatFile));
    final samples = (await input.samples.toList())
        .expand((chunk) => chunk)
        .toList();
    await input.close();
    _expect(
      samples.length == 2 && samples[0] == -0.5 && samples[1] == 0.75,
      'Web XFile float32 PCM was not normalized.',
    );
  } finally {
    await floatFile.dispose();
    web.URL.revokeObjectURL(floatBlobUrl);
  }

  await _expectCode(
    () => AudioInputReader.open(PathAudioSource('blob:opaque-browser-path')),
    AsrExceptionCode.unsupportedPlatform,
  );

  var listenCount = 0;
  final source = StreamController<Uint8List>(
    onListen: () {
      listenCount++;
    },
  );
  final input = await AudioInputReader.open(
    PcmStreamAudioSource(
      chunks: source.stream,
      sampleRate: 16000,
      channels: 1,
      encoding: PcmEncoding.s16le,
    ),
  );
  _expect(listenCount == 0, 'Web PCM stream subscribed before listen.');
  final samplesFuture = input.samples.toList();
  await Future<void>.delayed(Duration.zero);
  _expect(listenCount == 1, 'Web PCM stream did not subscribe on listen.');
  source
    ..add(Uint8List.fromList([0, 128, 0]))
    ..add(Uint8List.fromList([0, 255, 127]))
    ..close();
  final streamed = (await samplesFuture).expand((chunk) => chunk).toList();
  await input.close();
  _expect(
    streamed.length == 3 &&
        streamed.first == -1 &&
        (streamed.last - (32767 / 32768)).abs() < 1e-7,
    'Fragmented Web PCM did not normalize consistently.',
  );
}

Uint8List _pcm16MonoWav(List<int> samples) {
  final pcm = Uint8List(samples.length * 2);
  final pcmData = ByteData.sublistView(pcm);
  for (var index = 0; index < samples.length; index++) {
    pcmData.setInt16(index * 2, samples[index], Endian.little);
  }
  final format = Uint8List(16);
  ByteData.sublistView(format)
    ..setUint16(0, 1, Endian.little)
    ..setUint16(2, 1, Endian.little)
    ..setUint32(4, 16000, Endian.little)
    ..setUint32(8, 32000, Endian.little)
    ..setUint16(12, 2, Endian.little)
    ..setUint16(14, 16, Endian.little);
  final body = BytesBuilder(copy: false)
    ..add(ascii.encode('WAVE'))
    ..add(_wavChunk('fmt ', format))
    ..add(_wavChunk('data', pcm));
  final contents = body.takeBytes();
  final wave = Uint8List(8 + contents.length)
    ..setRange(0, 4, ascii.encode('RIFF'))
    ..setRange(8, 8 + contents.length, contents);
  ByteData.sublistView(wave).setUint32(4, contents.length, Endian.little);
  return wave;
}

Uint8List _float32MonoWav(List<double> samples) {
  final pcm = Uint8List(samples.length * 4);
  final pcmData = ByteData.sublistView(pcm);
  for (var index = 0; index < samples.length; index++) {
    pcmData.setFloat32(index * 4, samples[index], Endian.little);
  }
  final format = Uint8List(16);
  ByteData.sublistView(format)
    ..setUint16(0, 3, Endian.little)
    ..setUint16(2, 1, Endian.little)
    ..setUint32(4, 16000, Endian.little)
    ..setUint32(8, 64000, Endian.little)
    ..setUint16(12, 4, Endian.little)
    ..setUint16(14, 32, Endian.little);
  final body = BytesBuilder(copy: false)
    ..add(ascii.encode('WAVE'))
    ..add(_wavChunk('fmt ', format))
    ..add(_wavChunk('data', pcm));
  final contents = body.takeBytes();
  final wave = Uint8List(8 + contents.length)
    ..setRange(0, 4, ascii.encode('RIFF'))
    ..setRange(8, 8 + contents.length, contents);
  ByteData.sublistView(wave).setUint32(4, contents.length, Endian.little);
  return wave;
}

Uint8List _wavChunk(String id, Uint8List data) {
  final chunk = Uint8List(8 + data.length + (data.length.isOdd ? 1 : 0));
  chunk.setRange(0, 4, ascii.encode(id));
  ByteData.sublistView(chunk).setUint32(4, data.length, Endian.little);
  chunk.setRange(8, 8 + data.length, data);
  return chunk;
}

Future<void> _expectFault(Uri base, String mode) async {
  final client = await WebWorkerClient.start(
    workerUrl: base.resolve('tinyasr-smoke/fault_worker.js?mode=$mode'),
    wasmUrl: base.resolve('tinyasr-smoke/tinyasr.wasm'),
  );
  await _expectCode(
    () => client.loadModel(
      Uint8List.fromList([1, 2, 3]),
      Uint8List.fromList([4, 5, 6]),
    ),
    AsrExceptionCode.runtimeUnavailable,
  );
  await client.dispose();
}

Future<Uint8List> _fetchBytes(Uri uri) async {
  final response = await web.window.fetch(uri.toString().toJS).toDart;
  if (!response.ok)
    throw StateError('Smoke fixture request failed (${response.status}).');
  final buffer = await response.arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}

Future<void> _expectCode<T>(
  Future<T> Function() operation,
  AsrExceptionCode code,
) async {
  try {
    await operation();
  } on AsrException catch (error) {
    _expect(
      error.code == code,
      'Expected ${code.name}, got ${error.code.name}.',
    );
    return;
  }
  throw StateError('Expected ${code.name}, but the operation succeeded.');
}

void _expect(bool condition, String reason) {
  if (!condition) throw StateError(reason);
}

void _status(String status, String details) {
  web.document.documentElement?.setAttribute('data-tinyasr-smoke', status);
  if (web.document.body case final body?) body.textContent = details;
}
