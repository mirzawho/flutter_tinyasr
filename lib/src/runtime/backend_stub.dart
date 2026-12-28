import '../runtime/runtime_info.dart';
import 'runtime_backend.dart';

RuntimeBackend createRuntimeBackend(Object ownerToken) =>
    UnavailableRuntimeBackend(
      const RuntimeInfo(
        platform: AsrPlatform.unknown,
        backend: RuntimeBackendKind.unavailable,
        runtimeAvailable: false,
        reason: 'No TinyASR runtime is packaged for this platform yet.',
      ),
      ownerToken: ownerToken,
    );
