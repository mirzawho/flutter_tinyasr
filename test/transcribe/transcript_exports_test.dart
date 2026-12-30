import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';
import 'package:flutter_tinyasr/src/transcribe/transcription_events.dart';

void main() {
  group('TranscriptResultUtilities', () {
    test('JSON schema preserves result fields and Unicode without handles', () {
      final transcript = _transcript(
        text: 'می\u200cروم e\u0301 <safe & sound> "quoted"\nline',
        words: [
          _word('می\u200cروم،', 10, 1200),
          _word('e\u0301', 1400, 2100, join: true),
        ],
        language: 'fa',
        hasSpeech: null,
        audioDuration: const Duration(milliseconds: 2200),
        processingDuration: const Duration(milliseconds: 1300),
        metrics: const TranscriptMetrics(
          audioDuration: Duration(milliseconds: 2200),
          processingDuration: Duration(milliseconds: 1300),
          inferenceDuration: Duration(milliseconds: 900),
          elapsedDuration: Duration(milliseconds: 1150),
          realtimeFactor: 0.41,
          speedMultiplier: null,
        ),
      );

      final json = transcript.toJson();
      expect(transcriptJsonSchemaVersion, 1);
      expect(json, {
        'schemaVersion': 1,
        'text': 'می\u200cروم e\u0301 <safe & sound> "quoted"\nline',
        'language': 'fa',
        'hasSpeech': null,
        'audioDurationMicros': 2200000,
        'processingDurationMicros': 1300000,
        'words': [
          {
            'text': 'می\u200cروم،',
            'startMicros': 10,
            'endMicros': 1200,
            'join': false,
          },
          {
            'text': 'e\u0301',
            'startMicros': 1400,
            'endMicros': 2100,
            'join': true,
          },
        ],
        'metrics': {
          'audioDurationMicros': 2200000,
          'processingDurationMicros': 1300000,
          'inferenceDurationMicros': 900000,
          'elapsedDurationMicros': 1150000,
          'realtimeFactor': 0.41,
          'speedMultiplier': null,
        },
      });
      final encoded = jsonEncode(json);
      expect(jsonDecode(encoded), json);
      expect(encoded, contains(r'\"quoted\"'));
      expect(encoded, contains(r'\n'));
      expect(encoded, isNot(contains('nativeHandle')));
    });

    test('SRT keeps timed words, sentence boundaries and paragraph breaks', () {
      final transcript = _transcript(
        text: 'Hello, world!\n\nNext line.',
        words: [
          _word('Hello,', 400, 500000),
          _word('world!', 700000, 1200000),
          _word('\n\n', 0, 0, join: true),
          _word('Next', 2000000, 2400000),
          _word('line.', 2500000, 2900000),
        ],
      );

      expect(
        transcript.toSrt(),
        '1\n'
        '00:00:00,000 --> 00:00:01,200\n'
        'Hello, world!\n\n'
        '2\n'
        '00:00:02,000 --> 00:00:02,900\n'
        'Next line.',
      );
      _expectCaptionOrdering(transcript.toSrt(), webVtt: false);
    });

    test(
      'WebVTT preserves Persian, ZWNJ, combining marks and timestamp carry',
      () {
        final transcript = _transcript(
          text: 'می\u200cروم، خانه؟ e\u0301.',
          words: [
            TranscriptWord(
              text: 'می\u200cروم،',
              start: const Duration(
                hours: 99,
                minutes: 59,
                seconds: 59,
                microseconds: 999600,
              ),
              end: const Duration(hours: 100, milliseconds: 300),
            ),
            TranscriptWord(
              text: 'خانه؟',
              start: const Duration(hours: 100, milliseconds: 400),
              end: const Duration(hours: 100, microseconds: 999600),
            ),
            TranscriptWord(
              text: 'e\u0301.',
              start: const Duration(hours: 100, microseconds: 999700),
              end: const Duration(hours: 100, milliseconds: 1500),
            ),
          ],
        );

        expect(
          transcript.toVtt(),
          'WEBVTT\n\n'
          '100:00:00.000 --> 100:00:01.000\n'
          'می\u200cروم، خانه؟\n\n'
          '100:00:01.000 --> 100:00:01.500\n'
          'e\u0301.',
        );
        _expectCaptionOrdering(transcript.toVtt(), webVtt: true);
      },
    );

    test('caption text escapes markup and keeps a long word intact', () {
      final longWord = List.filled(43, 'x').join();
      final transcript = _transcript(
        text: 'Unsafe & <tag>. $longWord',
        words: [
          _word('Unsafe', 0, 100000),
          _word('&', 110000, 200000),
          _word('<tag>.', 210000, 500000),
          _word(longWord, 600000, 800000),
        ],
      );

      expect(
        transcript.toVtt(),
        'WEBVTT\n\n'
        '00:00:00.000 --> 00:00:00.500\n'
        'Unsafe &amp; &lt;tag&gt;.\n\n'
        '00:00:00.600 --> 00:00:00.800\n'
        '$longWord',
      );
      expect(transcript.toSrt(), contains('&amp; &lt;tag&gt;.'));
      expect(transcript.toSrt(), contains(longWord));
    });

    test(
      'cue grouping enforces two lines, duration and long-pause boundaries',
      () {
        final first = List.filled(25, 'a').join();
        final second = List.filled(25, 'b').join();
        final third = List.filled(25, 'c').join();
        final next = List.filled(20, 'n').join();
        final transcript = _transcript(
          text: '$first $second $third $next then later',
          words: [
            _word(first, 0, 1000000),
            _word(second, 1100000, 2000000),
            _word(third, 2100000, 3000000),
            _word(next, 4000000, 4500000),
            _word('then', 5000000, 9000000),
            _word('later', 10500000, 11000000),
          ],
        );
        final cues = _parseSrt(transcript.toSrt());

        expect(cues, hasLength(4));
        expect(cues[0].text, '$first\n$second');
        expect(cues[1].text, '$third\n$next');
        expect(cues[2].text, 'then');
        expect(cues[3].text, 'later');
      },
    );

    test(
      'empty transcript has empty SRT and a valid empty WebVTT document',
      () {
        final transcript = _transcript(
          text: '',
          words: const [],
          audioDuration: Duration.zero,
        );

        expect(transcript.toSrt(), isEmpty);
        expect(transcript.toVtt(), 'WEBVTT\n\n');
        expect(transcript.wordAt(Duration.zero), isNull);
        expect(transcript.toJson(), {
          'schemaVersion': 1,
          'text': '',
          'language': null,
          'hasSpeech': true,
          'audioDurationMicros': 0,
          'processingDurationMicros': 1000000,
          'words': <Object?>[],
          'metrics': null,
        });
      },
    );

    test(
      'subtitle export omits invalid times and keeps a positive interval',
      () {
        final transcript = _transcript(
          text: 'Negative Empty Tiny',
          words: [
            _word('Negative', -1000, 1000),
            _word('Empty', 1000, 1000),
            _word('Tiny', 100, 300),
          ],
        );

        expect(
          transcript.toVtt(),
          'WEBVTT\n\n'
          '00:00:00.000 --> 00:00:00.001\n'
          'Tiny',
        );
      },
    );

    test(
      'wordAt uses half-open intervals and deterministic overlap selection',
      () {
        final first = _word('first', 0, 1000000);
        final sameStart = _word('same start', 0, 800000);
        final overlap = _word('overlap', 500000, 1500000);
        final next = _word('next', 2000000, 3000000);
        final transcript = _transcript(
          text: 'first overlap next',
          words: [
            first,
            sameStart,
            overlap,
            _word('\n\n', 0, 0, join: true),
            next,
          ],
          audioDuration: const Duration(seconds: 3),
        );

        expect(transcript.wordAt(const Duration(microseconds: -1)), isNull);
        expect(transcript.wordAt(Duration.zero), same(first));
        expect(
          transcript.wordAt(const Duration(milliseconds: 500)),
          same(overlap),
        );
        expect(transcript.wordAt(const Duration(seconds: 1)), same(overlap));
        expect(transcript.wordAt(const Duration(milliseconds: 1500)), isNull);
        expect(transcript.wordAt(const Duration(seconds: 2)), same(next));
        expect(transcript.wordAt(const Duration(seconds: 3)), isNull);
      },
    );

    test(
      'exports final replacement snapshots without old or fake marker text',
      () {
        final reducer = TranscriptEventReducer(language: 'en');
        reducer.apply(
          CommitTranscriptionEvent([
            _word('Draft', 0, 500000),
            _word('text.', 600000, 900000),
          ]),
        );
        reducer.apply(
          ReplaceTranscriptionEvent([
            _word('Final.', 0, 600000),
            _word('\n\n', 0, 0, join: true),
            _word('Second.', 800000, 1200000, join: true),
          ]),
        );
        final update = reducer.finish();
        final transcript = _transcript(
          text: update.text,
          words: update.words,
          language: update.language,
        );

        expect(update.text, 'Final.\n\nSecond.');
        expect(transcript.toSrt(), isNot(contains('Draft')));
        expect(transcript.toSrt(), isNot(contains('\n\n\n')));
        expect(transcript.toSrt(), contains('Final.'));
        expect(transcript.toSrt(), contains('Second.'));
        expect(_parseSrt(transcript.toSrt()), hasLength(2));
      },
    );

    test('helpers do not mutate their source transcript snapshot', () {
      final words = [
        _word('A word.', 0, 900000),
        _word('Another.', 1000000, 1800000),
      ];
      final transcript = _transcript(text: 'A word. Another.', words: words);
      final originalWords = List<TranscriptWord>.of(transcript.words);
      final originalJson = transcript.toJson();

      transcript.toSrt();
      transcript.toVtt();
      transcript.wordAt(const Duration(milliseconds: 500));

      expect(transcript.text, 'A word. Another.');
      expect(transcript.words, orderedEquals(originalWords));
      expect(transcript.toJson(), originalJson);
    });
  });
}

