import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cross_file/cross_file.dart';
import 'package:cross_file_platform_interface/cross_file_platform_interface.dart';
import 'package:cross_file_web/cross_file_web.dart'
    show WebScopedStorageXFileCreationParams;
import 'package:flutter/widgets.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart'
    show
        FlutterASR,
        CapabilityStatus,
        RuntimeState,
        tinyAsrPinnedApiVersion,
        tinyAsrPinnedRevision;
import 'package:flutter_tinyasr/src/audio/audio_input_reader.dart';
import 'package:flutter_tinyasr/src/audio/audio_source.dart';
import 'package:flutter_tinyasr/src/cancellation/cancellation_token.dart';
import 'package:flutter_tinyasr/src/errors/asr_exception.dart';
import 'package:flutter_tinyasr/src/model/asr_model.dart';
import 'package:flutter_tinyasr/src/model/catalog/model_catalog.dart';
import 'package:flutter_tinyasr/src/model/storage/browser_model_storage.dart';
import 'package:flutter_tinyasr/src/runtime/web/web_worker_client.dart';
import 'package:flutter_tinyasr/src/runtime/web/web_runtime_assets.dart';
import 'package:flutter_tinyasr/src/transcribe/transcript.dart'
    show
        AudioFormat,
        ModelCompression,
        PcmEncoding,
        TranscriptWord,
        TranscriptionOptions,
        TranscriptionProgress;
import 'package:flutter_tinyasr/src/transcribe/transcription_events.dart'
    show ReplaceTranscriptionEvent, TranscriptEventReducer;
import 'package:web/web.dart' as web;

void main() {
  runApp(const SizedBox.shrink());
  unawaited(_runSmoke());
}

