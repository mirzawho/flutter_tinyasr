import 'package:flutter/foundation.dart';

enum AsrPlatform { android, ios, macos, windows, linux, web, unknown }

enum RuntimeBackendKind { native, web, unavailable }

@immutable
final class RuntimeInfo {
  const RuntimeInfo({
    required this.platform,
    required this.backend,
    required this.runtimeAvailable,
    this.workerApiAvailable,
    this.secureContext,
    this.webAssemblySimd128Available,
    this.effectiveThreads,
    this.apiVersion,
    this.runtimeVersion,
    this.reason,
  });

  final AsrPlatform platform;
  final RuntimeBackendKind backend;
  final bool runtimeAvailable;
  final bool? workerApiAvailable;
  final bool? secureContext;
  final bool? webAssemblySimd128Available;
  final int? effectiveThreads;
  final int? apiVersion;
  final String? runtimeVersion;
  final String? reason;
}
