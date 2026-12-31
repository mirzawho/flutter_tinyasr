import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import '../audio/audio_input_reader.dart';
import '../audio/audio_source.dart';
import '../audio/pcm_normalizer.dart';
import '../cancellation/cancellation_token.dart';
import '../errors/asr_exception.dart';
import '../model/asr_model.dart';
import '../runtime/runtime_backend.dart';
import 'transcript.dart';
import 'transcript_text.dart';
import 'transcription_session.dart';
import 'transcription_events.dart';

typedef TranscriptionSessionFactory = Future<TranscriptionSession> Function(
  AsrModel model,
  String language, {
  CancellationToken? cancellation,
  String? context,
  AsrModel? paragraphModel,
});

typedef PcmEncodedAudioDecoder = Future<Float32List> Function(
  Uint8List encoded, {
  required AudioFormat format,
  required AsrModel model,
  CancellationToken? cancellation,
});

/// Shared bounded audio-to-transcript pipeline for native and Web workers.
final class PcmTranscriptionBackend implements TranscriptionBackend {
  PcmTranscriptionBackend(
    this._startSession, {
    this.startLiveSession,
    PcmEncodedAudioDecoder? decodeEncodedAudio,
  }) : _decodeEncodedAudio = decodeEncodedAudio;

  final TranscriptionSessionFactory _startSession;
  final TranscriptionLiveSessionFactory? startLiveSession;
  final PcmEncodedAudioDecoder? _decodeEncodedAudio;

  @override
  Future<Transcript> transcribe(
    AudioSource source, {
    required AsrModel model,
    required String language,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) async {
    if (model.kind != ModelKind.recognizer) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'Transcription requires a recognizer model.',
      );
    }
    if (language.trim().isEmpty || !model.languages.contains(language)) {
      throw const AsrException(
        AsrExceptionCode.unsupportedLanguage,
        'The selected model does not list the requested language.',
      );
    }
    _throwIfCancelled(options.cancellation);

    final elapsed = Stopwatch()..start();
    final processing = Stopwatch()..start();
    NormalizedAudioInput? input;
    TranscriptionSession? session;
    var sessionFinished = false;
    var processedSamples = 0;
    var inferenceMicros = 0;
    final words = <TranscriptWord>[];

    try {
      input = await AudioInputReader.open(
        source,
        cancellation: options.cancellation,
        decodeEncodedAudio: _decodeEncodedAudio == null
            ? null
            : (bytes, {required format, cancellation}) => _decodeEncodedAudio(
                bytes,
                format: format,
                model: model,
                cancellation: cancellation,
              ),
      );
      _throwIfCancelled(options.cancellation);
      session = await _startSession(
        model,
        language,
        cancellation: options.cancellation,
        context: options.context,
        paragraphModel: options.paragraphModel,
      );

      await for (final samples in input.samples) {
        _throwIfCancelled(options.cancellation);
        if (samples.isEmpty) continue;
        final inference = Stopwatch()..start();
        final readyWords = await session.push(
          samples,
          cancellation: options.cancellation,
        );
        words.addAll(readyWords);
        _reportWords(options.onWords, readyWords);
        inference.stop();
        inferenceMicros += inference.elapsedMicroseconds;
        processedSamples += samples.length;
        _reportProgress(
          options.onProgress,
          processedSamples,
          input.sourceDuration,
          processingDuration: processing.elapsed,
          inferenceDuration: Duration(microseconds: inferenceMicros),
        );
      }

      _throwIfCancelled(options.cancellation);
      if (processedSamples == 0) {
        throw const AsrException(
          AsrExceptionCode.invalidAudio,
          'Audio input did not contain any complete samples.',
        );
      }

      final inference = Stopwatch()..start();
      final finalWords = await session.finish(
        cancellation: options.cancellation,
      );
      words.addAll(finalWords);
      _reportWords(options.onWords, finalWords);
      inference.stop();
      inferenceMicros += inference.elapsedMicroseconds;
      sessionFinished = true;
      _reportCompletedProgress(
        options.onProgress,
        processedSamples,
        input.sourceDuration,
        processingDuration: processing.elapsed,
        inferenceDuration: Duration(microseconds: inferenceMicros),
      );

      final audioDuration =
          input.sourceDuration ?? _durationForSamples(processedSamples);
      final processingDuration = processing.elapsed;
      final elapsedDuration = elapsed.elapsed;
      final processingSeconds = processingDuration.inMicroseconds / 1000000;
      final audioSeconds = audioDuration.inMicroseconds / 1000000;
      final realtimeFactor = processingSeconds > 0 && audioSeconds > 0
          ? processingSeconds / audioSeconds
          : null;
      final speedMultiplier = processingSeconds > 0 && audioSeconds > 0
          ? audioSeconds / processingSeconds
          : null;

      return Transcript(
        text: _joinText(words),
        words: words,
        language: language,
        // TinyASR's file API does not expose a reliable speech/no-speech bit.
        // Empty recognition is therefore not presented as proven silence.
        hasSpeech: null,
        audioDuration: audioDuration,
        processingDuration: processingDuration,
        metrics: TranscriptMetrics(
          audioDuration: audioDuration,
          processingDuration: processingDuration,
          inferenceDuration: Duration(microseconds: inferenceMicros),
          elapsedDuration: elapsedDuration,
          realtimeFactor: realtimeFactor,
          speedMultiplier: speedMultiplier,
        ),
      );
    } finally {
      processing.stop();
      elapsed.stop();
      if (session != null && !sessionFinished) {
        try {
          await session.cancel();
        } on Object {
          // Keep the original input, callback, or runtime failure visible.
        }
      }
      await input?.close();
    }
  }

  @override
  Stream<TranscriptUpdate> stream(
    PcmStreamAudioSource source, {
    required AsrModel model,
    required String language,
    bool lowCpu = false,
    String? context,
    AsrModel? paragraphModel,
  }) => _LivePcmTranscriptionStream(
    source: source,
    model: model,
    language: language,
    lowCpu: lowCpu,
    context: context,
    paragraphModel: paragraphModel,
    startSession: startLiveSession,
  ).stream;
}

