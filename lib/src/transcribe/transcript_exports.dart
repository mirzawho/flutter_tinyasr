import 'transcript.dart';

/// Version of the stable result map returned by [TranscriptResultUtilities.toJson].
const int transcriptJsonSchemaVersion = 1;

/// Persistence, subtitle and lookup helpers for a completed transcript.
///
/// Subtitle exports use source-relative word times. Timed text is grouped into
/// cues with at most two lines of 42 Unicode code points and a target duration
/// of six seconds. Sentence punctuation, paragraph markers and pauses of at
/// least 1.5 seconds end a cue. A single word is never split, so one unusually
/// long word may exceed the line or duration target. Words without a positive,
/// non-negative source interval are omitted from subtitle cues.
extension TranscriptResultUtilities on Transcript {
  /// Returns a deterministic JSON-compatible schema version 1 map.
  ///
  /// Durations and word times are exact integer microseconds. Nullable fields
  /// stay present as `null`, so unavailable measurements are not confused with
  /// zero. `join` preserves the backend's token spacing metadata.
  Map<String, Object?> toJson() => {
    'schemaVersion': transcriptJsonSchemaVersion,
    'text': text,
    'language': language,
    'hasSpeech': hasSpeech,
    'audioDurationMicros': audioDuration.inMicroseconds,
    'processingDurationMicros': processingDuration.inMicroseconds,
    'words': [
      for (final word in words)
        {
          'text': word.text,
          'startMicros': word.start.inMicroseconds,
          'endMicros': word.end.inMicroseconds,
          'join': word.join,
        },
    ],
    'metrics': metrics == null
        ? null
        : {
            'audioDurationMicros': metrics!.audioDuration.inMicroseconds,
            'processingDurationMicros':
                metrics!.processingDuration.inMicroseconds,
            'inferenceDurationMicros':
                metrics!.inferenceDuration?.inMicroseconds,
            'elapsedDurationMicros': metrics!.elapsedDuration?.inMicroseconds,
            'realtimeFactor': metrics!.realtimeFactor,
            'speedMultiplier': metrics!.speedMultiplier,
          },
  };

  /// Exports timed words as SubRip cues.
  ///
  /// Formatting-only newline tokens end a cue and are not exported as words.
  /// Caption text escapes `&`, `<` and `>` while preserving Unicode text and
  /// join markers. Empty results produce an empty string.
  String toSrt() => _subtitleCues(words)
      .asMap()
      .entries
      .map((entry) {
        final cue = entry.value;
        return '${entry.key + 1}\n'
            '${_timestamp(cue.startMilliseconds, separator: ',')} --> '
            '${_timestamp(cue.endMilliseconds, separator: ',')}\n'
            '${_escapeCaptionText(cue.text)}';
      })
      .join('\n\n');

  /// Exports timed words as WebVTT cues with the standard header.
  ///
  /// Empty results contain only `WEBVTT` and its required blank line.
  String toVtt() {
    final body = _subtitleCues(words)
        .map((cue) {
          return '${_timestamp(cue.startMilliseconds, separator: '.')} --> '
              '${_timestamp(cue.endMilliseconds, separator: '.')}\n'
              '${_escapeCaptionText(cue.text)}';
        })
        .join('\n\n');
    return body.isEmpty ? 'WEBVTT\n\n' : 'WEBVTT\n\n$body';
  }

  /// Returns the timed spoken word at [time], or `null` when none applies.
  ///
  /// Word intervals are half-open: `start <= time < end`. Negative times and
  /// times at or beyond [audioDuration] are outside the transcript. Formatting
  /// markers and intervals without positive non-negative timing are ignored.
  /// If intervals overlap, the word with the latest start wins; equal starts
  /// retain the first word in source order.
  TranscriptWord? wordAt(Duration time) {
    if (time.isNegative || time >= audioDuration) return null;
    TranscriptWord? match;
    for (final word in words) {
      if (_isFormattingOnly(word.text) ||
          word.start.isNegative ||
          word.end <= word.start ||
          time < word.start ||
          time >= word.end) {
        continue;
      }
      if (match == null || word.start > match.start) match = word;
    }
    return match;
  }
}

const _maximumLineCodePoints = 42;
const _maximumCueLines = 2;
const _maximumCueDurationMicros = 6 * Duration.microsecondsPerSecond;
const _pauseBoundaryMicros = 1500 * Duration.microsecondsPerMillisecond;
final _lineBreakPattern = RegExp(r'\r\n|\r|\n');
final _sentenceEndingPattern = RegExp(r'[.!?…。！？؟۔։]["”’»\)\]\}]*$');

final class _SubtitleCue {
  const _SubtitleCue({
    required this.startMilliseconds,
    required this.endMilliseconds,
    required this.text,
    required this.order,
  });