Future<void> _runSmoke() async {
  _status('running', 'Preparing browser runtime smoke test.');
  try {
    if (Uri.base.queryParameters['tinyasr-lock-smoke'] == 'follower') {
      await _runStorageLockFollower();
      return;
    }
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
    if (await _runBrowserStorageSmoke()) return;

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
      !info.runtimeAvailable && info.state == RuntimeState.notInitialized,
      'runtime.info() reported the Web runtime as ready before its assets were checked.',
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
      info.languageIdentificationModelStatus == CapabilityStatus.unknown &&
          info.paragraphFormattingModelStatus == CapabilityStatus.unknown,
      'runtime.info() did not keep unloaded language identification capability unknown.',
    );
    _expect(
      info.engineRevision == tinyAsrPinnedRevision &&
          info.pinnedApiVersion == tinyAsrPinnedApiVersion &&
          info.selectedArtifact == null,
      'runtime.info() did not distinguish pinned metadata from selected runtime facts.',
    );
    _expect(
      web.window.performance.getEntriesByType('resource').length ==
          resourcesBeforeInfo,
      'runtime.info() started a worker or fetched an artifact.',
    );
    await asr.dispose();

    final base = Uri.parse(web.document.baseURI);
    final packagedAssets = await WebRuntimeAssets.load();
    final workerUrl = packagedAssets.workerUrl;
    final wasmUrl = packagedAssets.wasmUrl;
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
    final tinypar = await _fetchBytes(
      base.resolve('tinyasr-smoke/tinypar.tpar'),
    );
    final tinyparSha256 = sha256.convert(tinypar).toString();
    _expect(
      tinyparSha256 ==
          '0a1d94dd4580a67ba3a38946ff66681e2640bf02e411604410a12b6103896ac9',
      'TinyPar fixture did not match the pinned installed artifact checksum.',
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

    await _runPublicModelLifecycleSmoke(recognizer, vad, pcmBytes, base);

    final client = await WebWorkerClient.startPackaged();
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

    final foreignClient = await WebWorkerClient.startPackaged();
    await _expectCode(
      () => foreignClient.unloadModel(model),
      AsrExceptionCode.modelNotOwned,
    );
    await foreignClient.dispose();
    await foreignClient.dispose();

    final recognition = await client.startRecognition(model, 'en');
    final cancellation = CancellationToken();
    final activePush = recognition.push(
      Float32List.sublistView(pcm, 0, 32000),
      cancellation: cancellation,
    );
    cancellation.cancel();
    await _expectCode(() => activePush, AsrExceptionCode.cancelled);
    await recognition.cancel();

    await _expectCode(
      () => client.startLiveSession(
        model,
        'en',
        lowCpu: false,
        context: 'A malformed formatter must not poison this recognizer',
        paragraphModel: Uint8List.fromList([0, 0, 0]),
      ),
      AsrExceptionCode.modelCorrupted,
    );

    final cancelledFormattedSession = await client.startLiveSession(
      model,
      'en',
      lowCpu: false,
      context: 'Cancel this formatter session before recognition',
      paragraphModel: tinypar,
    );
    await cancelledFormattedSession.cancel();

    final formattedSession = await client.startLiveSession(
      model,
      'en',
      lowCpu: false,
      context: 'FLEURS short English speech with a preferred vocabulary',
      paragraphModel: tinypar,
    );
    for (var start = 0; start < pcm.length; start += 32000) {
      final end = (start + 32000).clamp(0, pcm.length);
      await formattedSession.push(Float32List.sublistView(pcm, start, end));
    }
    final formattedEvents = await formattedSession.finish();
    _expect(
      formattedEvents.isNotEmpty,
      'TinyPar live session returned no transcription events.',
    );
    final formattedReducer = TranscriptEventReducer(language: 'en');
    for (final event in formattedEvents) {
      formattedReducer.apply(event);
    }
    final formattedSnapshot = formattedReducer.finish();
    final unformattedSession = await client.startLiveSession(
      model,
      'en',
      lowCpu: false,
      context: 'A different per-session vocabulary hint',
    );
    for (var start = 0; start < pcm.length; start += 32000) {
      final end = (start + 32000).clamp(0, pcm.length);
      await unformattedSession.push(Float32List.sublistView(pcm, start, end));
    }
    final unformattedEvents = await unformattedSession.finish();
    _expect(
      !unformattedEvents.any((event) => event is ReplaceTranscriptionEvent),
      'TinyPar configuration leaked into a later live session.',
    );
    final unformattedReducer = TranscriptEventReducer(language: 'en');
    for (final event in unformattedEvents) {
      unformattedReducer.apply(event);
    }
    final unformattedSnapshot = unformattedReducer.finish();
    _expect(
      formattedSnapshot.text.isNotEmpty && unformattedSnapshot.text.isNotEmpty,
      'Formatted and unformatted sessions must both produce final snapshots.',
    );

    final formattedFile = await client.startRecognition(
      model,
      'en',
      context: 'FLEURS file transcription with TinyPar formatting',
      paragraphModel: tinypar,
    );
    final formattedFileWords = <TranscriptWord>[];
    for (var start = 0; start < pcm.length; start += 32000) {
      final end = (start + 32000).clamp(0, pcm.length);
      formattedFileWords.addAll(
        await formattedFile.push(Float32List.sublistView(pcm, start, end)),
      );
    }
    formattedFileWords.addAll(await formattedFile.finish());
    _expect(
      formattedFileWords.any((word) => word.text.trim().isNotEmpty),
      'TinyPar file transcription returned no words.',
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
    await _expectCode(
      () => WebWorkerClient.start(
        workerUrl: workerUrl,
        wasmUrl: base.resolve('tinyasr-smoke/wrong-mime.wasm'),
        expectedWorkerBuildId: packagedAssets.workerBuildId,
        expectedWasmSha256: packagedAssets.wasmSha256,
      ),
      AsrExceptionCode.runtimeUnavailable,
    );
    await _expectCode(
      () => WebWorkerClient.start(
        workerUrl: workerUrl,
        wasmUrl: base.resolve('tinyasr-smoke/missing.wasm'),
        expectedWorkerBuildId: packagedAssets.workerBuildId,
        expectedWasmSha256: packagedAssets.wasmSha256,
      ),
      AsrExceptionCode.runtimeUnavailable,
    );
    await _expectCode(
      () => WebWorkerClient.start(
        workerUrl: workerUrl,
        wasmUrl: wasmUrl,
        expectedWorkerBuildId: packagedAssets.workerBuildId,
        expectedWasmSha256: List.filled(64, '0').join(),
      ),
      AsrExceptionCode.runtimeUnavailable,
    );
    await _expectCode(
      () => WebWorkerClient.start(
        workerUrl: workerUrl,
        wasmUrl: wasmUrl,
        expectedWorkerBuildId: 'stale-worker-build',
        expectedWasmSha256: packagedAssets.wasmSha256,
      ),
      AsrExceptionCode.runtimeUnavailable,
    );
    await _expectFault(base, 'crash', wasmUrl);
    await _expectFault(base, 'invalid-reply', wasmUrl);

    _status(
      'pass',
      'Dart backend=${const String.fromEnvironment('WEB_SMOKE_BACKEND')}; '
          'Chrome=${web.window.navigator.userAgent}; TinyASR API=10; '
          'threads=1; Wasm memory $initialMemory->$loadedMemory bytes; '
          'TinyPar SHA-256=$tinyparSha256; '
          'formattedChars=${formattedSnapshot.text.length}; '
          'unformattedChars=${unformattedSnapshot.text.length}; '
          'outputsMatch=${formattedSnapshot.text == unformattedSnapshot.text}; '
          'formatReplaceEvents=${formattedEvents.whereType<ReplaceTranscriptionEvent>().length}; '
          'segments=${segments.length}; no COOP/COEP; no service worker.',
    );
  } on Object catch (error, stack) {
    final cause = error is AsrException ? error.cause : null;
    _status('fail', '$error${cause == null ? '' : ' cause=$cause'}\n$stack');
  }
}

Future<void> _runPublicModelLifecycleSmoke(
  Uint8List recognizer,
  Uint8List vad,
  Uint8List pcmBytes,
  Uri base,
) async {
  final recognizerFirst = recognizer.first;
  final recognizerLast = recognizer.last;
  final vadFirst = vad.first;
  final owner = FlutterASR();
  final foreign = FlutterASR();
  try {
    final info = await owner.runtime.info();
    _expect(
      !info.runtimeAvailable &&
          info.state == RuntimeState.notInitialized &&
          info.workerApiAvailable == true &&
          info.webAssemblySimd128Available == true &&
          info.apiVersion == null &&
          info.selectedArtifact == null,
      'runtime.info() did not report package capability without initializing the Wasm API: ${info.reason}',
    );
    final recognizerFile = _webFileFromBytes(recognizer, 'recognizer.tzf');
    final vadFile = _webFileFromBytes(vad, 'silero_vad.onnx');
    late final AsrModel model;
    try {
      model = await owner.model.load(
        recognizerFile.file,
        vad: vadFile.file,
        id: 'public-web-lifecycle-smoke',
      );
    } finally {
      await _disposeWebFile(recognizerFile);
      await _disposeWebFile(vadFile);
    }
    _expect(
      model.isLoaded && !model.isInstalled,
      'BYOM model state was wrong after load.',
    );
    final initializedInfo = await owner.runtime.info();
    _expect(
      initializedInfo.runtimeAvailable &&
          initializedInfo.state == RuntimeState.available &&
          initializedInfo.apiVersion == tinyAsrPinnedApiVersion &&
          initializedInfo.pinnedApiVersion == tinyAsrPinnedApiVersion &&
          initializedInfo.selectedArtifact == 'tinyasr.wasm' &&
          initializedInfo.effectiveThreads == 1 &&
          initializedInfo.recognizerModelStatus == CapabilityStatus.supported &&
          initializedInfo.paragraphFormattingModelStatus ==
              CapabilityStatus.supported &&
          initializedInfo.wavInputStatus == CapabilityStatus.supported &&
          initializedInfo.mp3InputStatus == CapabilityStatus.unknown &&
          initializedInfo.aacM4aInputStatus == CapabilityStatus.unknown &&
          initializedInfo.oggOpusInputStatus == CapabilityStatus.unknown &&
          initializedInfo.webmOpusInputStatus == CapabilityStatus.unknown &&
          initializedInfo.flacInputStatus == CapabilityStatus.unknown,
      'runtime.info() did not report the checked Web worker identity and thread count.',
    );
    _expect(
      model.languages.contains('en') && model.languages.contains('fa'),
      'The Web runtime did not return pinned model language metadata.',
    );
    final loadedSnapshot = await owner.monitor.snapshot(model: model);
    _expect(
      loadedSnapshot.models.single.isLoaded &&
          loadedSnapshot.models.single.activeSessions == 0 &&
          loadedSnapshot.wasmLinearMemoryBytes != null &&
          loadedSnapshot.wasmLinearMemoryBytes! > 0 &&
          loadedSnapshot.process.memoryBytes == null,
      'Monitoring did not report live model state and distinct Wasm memory.',
    );

    final wavBytes = _makeFloat32Wav(pcmBytes);
    final inputFile = _webFileFromBytes(wavBytes, 'fleurs_en.wav');
    final progress = <TranscriptionProgress>[];
    final wordBatches = <List<TranscriptWord>>[];
    final activeMonitoringSample = Completer<void>();
    var sawActiveSession = false;
    var sawWasmMemoryWhileActive = false;
    final monitoringSubscription = owner.monitor
        .stream(interval: const Duration(milliseconds: 20), model: model)
        .listen((snapshot) {
          if (snapshot.activeOperationCount == 0) return;
          sawActiveSession =
              sawActiveSession ||
              (snapshot.models.isNotEmpty &&
                  snapshot.models.single.isProcessing);
          sawWasmMemoryWhileActive =
              sawWasmMemoryWhileActive ||
              (snapshot.wasmLinearMemoryBytes ?? 0) > 0;
          if (sawActiveSession &&
              sawWasmMemoryWhileActive &&
              !activeMonitoringSample.isCompleted) {
            activeMonitoringSample.complete();
          }
        });
    try {
      final fromFileFuture = owner.transcribe.fromFile(
        inputFile.file,
        model: model,
        language: 'en',
        options: TranscriptionOptions(
          onWords: wordBatches.add,
          onProgress: progress.add,
        ),
      );
      await activeMonitoringSample.future.timeout(const Duration(seconds: 30));
      _expect(
        sawActiveSession && sawWasmMemoryWhileActive,
        'Monitoring did not report active model use and measured Wasm memory.',
      );
      final fromFile = await fromFileFuture;
      final fromBytes = await owner.transcribe.fromBytes(
        wavBytes,
        model: model,
        language: 'en',
      );
      final fromPcm = await owner.transcribe.fromPcm(
        pcmBytes,
        model: model,
        language: 'en',
        sampleRate: 16000,
        channels: 1,
        encoding: PcmEncoding.f32le,
      );
      _status('running', 'Running English live PCM inference.');
      final liveUpdates = await owner.transcribe
          .stream(
            _boundedPcmChunks(pcmBytes),
            model: model,
            language: 'en',
            sampleRate: 16000,
            channels: 1,
            encoding: PcmEncoding.f32le,
            lowCpu: true,
          )
          .toList();
      _expect(fromFile.text.isNotEmpty, 'Public Web transcription was empty.');
      _expect(
        liveUpdates.isNotEmpty &&
            liveUpdates.where((update) => update.isFinal).length == 1 &&
            liveUpdates.last.isFinal &&
            liveUpdates.last.text.isNotEmpty &&
            liveUpdates.last.language == 'en',
        'Live Web PCM streaming did not emit one nonempty final update.',
      );
      _expect(
        fromBytes.text == fromFile.text && fromPcm.text == fromFile.text,
        'Equivalent file, encoded-byte and PCM inputs returned different text.',
      );
      final completedSnapshot = await owner.monitor.snapshot(model: model);
      _expect(
        (completedSnapshot.models.single.totalTranscriptions ?? 0) >= 4 &&
            completedSnapshot.models.single.activeSessions == 0 &&
            completedSnapshot.activeOperationCount == 0,
        'Monitoring did not settle successful file and live operations.',
      );
      _expect(
        _sameWordIdentity(fromBytes.words, fromFile.words) &&
            _sameWordIdentity(fromPcm.words, fromFile.words),
        'Equivalent inputs returned different timed words: '
        'file=${_wordIdentity(fromFile.words)}; '
        'bytes=${_wordIdentity(fromBytes.words)}; '
        'pcm=${_wordIdentity(fromPcm.words)}.',
      );
      _expect(
        progress.isNotEmpty && progress.last.fraction == 1,
        'Public Web transcription progress did not complete from processed audio.',
      );
      _expect(
        _sameWordIdentity(
          wordBatches.expand((batch) => batch).toList(),
          fromFile.words,
        ),
        'Public Web transcription word batches did not match the final result.',
      );
      _expect(
        fromFile.hasSpeech == null,
        'The Web backend fabricated a speech-presence result.',
      );

      const compressedFixtures = <(AudioFormat, String)>[
        (AudioFormat.mp3, 'fleurs_en_test.mp3'),
        (AudioFormat.aacM4a, 'fleurs_en_test.m4a'),
        (AudioFormat.opusOgg, 'fleurs_en_test.opus.ogg'),
        (AudioFormat.opusWebM, 'fleurs_en_test.opus.webm'),
        (AudioFormat.flac, 'fleurs_en_test.flac'),
      ];
      for (final (format, fileName) in compressedFixtures) {
        final compressedBytes = await _fetchBytes(
          base.resolve('tinyasr-smoke/$fileName'),
        );
        final compressedFile = _webFileFromBytes(compressedBytes, fileName);
        try {
          final compressedFromFile = await owner.transcribe.fromFile(
            compressedFile.file,
            model: model,
            language: 'en',
          );
          final compressedFromBytes = await owner.transcribe.fromBytes(
            compressedBytes,
            model: model,
            language: 'en',
            format: format,
          );
          _expect(
            compressedFromFile.text.isNotEmpty,
            '$fileName did not produce recognized speech.',
          );
          _expect(
            compressedFromBytes.text == compressedFromFile.text &&
                _sameWordIdentity(
                  compressedFromBytes.words,
                  compressedFromFile.words,
                ),
            '$fileName byte and file inputs returned different results.',
          );
          _expect(
            (compressedFromFile.audioDuration - fromFile.audioDuration)
                    .inMilliseconds
                    .abs() <=
                10,
            '$fileName duration differed from the WAV reference by more than 10 ms.',
          );
          _expect(
            _sameWordIdentityWithinTolerance(
              compressedFromFile.words,
              fromFile.words,
              const Duration(milliseconds: 150),
            ),
            '$fileName word boundaries differed from the WAV reference by more than 150 ms.',
          );
          final compressedInfo = await owner.runtime.info();
          _expect(
            _compressedStatus(compressedInfo, format) ==
                CapabilityStatus.supported,
            '$fileName did not update its runtime capability to supported.',
          );
        } finally {
          await _disposeWebFile(compressedFile);
        }
      }

      final flacBytes = await _fetchBytes(
        base.resolve('tinyasr-smoke/fleurs_en_test.flac'),
      );
      final truncatedFlac = Uint8List.sublistView(flacBytes, 0, 16);
      final corruptFlac = Uint8List.fromList(flacBytes)
        ..setRange(5, 8, const [0x7f, 0xff, 0xff]);
      for (final malformed in [truncatedFlac, corruptFlac]) {
        await _expectCode(
          () => owner.transcribe.fromBytes(
            malformed,
            model: model,
            language: 'en',
            format: AudioFormat.flac,
          ),
          AsrExceptionCode.invalidAudio,
        );
        final malformedFile = _webFileFromBytes(malformed, 'malformed.flac');
        try {
          await _expectCode(
            () => owner.transcribe.fromFile(
              malformedFile.file,
              model: model,
              language: 'en',
            ),
            AsrExceptionCode.invalidAudio,
          );
        } finally {
          await _disposeWebFile(malformedFile);
        }
      }

      final mp3Bytes = await _fetchBytes(
        base.resolve('tinyasr-smoke/fleurs_en_test.mp3'),
      );
      await _expectCode(
        () => owner.transcribe.fromBytes(
          mp3Bytes,
          model: model,
          language: 'en',
          format: AudioFormat.flac,
        ),
        AsrExceptionCode.invalidAudio,
      );

      for (final fileName in [
        'reject_three_channel.flac',
        'reject_4khz.flac',
      ]) {
        final unsupported = await _fetchBytes(
          base.resolve('tinyasr-smoke/$fileName'),
        );
        await _expectCode(
          () => owner.transcribe.fromBytes(
            unsupported,
            model: model,
            language: 'en',
            format: AudioFormat.flac,
          ),
          AsrExceptionCode.unsupportedAudioFormat,
        );
        final unsupportedFile = _webFileFromBytes(unsupported, fileName);
        try {
          await _expectCode(
            () => owner.transcribe.fromFile(
              unsupportedFile.file,
              model: model,
              language: 'en',
            ),
            AsrExceptionCode.unsupportedAudioFormat,
          );
        } finally {
          await _disposeWebFile(unsupportedFile);
        }
      }

      final persianWavBytes = await _fetchBytes(
        base.resolve('tinyasr-smoke/fleurs_fa_test.wav'),
      );
      final persianPcmBytes = await _fetchBytes(
        base.resolve('tinyasr-smoke/fleurs_fa_f32le.pcm'),
      );
      final persianFile = _webFileFromBytes(persianWavBytes, 'fleurs_fa.wav');
      try {
        final persianFromFile = await owner.transcribe.fromFile(
          persianFile.file,
          model: model,
          language: 'fa',
        );
        final persianFromBytes = await owner.transcribe.fromBytes(
          persianWavBytes,
          model: model,
          language: 'fa',
        );
        final persianFromPcm = await owner.transcribe.fromPcm(
          persianPcmBytes,
          model: model,
          language: 'fa',
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.f32le,
        );
        _expect(
          persianFromFile.language == 'fa' &&
              persianFromFile.text.isNotEmpty &&
              RegExp(r'[\u0600-\u06FF]').hasMatch(persianFromFile.text),
          'The bilingual Web model did not return Persian speech text.',
        );
        _expect(
          persianFromBytes.text == persianFromFile.text &&
              persianFromPcm.text == persianFromFile.text,
          'Equivalent Persian file, encoded-byte and PCM inputs returned different text.',
        );
        _expect(
          _sameWordIdentity(persianFromBytes.words, persianFromFile.words) &&
              _sameWordIdentity(persianFromPcm.words, persianFromFile.words),
          'Equivalent Persian inputs returned different timed words.',
        );
      } finally {
        await _disposeWebFile(persianFile);
      }

      final silence = Uint8List(16000 * 4);
      _status('running', 'Running live PCM silence finalization.');
      final silentTranscript = await owner.transcribe.fromPcm(
        silence,
        model: model,
        language: 'en',
        sampleRate: 16000,
        channels: 1,
        encoding: PcmEncoding.f32le,
      );
      _expect(
        silentTranscript.text.isEmpty && silentTranscript.hasSpeech == null,
        'The Web backend treated empty recognition as proven silence or failed the silence input.',
      );
      final silentLiveUpdates = await owner.transcribe
          .stream(
            Stream<Uint8List>.value(silence),
            model: model,
            language: 'en',
            sampleRate: 16000,
            channels: 1,
            encoding: PcmEncoding.f32le,
          )
          .toList();
      _expect(
        silentLiveUpdates.where((update) => update.isFinal).length == 1 &&
            silentLiveUpdates.last.text.isEmpty,
        'Live Web silence input did not complete with one empty final snapshot.',
      );
      await _expectCode(
        () => owner.transcribe.fromPath(
          '/not-available-on-web.wav',
          model: model,
          language: 'en',
        ),
        AsrExceptionCode.unsupportedPlatform,
      );
      final cancelled = CancellationToken()..cancel();
      await _expectCode(
        () => owner.transcribe.fromPcm(
          pcmBytes,
          model: model,
          language: 'en',
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.f32le,
          options: TranscriptionOptions(cancellation: cancelled),
        ),
        AsrExceptionCode.cancelled,
      );
      await _expectCode(
        () =>
            owner.transcribe.fromBytes(wavBytes, model: model, language: 'zz'),
        AsrExceptionCode.unsupportedLanguage,
      );
    } finally {
      await monitoringSubscription.cancel();
      await _disposeWebFile(inputFile);
    }

    await _expectCode(
      () => foreign.model.warmup(model),
      AsrExceptionCode.modelNotOwned,
    );
    await owner.model.unload(model);
    await owner.model.unload(model);
    final unloaded = await owner.model.get(model.id);
    _expect(
      !unloaded.isLoaded,
      'The public model remained loaded after unload.',
    );
    await owner.model.warmup(unloaded);
    _expect(
      (await owner.model.get(model.id)).isLoaded,
      'The public model did not reload after warmup.',
    );
    await _expectCode(
      () => owner.model.remove(model.id),
      AsrExceptionCode.modelInUse,
    );
    await owner.model.unload(model);
    await owner.model.remove(model.id);
    await _expectCode(
      () => owner.model.get(model.id),
      AsrExceptionCode.modelNotInstalled,
    );
    _expect(
      recognizer.first == recognizerFirst &&
          recognizer.last == recognizerLast &&
          vad.first == vadFirst,
      'Removing the public Web model changed caller-owned input bytes.',
    );
    if (const bool.fromEnvironment('WEB_SMOKE_CUSTOM_URL')) {
      await _runCustomUrlSmoke(owner, pcmBytes, base);
    }
  } finally {
    await foreign.dispose();
    await owner.dispose();
  }
}

CapabilityStatus _compressedStatus(info, AudioFormat format) =>
    switch (format) {
      AudioFormat.mp3 => info.mp3InputStatus,
      AudioFormat.aacM4a => info.aacM4aInputStatus,
      AudioFormat.opusOgg => info.oggOpusInputStatus,
      AudioFormat.opusWebM => info.webmOpusInputStatus,
      AudioFormat.flac => info.flacInputStatus,
      AudioFormat.wav => info.wavInputStatus,
    };

Future<void> _runCustomUrlSmoke(
  FlutterASR owner,
  Uint8List pcmBytes,
  Uri base,
) async {
  _status('running', 'Downloading and recognizing with a custom URL model.');
  final catalog = await loadBundledModelCatalog();
  final entry = catalog['en-fa']!;
  final recognizer = entry.artifacts
      .singleWhere((binding) => binding.installName == 'recognizer')
      .artifact;
  final vad = entry.artifacts
      .singleWhere((binding) => binding.installName == 'vad')
      .artifact;
  const customRecognizerUrl = String.fromEnvironment(
    'WEB_SMOKE_CUSTOM_RECOGNIZER_URL',
  );
  const customRecognizerSha256 = String.fromEnvironment(
    'WEB_SMOKE_CUSTOM_RECOGNIZER_SHA256',
  );
  const customVadUrl = String.fromEnvironment('WEB_SMOKE_CUSTOM_VAD_URL');
  const customVadSha256 = String.fromEnvironment('WEB_SMOKE_CUSTOM_VAD_SHA256');
  final hasCustomOverrides = [
    customRecognizerUrl,
    customRecognizerSha256,
    customVadUrl,
    customVadSha256,
  ].any((value) => value.isNotEmpty);
  _expect(
    !hasCustomOverrides ||
        [
          customRecognizerUrl,
          customRecognizerSha256,
          customVadUrl,
          customVadSha256,
        ].every((value) => value.isNotEmpty),
    'The custom Web smoke source overrides are incomplete.',
  );
  _expect(
    hasCustomOverrides || recognizer.compression == vad.compression,
    'The pinned custom smoke pair needs a common compression setting.',
  );
  final model = await owner.model.downloadFromUrl(
    hasCustomOverrides ? Uri.parse(customRecognizerUrl) : recognizer.sourceUri,
    id: 'public-web-custom-url-smoke',
    sha256: hasCustomOverrides
        ? customRecognizerSha256
        : recognizer.sourceSha256,
    revision: 'custom-${entry.revision}',
    vadUri: hasCustomOverrides ? Uri.parse(customVadUrl) : vad.sourceUri,
    vadSha256: hasCustomOverrides ? customVadSha256 : vad.sourceSha256,
    compression: hasCustomOverrides
        ? ModelCompression.none
        : recognizer.compression,
  );
  _expect(
    model.sourceKind == ModelSourceKind.customUrl &&
        model.isInstalled &&
        !model.isLoaded,
    'The custom URL install loaded a model implicitly or lost its source kind.',
  );
  await owner.model.warmup(model);
  final loaded = await owner.model.get(model.id);
  _expect(
    loaded.isLoaded && loaded.languages.contains('en'),
    'The custom URL model did not warm with its runtime language metadata.',
  );
  final transcript = await owner.transcribe.fromPcm(
    pcmBytes,
    model: loaded,
    language: 'en',
    sampleRate: 16000,
    channels: 1,
    encoding: PcmEncoding.f32le,
  );
  _expect(
    transcript.text.isNotEmpty,
    'The custom URL model returned empty public transcription.',
  );
  final languageEntry = catalog['tinylid']!;
  final tinylid = languageEntry.artifacts
      .singleWhere((binding) => binding.installName == 'tinylid')
      .artifact;
  final languageVad = languageEntry.artifacts
      .singleWhere((binding) => binding.installName == 'vad')
      .artifact;
  const customTinylidUrl = String.fromEnvironment(
    'WEB_SMOKE_CUSTOM_TINYLID_URL',
  );
  const customTinylidSha256 = String.fromEnvironment(
    'WEB_SMOKE_CUSTOM_TINYLID_SHA256',
  );
  _expect(
    customTinylidUrl.isNotEmpty && customTinylidSha256.isNotEmpty,
    'The custom Web TinyLID smoke source overrides are incomplete.',
  );
  _expect(
    tinylid.installedSha256 == customTinylidSha256 &&
        languageVad.installedSha256 == customVadSha256,
    'The custom TinyLID/VAD smoke inputs do not match the pinned installed bytes.',
  );
  final languageModel = await owner.model.downloadFromUrl(
    Uri.parse(customTinylidUrl),
    id: 'public-web-custom-tinylid-smoke',
    sha256: customTinylidSha256,
    revision: 'custom-${languageEntry.revision}',
    vadUri: Uri.parse(customVadUrl),
    vadSha256: customVadSha256,
    kind: ModelKind.languageIdentification,
    compression: ModelCompression.none,
  );
  _expect(
    languageModel.kind == ModelKind.languageIdentification &&
        languageModel.isInstalled &&
        !languageModel.isLoaded,
    'The custom TinyLID install loaded implicitly or lost its model kind.',
  );
  await owner.model.warmup(languageModel);
  final loadedLanguageModel = await owner.model.get(languageModel.id);
  _expect(
    loadedLanguageModel.languages.toSet().containsAll(['en', 'fa', 'de']),
    'TinyLID did not expose actual English, Persian and German language codes.',
  );
  final runtimeInfo = await owner.runtime.info();
  _expect(
    runtimeInfo.languageIdentificationModelStatus == CapabilityStatus.supported,
    'Web runtime metadata did not expose TinyLID support after model load.',
  );

  final englishFile = _webFileFromBytes(
    _makeFloat32Wav(pcmBytes),
    'english-f32.wav',
  );
  final persianPcm = await _fetchBytes(
    base.resolve('tinyasr-smoke/fleurs_fa_f32le.pcm'),
  );
  final persianFile = _webFileFromBytes(
    _makeFloat32Wav(persianPcm),
    'persian-f32.wav',
  );
  try {
    final englishDetection = await owner.language.detect(
      englishFile.file,
      model: loadedLanguageModel,
      candidates: const ['en', 'fa'],
    );
    final persianDetection = await owner.language.detect(
      persianFile.file,
      model: loadedLanguageModel,
      candidates: const ['en', 'fa'],
    );
    final persianOutsideCandidate = await owner.language.detect(
      persianFile.file,
      model: loadedLanguageModel,
      candidates: const ['en'],
    );
    _expect(
      englishDetection.language == 'en' && englishDetection.hasSpeech == true,
      'TinyLID did not detect English speech from a browser XFile.',
    );
    _expect(
      persianDetection.language == 'fa' && persianDetection.hasSpeech == true,
      'TinyLID did not detect Persian speech from a browser XFile.',
    );
    _expect(
      (persianOutsideCandidate.language == null ||
              persianOutsideCandidate.language == 'en') &&
          ((persianOutsideCandidate.language == null) ==
              (persianOutsideCandidate.probability == null)) &&
          persianOutsideCandidate.hasSpeech == true,
      'TinyLID returned an invalid code or probability for one candidate.',
    );
    print(
      'WEB_TINYLID english=${englishDetection.language}/${englishDetection.probability} '
      'persian_fa_ir=${persianDetection.language}/${persianDetection.probability} '
      'outside_en=${persianOutsideCandidate.language}/${persianOutsideCandidate.probability} '
      'codes=${loadedLanguageModel.languages.length}',
    );

    final automaticEnglish = await owner.transcribe.fromPcm(
      pcmBytes,
      model: loaded,
      language: 'auto',
      languageModel: loadedLanguageModel,
      candidates: const ['en', 'fa'],
      sampleRate: 16000,
      channels: 1,
      encoding: PcmEncoding.f32le,
    );
    final automaticPersian = await owner.transcribe.fromPcm(
      persianPcm,
      model: loaded,
      language: 'auto',
      languageModel: loadedLanguageModel,
      candidates: const ['en', 'fa'],
      sampleRate: 16000,
      channels: 1,
      encoding: PcmEncoding.f32le,
    );
    _expect(
      automaticEnglish.language == 'en' && automaticEnglish.text.isNotEmpty,
      'Auto recognition did not select English exactly once.',
    );
    _expect(
      automaticPersian.language == 'fa' &&
          automaticPersian.text.isNotEmpty &&
          RegExp(r'[\u0600-\u06FF]').hasMatch(automaticPersian.text),
      'Auto recognition did not select Persian exactly once.',
    );
    final livePcmLength = pcmBytes.length < 16000 * 4 * 4
        ? pcmBytes.length
        : 16000 * 4 * 4;
    final livePcm = Uint8List.sublistView(pcmBytes, 0, livePcmLength);
    final automaticLive = await owner.transcribe
        .stream(
          _pacedPcmChunks(livePcm),
          model: loaded,
          language: 'auto',
          languageModel: loadedLanguageModel,
          candidates: const ['en', 'fa'],
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.f32le,
        )
        .toList();
    _expect(
      automaticLive.length > 0 &&
          automaticLive.where((update) => update.isFinal).length == 1 &&
          automaticLive.last.language == 'en' &&
          automaticLive.last.text.isNotEmpty,
      'Live auto recognition did not replay the buffered English prefix.',
    );
    await _expectCode(
      () => owner.transcribe.fromPcm(
        pcmBytes,
        model: loaded,
        language: 'auto',
        languageModel: loadedLanguageModel,
        candidates: const ['de'],
        sampleRate: 16000,
        channels: 1,
        encoding: PcmEncoding.f32le,
      ),
      AsrExceptionCode.unsupportedLanguage,
    );
    await _expectCode(
      () => owner.transcribe.fromPcm(
        persianPcm,
        model: loaded,
        language: 'auto',
        languageModel: loadedLanguageModel,
        candidates: const ['en'],
        sampleRate: 16000,
        channels: 1,
        encoding: PcmEncoding.f32le,
      ),
      AsrExceptionCode.languageUndetermined,
    );
    await _expectCode(
      () => owner.transcribe.fromPcm(
        pcmBytes,
        model: loaded,
        language: 'auto',
        languageModel: loaded,
        candidates: const ['en'],
        sampleRate: 16000,
        channels: 1,
        encoding: PcmEncoding.f32le,
      ),
      AsrExceptionCode.modelIncompatible,
    );
    final silence = Uint8List(16000 * 4);
    final silentFile = _webFileFromBytes(
      _makeFloat32Wav(silence),
      'silence-f32.wav',
    );
    try {
      final silentDetection = await owner.language.detect(
        silentFile.file,
        model: loadedLanguageModel,
        candidates: const ['en', 'fa'],
      );
      _expect(
        silentDetection.language == null &&
            silentDetection.probability == null &&
            silentDetection.hasSpeech == false,
        'TinyLID did not return its explicit no-speech result for silence.',
      );
      await _expectCode(
        () => owner.transcribe.fromPcm(
          silence,
          model: loaded,
          language: 'auto',
          languageModel: loadedLanguageModel,
          candidates: const ['en', 'fa'],
          sampleRate: 16000,
          channels: 1,
          encoding: PcmEncoding.f32le,
        ),
        AsrExceptionCode.languageUndetermined,
      );
    } finally {
      await _disposeWebFile(silentFile);
    }
    _expect(
      (await owner.transcribe.fromPcm(
        pcmBytes,
        model: loaded,
        language: 'en',
        sampleRate: 16000,
        channels: 1,
        encoding: PcmEncoding.f32le,
      )).text.isNotEmpty,
      'A language-detection error left later explicit recognition unusable.',
    );
  } finally {
    await _disposeWebFile(englishFile);
    await _disposeWebFile(persianFile);
    await owner.model.unload(loadedLanguageModel);
    await owner.model.remove(loadedLanguageModel.id);
    await owner.model.unload(loaded);
    await owner.model.remove(model.id);
  }
}

_WebSmokeFile _webFileFromBytes(Uint8List bytes, String name) {
  final file = web.File(<web.BlobPart>[bytes.toJS].toJS, name);
  final params = WebScopedStorageXFileCreationParams.fromBlob(file);
  final platformFile = PlatformScopedStorageXFile(params);
  return _WebSmokeFile(_SmokeXFile(platformFile));
}

Future<void> _disposeWebFile(_WebSmokeFile file) async {
  await file.file.dispose();
}

final class _WebSmokeFile {
  const _WebSmokeFile(this.file);

  final XFile file;
}

final class _SmokeXFile extends XFile {
  // ignore: invalid_use_of_internal_member
  _SmokeXFile(super.platform);
}

Uint8List _makeFloat32Wav(Uint8List pcmBytes) {
  if (pcmBytes.isEmpty || pcmBytes.lengthInBytes % 4 != 0) {
    throw StateError('The float32 fixture must contain complete PCM samples.');
  }
  final bytes = Uint8List(44 + pcmBytes.lengthInBytes);
  final data = ByteData.sublistView(bytes);
  bytes.setRange(0, 4, ascii.encode('RIFF'));
  data.setUint32(4, 36 + pcmBytes.lengthInBytes, Endian.little);
  bytes.setRange(8, 12, ascii.encode('WAVE'));
  bytes.setRange(12, 16, ascii.encode('fmt '));
  data
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 3, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, 16000, Endian.little)
    ..setUint32(28, 64000, Endian.little)
    ..setUint16(32, 4, Endian.little)
    ..setUint16(34, 32, Endian.little);
  bytes.setRange(36, 40, ascii.encode('data'));
  data.setUint32(40, pcmBytes.lengthInBytes, Endian.little);
  bytes.setRange(44, bytes.length, pcmBytes);
  return bytes;
}

