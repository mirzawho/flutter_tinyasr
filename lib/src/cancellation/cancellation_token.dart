import 'dart:async';

/// A cooperative signal for cancelling a model or recognition operation.
///
/// Pass the token to an operation and call [cancel] when the caller no longer
/// needs the result. Cancellation may wait for a synchronous native decoder or
/// inference call to finish before its resources are released.
final class CancellationToken {
  final Completer<void> _cancelled = Completer<void>();
  bool _isCancelled = false;

  /// Whether [cancel] has been called.
  bool get isCancelled => _isCancelled;

  /// Completes when [cancel] is first called.
  Future<void> get whenCancelled => _cancelled.future;

  /// Requests cancellation. Repeated calls have no additional effect.
  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    _cancelled.complete();
  }
}
