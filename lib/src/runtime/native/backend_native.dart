import 'package:flutter/foundation.dart';

import '../runtime_info.dart';
import '../runtime_backend.dart';

RuntimeBackend createRuntimeBackend(Object ownerToken) {
  final platform = switch (defaultTargetPlatform) {
    TargetPlatform.android => AsrPlatform.android,
    TargetPlatform.iOS => AsrPlatform.ios,
    TargetPlatform.macOS => AsrPlatform.macos,
    TargetPlatform.windows => AsrPlatform.windows,
    TargetPlatform.linux => AsrPlatform.linux,
    TargetPlatform.fuchsia => AsrPlatform.unknown,
  };

  return UnavailableRuntimeBackend(
    RuntimeInfo(
      platform: platform,
      backend: RuntimeBackendKind.native,
      runtimeAvailable: false,
      reason: 'Native TinyASR runtime artifacts are not packaged yet.',
    ),
    ownerToken: ownerToken,
  );
}