List<String> _wordIdentity(List<TranscriptWord> words) => words
    .map(
      (word) =>
          '${word.text}:${word.start.inMicroseconds}:${word.end.inMicroseconds}:${word.join}',
    )
    .toList(growable: false);

bool _sameWordIdentity(List<TranscriptWord> left, List<TranscriptWord> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    final leftWord = left[index];
    final rightWord = right[index];
    if (leftWord.text != rightWord.text ||
        leftWord.start != rightWord.start ||
        leftWord.end != rightWord.end ||
        leftWord.join != rightWord.join) {
      return false;
    }
  }
  return true;
}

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

Future<bool> _runBrowserStorageSmoke() async {
  const phaseKey = 'tinyasr-browser-storage-smoke-v1';
  final backend = const String.fromEnvironment('WEB_SMOKE_BACKEND');
  final opfsModelId = 'storage-opfs-$backend';
  final idbModelId = 'storage-idb-$backend';
  final phase = web.window.sessionStorage.getItem(phaseKey);

  if (phase == 'site-data-cleared') {
    final resourcesBeforeOpen = web.window.performance
        .getEntriesByType('resource')
        .length;
    final storage = await BrowserModelStorage.open();
    _expect(
      (await storage.installed()).isEmpty,
      'Cleared browser model data reappeared as an installed model.',
    );
    _expect(
      web.window.performance.getEntriesByType('resource').length ==
          resourcesBeforeOpen,
      'Opening after browser model site-data removal triggered a network request.',
    );
    await storage.close();
    web.window.sessionStorage.removeItem(phaseKey);
    return false;
  }

  if (phase == null) {
    final storage = await BrowserModelStorage.open();
    _expect(
      storage.info.adapter == BrowserStorageAdapter.opfs,
      'Chrome did not select OPFS as the primary storage adapter.',
    );
    final resourcesBefore = web.window.performance
        .getEntriesByType('resource')
        .length;
    await storage.install(
      _storageFixture(
        id: opfsModelId,
        sourceKind: ModelSourceKind.catalog,
        revision: 'controlled-opfs-v1',
        recognizer: [1, 2, 3, 4],
        vad: [8, 9, 10],
      ),
    );
    _expect(
      await storage.isInstalled(opfsModelId),
      'OPFS model was not installed.',
    );
    _expect(
      (await storage.readArtifact(opfsModelId, 'recognizer')).join(',') ==
          '1,2,3,4',
      'OPFS artifact read did not preserve the controlled bytes.',
    );
    _expect(
      web.window.performance.getEntriesByType('resource').length ==
          resourcesBefore,
      'Installing or reading a browser model triggered a network request.',
    );
    await storage.close();
    web.window.sessionStorage.setItem(phaseKey, 'opfs');
    web.window.location.reload();
    return true;
  }

  if (phase == 'opfs') {
    final storage = await BrowserModelStorage.open();
    _expect(
      storage.info.adapter == BrowserStorageAdapter.opfs,
      'OPFS adapter selection changed after the browser reload.',
    );
    _expect(
      await storage.isInstalled(opfsModelId),
      'The OPFS model did not survive the browser reload.',
    );
    final opfsManifest = await storage.manifest(opfsModelId);
    _expect(
      opfsManifest?.revision == 'controlled-opfs-v1' &&
          opfsManifest?.sourceKind == ModelSourceKind.catalog,
      'The OPFS revision or model identity changed after reload.',
    );
    _expect(
      (await storage.readArtifact(opfsModelId, 'vad')).join(',') == '8,9,10',
      'The OPFS VAD artifact was not readable after reload.',
    );
    final opfsResourcesBeforeEviction = web.window.performance
        .getEntriesByType('resource')
        .length;
    await storage.evictArtifactForTesting(opfsManifest!.artifacts.first.sha256);
    _expect(
      !await storage.isInstalled(opfsModelId),
      'An externally missing OPFS artifact remained reported as installed.',
    );
    _expect(
      web.window.performance.getEntriesByType('resource').length ==
          opfsResourcesBeforeEviction,
      'Detecting an evicted OPFS artifact triggered a network request.',
    );
    await _verifySharedDependencyRetention(storage, backend, 'opfs');

    final indexedDb = await BrowserModelStorage.open(
      preference: BrowserStoragePreference.indexedDbForTesting,
    );
    _expect(
      indexedDb.info.adapter == BrowserStorageAdapter.indexedDb,
      'IndexedDB fallback selection was not exercised.',
    );
    await indexedDb.install(
      _storageFixture(
        id: idbModelId,
        sourceKind: ModelSourceKind.customUrl,
        revision: 'controlled-indexeddb-v1',
        recognizer: [5, 6, 7, 8],
        vad: [8, 9, 10],
      ),
    );
    await storage.close();
    await indexedDb.close();
    web.window.sessionStorage.setItem(phaseKey, 'indexeddb');
    web.window.location.reload();
    return true;
  }

  if (phase != 'indexeddb') {
    throw StateError('Unknown browser storage smoke phase: $phase');
  }

  final indexedDb = await BrowserModelStorage.open(
    preference: BrowserStoragePreference.indexedDbForTesting,
  );
  final resourcesBefore = web.window.performance
      .getEntriesByType('resource')
      .length;
  _expect(
    await indexedDb.isInstalled(idbModelId),
    'The IndexedDB model did not survive the browser reload.',
  );
  final idbManifest = await indexedDb.manifest(idbModelId);
  _expect(
    idbManifest?.revision == 'controlled-indexeddb-v1' &&
        idbManifest?.sourceKind == ModelSourceKind.customUrl,
    'The IndexedDB revision or model identity changed after reload.',
  );
  _expect(
    (await indexedDb.readArtifact(idbModelId, 'recognizer')).join(',') ==
        '5,6,7,8',
    'IndexedDB artifact read did not preserve the controlled bytes.',
  );
  _expect(
    web.window.performance.getEntriesByType('resource').length ==
        resourcesBefore,
    'Opening the installed model triggered a network request.',
  );
  await _verifyManifestKeyIsolation(backend);

  await _verifySharedDependencyRetention(indexedDb, backend, 'indexeddb');

  for (final (label, preference) in [
    ('opfs', BrowserStoragePreference.automatic),
    ('indexeddb', BrowserStoragePreference.indexedDbForTesting),
  ]) {
    for (final (boundary, artifactIndex) in [
      (BrowserStorageWriteBoundary.afterStagingRecord, -1),
      (BrowserStorageWriteBoundary.afterArtifactWrite, 0),
      (BrowserStorageWriteBoundary.afterArtifactWrite, 1),
      (BrowserStorageWriteBoundary.beforeManifestCommit, -1),
    ]) {
      await _verifyStorageWriteFailureBoundary(
        backend: backend,
        label: label,
        preference: preference,
        boundary: boundary,
        artifactIndex: artifactIndex,
      );
    }
    await _verifyStorageCancellation(backend, label, preference);
  }
  await _verifyStorageCrossTabLock(backend);

  final evictedId = 'storage-evicted-$backend';
  final evicted = _storageFixture(
    id: evictedId,
    sourceKind: ModelSourceKind.customUrl,
    revision: 'externally-evicted',
    recognizer: [81, 82],
    vad: [91, 92],
  );
  await indexedDb.install(evicted);
  await indexedDb.evictArtifactForTesting(evicted.artifacts.first.sha256);
  _expect(
    !await indexedDb.isInstalled(evictedId),
    'An externally missing artifact remained reported as installed.',
  );
  await indexedDb.remove(idbModelId);
  await indexedDb.close();
  await _clearBrowserModelSiteData();
  web.window.sessionStorage.setItem(phaseKey, 'site-data-cleared');
  web.window.location.reload();
  return true;
}

