import 'dart:typed_data';

import '../audio/audio_input_reader.dart';
import '../audio/audio_source.dart';
import '../cancellation/cancellation_token.dart';
import '../errors/asr_exception.dart';
import '../model/asr_model.dart';
import '../runtime/runtime_backend.dart';
import 'asr_language.dart';

const int maxLanguageDetectionSamples = 30 * 16000;

/// Normalizes the same portable file/bytes/PCM inputs used by transcription
/// before calling the platform-owned TinyLID model.
final class PcmLanguageBackend implements LanguageBackend {
  const PcmLanguageBackend(this._models);

  final ModelStore _models;

  @override
  Future<List<AsrLanguageInfo>> all({AsrModel? model}) =>
      _models.languageInfo(model: model);

  @override
  Future<LanguageDetection> detect(
    AudioSource source, {
    required AsrModel model,
    List<String>? candidates,
    CancellationToken? cancellation,
  }) async {
    if (model.kind != ModelKind.languageIdentification) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'Language detection requires a TinyLID model.',
      );
    }
    _validateCandidates(model, candidates);
    _throwIfCancelled(cancellation);

    final input = await AudioInputReader.open(
      source,
      cancellation: cancellation,
    );
    final chunks = <Float32List>[];
    var sampleCount = 0;
    try {
      await for (final chunk in input.samples) {
        _throwIfCancelled(cancellation);
        final remaining = maxLanguageDetectionSamples - sampleCount;
        if (remaining <= 0) break;
        final count = chunk.length < remaining ? chunk.length : remaining;
        if (count > 0) {
          chunks.add(count == chunk.length ? chunk : chunk.sublist(0, count));
          sampleCount += count;
        }
        if (sampleCount == maxLanguageDetectionSamples) break;
      }
      _throwIfCancelled(cancellation);
      if (sampleCount == 0) {
        throw const AsrException(
          AsrExceptionCode.invalidAudio,
          'Audio input did not contain any complete samples.',
        );
      }
      final samples = Float32List(sampleCount);
      var offset = 0;
      for (final chunk in chunks) {
        samples.setRange(offset, offset + chunk.length, chunk);
        offset += chunk.length;
      }
      _throwIfCancelled(cancellation);
      return await _models.detectNormalizedAudio(
        samples,
        model: model,
        candidates: candidates,
        cancellation: cancellation,
      );
    } finally {
      await input.close();
    }
  }
}

void validateLanguageCandidates(AsrModel model, List<String>? candidates) {
  _validateCandidates(model, candidates);
}

void _validateCandidates(AsrModel model, List<String>? candidates) {
  if (candidates == null) return;
  if (candidates.isEmpty ||
      candidates.any((code) => code.trim().isEmpty || code.trim() != code) ||
      candidates.toSet().length != candidates.length) {
    throw const AsrException(
      AsrExceptionCode.unsupportedLanguage,
      'Language candidates must be non-empty, exact, and unique.',
    );
  }
  if (candidates.any((code) => !model.languages.contains(code))) {
    throw const AsrException(
      AsrExceptionCode.unsupportedLanguage,
      'The selected model does not support every requested language candidate.',
    );
  }
}

void throwIfLanguageDetectionCancelled(CancellationToken? cancellation) {
  _throwIfCancelled(cancellation);
}

void _throwIfCancelled(CancellationToken? cancellation) {
  if (cancellation?.isCancelled ?? false) {
    throw const AsrException(
      AsrExceptionCode.cancelled,
      'Language detection was cancelled.',
    );
  }
}
