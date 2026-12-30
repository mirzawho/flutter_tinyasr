/// Calculates process CPU percentage from process-time and monotonic samples.
///
/// The calculator has no platform dependencies, so rate semantics can be
/// covered independently from native operating-system APIs.
final class CpuRateCalculator {
  Duration? _previousCpuTime;
  Duration? _previousMonotonicTime;

  /// Adds a sample and returns a percentage, or `null` when the interval is
  /// the first sample, unavailable, non-monotonic, or otherwise invalid.
  ///
  /// A value of 100 means one logical processor was fully occupied. Values
  /// above 100 are valid when a process uses multiple processors.
  double? addSample({
    required Duration? cpuTime,
    required Duration monotonicTime,
  }) {
    final previousCpuTime = _previousCpuTime;
    final previousMonotonicTime = _previousMonotonicTime;

    if (cpuTime == null || cpuTime.isNegative || monotonicTime.isNegative) {
      reset();
      return null;
    }

    _previousCpuTime = cpuTime;
    _previousMonotonicTime = monotonicTime;

    if (previousCpuTime == null || previousMonotonicTime == null) {
      return null;
    }

    final cpuDeltaMicros =
        cpuTime.inMicroseconds - previousCpuTime.inMicroseconds;
    final monotonicDeltaMicros =
        monotonicTime.inMicroseconds - previousMonotonicTime.inMicroseconds;
    if (cpuDeltaMicros < 0 || monotonicDeltaMicros <= 0) return null;

    final percent = cpuDeltaMicros / monotonicDeltaMicros * 100;
    return percent.isFinite && percent >= 0 ? percent : null;
  }

  /// Discards the prior interval baseline after a failed platform sample.
  void reset() {
    _previousCpuTime = null;
    _previousMonotonicTime = null;
  }
}
