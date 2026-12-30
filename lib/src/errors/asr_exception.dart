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

/// An SDK failure with a stable [code] and a human-readable [message].
///
/// Callers should branch on [code], not parse [message]. [cause] is optional
/// diagnostic detail and may contain platform-specific information.
final class AsrException implements Exception {
  /// Creates a typed SDK exception.
  const AsrException(this.code, this.message, {this.cause});

  /// Stable failure category suitable for application recovery logic.
  final AsrExceptionCode code;

  /// Human-readable failure detail. It is not a stable machine interface.
  final String message;

  /// Optional underlying failure, when the backend can provide one.
  final Object? cause;

  @override
  String toString() => 'AsrException(${code.name}): $message';
}
