import 'dart:typed_data';

import '../cancellation/cancellation_token.dart';
import 'transcript.dart';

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
