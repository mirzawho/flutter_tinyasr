/// Stable categories for failures reported by the public SDK.
enum AsrExceptionCode {
  /// A required model is absent from managed storage.
  modelNotInstalled,

  /// A model handle belongs to another SDK instance.
  modelNotOwned,

  /// Installed bytes failed integrity or structural validation.
  modelCorrupted,

  /// A model does not match the requested runtime or operation.
  modelIncompatible,

  /// A model cannot be removed or unloaded while it is in use.
  modelInUse,

  /// The requested language or candidate set is not valid for the model.
  unsupportedLanguage,

  /// Automatic language selection could not choose a supported language.
  languageUndetermined,

  /// The encoded input format is not supported by this runtime.
  unsupportedAudioFormat,

  /// Audio bytes are malformed, truncated, or otherwise invalid.
  invalidAudio,

  /// A custom model source or its metadata failed validation.
  invalidModelSource,

  /// A model artifact request or integrity check failed.
  downloadFailed,

  /// Managed storage could not complete an operation due to quota or capacity.
  insufficientStorage,

  /// An operation could not be admitted because bounded resources are busy.
  resourceBusy,

  /// Input exceeded a bounded audio or transfer limit.
  bufferOverflow,

  /// The operation was cooperatively cancelled.
  cancelled,

  /// A live session is closed and cannot accept further input.
  sessionClosed,

  /// The owning `FlutterASR` instance is disposing or disposed.
  engineDisposed,

  /// The requested operation is unavailable on the current platform.
  unsupportedPlatform,

  /// The native or Web runtime could not pass startup checks.
  runtimeUnavailable,

  /// A native API returned an error.
  nativeError,
}

/// The bounded origin category for an input or transfer overflow.
enum AsrDiagnosticStage {
  livePcmQueue,
  livePcmInputChunkLimit,
  autoLanguageHold,
  autoLanguageInputChunkLimit,
  encodedInputLimit,
  decodedInputLimit,
  nativeRequestLimit,
  webRequestLimit,
  workerDecodeLimit,
}

/// Numeric queue context safe to include in local diagnostics.
///
/// This contains byte/sample counts only; never input, transcript, or caller
/// supplied identifiers. Unobservable fields remain null.
final class AsrDiagnosticData {
  const AsrDiagnosticData({
    required this.stage,
    this.inputBytes,
    this.limitSamples,
    this.pendingRawBytes,
    this.pendingNormalizedSamples,
    this.inFlightBytes,
    this.inFlightSamples,
    this.inFlightInputSampleEstimate,
    this.acceptedSampleEstimate,
    this.consumedSamples,
    this.queueHighWaterSamples,
    this.interArrival,
    this.inFlightDuration,
    this.completedPushCount,
    this.completedPushTotal,
    this.completedPushMax,
    this.normalizerStepCount,
    this.normalizerStepTotal,
    this.normalizerStepMax,
    this.normalizedSamples,
    this.rejectedSamples,
    this.pauseCount,
    this.resumeCount,
    this.recentChunkBytes,
    this.chunkSizeHistogram,
    this.interArrivalHistogram,
  });

  final AsrDiagnosticStage stage;
  final int? inputBytes;

  /// The configured sample admission limit for the overflow stage.
  final int? limitSamples;
  final int? pendingRawBytes;

  /// Estimated normalized samples waiting in the input queue.
  final int? pendingNormalizedSamples;

  /// Raw bytes represented by the one request currently in flight.
  final int? inFlightBytes;

  /// Actual normalized sample count represented by the in-flight request.
  final int? inFlightSamples;

  /// Estimated normalized samples retained by the current raw input chunk.
  final int? inFlightInputSampleEstimate;

  /// Queue-admission estimate for samples accepted so far.
  final int? acceptedSampleEstimate;

  /// Actual normalized samples whose native push completed.
  final int? consumedSamples;

  /// High-water mark of the queue-admission sample estimate.
  final int? queueHighWaterSamples;

  /// Time between the two most recent source chunk arrivals.
  final Duration? interArrival;

  /// Wall duration of the request still in flight at failure, not CPU time.
  final Duration? inFlightDuration;

  /// Number of completed native push requests observed before failure.
  final int? completedPushCount;

  /// Cumulative wall duration of completed push requests.
  final Duration? completedPushTotal;

  /// Maximum wall duration of a completed push request.
  final Duration? completedPushMax;

  /// Synchronous PCM normalizer iterator steps observed before failure.
  final int? normalizerStepCount;

  /// Total wall time in normalizer iterator steps, excluding native push.
  final Duration? normalizerStepTotal;

  /// Maximum wall time of one normalizer iterator step.
  final Duration? normalizerStepMax;

  /// Actual normalized samples produced by the PCM normalizer.
  final int? normalizedSamples;

  /// Queue-admission estimate rejected by the current failed chunk.
  final int? rejectedSamples;
  final int? pauseCount;
  final int? resumeCount;
  final List<int>? recentChunkBytes;
  final List<int>? chunkSizeHistogram;
  final List<int>? interArrivalHistogram;
}

/// An SDK failure with a stable [code] and a human-readable [message].
///
/// Callers should branch on [code], not parse [message]. [cause] is optional
/// diagnostic detail and may contain platform-specific information.
final class AsrException implements Exception {
  /// Creates a typed SDK exception.
  const AsrException(this.code, this.message, {this.cause, this.diagnostic});

  /// Stable failure category suitable for application recovery logic.
  final AsrExceptionCode code;

  /// Human-readable failure detail. It is not a stable machine interface.
  final String message;

  /// Optional underlying failure, when the backend can provide one.
  final Object? cause;

  /// Optional safe numeric context for local diagnostics.
  final AsrDiagnosticData? diagnostic;

  @override
  String toString() => 'AsrException(${code.name}): $message';
}
