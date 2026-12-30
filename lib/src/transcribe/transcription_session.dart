import 'dart:typed_data';

import '../cancellation/cancellation_token.dart';
import '../model/asr_model.dart';
import 'transcript.dart';
import 'transcription_events.dart';

/// A bounded, private bridge to one native or Web file-recognition session.
abstract interface class TranscriptionSession {
  Future<List<TranscriptWord>> push(
    Float32List samples, {
    CancellationToken? cancellation,
  });

  /// Flushes upstream state and returns all words produced by the final drain.
  Future<List<TranscriptWord>> finish({CancellationToken? cancellation});

  /// Frees an unfinished session after cancellation or an input/callback error.
  Future<void> cancel();
}

typedef TranscriptionLiveSessionFactory =
    Future<LiveTranscriptionSession> Function(
      AsrModel model,
      String language, {
      required bool lowCpu,
      String? context,
      AsrModel? paragraphModel,
    });

/// Private bridge to one live session owned by a native isolate or Web Worker.
abstract interface class LiveTranscriptionSession {
  Future<List<TranscriptionEvent>> push(Float32List samples);

  Future<List<TranscriptionEvent>> finish();

  Future<void> cancel();
}
