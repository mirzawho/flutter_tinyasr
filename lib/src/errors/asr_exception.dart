enum AsrExceptionCode {
  modelNotInstalled,
  modelNotOwned,
  modelCorrupted,
  modelIncompatible,
  modelInUse,
  unsupportedLanguage,
  languageUndetermined,
  unsupportedAudioFormat,
  invalidAudio,
  invalidModelSource,
  downloadFailed,
  insufficientStorage,
  resourceBusy,
  bufferOverflow,
  cancelled,
  sessionClosed,
  engineDisposed,
  unsupportedPlatform,
  runtimeUnavailable,
  nativeError,
}

final class AsrException implements Exception {
  const AsrException(this.code, this.message, {this.cause});

  final AsrExceptionCode code;
  final String message;
  final Object? cause;

  @override
  String toString() => 'AsrException(${code.name}): $message';
}
