import 'dart:async';

import 'package:flutter/foundation.dart';

import 'runtime_backend.dart';

final Object _backendFactoryZoneKey = Object();

RuntimeBackend createRuntimeBackend(
  RuntimeBackend Function(Object ownerToken) fallback,
  Object ownerToken,
) {
  final factory = Zone.current[_backendFactoryZoneKey];
  if (factory is RuntimeBackend Function(Object ownerToken)) {
    return factory(ownerToken);
  }
  return fallback(ownerToken);
}

@visibleForTesting
T createWithRuntimeBackendForTesting<T>(
  RuntimeBackend Function(Object ownerToken) backendFactory,
  T Function() create,
) => runZoned(create, zoneValues: {_backendFactoryZoneKey: backendFactory});