Future<void> _verifyManifestKeyIsolation(String backend) async {
  final storage = await BrowserModelStorage.open(
    preference: BrowserStoragePreference.indexedDbForTesting,
  );
  const firstId = 'storage-identity-first';
  const secondId = 'storage-identity-second';
  final first = await storage.install(
    _storageFixture(
      id: firstId,
      sourceKind: ModelSourceKind.catalog,
      revision: 'identity-first',
      recognizer: [121, 122],
      vad: [123, 124],
    ),
  );
  await storage.install(
    _storageFixture(
      id: secondId,
      sourceKind: ModelSourceKind.customUrl,
      revision: 'identity-second',
      recognizer: [125, 126],
      vad: [127, 128],
    ),
  );
  final mismatched = Map<String, Object?>.from(first.toJson())
    ..['id'] = secondId;
  await _rewriteStoredManifestForSmoke(firstId, mismatched);
  _expect(
    await storage.manifest(firstId) == null,
    'A manifest with a mismatched storage key remained installed.',
  );
  final second = await storage.manifest(secondId);
  _expect(
    second?.revision == 'identity-second' &&
        (await storage.readArtifact(secondId, 'recognizer')).join(',') ==
            '125,126',
    'A corrupt manifest removed or exposed another model installation ($backend).',
  );
  await storage.close();
}