Transcript _transcript({
  required String text,
  required Iterable<TranscriptWord> words,
  String? language,
  bool? hasSpeech = true,
  Duration audioDuration = const Duration(seconds: 10),
  Duration processingDuration = const Duration(seconds: 1),
  TranscriptMetrics? metrics,
}) => Transcript(
  text: text,
  words: words,
  language: language,
  hasSpeech: hasSpeech,
  audioDuration: audioDuration,
  processingDuration: processingDuration,
  metrics: metrics,
);

TranscriptWord _word(
  String text,
  int startMicros,
  int endMicros, {
  bool join = false,
}) => TranscriptWord(
  text: text,
  start: Duration(microseconds: startMicros),
  end: Duration(microseconds: endMicros),
  join: join,
);

final class _ParsedCue {
  const _ParsedCue(this.startMilliseconds, this.endMilliseconds, this.text);

  final int startMilliseconds;
  final int endMilliseconds;
  final String text;
}

List<_ParsedCue> _parseSrt(String source) =>
    _parseCaption(source, webVtt: false);

void _expectCaptionOrdering(String source, {required bool webVtt}) {
  final cues = _parseCaption(source, webVtt: webVtt);
  for (var index = 0; index < cues.length; index++) {
    expect(
      cues[index].endMilliseconds,
      greaterThan(cues[index].startMilliseconds),
    );
    if (index > 0) {
      expect(
        cues[index].startMilliseconds,
        greaterThanOrEqualTo(cues[index - 1].startMilliseconds),
      );
    }
  }
}

