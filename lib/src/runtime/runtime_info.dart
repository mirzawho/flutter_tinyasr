import 'package:flutter/foundation.dart';

/// Platform identified by the current runtime adapter.
enum AsrPlatform {
  android,
  ios,
  macos,
  windows,
  linux,
  web,

  /// The runtime adapter could not identify a supported platform.
  unknown,
}

/// Private execution backend selected for the current platform.
enum RuntimeBackendKind {
  /// Native FFI runtime behind the private worker boundary.
  native,

  /// Web Worker running the TinyASR Wasm runtime.
  web,

  /// No runnable backend is available.
  unavailable,
}

/// Initialization state reported by `FlutterASR.runtime.info()`.
enum RuntimeState {
  /// Runtime checks have not been requested or completed.
  notInitialized,

  /// Runtime startup checks are in progress.
  initializing,

  /// Runtime identity checks succeeded and the backend can be started.
  available,

  /// Runtime startup or identity checks failed.
  unavailable,

  /// The owning SDK instance has been disposed.
  disposed,
}

/// Evidence state for a capability on the current runtime.
///
/// `unknown` is not equivalent to `unsupported`; it means the runtime has not
/// provided enough evidence to make either claim.
enum CapabilityStatus {
  /// A runtime check established that the capability is available.
  supported,

  /// The current runtime does not implement the capability.
  unsupported,

  /// No runtime check has established support or lack of support.
  unknown,
}

const String tinyAsrPinnedRevision = '39021c5372df3d311c9968583c60331e03ab097b';
const int tinyAsrPinnedApiVersion = 10;
const String tinyAsrPinnedCompatibility =
    'tinyasr-api-$tinyAsrPinnedApiVersion@$tinyAsrPinnedRevision';

/// Runtime identity and capability information for one SDK instance.
///
/// Capability fields remain unknown until the runtime can verify them. This
/// snapshot does not claim support for another OS, architecture, browser, or
/// device.
@immutable
final class RuntimeInfo {
  /// Creates a runtime information snapshot.
  const RuntimeInfo({
    required this.platform,
    required this.backend,
    required this.runtimeAvailable,
    this.state = RuntimeState.notInitialized,
    this.workerApiAvailable,
    this.secureContext,
    this.webAssemblySimd128Available,
    this.workerApiStatus = CapabilityStatus.unknown,
    this.secureContextStatus = CapabilityStatus.unknown,
    this.webAssemblySimd128Status = CapabilityStatus.unknown,
    this.recognizerModelStatus = CapabilityStatus.unknown,
    this.languageIdentificationModelStatus = CapabilityStatus.unknown,
    this.paragraphFormattingModelStatus = CapabilityStatus.unknown,
    this.wavInputStatus = CapabilityStatus.unknown,
    this.pcmS16LeInputStatus = CapabilityStatus.unknown,
    this.pcmF32LeInputStatus = CapabilityStatus.unknown,
    this.mp3InputStatus = CapabilityStatus.unknown,
    this.aacM4aInputStatus = CapabilityStatus.unknown,
    this.oggOpusInputStatus = CapabilityStatus.unknown,
    this.webmOpusInputStatus = CapabilityStatus.unknown,
    this.flacInputStatus = CapabilityStatus.unknown,
    this.engineRevision,
    this.pinnedApiVersion,
    this.selectedArtifact,
    this.requestedThreads,
    this.effectiveThreads,
    this.apiVersion,
    this.runtimeVersion,
    this.reason,
  });

  /// Platform selected by the conditional runtime implementation.
  final AsrPlatform platform;

  /// Runtime backend kind.
  final RuntimeBackendKind backend;

  /// Initialization and disposal state.
  final RuntimeState state;

  /// True only after this runtime has been checked successfully.
  final bool runtimeAvailable;

  /// Whether the Web Worker API is available, or null before it is checked.
  final bool? workerApiAvailable;

  /// Whether the Web page has a secure context, or null when not applicable.
  final bool? secureContext;

  /// Whether WebAssembly SIMD128 is available, or null before it is checked.
  final bool? webAssemblySimd128Available;

  /// Evidence state for the Web Worker API.
  final CapabilityStatus workerApiStatus;

  /// Evidence state for a secure Web context.
  final CapabilityStatus secureContextStatus;

  /// Evidence state for WebAssembly SIMD128.
  final CapabilityStatus webAssemblySimd128Status;

  /// Evidence state for recognizer model loading.
  final CapabilityStatus recognizerModelStatus;

  /// Evidence state for TinyLID model loading.
  final CapabilityStatus languageIdentificationModelStatus;

  /// Evidence state for TinyPar model loading.
  final CapabilityStatus paragraphFormattingModelStatus;

  /// Evidence state for WAV input.
  final CapabilityStatus wavInputStatus;

  /// Evidence state for signed 16-bit little-endian PCM input.
  final CapabilityStatus pcmS16LeInputStatus;

  /// Evidence state for float32 little-endian PCM input.
  final CapabilityStatus pcmF32LeInputStatus;

  /// Evidence state for MP3 input.
  final CapabilityStatus mp3InputStatus;

  /// Evidence state for AAC-LC/M4A input.
  final CapabilityStatus aacM4aInputStatus;

  /// Evidence state for Ogg/Opus input.
  final CapabilityStatus oggOpusInputStatus;

  /// Evidence state for WebM/Opus input.
  final CapabilityStatus webmOpusInputStatus;

  /// Evidence state for FLAC input.
  final CapabilityStatus flacInputStatus;

  /// Source revision pinned by this package, whether or not it has initialized.
  final String? engineRevision;

  /// API version expected by the package's generated bindings and lock file.
  final int? pinnedApiVersion;

  /// Safe logical artifact identity selected by the runtime, if verified.
  final String? selectedArtifact;

  /// Null means the SDK did not request a thread count.
  final int? requestedThreads;

  /// Null means the runtime has not reported an effective thread count.
  final int? effectiveThreads;

  /// Actual API value read from an initialized runtime.
  final int? apiVersion;

  /// Runtime version reported by an initialized engine, when available.
  final String? runtimeVersion;

  /// Redacted reason for an unavailable runtime, when available.
  final String? reason;
}