Future<void> _rewriteStoredManifestForSmoke(
  String id,
  Map<String, Object?> manifest,
) async {
  const databaseName = 'flutter-tinyasr-models-v1';
  final openRequest = web.window.indexedDB.open(databaseName, 2);
  final databaseResult = Completer<web.IDBDatabase>();
  openRequest.onsuccess = ((web.Event _) {
    if (!databaseResult.isCompleted) {
      databaseResult.complete(openRequest.result as web.IDBDatabase);
    }
  }).toJS;
  openRequest.onerror = ((web.Event _) {
    if (!databaseResult.isCompleted) {
      databaseResult.completeError(
        StateError('Could not open IndexedDB for manifest corruption smoke.'),
      );
    }
  }).toJS;
  final database = await databaseResult.future;
  final transaction = database.transaction('models'.toJS, 'readwrite');
  final completed = Completer<void>();
  transaction.oncomplete = ((web.Event _) {
    if (!completed.isCompleted) completed.complete();
  }).toJS;
  transaction.onerror = ((web.Event _) {
    if (!completed.isCompleted) {
      completed.completeError(
        StateError('Could not write the corrupted smoke manifest.'),
      );
    }
  }).toJS;
  transaction.onabort = ((web.Event _) {
    if (!completed.isCompleted) {
      completed.completeError(
        StateError('IndexedDB aborted the manifest corruption smoke.'),
      );
    }
  }).toJS;
  transaction.objectStore('models').put(jsonEncode(manifest).toJS, id.toJS);
  await completed.future;
  database.close();
}

