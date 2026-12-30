import '../logs/local_asr_log_source.dart';
import '../runtime/runtime_info.dart';
import 'runtime_backend.dart';

RuntimeBackend createRuntimeBackend(
  Object ownerToken,
  LocalAsrLogSource logs,
) => UnavailableRuntimeBackend(
  const RuntimeInfo(
    platform: AsrPlatform.unknown,
    backend: RuntimeBackendKind.unavailable,
    runtimeAvailable: false,
    state: RuntimeState.unavailable,
    reason: 'No TinyASR runtime is packaged for this platform yet.',
  ),
  ownerToken: ownerToken,
  logs: logs,
);