  final int startMilliseconds;
  final int endMilliseconds;
  final String text;
  final int order;
}

List<_SubtitleCue> _subtitleCues(Iterable<TranscriptWord> sourceWords) {
  final cues = <_SubtitleCue>[];
  var current = <TranscriptWord>[];
  var cueOrder = 0;

  void finishCue() {
    if (current.isEmpty) return;
    final rendered = _renderCueLines(current);
    if (rendered != null && rendered.isNotEmpty) {
      final startMicros = current
          .map((word) => word.start.inMicroseconds)
          .reduce((left, right) => left < right ? left : right);
      final endMicros = current
          .map((word) => word.end.inMicroseconds)
          .reduce((left, right) => left > right ? left : right);
      final startMilliseconds = _roundedMilliseconds(startMicros);
      var endMilliseconds = _roundedMilliseconds(endMicros);
      if (endMilliseconds <= startMilliseconds) {
        endMilliseconds = startMilliseconds + 1;
      }
      cues.add(
        _SubtitleCue(
          startMilliseconds: startMilliseconds,
          endMilliseconds: endMilliseconds,
          text: rendered,
          order: cueOrder++,
        ),
      );
    }
    current = <TranscriptWord>[];
  }

  void addTimedWord(TranscriptWord word) {
    if (_isFormattingOnly(word.text) ||
        word.start.isNegative ||
        word.end <= word.start) {
      return;
    }

    if (current.isNotEmpty) {
      final currentStart = current
          .map((item) => item.start.inMicroseconds)
          .reduce((left, right) => left < right ? left : right);
      final currentEnd = current
          .map((item) => item.end.inMicroseconds)
          .reduce((left, right) => left > right ? left : right);
      final candidateStart = currentStart < word.start.inMicroseconds
          ? currentStart
          : word.start.inMicroseconds;
      final candidateEnd = currentEnd > word.end.inMicroseconds
          ? currentEnd
          : word.end.inMicroseconds;
      final pause = word.start.inMicroseconds - currentEnd;
      final durationExceeded =
          candidateEnd - candidateStart > _maximumCueDurationMicros;
      final lineLimitExceeded = _renderCueLines([...current, word]) == null;
      if (pause >= _pauseBoundaryMicros ||
          durationExceeded ||
          lineLimitExceeded) {
        finishCue();
      }
    }

    current.add(word);
    if (_sentenceEndingPattern.hasMatch(word.text.trimRight())) finishCue();
  }

  for (final word in sourceWords) {
    if (!word.text.contains('\n') && !word.text.contains('\r')) {
      addTimedWord(word);
      continue;
    }

    final pieces = word.text.split(_lineBreakPattern);
    for (var index = 0; index < pieces.length; index++) {
      if (index > 0) finishCue();
      final text = pieces[index];
      if (_isFormattingOnly(text)) continue;
      addTimedWord(
        TranscriptWord(
          text: text,
          start: word.start,
          end: word.end,
          join: index == 0 && word.join,
        ),
      );
    }
  }
  finishCue();

  cues.sort((left, right) {
    final byStart = left.startMilliseconds.compareTo(right.startMilliseconds);
    return byStart == 0 ? left.order.compareTo(right.order) : byStart;
  });
  return cues;
}

String? _renderCueLines(List<TranscriptWord> words) {
  final lines = <String>[''];
  for (final word in words) {
    final lineIndex = lines.length - 1;
    final line = lines[lineIndex];
    final separator = line.isEmpty || word.join ? '' : ' ';
    final candidate = '$line$separator${word.text}';
    if (line.isEmpty || candidate.runes.length <= _maximumLineCodePoints) {
      lines[lineIndex] = candidate;
      continue;
    }
    if (lines.length == _maximumCueLines) return null;
    lines.add(word.text);
  }
  return lines.join('\n');
}

bool _isFormattingOnly(String text) => text.trim().isEmpty;

int _roundedMilliseconds(int microseconds) => (microseconds + 500) ~/ 1000;

String _timestamp(int milliseconds, {required String separator}) {
  final hours = milliseconds ~/ Duration.millisecondsPerHour;
  final minutes =
      (milliseconds ~/ Duration.millisecondsPerMinute) %
      Duration.minutesPerHour;
  final seconds =
      (milliseconds ~/ Duration.millisecondsPerSecond) %
      Duration.secondsPerMinute;
  final remainder = milliseconds % Duration.millisecondsPerSecond;
  return '${hours.toString().padLeft(2, '0')}:'
      '${minutes.toString().padLeft(2, '0')}:'
      '${seconds.toString().padLeft(2, '0')}'
      '$separator${remainder.toString().padLeft(3, '0')}';
}

String _escapeCaptionText(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