Future<void> _verifySharedDependencyRetention(
  BrowserModelStorage storage,
  String backend,
  String label,
) async {
  final sharedVad = Uint8List.fromList([31, 32, 33]);
  final sharedVadDigest = sha256.convert(sharedVad).toString();
  final firstId = 'storage-shared-a-$backend-$label';
  final secondId = 'storage-shared-b-$backend-$label';
  await storage.install(
    BrowserModelInstallation(
      id: firstId,
      sourceKind: ModelSourceKind.catalog,
      kind: ModelKind.recognizer,
      languages: const [],
      revision: 'shared-vad-a',
      artifacts: [
        _storageArtifact('recognizer', [11, 12]),
        BrowserModelArtifactInput(
          name: 'vad',
          sha256: sharedVadDigest,
          bytes: sharedVad,
        ),
      ],
    ),
  );
  await storage.install(
    BrowserModelInstallation(
      id: secondId,
      sourceKind: ModelSourceKind.customUrl,
      kind: ModelKind.recognizer,
      languages: const [],
      revision: 'shared-vad-b',
      artifacts: [
        _storageArtifact('recognizer', [13, 14]),
        BrowserModelArtifactInput(
          name: 'vad',
          sha256: sharedVadDigest,
          bytes: sharedVad,
        ),
      ],
    ),
  );
  await storage.remove(firstId);
  _expect(
    (await storage.readArtifact(secondId, 'vad')).join(',') == '31,32,33',
    'Removing a $label model removed a dependency still used by another.',
  );
}

