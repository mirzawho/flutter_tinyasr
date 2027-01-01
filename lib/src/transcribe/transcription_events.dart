import '../errors/asr_exception.dart';
import 'transcript.dart';
import 'transcript_text.dart';

sealed class TranscriptionEvent {
  const TranscriptionEvent();

  static List<TranscriptionEvent> parseList(Object? value) {
    if (value is! List) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The TinyASR runtime returned an invalid event list.',
      );
    }
    return List.unmodifiable(value.map(_parse));
  }

  static TranscriptionEvent _parse(Object? value) {
    if (value is! Map || value['type'] is! String) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The TinyASR runtime returned an invalid transcript event.',
      );
    }
    return switch (value['type']) {
      'commit' => CommitTranscriptionEvent(_words(value['words'])),
      'replace' => ReplaceTranscriptionEvent(_words(value['words'])),
      'partial' => PartialTranscriptionEvent(
        open: _words(value['open']),
        tail: _words(value['tail']),
      ),
      'eou' => _endOfUtterance(value),
      _ => throw const AsrException(
        AsrExceptionCode.nativeError,
        'The TinyASR runtime returned an unknown transcript event.',
      ),
    };
  }

  static List<TranscriptWord> _words(Object? value) {
    if (value is! List) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The TinyASR runtime returned an invalid word list.',
      );
    }
    return List.unmodifiable(
      value.map((item) {
        if (item is! Map ||
            item['text'] is! String ||
            item['start'] is! num ||
            item['end'] is! num ||
            (item['join'] != null && item['join'] is! bool)) {
          throw const AsrException(
            AsrExceptionCode.nativeError,
            'The TinyASR runtime returned an invalid transcript word.',
          );
        }
        final start = (item['start'] as num).toDouble();
        final end = (item['end'] as num).toDouble();
        if (!start.isFinite || !end.isFinite || start < 0 || end < start) {
          throw const AsrException(
            AsrExceptionCode.nativeError,
            'The TinyASR runtime returned invalid word timestamps.',
          );
        }
        return TranscriptWord(
          text: item['text'] as String,
          start: Duration(microseconds: (start * 1000000).round()),
          end: Duration(microseconds: (end * 1000000).round()),
          join: item['join'] == true,
        );
      }),
    );
  }

  static EndOfUtteranceTranscriptionEvent _endOfUtterance(Map event) {
    final atValue = event['at'];
    final probabilityValue = event['p'];
    if (atValue is! num || probabilityValue is! num) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The TinyASR runtime returned invalid end-of-utterance data.',
      );
    }
    final at = atValue.toDouble();
    final probability = probabilityValue.toDouble();
    if (!at.isFinite ||
        at < 0 ||
        !probability.isFinite ||
        probability < 0 ||
        probability > 1) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The TinyASR runtime returned invalid end-of-utterance values.',
      );
    }
    return EndOfUtteranceTranscriptionEvent(
      Duration(microseconds: (at * 1000000).round()),
      probability,
    );
  }
}

final class CommitTranscriptionEvent extends TranscriptionEvent {
  const CommitTranscriptionEvent(this.words);

  final List<TranscriptWord> words;
}

final class ReplaceTranscriptionEvent extends TranscriptionEvent {
  const ReplaceTranscriptionEvent(this.words);

  final List<TranscriptWord> words;
}

final class PartialTranscriptionEvent extends TranscriptionEvent {
  const PartialTranscriptionEvent({required this.open, required this.tail});

  final List<TranscriptWord> open;
  final List<TranscriptWord> tail;
}

final class EndOfUtteranceTranscriptionEvent extends TranscriptionEvent {
  const EndOfUtteranceTranscriptionEvent(this.at, this.probability);

  final Duration at;
  final double probability;
}

/// Applies TinyASR's append, replace and provisional-text event contract.
final class TranscriptEventReducer {
  TranscriptEventReducer({required this.language});

  final String language;
  final List<TranscriptWord> _committed = [];
  String _committedText = '';
  List<TranscriptWord> _partial = const [];
  EndOfUtterance? _endOfUtterance;

  List<TranscriptWord> get committedWords => List.unmodifiable(_committed);
  List<TranscriptWord> get partialWords => List.unmodifiable(_partial);

  TranscriptUpdate apply(TranscriptionEvent event) {
    _endOfUtterance = null;
    switch (event) {
      case CommitTranscriptionEvent(:final words):
        _committed.addAll(words);
        _committedText = _appendTranscriptWords(_committedText, words);
        _partial = const [];
      case ReplaceTranscriptionEvent(:final words):
        _committed
          ..clear()
          ..addAll(words);
        _committedText = joinTranscriptWords(words);
        _partial = const [];
      case PartialTranscriptionEvent(:final open, :final tail):
        _partial = List.unmodifiable([...open, ...tail]);
      case EndOfUtteranceTranscriptionEvent(:final at, :final probability):
        _endOfUtterance = EndOfUtterance(at: at, probability: probability);
    }
    return _snapshot(isFinal: false);
  }

  TranscriptUpdate finish({TranscriptMetrics? metrics}) {
    _committed.addAll(_partial);
    _committedText = _appendTranscriptWords(_committedText, _partial);
    _partial = const [];
    return _snapshot(isFinal: true, metrics: metrics);
  }

  TranscriptUpdate _snapshot({
    required bool isFinal,
    TranscriptMetrics? metrics,
  }) {
    final partialText = joinTranscriptWords(_partial);
    return TranscriptUpdate(
      text: _appendTranscriptWords(_committedText, _partial),
      committedText: _committedText,
      partialText: partialText,
      words: _snapshotWords(),
      language: language,
      isFinal: isFinal,
      endOfUtterance: _endOfUtterance,
      metrics: metrics,
    );
  }

  Iterable<TranscriptWord> _snapshotWords() sync* {
    yield* _committed;
    yield* _partial;
  }
}

String _appendTranscriptWords(String existing, Iterable<TranscriptWord> words) {
  var hasText = existing.isNotEmpty;
  StringBuffer? text;
  for (final word in words) {
    if (word.text.isEmpty) continue;
    text ??= StringBuffer(existing);
    if (hasText && !word.join) text.write(' ');
    text.write(word.text);
    hasText = true;
  }
  return text?.toString() ?? existing;
}