List<_ParsedCue> _parseCaption(String source, {required bool webVtt}) {
  final lines = source.split('\n');
  var cursor = 0;
  if (webVtt) {
    expect(lines.take(2), ['WEBVTT', '']);
    cursor = 2;
  }
  final cues = <_ParsedCue>[];
  while (cursor < lines.length) {
    if (lines[cursor].isEmpty) {
      cursor++;
      continue;
    }
    if (!webVtt) {
      expect(int.tryParse(lines[cursor]), cues.length + 1);
      cursor++;
    }
    final timing = lines[cursor++];
    final pattern = webVtt
        ? RegExp(
            r'^(\d{2,}):(\d{2}):(\d{2})\.(\d{3}) --> (\d{2,}):(\d{2}):(\d{2})\.(\d{3})$',
          )
        : RegExp(
            r'^(\d{2,}):(\d{2}):(\d{2}),(\d{3}) --> (\d{2,}):(\d{2}):(\d{2}),(\d{3})$',
          );
    final match = pattern.firstMatch(timing);
    expect(match, isNotNull, reason: 'Invalid caption timing: $timing');
    final start = _timestampMilliseconds(match!, 1);
    final end = _timestampMilliseconds(match, 5);
    expect(cursor, lessThan(lines.length));
    final text = <String>[];
    while (cursor < lines.length && lines[cursor].isNotEmpty) {
      text.add(lines[cursor++]);
    }
    expect(text, isNotEmpty);
    cues.add(_ParsedCue(start, end, text.join('\n')));
  }
  return cues;
}

int _timestampMilliseconds(RegExpMatch match, int group) {
  final hours = int.parse(match[group]!);
  final minutes = int.parse(match[group + 1]!);
  final seconds = int.parse(match[group + 2]!);
  final milliseconds = int.parse(match[group + 3]!);
  return (((hours * 60 + minutes) * 60 + seconds) * 1000) + milliseconds;
}