Future<void> _clearBrowserModelSiteData() async {
  const databaseName = 'flutter-tinyasr-models-v1';
  const opfsDirectory = 'flutter-tinyasr-models-v1';
  final request = web.window.indexedDB.deleteDatabase(databaseName);
  final completed = Completer<void>();
  request.onsuccess = ((web.Event _) {
    if (!completed.isCompleted) completed.complete();
  }).toJS;
  request.onerror = ((web.Event _) {
    if (!completed.isCompleted) {
      completed.completeError(
        StateError('Could not clear the browser model IndexedDB database.'),
      );
    }
  }).toJS;
  request.onblocked = ((web.Event _) {
    if (!completed.isCompleted) {
      completed.completeError(
        StateError(
          'Browser model IndexedDB remained open during data removal.',
        ),
      );
    }
  }).toJS;
  await completed.future;

  final root = await web.window.navigator.storage.getDirectory().toDart;
  try {
    await root
        .removeEntry(
          opfsDirectory,
          web.FileSystemRemoveOptions(recursive: true),
        )
        .toDart;
  } on Object catch (error) {
    if (!error.toString().toLowerCase().contains('notfounderror')) rethrow;
  }
}

Future<void> _runStorageLockFollower() async {
  final backend = const String.fromEnvironment('WEB_SMOKE_BACKEND');
  final prefix = 'tinyasr-storage-lock-$backend';
  final id = 'storage-cross-tab-$backend';
  web.window.localStorage.setItem('$prefix-ready', 'ready');
  try {
    await _waitForStorageMarker('$prefix-start', 'start');
    final storage = await BrowserModelStorage.open();
    final installed = await storage.isInstalled(id);
    await storage.close();
    web.window.localStorage.setItem(
      '$prefix-result',
      installed ? 'installed' : 'missing',
    );
    _expect(
      installed,
      'A second browser tab could not observe the committed install.',
    );
    _status('pass', 'Second-tab install visibility completed.');
  } on Object catch (error) {
    web.window.localStorage.setItem('$prefix-result', 'error:$error');
    rethrow;
  }
}