void _reportProgress(
  TranscriptionProgressCallback? onProgress,
  int processedSamples,
  Duration? totalDuration, {
  Duration? processingDuration,
  Duration? inferenceDuration,
}) {
  if (onProgress == null) return;
  final processed = _durationForSamples(processedSamples);
  final totalMicros = totalDuration?.inMicroseconds;
  final fraction = totalMicros == null || totalMicros <= 0
      ? null
      : (processed.inMicroseconds / totalMicros).clamp(0.0, 1.0).toDouble();
  onProgress(
    TranscriptionProgress(
      processedDuration: processed,
      totalDuration: totalDuration,
      fraction: fraction,
      processingDuration: processingDuration,
      inferenceDuration: inferenceDuration,
    ),
  );
}

void _reportWords(
  TranscriptionWordsCallback? onWords,
  List<TranscriptWord> words,
) {
  if (onWords == null || words.isEmpty) return;
  onWords(List<TranscriptWord>.unmodifiable(words));
}

void _reportCompletedProgress(
  TranscriptionProgressCallback? onProgress,
  int processedSamples,
  Duration? totalDuration, {
  Duration? processingDuration,
  Duration? inferenceDuration,
}) {
  if (onProgress == null) return;
  if (totalDuration case final total? when total > Duration.zero) {
    onProgress(
      TranscriptionProgress(
        processedDuration: total,
        totalDuration: total,
        fraction: 1,
        processingDuration: processingDuration,
        inferenceDuration: inferenceDuration,
      ),
    );
    return;
  }
  _reportProgress(
    onProgress,
    processedSamples,
    null,
    processingDuration: processingDuration,
    inferenceDuration: inferenceDuration,
  );
}

Duration _durationForSamples(int samples) =>
    Duration(microseconds: (samples * 1000000 / 16000).round());

String _joinText(List<TranscriptWord> words) => joinTranscriptWords(words);

void _throwIfCancelled(CancellationToken? cancellation) {
  if (cancellation?.isCancelled ?? false) {
    throw const AsrException(
      AsrExceptionCode.cancelled,
      'Transcription was cancelled.',
    );
  }
}

final class _LivePcmTranscriptionStream {
  _LivePcmTranscriptionStream({
    required this.source,
    required this.model,
    required this.language,
    required this.lowCpu,
    required this.context,
    required this.paragraphModel,
    required this.startSession,
  });

