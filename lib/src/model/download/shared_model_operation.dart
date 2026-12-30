import 'dart:async';

import '../../cancellation/cancellation_token.dart';
import '../../errors/asr_exception.dart';
import '../../transcribe/transcript.dart';

/// Shares a single model operation while keeping cancellation local to each
/// caller. The shared request stops only after its last waiter cancels.
final class SharedModelOperation<T> {
  SharedModelOperation(
    Future<T> Function(
      CancellationToken sharedCancellation,
      DownloadProgressCallback reportProgress,
    )
    start,
  ) : _start = start;

  final Future<T> Function(
    CancellationToken sharedCancellation,
    DownloadProgressCallback reportProgress,
  )
  _start;
  final CancellationToken _sharedCancellation = CancellationToken();
  final List<DownloadProgressCallback> _listeners = [];
  late Future<T> future;
  var _started = false;
  var _completed = false;
  var _waiters = 0;

  void start() {
    if (_started) return;
    _started = true;
    future = _run();
  }

  Future<T> _run() async {
    try {
      return await _start(_sharedCancellation, _reportProgress);
    } finally {
      _completed = true;
    }
  }

  Future<T> wait({
    CancellationToken? cancellation,
    DownloadProgressCallback? onProgress,
  }) async {
    if (!_started) start();
    if (cancellation?.isCancelled ?? false) {
      throw const AsrException(
        AsrExceptionCode.cancelled,
        'The model operation was cancelled.',
      );
    }
    _waiters++;
    if (onProgress != null) _listeners.add(onProgress);
    try {
      if (cancellation == null) return await future;
      return await Future.any<T>([
        future,
        cancellation.whenCancelled.then<T>((_) {
          throw const AsrException(
            AsrExceptionCode.cancelled,
            'The model operation was cancelled.',
          );
        }),
      ]);
    } finally {
      if (onProgress != null) {
        final index = _listeners.indexOf(onProgress);
        if (index >= 0) _listeners.removeAt(index);
      }
      _waiters--;
      if (_waiters == 0 && !_completed) _sharedCancellation.cancel();
    }
  }

  void cancel() => _sharedCancellation.cancel();

  void _reportProgress(DownloadProgress progress) {
    for (final listener in _listeners.toList()) {
      try {
        listener(progress);
      } on Object {
        // A consumer callback must not interrupt an integrity-sensitive write.
      }
    }
  }
}
