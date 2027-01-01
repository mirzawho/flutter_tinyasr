import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/src/transcribe/transcript.dart';
import 'package:flutter_tinyasr/src/transcribe/transcription_events.dart';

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
