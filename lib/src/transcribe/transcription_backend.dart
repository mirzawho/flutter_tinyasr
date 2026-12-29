import 'dart:async';

import '../audio/audio_input_reader.dart';
import '../audio/audio_source.dart';
import '../cancellation/cancellation_token.dart';
import '../errors/asr_exception.dart';
import '../model/asr_model.dart';
import '../runtime/runtime_backend.dart';
import 'transcript.dart';
import 'transcription_session.dart';

typedef TranscriptionSessionFactory = Future<TranscriptionSession> Function(
  AsrModel model,
  String language, {
  CancellationToken? cancellation,
});

/// Shared bounded audio-to-transcript pipeline for native and Web workers.
final class PcmTranscriptionBackend implements TranscriptionBackend {
  PcmTranscriptionBackend(this._startSession);

  final TranscriptionSessionFactory _startSession;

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
      );
      _throwIfCancelled(options.cancellation);
      session = await _startSession(
        model,
        language,
        cancellation: options.cancellation,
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
  }) => Stream<TranscriptUpdate>.error(
    const AsrException(
      AsrExceptionCode.runtimeUnavailable,
      'Streaming recognition is tracked separately and is not implemented yet.',
    ),
  );
}

void _reportProgress(
  TranscriptionProgressCallback? onProgress,
  int processedSamples,
  Duration? totalDuration,
) {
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
  Duration? totalDuration,
) {
  if (onProgress == null) return;
  if (totalDuration case final total? when total > Duration.zero) {
    onProgress(
      TranscriptionProgress(
        processedDuration: total,
        totalDuration: total,
        fraction: 1,
      ),
    );
    return;
  }
  _reportProgress(onProgress, processedSamples, null);
}

Duration _durationForSamples(int samples) =>
    Duration(microseconds: (samples * 1000000 / 16000).round());

String _joinText(List<TranscriptWord> words) {
  final text = StringBuffer();
  var hasText = false;
  for (final word in words) {
    if (word.text.isEmpty) continue;
    if (hasText && !word.join) text.write(' ');
    text.write(word.text);
    hasText = true;
  }
  return text.toString();
}

void _throwIfCancelled(CancellationToken? cancellation) {
  if (cancellation?.isCancelled ?? false) {
    throw const AsrException(
      AsrExceptionCode.cancelled,
      'Transcription was cancelled.',
    );
  }
}
