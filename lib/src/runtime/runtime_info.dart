import 'package:flutter/foundation.dart';

enum AsrPlatform { android, ios, macos, windows, linux, web, unknown }

enum RuntimeBackendKind { native, web, unavailable }

enum RuntimeState {
  notInitialized,
  initializing,
  available,
  unavailable,
  disposed,
}

enum CapabilityStatus { supported, unsupported, unknown }

const String tinyAsrPinnedRevision = '39021c5372df3d311c9968583c60331e03ab097b';
const int tinyAsrPinnedApiVersion = 10;
const String tinyAsrPinnedCompatibility =
    'tinyasr-api-$tinyAsrPinnedApiVersion@$tinyAsrPinnedRevision';

@immutable
final class RuntimeInfo {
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

  final AsrPlatform platform;
  final RuntimeBackendKind backend;
  final RuntimeState state;

  /// True only after this runtime has been checked successfully.
  final bool runtimeAvailable;

  final bool? workerApiAvailable;
  final bool? secureContext;
  final bool? webAssemblySimd128Available;
  final CapabilityStatus workerApiStatus;
  final CapabilityStatus secureContextStatus;
  final CapabilityStatus webAssemblySimd128Status;
  final CapabilityStatus recognizerModelStatus;
  final CapabilityStatus languageIdentificationModelStatus;
  final CapabilityStatus paragraphFormattingModelStatus;
  final CapabilityStatus wavInputStatus;
  final CapabilityStatus pcmS16LeInputStatus;
  final CapabilityStatus pcmF32LeInputStatus;
  final CapabilityStatus mp3InputStatus;
  final CapabilityStatus aacM4aInputStatus;
  final CapabilityStatus oggOpusInputStatus;
  final CapabilityStatus webmOpusInputStatus;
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
  final String? runtimeVersion;
  final String? reason;
}
