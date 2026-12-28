import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:web/web.dart' as web;

import '../../errors/asr_exception.dart';

const String _manifestAsset =
    'packages/flutter_tinyasr/web/runtime/assets.json';
const String _workerAsset =
    'packages/flutter_tinyasr/web/workers/tinyasr_worker.js';
const String _wasmAsset = 'packages/flutter_tinyasr/web/runtime/tinyasr.wasm';

/// Verified package asset identities resolved beneath the application's base.
final class WebRuntimeAssets {
  const WebRuntimeAssets._({
    required this.workerUrl,
    required this.wasmUrl,
    required this.workerBuildId,
    required this.workerSha256,
    required this.wasmSha256,
  });

  final Uri workerUrl;
  final Uri wasmUrl;
  final String workerBuildId;
  final String workerSha256;
  final String wasmSha256;

  static Future<WebRuntimeAssets> load({Uri? applicationBase}) async {
    try {
      final decoded = jsonDecode(await rootBundle.loadString(_manifestAsset));
      if (decoded is! Map<String, Object?>) {
        throw const FormatException(
          'Web asset manifest root was not an object.',
        );
      }
      final upstream = _map(decoded['upstream']);
      final worker = _map(decoded['worker']);
      final wasm = _map(decoded['wasm']);
      final workerBuildId = _string(decoded['workerBuildId']);
      final workerHash = _hash(worker['sha256']);
      final wasmHash = _hash(wasm['sha256']);
      if (decoded['schemaVersion'] != 1 ||
          decoded['protocolVersion'] != 1 ||
          decoded['apiVersion'] != 10 ||
          upstream['apiVersion'] != 10 ||
          upstream['commit'] != '39021c5372df3d311c9968583c60331e03ab097b' ||
          worker['packageAsset'] != _workerAsset ||
          worker['urlPath'] != 'assets/$_workerAsset' ||
          wasm['packageAsset'] != _wasmAsset ||
          wasm['urlPath'] != 'assets/$_wasmAsset' ||
          wasm['contentType'] != 'application/wasm') {
        throw const FormatException(
          'Web asset manifest did not match the pinned package layout.',
        );
      }
      if (workerBuildId.isEmpty ||
          worker['buildId'] != workerBuildId ||
          _integer(worker['protocolVersion']) != 1 ||
          _integer(worker['apiVersion']) != 10) {
        throw const FormatException(
          'Web worker identity did not match the package manifest.',
        );
      }

      final base = applicationBase ?? Uri.parse(web.document.baseURI);
      if (!_isHttp(base) || !base.path.endsWith('/')) {
        throw const FormatException(
          'Application base URL must be an HTTP(S) directory URL.',
        );
      }
      final current = Uri.parse(web.window.location.href);
      final workerUrl = _versioned(
        base.resolve('assets/$_workerAsset'),
        workerHash,
      );
      final wasmUrl = _versioned(base.resolve('assets/$_wasmAsset'), wasmHash);
      if (!_sameOrigin(current, workerUrl) || !_sameOrigin(current, wasmUrl)) {
        throw const FormatException(
          'Package runtime assets must use the application origin.',
        );
      }
      return WebRuntimeAssets._(
        workerUrl: workerUrl,
        wasmUrl: wasmUrl,
        workerBuildId: workerBuildId,
        workerSha256: workerHash,
        wasmSha256: wasmHash,
      );
    } on AsrException {
      rethrow;
    } on Object catch (error) {
      throw AsrException(
        AsrExceptionCode.runtimeUnavailable,
        'The packaged TinyASR Web runtime manifest is missing or invalid.',
        cause: error,
      );
    }
  }

  static Uri _versioned(Uri uri, String identity) =>
      uri.replace(queryParameters: {...uri.queryParameters, 'v': identity});

  static bool _isHttp(Uri uri) =>
      (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty;

  static bool _sameOrigin(Uri left, Uri right) =>
      left.scheme == right.scheme &&
      left.host.toLowerCase() == right.host.toLowerCase() &&
      left.port == right.port;

  static Map<String, Object?> _map(Object? value) {
    if (value is Map<String, Object?>) return value;
    throw const FormatException('Web asset manifest entry was not an object.');
  }

  static String _string(Object? value) {
    if (value is String) return value;
    throw const FormatException('Web asset manifest value was not text.');
  }

  static String _hash(Object? value) {
    final hash = _string(value);
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
      throw const FormatException('Web asset SHA-256 was malformed.');
    }
    return hash;
  }

  static int _integer(Object? value) {
    if (value is int) return value;
    throw const FormatException(
      'Web asset manifest version was not an integer.',
    );
  }
}
