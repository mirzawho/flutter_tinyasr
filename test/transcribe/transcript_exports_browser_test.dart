@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';
import 'package:web/web.dart' as web;

void main() {
  test(
    'generated WebVTT is accepted by the browser caption-track parser',
    () async {
      final transcript = Transcript(
        text: 'Hello, world!\n\nSecond line.',
        words: [
          _word('Hello,', 0, 400000),
          _word('world!', 500000, 900000),
          _word('\n\n', 0, 0, join: true),
          _word('Second', 1200000, 1500000, join: true),
          _word('line.', 1600000, 2000000),
        ],
        language: 'en',
        hasSpeech: true,
        audioDuration: const Duration(seconds: 3),
        processingDuration: const Duration(milliseconds: 100),
      );
      final vttUrl = web.URL.createObjectURL(
        web.Blob(
          [transcript.toVtt().toJS].toJS,
          web.BlobPropertyBag(type: 'text/vtt'),
        ),
      );
      final audioUrl = web.URL.createObjectURL(
        web.Blob(
          [_minimalWave().toJS].toJS,
          web.BlobPropertyBag(type: 'audio/wav'),
        ),
      );
      final video = web.HTMLVideoElement()..preload = 'metadata';
      final track = web.HTMLTrackElement()
        ..kind = 'captions'
        ..srclang = 'en'
        ..default_ = true
        ..src = vttUrl;
      final loaded = Completer<void>();
      track.addEventListener(
        'load',
        ((web.Event _) {
          if (!loaded.isCompleted) loaded.complete();
        }).toJS,
      );
      track.addEventListener(
        'error',
        ((web.Event _) {
          if (!loaded.isCompleted) {
            loaded.completeError(
              StateError('The browser rejected the generated WebVTT track.'),
            );
          }
        }).toJS,
      );
      video.src = audioUrl;
      video.append(track as JSAny);
      web.document.body?.append(video as JSAny);
      video.load();

      try {
        await loaded.future.timeout(const Duration(seconds: 10));
        expect(track.readyState, web.HTMLTrackElement.LOADED);
        final cues = track.track.cues;
        expect(cues?.length, 2);
        final first = cues![0] as web.VTTCue;
        final second = cues[1] as web.VTTCue;
        expect(first.text, 'Hello, world!');
        expect(first.startTime, 0);
        expect(first.endTime, 0.9);
        expect(second.text, 'Second line.');
        expect(second.startTime, 1.2);
        expect(second.endTime, 2);
      } finally {
        video.remove();
        web.URL.revokeObjectURL(vttUrl);
        web.URL.revokeObjectURL(audioUrl);
      }
    },
  );
}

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

Uint8List _minimalWave() {
  final bytes = <int>[
    0x52, 0x49, 0x46, 0x46, // RIFF
    38, 0, 0, 0,
    0x57, 0x41, 0x56, 0x45, // WAVE
    0x66, 0x6d, 0x74, 0x20, // fmt
    16, 0, 0, 0,
    1, 0, // PCM
    1, 0, // mono
    0x40, 0x1f, 0, 0, // 8000 Hz
    0x80, 0x3e, 0, 0, // 16000 bytes per second
    2, 0, // block alignment
    16, 0, // bits per sample
    0x64, 0x61, 0x74, 0x61, // data
    2, 0, 0, 0,
    0, 0,
  ];
  return Uint8List.fromList(bytes);
}