  final PcmStreamAudioSource source;
  final AsrModel model;
  final String language;
  final bool lowCpu;
  final String? context;
  final AsrModel? paragraphModel;
  final TranscriptionLiveSessionFactory? startSession;

  late final StreamController<TranscriptUpdate> _controller =
      StreamController<TranscriptUpdate>(
        sync: true,
        onListen: _onListen,
        onPause: _onPause,
        onResume: _onResume,
        onCancel: _onCancel,
      );

  Stream<TranscriptUpdate> get stream => _controller.stream;

  PcmNormalizer? _normalizer;
  PcmInputFormat? _format;
  LiveTranscriptionSession? _session;
  StreamSubscription<Uint8List>? _inputSubscription;
  final ListQueue<_QueuedPcmInput> _pendingInput = ListQueue<_QueuedPcmInput>();
  final Stopwatch _elapsed = Stopwatch();
  Iterator<Float32List>? _currentPcmIterator;
  TranscriptEventReducer? _reducer;
  Completer<void>? _pumpSettled;
  Completer<void>? _failureSettled;
  Object? _pendingFailure;
  StackTrace? _pendingFailureStack;
  int _pendingInputSamples = 0;
  int _inFlightInputSampleEstimate = 0;
  bool _hasOversizedLiveInputChunk = false;
  bool _currentInputOversized = false;
  int _pendingInputBytes = 0;
  int _acceptedSampleEstimate = 0;
  int _consumedSamples = 0;
  int _queueHighWaterSamples = 0;
  int _inFlightBytes = 0;
  int _inFlightSamples = 0;
  int _completedPushCount = 0;
  int _completedPushTotalMicros = 0;
  int _completedPushMaxMicros = 0;
  int _normalizerStepCount = 0;
  int _normalizerStepTotalMicros = 0;
  int _normalizerStepMaxMicros = 0;
  int _normalizedSamples = 0;
  int _rejectedSamples = 0;
  int _pauseCount = 0;
  int _resumeCount = 0;
  Stopwatch? _activePushWatch;
  late final Stopwatch? _diagnosticClock = source.collectDiagnostics
      ? (Stopwatch()..start())
      : null;
  Duration? _lastInputArrival;
  Duration? _lastInterArrival;
  late final List<int>? _recentChunkBytes = source.collectDiagnostics
      ? List<int>.filled(64, 0)
      : null;
  late final List<int>? _chunkSizeHistogram = source.collectDiagnostics
      ? List<int>.filled(8, 0)
      : null;
  late final List<int>? _interArrivalHistogram = source.collectDiagnostics
      ? List<int>.filled(8, 0)
      : null;
  int _recentChunkCount = 0;
  int _recentChunkCursor = 0;
  int _processingMicros = 0;
  int _inferenceMicros = 0;
  bool _inputDone = false;
  bool _normalizerFinished = false;
  bool _inputPaused = false;
  bool _pumping = false;
  bool _cancelled = false;
  bool _terminal = false;
  bool _sessionFinished = false;
  bool _failureSettling = false;
  Future<void>? _startFuture;

  void _onListen() {
    _elapsed.start();
    _startFuture = _start();
    unawaited(_startFuture!);
  }

