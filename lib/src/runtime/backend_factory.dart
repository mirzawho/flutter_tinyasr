import 'dart:async';

import 'package:flutter/foundation.dart';

import '../logs/local_asr_log_source.dart';
import 'runtime_backend.dart';

final Object _backendFactoryZoneKey = Object();

RuntimeBackend createRuntimeBackend(
  RuntimeBackend Function(Object ownerToken, LocalAsrLogSource logs) fallback,
  Object ownerToken,
  LocalAsrLogSource logs,
) {
  final factory = Zone.current[_backendFactoryZoneKey];
  if (factory is RuntimeBackend Function(Object ownerToken)) {
    return factory(ownerToken);
  }
  return fallback(ownerToken, logs);
}

@visibleForTesting
T createWithRuntimeBackendForTesting<T>(
  RuntimeBackend Function(Object ownerToken) backendFactory,
  T Function() create,
) => runZoned(create, zoneValues: {_backendFactoryZoneKey: backendFactory});