Future<void> _verifyStorageCrossTabLock(String backend) async {
  final prefix = 'tinyasr-storage-lock-$backend';
  final id = 'storage-cross-tab-$backend';
  for (final suffix in ['ready', 'start', 'result']) {
    web.window.localStorage.removeItem('$prefix-$suffix');
  }
  final followerUrl = Uri.base
      .replace(queryParameters: {'tinyasr-lock-smoke': 'follower'})
      .toString();
  final follower = web.window.open(
    followerUrl,
    'tinyasr-storage-lock-follower',
  );
  _expect(follower != null, 'Chrome blocked the controlled second-tab smoke.');
  try {
    await _waitForStorageMarker('$prefix-ready', 'ready');
    final storage = await BrowserModelStorage.open(
      faultInjector: (boundary, _) async {
        if (boundary == BrowserStorageWriteBoundary.afterStagingRecord) {
          web.window.localStorage.setItem('$prefix-start', 'start');
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
      },
    );
    await storage.install(
      _storageFixture(
        id: id,
        sourceKind: ModelSourceKind.catalog,
        revision: 'cross-tab-commit',
        recognizer: [111, 112],
        vad: [113, 114],
      ),
    );
    await storage.close();
    final result = await _waitForStorageResult('$prefix-result');
    _expect(
      result == 'installed',
      'The second tab observed incomplete or failed storage: $result.',
    );
  } finally {
    follower?.close();
  }
}

Future<void> _waitForStorageMarker(String key, String expected) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (DateTime.now().isBefore(deadline)) {
    if (web.window.localStorage.getItem(key) == expected) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw StateError('Timed out waiting for browser storage marker $key.');
}

Future<String> _waitForStorageResult(String key) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (DateTime.now().isBefore(deadline)) {
    final result = web.window.localStorage.getItem(key);
    if (result != null) return result;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  throw StateError('Timed out waiting for browser storage result $key.');
}

Future<void> _verifyStorageWriteFailureBoundary({
  required String backend,
  required String label,
  required BrowserStoragePreference preference,
  required BrowserStorageWriteBoundary boundary,
  required int artifactIndex,
}) async {
  final id = 'storage-protected-$backend-$label';
  final storage = await BrowserModelStorage.open(preference: preference);
  final invalidId = '$id-unverified';
  await _expectCode(
    () => storage.install(
      BrowserModelInstallation(
        id: invalidId,
        sourceKind: ModelSourceKind.catalog,
        kind: ModelKind.recognizer,
        languages: const [],
        revision: 'hash-mismatch',
        artifacts: [
          BrowserModelArtifactInput(
            name: 'recognizer',
            sha256: List.filled(64, '0').join(),
            bytes: Uint8List.fromList([1, 2, 3]),
          ),
        ],
      ),
    ),
    AsrExceptionCode.modelCorrupted,
  );
  _expect(
    !await storage.isInstalled(invalidId),
    '$label published an artifact with a mismatched content hash.',
  );
  await storage.install(
    _storageFixture(
      id: id,
      sourceKind: ModelSourceKind.catalog,
      revision: 'valid-before-failure',
      recognizer: [41, 42, 43],
      vad: [51, 52],
    ),
  );
  await storage.close();

  final faulted = await BrowserModelStorage.open(
    preference: preference,
    faultInjector: (reachedBoundary, reachedArtifactIndex) async {
      if (reachedBoundary == boundary &&
          reachedArtifactIndex == artifactIndex) {
        throw const AsrException(
          AsrExceptionCode.insufficientStorage,
          'Injected browser quota failure.',
        );
      }
    },
  );
  await _expectCode(
    () => faulted.install(
      _storageFixture(
        id: id,
        sourceKind: ModelSourceKind.catalog,
        revision: 'must-not-publish',
        recognizer: [61, 62, 63],
        vad: [71, 72],
      ),
    ),
    AsrExceptionCode.insufficientStorage,
  );
  final preserved = await faulted.manifest(id);
  _expect(
    preserved?.revision == 'valid-before-failure',
    '$label failure at ${boundary.name} changed the previous valid manifest.',
  );
  _expect(
    (await faulted.readArtifact(id, 'recognizer')).join(',') == '41,42,43',
    '$label failure at ${boundary.name} changed the previous artifact bytes.',
  );
  await faulted.recover();
  await faulted.close();
}

Future<void> _verifyStorageCancellation(
  String backend,
  String label,
  BrowserStoragePreference preference,
) async {
  final id = 'storage-cancelled-$backend-$label';
  final initial = await BrowserModelStorage.open(preference: preference);
  await initial.install(
    _storageFixture(
      id: id,
      sourceKind: ModelSourceKind.customUrl,
      revision: 'valid-before-cancellation',
      recognizer: [91, 92],
      vad: [93, 94],
    ),
  );
  await initial.close();

  final cancellation = CancellationToken();
  final storage = await BrowserModelStorage.open(
    preference: preference,
    faultInjector: (boundary, _) async {
      if (boundary == BrowserStorageWriteBoundary.afterStagingRecord) {
        cancellation.cancel();
      }
    },
  );
  await _expectCode(
    () => storage.install(
      _storageFixture(
        id: id,
        sourceKind: ModelSourceKind.customUrl,
        revision: 'cancelled-replacement',
        recognizer: [101, 102],
        vad: [103, 104],
      ),
      cancellation: cancellation,
    ),
    AsrExceptionCode.cancelled,
  );
  _expect(
    (await storage.manifest(id))?.revision == 'valid-before-cancellation',
    '$label cancellation replaced the previous valid manifest.',
  );
  _expect(
    (await storage.readArtifact(id, 'recognizer')).join(',') == '91,92',
    '$label cancellation changed previously installed artifact bytes.',
  );
  await storage.recover();
  await storage.close();
}

BrowserModelInstallation _storageFixture({
  required String id,
  required ModelSourceKind sourceKind,
  required String revision,
  required List<int> recognizer,
  required List<int> vad,
}) => BrowserModelInstallation(
  id: id,
  sourceKind: sourceKind,
  kind: ModelKind.recognizer,
  languages: const [],
  revision: revision,
  runtimeCompatibility: 'storage-smoke-only',
  artifacts: [
    _storageArtifact('recognizer', recognizer),
    _storageArtifact('vad', vad),
  ],
);

BrowserModelArtifactInput _storageArtifact(String name, List<int> values) {
  final bytes = Uint8List.fromList(values);
  return BrowserModelArtifactInput(
    name: name,
    sha256: sha256.convert(bytes).toString(),
    bytes: bytes,
  );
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

Future<void> _expectFault(Uri base, String mode, Uri wasmUrl) async {
  final client = await WebWorkerClient.start(
    workerUrl: base.resolve('tinyasr-smoke/fault_worker.js?mode=$mode'),
    wasmUrl: wasmUrl,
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

Stream<Uint8List> _boundedPcmChunks(Uint8List pcmBytes) async* {
  const maxChunkBytes = 32000 * 4;
  for (var start = 0; start < pcmBytes.lengthInBytes; start += maxChunkBytes) {
    final end = (start + maxChunkBytes).clamp(0, pcmBytes.lengthInBytes);
    yield Uint8List.sublistView(pcmBytes, start, end);
  }
}

Stream<Uint8List> _pacedPcmChunks(
  Uint8List pcm, {
  int chunkBytes = 4096,
  Duration interval = const Duration(milliseconds: 160),
}) async* {
  for (var start = 0; start < pcm.length; start += chunkBytes) {
    final end = (start + chunkBytes).clamp(0, pcm.length);
    yield Uint8List.sublistView(pcm, start, end);
    await Future<void>.delayed(interval);
  }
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