  Future<void> _start() async {
    try {
      if (model.kind != ModelKind.recognizer) {
        throw const AsrException(
          AsrExceptionCode.modelIncompatible,
          'Streaming transcription requires a recognizer model.',
        );
      }
      if (language.trim().isEmpty || !model.languages.contains(language)) {
        throw const AsrException(
          AsrExceptionCode.unsupportedLanguage,
          'The selected model does not list the requested language.',
        );
      }
      final factory = startSession;
      if (factory == null) {
        throw const AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'Live streaming is unavailable on this runtime.',
        );
      }
      final format = PcmInputFormat(
        sampleRate: source.sampleRate,
        channels: source.channels,
        encoding: source.encoding,
      );
      _format = format;
      _normalizer = PcmNormalizer(
        format,
        maxOutputSamples: livePcmOutputBlockSamples,
      );
      _reducer = TranscriptEventReducer(language: language);
      final session = await factory(
        model,
        language,
        lowCpu: lowCpu,
        context: context,
        paragraphModel: paragraphModel,
      );
      _session = session;
      if (_cancelled) {
        await session.cancel();
        return;
      }
      _inputSubscription = source.chunks.listen(
        _onInput,
        onError: _onInputError,
        onDone: _onInputDone,
        cancelOnError: false,
      );
      if (_controller.isPaused && !source.chunks.isBroadcast) {
        _inputPaused = true;
        _inputSubscription?.pause();
      }
    } on Object catch (error, stackTrace) {
      _fail(error, stackTrace);
    }
  }

  void _onInput(Uint8List bytes) {
    if (_terminal || _cancelled) return;
    if (!_enqueueInput(bytes)) return;
    _schedulePump();
  }

  bool _enqueueInput(Uint8List bytes) {
    if (bytes.isEmpty) return true;
    final format = _format;
    if (format == null) return false;
    final estimatedSamples =
        (bytes.length *
                normalizedPcmSampleRate /
                (format.sampleRate * format.frameBytes))
            .ceil() +
        1;
    if (source.collectDiagnostics) {
      final now = _diagnosticClock!.elapsed;
      final previous = _lastInputArrival;
      _recordDiagnosticChunk(bytes.length);
      if (previous != null) {
        _lastInterArrival = now - previous;
        _recordDiagnosticInterval(_lastInterArrival!.inMicroseconds);
      }
      _lastInputArrival = now;
    }
    final startsImmediately =
        !_pumping && _pendingInput.isEmpty && !_controller.isPaused;
    final oversizedInput = estimatedSamples > maxLiveInputChunkSamples;
    final canAdmitOversizedInput =
        oversizedInput &&
        estimatedSamples <= maxOversizedLiveInputChunkSamples &&
        !_hasOversizedLiveInputChunk &&
        _pendingInput.isEmpty &&
        _inFlightInputSampleEstimate <= maxLiveInputChunkSamples;
    final exceedsQueue =
        _pendingInputSamples + estimatedSamples > maxNormalizedChunkSamples;
    if ((oversizedInput && !canAdmitOversizedInput) ||
        (exceedsQueue && !canAdmitOversizedInput)) {
      if (source.collectDiagnostics) _rejectedSamples += estimatedSamples;
      final stage = oversizedInput
          ? AsrDiagnosticStage.livePcmInputChunkLimit
          : AsrDiagnosticStage.livePcmQueue;
      _fail(
        AsrException(
          AsrExceptionCode.bufferOverflow,
          oversizedInput
              ? 'A live PCM input chunk exceeded its bounded isolated-chunk admission.'
              : 'Live PCM exceeded the two-second normalized input queue.',
          diagnostic: AsrDiagnosticData(
            stage: stage,
            inputBytes: bytes.length,
            limitSamples: oversizedInput
                ? maxOversizedLiveInputChunkSamples
                : maxNormalizedChunkSamples,
            pendingRawBytes: source.collectDiagnostics
                ? _pendingInputBytes
                : null,
            pendingNormalizedSamples: source.collectDiagnostics
                ? _pendingInputSamples
                : null,
            inFlightBytes: source.collectDiagnostics ? _inFlightBytes : null,
            inFlightSamples: source.collectDiagnostics
                ? _inFlightSamples
                : null,
            inFlightInputSampleEstimate: source.collectDiagnostics
                ? _inFlightInputSampleEstimate
                : null,
            acceptedSampleEstimate: source.collectDiagnostics
                ? _acceptedSampleEstimate
                : null,
            consumedSamples: source.collectDiagnostics
                ? _consumedSamples
                : null,
            queueHighWaterSamples: source.collectDiagnostics
                ? _queueHighWaterSamples
                : null,
            interArrival: source.collectDiagnostics ? _lastInterArrival : null,
            recentChunkBytes: source.collectDiagnostics
                ? List<int>.unmodifiable(_recentChunkSnapshot())
                : null,
            chunkSizeHistogram: source.collectDiagnostics
                ? List<int>.unmodifiable(_chunkSizeHistogram!)
                : null,
            interArrivalHistogram: source.collectDiagnostics
                ? List<int>.unmodifiable(_interArrivalHistogram!)
                : null,
            inFlightDuration: source.collectDiagnostics
                ? _activePushWatch?.elapsed
                : null,
            completedPushCount: source.collectDiagnostics
                ? _completedPushCount
                : null,
            completedPushTotal: source.collectDiagnostics
                ? Duration(microseconds: _completedPushTotalMicros)
                : null,
            completedPushMax: source.collectDiagnostics
                ? Duration(microseconds: _completedPushMaxMicros)
                : null,
            normalizerStepCount: source.collectDiagnostics
                ? _normalizerStepCount
                : null,
            normalizerStepTotal: source.collectDiagnostics
                ? Duration(microseconds: _normalizerStepTotalMicros)
                : null,
            normalizerStepMax: source.collectDiagnostics
                ? Duration(microseconds: _normalizerStepMaxMicros)
                : null,
            normalizedSamples: source.collectDiagnostics
                ? _normalizedSamples
                : null,
            rejectedSamples: source.collectDiagnostics
                ? _rejectedSamples
                : null,
            pauseCount: source.collectDiagnostics ? _pauseCount : null,
            resumeCount: source.collectDiagnostics ? _resumeCount : null,
          ),
        ),
        StackTrace.current,
      );
      return false;
    }
    final accountedSamples = estimatedSamples;
    _pendingInput.addLast(
      _QueuedPcmInput(
        Uint8List.fromList(bytes),
        accountedSamples,
        canAdmitOversizedInput,
      ),
    );
    _pendingInputSamples += accountedSamples;
    if (canAdmitOversizedInput) _hasOversizedLiveInputChunk = true;
    if (source.collectDiagnostics) _pendingInputBytes += bytes.length;
    _acceptedSampleEstimate += source.collectDiagnostics ? accountedSamples : 0;
    final pendingSamples = _pendingInputSamples;
    if (source.collectDiagnostics &&
        !canAdmitOversizedInput &&
        pendingSamples > _queueHighWaterSamples) {
      _queueHighWaterSamples = pendingSamples;
    }
    if ((canAdmitOversizedInput ||
            (!startsImmediately &&
                pendingSamples >= livePcmQueueHighWaterSamples)) &&
        !source.chunks.isBroadcast) {
      _pauseInput();
    }
    return true;
  }

  void _recordDiagnosticChunk(int byteCount) {
    final histogram = _chunkSizeHistogram!;
    final bucket = switch (byteCount) {
      <= 320 => 0,
      <= 640 => 1,
      <= 1280 => 2,
      <= 2048 => 3,
      <= 4096 => 4,
      <= 8192 => 5,
      <= 16384 => 6,
      _ => 7,
    };
    histogram[bucket]++;
    final tail = _recentChunkBytes!;
    tail[_recentChunkCursor] = byteCount;
    _recentChunkCursor = (_recentChunkCursor + 1) % tail.length;
    if (_recentChunkCount < tail.length) _recentChunkCount++;
  }

  void _recordDiagnosticInterval(int microseconds) {
    final histogram = _interArrivalHistogram!;
    final bucket = switch (microseconds) {
      <= 5000 => 0,
      <= 10000 => 1,
      <= 20000 => 2,
      <= 40000 => 3,
      <= 80000 => 4,
      <= 160000 => 5,
      <= 320000 => 6,
      _ => 7,
    };
    histogram[bucket]++;
  }

  List<int> _recentChunkSnapshot() {
    final tail = _recentChunkBytes!;
    if (_recentChunkCount < tail.length) {
      return tail.sublist(0, _recentChunkCount);
    }
    return [...tail.skip(_recentChunkCursor), ...tail.take(_recentChunkCursor)];
  }

  void _onInputError(Object error, StackTrace stackTrace) =>
      _fail(error, stackTrace);

  void _onInputDone() {
    if (_terminal || _cancelled) return;
    _inputDone = true;
    _schedulePump();
  }

  void _schedulePump() {
    if (_pumping || _terminal || _cancelled || _controller.isPaused) return;
    if (_pendingFailure != null) {
      unawaited(_settleFailure());
      return;
    }
    if (_pendingInput.isEmpty && _currentPcmIterator == null && !_inputDone) {
      return;
    }
    _pumping = true;
    _pumpSettled = Completer<void>();
    unawaited(_pump());
  }

  Future<void> _pump() async {
    try {
      while (!_terminal && !_cancelled && !_controller.isPaused) {
        if (_pendingFailure != null) return;
        if (_currentPcmIterator == null) {
          if (_pendingInput.isNotEmpty) {
            final queued = _pendingInput.removeFirst();
            _pendingInputSamples -= queued.accountedSamples;
            _inFlightInputSampleEstimate = queued.accountedSamples;
            _currentInputOversized = queued.isOversized;
            if (source.collectDiagnostics) {
              _pendingInputBytes -= queued.bytes.length;
              _inFlightBytes = queued.bytes.length;
            }
            if (_inputPaused &&
                _inFlightInputSampleEstimate <= maxLiveInputChunkSamples &&
                _pendingInputSamples <= livePcmQueueLowWaterSamples) {
              _resumeInput();
            }
            _currentPcmIterator = _normalizer!.add(queued.bytes).iterator;
            continue;
          }
          if (_inputDone && !_normalizerFinished) {
            _normalizerFinished = true;
            _currentPcmIterator = _normalizer!.finish().iterator;
            continue;
          }
          break;
        }
        final decode = Stopwatch()..start();
        final hasSamples = _currentPcmIterator!.moveNext();
        decode.stop();
        _processingMicros += decode.elapsedMicroseconds;
        if (source.collectDiagnostics) {
          _normalizerStepCount++;
          _normalizerStepTotalMicros += decode.elapsedMicroseconds;
          if (decode.elapsedMicroseconds > _normalizerStepMaxMicros) {
            _normalizerStepMaxMicros = decode.elapsedMicroseconds;
          }
        }
        if (!hasSamples) {
          _currentPcmIterator = null;
          _inFlightInputSampleEstimate = 0;
          if (_currentInputOversized) _hasOversizedLiveInputChunk = false;
          _currentInputOversized = false;
          if (source.collectDiagnostics) {
            _inFlightBytes = 0;
            _inFlightSamples = 0;
          }
          if (_inputPaused &&
              _inFlightInputSampleEstimate <= maxLiveInputChunkSamples &&
              _pendingInputSamples <= livePcmQueueLowWaterSamples) {
            _resumeInput();
          }
          continue;
        }
        final samples = _currentPcmIterator!.current;
        if (source.collectDiagnostics) {
          _normalizedSamples += samples.length;
          _inFlightSamples = samples.length;
        }
        final inference = Stopwatch()..start();
        if (source.collectDiagnostics) _activePushWatch = inference;
        final events = await _session!.push(samples);
        inference.stop();
        if (source.collectDiagnostics) {
          _activePushWatch = null;
          _completedPushCount++;
          _completedPushTotalMicros += inference.elapsedMicroseconds;
          if (inference.elapsedMicroseconds > _completedPushMaxMicros) {
            _completedPushMaxMicros = inference.elapsedMicroseconds;
          }
          _consumedSamples += samples.length;
          _inFlightSamples = 0;
        }
        _inferenceMicros += inference.elapsedMicroseconds;
        if (_pendingFailure != null || _cancelled) return;
        for (final event in events) {
          _controller.add(_reducer!.apply(event));
        }
      }

      if (_inputDone &&
          _pendingInput.isEmpty &&
          _currentPcmIterator == null &&
          _normalizerFinished &&
          !_terminal &&
          !_cancelled) {
        final inference = Stopwatch()..start();
        final events = await _session!.finish();
        inference.stop();
        _inferenceMicros += inference.elapsedMicroseconds;
        if (_pendingFailure != null || _cancelled) return;
        for (final event in events) {
          _controller.add(_reducer!.apply(event));
        }
        _sessionFinished = true;
        _elapsed.stop();
        final audioDuration = _normalizer!.sourceDuration;
        final processingDuration = Duration(
          microseconds: _processingMicros + _inferenceMicros,
        );
        final elapsedDuration = _elapsed.elapsed;
        final audioSeconds = audioDuration.inMicroseconds / 1000000;
        final processingSeconds = processingDuration.inMicroseconds / 1000000;
        final metrics = TranscriptMetrics(
          audioDuration: audioDuration,
          processingDuration: processingDuration,
          inferenceDuration: Duration(microseconds: _inferenceMicros),
          elapsedDuration: elapsedDuration,
          realtimeFactor: audioSeconds > 0 && processingSeconds > 0
              ? processingSeconds / audioSeconds
              : null,
          speedMultiplier: audioSeconds > 0 && processingSeconds > 0
              ? audioSeconds / processingSeconds
              : null,
        );
        _terminal = true;
        _controller.add(_reducer!.finish(metrics: metrics));
        unawaited(_controller.close());
      }
    } on Object catch (error, stackTrace) {
      _fail(error, stackTrace);
    } finally {
      _pumping = false;
      if (!(_pumpSettled?.isCompleted ?? true)) _pumpSettled!.complete();
      if (_pendingFailure != null && !_cancelled) {
        unawaited(_settleFailure());
      } else if (!_terminal && !_cancelled && !_controller.isPaused) {
        _schedulePump();
      }
    }
  }

  void _pauseInput() {
    if (_inputPaused || source.chunks.isBroadcast) return;
    _inputPaused = true;
    if (source.collectDiagnostics) _pauseCount++;
    _inputSubscription?.pause();
  }

  void _resumeInput() {
    if (!_inputPaused) return;
    _inputPaused = false;
    if (source.collectDiagnostics) _resumeCount++;
    _inputSubscription?.resume();
  }

  void _onPause() {
    _pauseInput();
  }

  void _onResume() {
    _resumeInput();
    _schedulePump();
  }

  void _fail(Object error, StackTrace stackTrace) {
    if (_terminal || _cancelled || _pendingFailure != null) return;
    _pendingFailure = error;
    _pendingFailureStack = stackTrace;
    _failureSettled = Completer<void>();
    final cancellation = _inputSubscription?.cancel();
    if (_pumping) {
      if (cancellation != null) unawaited(cancellation);
    } else {
      unawaited(_settleFailure(cancellation));
    }
  }

  Future<void> _settleFailure([Future<void>? inputCancellation]) async {
    if (_terminal || _cancelled || _pumping || _failureSettling) return;
    _failureSettling = true;
    _terminal = true;
    try {
      try {
        await (inputCancellation ?? _inputSubscription?.cancel());
      } on Object {
        // Preserve the original input/runtime failure and still free the session.
      }
      if (!_sessionFinished) {
        try {
          await _session?.cancel();
        } on Object {
          // Keep the original stream failure visible.
        }
      }
      _clearPendingInput();
      _elapsed.stop();
      final error = _pendingFailure;
      if (error != null && !_cancelled) {
        _controller.addError(error, _pendingFailureStack ?? StackTrace.current);
      }
      unawaited(_controller.close());
    } finally {
      _failureSettling = false;
      if (!(_failureSettled?.isCompleted ?? true)) _failureSettled!.complete();
    }
  }

  void _clearPendingInput() {
    _pendingInput.clear();
    _pendingInputSamples = 0;
    _pendingInputBytes = 0;
    _inFlightInputSampleEstimate = 0;
    _inFlightBytes = 0;
    _inFlightSamples = 0;
    _currentPcmIterator = null;
    _hasOversizedLiveInputChunk = false;
    _currentInputOversized = false;
  }

  Future<void> _onCancel() async {
    if (_pendingFailure != null) {
      _cancelled = true;
      _terminal = true;
      _elapsed.stop();
      try {
        await _inputSubscription?.cancel();
      } on Object {
        // Continue waiting for in-flight native work and release its session.
      }
      final pumpSettled = _pumpSettled;
      if (pumpSettled != null && !pumpSettled.isCompleted) {
        await pumpSettled.future;
      }
      final failureSettled = _failureSettled;
      if (_failureSettling &&
          failureSettled != null &&
          !failureSettled.isCompleted) {
        await failureSettled.future;
      } else {
        if (!_sessionFinished) await _session?.cancel();
        if (failureSettled != null && !failureSettled.isCompleted) {
          failureSettled.complete();
        }
      }
      _clearPendingInput();
      return;
    }
    if (_terminal) return;
    _cancelled = true;
    _terminal = true;
    _elapsed.stop();
    final starting = _startFuture;
    if (starting != null) await starting;
    try {
      await _inputSubscription?.cancel();
    } on Object {
      // Continue waiting for in-flight native work and release its session.
    }
    final pumpSettled = _pumpSettled;
    if (pumpSettled != null && !pumpSettled.isCompleted) {
      await pumpSettled.future;
    }
    if (!_sessionFinished) await _session?.cancel();
    _clearPendingInput();
  }
}

final class _QueuedPcmInput {
  const _QueuedPcmInput(this.bytes, this.accountedSamples, this.isOversized);

  final Uint8List bytes;
  final int accountedSamples;
  final bool isOversized;
}
