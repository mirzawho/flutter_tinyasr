import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/transcribe/transcript.dart';
import 'package:flutter_tinyasr/src/transcribe/transcription_events.dart';
import 'package:flutter_tinyasr/src/transcribe/transcript_exports.dart';
import 'package:flutter_tinyasr/src/transcribe/transcript_text.dart';

void main() {
  test('synthetic long-history reducer benchmark', () {
    final cases = <Map<String, Object?>>[];
    for (final minutes in [1, 10, 60]) {
      final reducer = TranscriptEventReducer(language: 'en');
      final latencies = <int>[];
      final retained = <TranscriptUpdate>[];
      final eventCount = minutes * 60 * 2;
      var outputChars = 0;
      var totalWordReferences = 0;
      final wall = Stopwatch()..start();
      for (var eventIndex = 0; eventIndex < eventCount; eventIndex++) {
        final second = eventIndex ~/ 2;
        final wordBase = second * 2;
        final first = _word(
          'w${wordBase.toString().padLeft(5, '0')}',
          wordBase,
        );
        final secondWord = _word(
          'w${(wordBase + 1).toString().padLeft(5, '0')}',
          wordBase + 1,
        );
        final event = eventIndex.isEven
            ? PartialTranscriptionEvent(open: [first], tail: [secondWord])
            : CommitTranscriptionEvent([first, secondWord]);
        final watch = Stopwatch()..start();
        final update = reducer.apply(event);
        watch.stop();
        latencies.add(watch.elapsedMicroseconds);
        totalWordReferences += update.words.length;
        outputChars +=
            update.text.length +
            update.committedText.length +
            update.partialText.length;
        if (eventIndex % 100 == 0) retained.add(update);
      }
      final finalUpdate = reducer.finish();
      wall.stop();
      expect(finalUpdate.isFinal, isTrue);
      expect(finalUpdate.words, hasLength(minutes * 120));
      expect(retained.first.words, hasLength(2));
      expect(retained.first.text, 'w00000 w00001');
      expect(retained.first.words.map((word) => word.text), [
        'w00000',
        'w00001',
      ]);
      cases.add({
        'minutes': minutes,
        'events': eventCount + 1,
        'syntheticWordsPerMinute': 120,
        'wallMicros': wall.elapsedMicroseconds,
        'eventElapsedMicros': latencies.fold<int>(0, (a, b) => a + b),
        'eventLatencyMicros': {
          'p50': _percentile(latencies, .50),
          'p95': _percentile(latencies, .95),
          'p99': _percentile(latencies, .99),
          'max': latencies.reduce((a, b) => a > b ? a : b),
        },
        'finalWords': finalUpdate.words.length,
        'finalTextChars': finalUpdate.text.length,
        'totalSnapshotWordReferences': totalWordReferences,
        'textCharsReturnedAcrossSnapshots': outputChars,
        'retainedSnapshotCount': retained.length,
      });
    }
    // The test runner supplies Flutter's dart:ui runtime, which standalone Dart
    // cannot load for this public Flutter package.
    // ignore: avoid_print
    print(
      jsonEncode({
        'schema': 'issue76-transcript-reducer-benchmark-v1',
        'commit': Process.runSync('git', [
          'rev-parse',
          'HEAD',
        ]).stdout.toString().trim(),
        'cpuMax': _readOptional('/sys/fs/cgroup/cpu.max'),
        'memoryMax': _readOptional('/sys/fs/cgroup/memory.max'),
        'cases': cases,
      }),
    );
  });

  test('synthetic long-history export and lookup benchmark', () {
    final cases = <Map<String, Object?>>[];
    for (final minutes in [1, 10, 60]) {
      final words = List<TranscriptWord>.generate(minutes * 120, (index) {
        final start = Duration(milliseconds: index * 500);
        return TranscriptWord(
          text: index.isEven ? 'speech' : 'واژه',
          start: start,
          end: start + const Duration(milliseconds: 300),
          join: index % 7 == 0,
        );
      }, growable: false);
      final transcript = Transcript(
        text: joinTranscriptWords(words),
        words: words,
        audioDuration: Duration(minutes: minutes),
        processingDuration: Duration.zero,
        hasSpeech: true,
        language: 'fa',
      );
      final jsonMicros = <int>[];
      final srtMicros = <int>[];
      final vttMicros = <int>[];
      var jsonBytes = 0;
      var srtBytes = 0;
      var vttBytes = 0;
      for (var iteration = 0; iteration < 3; iteration++) {
        var watch = Stopwatch()..start();
        jsonBytes = utf8.encode(jsonEncode(transcript.toJson())).length;
        watch.stop();
        jsonMicros.add(watch.elapsedMicroseconds);
        watch = Stopwatch()..start();
        srtBytes = utf8.encode(transcript.toSrt()).length;
        watch.stop();
        srtMicros.add(watch.elapsedMicroseconds);
        watch = Stopwatch()..start();
        vttBytes = utf8.encode(transcript.toVtt()).length;
        watch.stop();
        vttMicros.add(watch.elapsedMicroseconds);
      }
      var lookupHits = 0;
      final lookupCount = minutes * 6;
      final lookupWatch = Stopwatch()..start();
      for (var iteration = 0; iteration < 3; iteration++) {
        for (var query = 0; query < lookupCount; query++) {
          final word = transcript.wordAt(
            Duration(seconds: query * 10, milliseconds: 100),
          );
          if (word != null) lookupHits++;
        }
      }
      lookupWatch.stop();
      cases.add({
        'minutes': minutes,
        'words': words.length,
        'jsonBytes': jsonBytes,
        'srtBytes': srtBytes,
        'vttBytes': vttBytes,
        'jsonMicros': _summary(jsonMicros),
        'srtMicros': _summary(srtMicros),
        'vttMicros': _summary(vttMicros),
        'wordAtQueries': lookupCount * 3,
        'wordAtHits': lookupHits,
        'wordAtTotalMicros': lookupWatch.elapsedMicroseconds,
      });
      expect(lookupHits, lookupCount * 3);
    }
    // ignore: avoid_print
    print(
      jsonEncode({'schema': 'issue76-export-benchmark-v1', 'cases': cases}),
    );
  });
}

TranscriptWord _word(String text, int second) => TranscriptWord(
  text: text,
  start: Duration(seconds: second),
  end: Duration(milliseconds: second * 1000 + 300),
);

int _percentile(List<int> values, double p) {
  final sorted = List<int>.of(values)..sort();
  return sorted[((sorted.length - 1) * p).round()];
}

String? _readOptional(String path) {
  try {
    return File(path).readAsStringSync().trim();
  } on FileSystemException {
    return null;
  }
}

Map<String, int> _summary(List<int> values) => {
  'samples': values.length,
  'median': _percentile(values, .50),
  'min': values.reduce((a, b) => a < b ? a : b),
  'max': values.reduce((a, b) => a > b ? a : b),
};
