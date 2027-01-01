import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../../cancellation/cancellation_token.dart';
import '../../errors/asr_exception.dart';
import 'artifact_temporary_storage.dart';
import '../../transcribe/transcript.dart';
import '../asr_model.dart';

const int _maximumCustomSourceBytes = 256 * 1024 * 1024;
const int _maximumCustomInstalledBytes = 512 * 1024 * 1024;
const int _maximumRedirects = 5;

final class DownloadedModelArtifact {
  DownloadedModelArtifact({
    required this.descriptor,
    required this.bytes,
    required this.sourceSizeBytes,
    required this.installedSha256,
  });

  final AsrModelArtifact descriptor;

  /// SDK-owned verified bytes. In-package callers treat this buffer as
  /// immutable; copying here would duplicate every decoded model payload.
  final Uint8List bytes;
  final int sourceSizeBytes;
  final String installedSha256;
}

/// Fetches only explicitly requested model artifacts and verifies both the
/// transfer representation and the decoded bytes before returning them.
final class ModelArtifactDownloader {
  ModelArtifactDownloader({
    http.Client? client,
    Future<ArtifactTemporaryStorage> Function()? temporaryStorageFactory,
  }) : _clientOverride = client,
       _temporaryStorageFactory = temporaryStorageFactory;

  final http.Client? _clientOverride;
  final Future<ArtifactTemporaryStorage> Function()? _temporaryStorageFactory;
  http.Client? _defaultClient;
  http.Client get _client =>
      _clientOverride ?? (_defaultClient ??= http.Client());
  bool get _ownsClient => _clientOverride == null;
  final Map<String, _SharedArtifactDownload> _inFlight = {};
  bool _closed = false;

  Future<DownloadedModelArtifact> download(
    AsrModelArtifact artifact, {
    Uri? sourceBaseUri,
    CancellationToken? cancellation,
    DownloadProgressCallback? onProgress,
    int completedBytes = 0,
    int? totalBytes,
  }) => _download(
    artifact,
    sourceBaseUri: sourceBaseUri,
    cancellation: cancellation,
    onProgress: onProgress,
    completedBytes: completedBytes,
    totalBytes: totalBytes,
    allowUrlQuery: false,
  );

  /// Downloads one caller-described custom model artifact.
  ///
  /// The caller pins the transferred bytes with [sourceSha256]. The SDK
  /// measures the source size, validates the supported model signature after
  /// optional decompression, and records the installed digest it computes.
  Future<DownloadedModelArtifact> downloadCustom(
    Uri sourceUri, {
    required String name,
    required String sourceSha256,
    ModelCompression compression = ModelCompression.none,
    CancellationToken? cancellation,
    DownloadProgressCallback? onProgress,
    int completedBytes = 0,
  }) async {
    if (!_isSafeCustomHttpsUri(sourceUri) ||
        !_isValidDigest(sourceSha256) ||
        !const {'recognizer', 'vad', 'tinylid', 'tinypar'}.contains(name)) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'A custom model artifact needs a safe HTTPS URL, SHA-256, and supported role.',
      );
    }
    final placeholder = AsrModelArtifact(
      name: name,
      sourceUri: sourceUri,
      compression: compression,
      sourceSha256: sourceSha256.toLowerCase(),
      sourceSizeBytes: 0,
      installedSha256: '',
      installedSizeBytes: 0,
      format: 'custom:$name',
    );
    final downloaded = await _download(
      placeholder,
      cancellation: cancellation,
      onProgress: onProgress,
      completedBytes: completedBytes,
      allowUrlQuery: true,
    );
    final descriptor = AsrModelArtifact(
      name: name,
      sourceUri: stripModelUriQuery(sourceUri),
      compression: compression,
      sourceSha256: sourceSha256.toLowerCase(),
      sourceSizeBytes: downloaded.sourceSizeBytes,
      installedSha256: downloaded.installedSha256,
      installedSizeBytes: downloaded.bytes.length,
      format: _detectedFormat(name, downloaded.bytes),
    );
    return DownloadedModelArtifact(
      descriptor: descriptor,
      bytes: downloaded.bytes,
      sourceSizeBytes: downloaded.sourceSizeBytes,
      installedSha256: downloaded.installedSha256,
    );
  }

  Future<DownloadedModelArtifact> _download(
    AsrModelArtifact artifact, {
    Uri? sourceBaseUri,
    CancellationToken? cancellation,
    DownloadProgressCallback? onProgress,
    int completedBytes = 0,
    int? totalBytes,
    required bool allowUrlQuery,
  }) async {
    if (_closed) {
      throw const AsrException(
        AsrExceptionCode.engineDisposed,
        'The model downloader is closed.',
      );
    }
    if (!(allowUrlQuery
        ? _isSafeCustomHttpsUri(artifact.sourceUri)
        : _isSafeHttpsUri(artifact.sourceUri))) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'A model artifact source must use HTTPS.',
      );
    }
    final sourceUri = _resolveSourceUri(artifact.sourceUri, sourceBaseUri);
    _throwIfCancelled(cancellation);

    final reporter = onProgress == null
        ? null
        : (DownloadProgress progress) {
            final progressTotal =
                totalBytes ??
                (completedBytes == 0 ? progress.totalBytes : null);
            final absoluteCompleted = completedBytes + progress.downloadedBytes;
            onProgress(
              DownloadProgress(
                phase: progress.phase,
                downloadedBytes: absoluteCompleted,
                totalBytes: progressTotal,
                fraction: progressTotal == null || progressTotal <= 0
                    ? null
                    : math.min(1, absoluteCompleted / progressTotal).toDouble(),
              ),
            );
          };
    final identity = _artifactIdentity(artifact, sourceUri);
    var shared = _inFlight[identity];
    if (shared == null) {
      shared = _SharedArtifactDownload(
        (sharedCancellation, progress) => _fetchAndVerify(
          artifact,
          sourceUri: sourceUri,
          sharedCancellation: sharedCancellation,
          onProgress: progress,
        ),
      );
      _inFlight[identity] = shared;
      shared.start();
      final started = shared;
      unawaited(
        started.future.then<void>(
          (_) => _removeIfCurrent(identity, started),
          onError: (Object _, StackTrace __) =>
              _removeIfCurrent(identity, started),
        ),
      );
    }
    return shared.wait(cancellation, reporter);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    final active = _inFlight.values.toList();
    for (final download in active) {
      download.cancel();
    }
    await Future.wait<void>(
      active.map(
        (download) => download.future.then<void>(
          (_) {},
          onError: (Object _, StackTrace __) {},
        ),
      ),
    );
    if (_ownsClient) _defaultClient?.close();
  }

  void _removeIfCurrent(String digest, _SharedArtifactDownload download) {
    if (identical(_inFlight[digest], download)) _inFlight.remove(digest);
  }

  Future<DownloadedModelArtifact> _fetchAndVerify(
    AsrModelArtifact artifact, {
    required Uri sourceUri,
    required CancellationToken sharedCancellation,
    required DownloadProgressCallback onProgress,
  }) async {
    final sourceBytes = await _fetch(
      artifact,
      sourceUri: sourceUri,
      cancellation: sharedCancellation,
      onProgress: onProgress,
    );
    _throwIfCancelled(sharedCancellation);
    final sourceHash = sha256.convert(sourceBytes).toString();
    if (sourceHash != artifact.sourceSha256.toLowerCase() ||
        (artifact.sourceSizeBytes > 0 &&
            sourceBytes.length != artifact.sourceSizeBytes)) {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'The downloaded model artifact failed its size or SHA-256 check.',
      );
    }
    onProgress(
      DownloadProgress(
        phase: DownloadPhase.verifying,
        downloadedBytes: sourceBytes.length,
        totalBytes: artifact.sourceSizeBytes > 0
            ? artifact.sourceSizeBytes
            : null,
      ),
    );

    onProgress(
      DownloadProgress(
        phase: DownloadPhase.extracting,
        downloadedBytes: sourceBytes.length,
        totalBytes: artifact.sourceSizeBytes > 0
            ? artifact.sourceSizeBytes
            : null,
      ),
    );
    final installedBytes = _decode(artifact, sourceBytes);
    _throwIfCancelled(sharedCancellation);
    final installedHash = sha256.convert(installedBytes).toString();
    if ((artifact.installedSizeBytes > 0 &&
            installedBytes.length != artifact.installedSizeBytes) ||
        (artifact.installedSha256.isNotEmpty &&
            artifact.installedSha256 != installedHash)) {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'The decoded model artifact failed its size or SHA-256 check.',
      );
    }
    if (!_matchesFormat(artifact.format, installedBytes)) {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'The decoded model artifact does not match its declared format.',
      );
    }
    return DownloadedModelArtifact(
      descriptor: artifact,
      bytes: installedBytes,
      sourceSizeBytes: sourceBytes.length,
      installedSha256: installedHash,
    );
  }

  Future<Uint8List> _fetch(
    AsrModelArtifact artifact, {
    required Uri sourceUri,
    required CancellationToken cancellation,
    required DownloadProgressCallback? onProgress,
  }) async {
    final sourceSizeBytes = artifact.sourceSizeBytes;
    final maximumBytes = sourceSizeBytes > 0
        ? sourceSizeBytes
        : _maximumCustomSourceBytes;
    final abort = Completer<void>();
    unawaited(
      cancellation.whenCancelled.then((_) {
        if (!abort.isCompleted) abort.complete();
      }),
    );
    var uri = sourceUri;
    ArtifactTemporaryFile? temporaryFile;
    try {
      final temporaryStorageFactory = _temporaryStorageFactory;
      if (temporaryStorageFactory != null) {
        temporaryFile = await (await temporaryStorageFactory())
            .createTemporaryArtifact();
      }
      for (var redirects = 0; redirects <= _maximumRedirects; redirects++) {
        _throwIfCancelled(cancellation);
        final request = http.AbortableRequest(
          'GET',
          uri,
          abortTrigger: abort.future,
        )..followRedirects = false;
        final response = await _client.send(request);
        if (_isRedirect(response.statusCode)) {
          final location = response.headers['location'];
          await response.stream.drain<void>();
          if (location == null || redirects == _maximumRedirects) {
            throw const AsrException(
              AsrExceptionCode.downloadFailed,
              'The model server returned an invalid redirect.',
            );
          }
          final redirectedUri = uri.resolve(location);
          if (redirectedUri.scheme != 'https' ||
              redirectedUri.host.isEmpty ||
              redirectedUri.userInfo.isNotEmpty) {
            throw const AsrException(
              AsrExceptionCode.invalidModelSource,
              'Model downloads cannot follow redirects away from HTTPS.',
            );
          }
          uri = redirectedUri;
          continue;
        }
        if (response.statusCode != 200) {
          await response.stream.drain<void>();
          throw AsrException(
            AsrExceptionCode.downloadFailed,
            'The model server returned HTTP ${response.statusCode}.',
          );
        }
        final responseLength = response.contentLength;
        if (sourceSizeBytes > 0 &&
            responseLength != null &&
            responseLength != sourceSizeBytes) {
          await response.stream.drain<void>();
          throw const AsrException(
            AsrExceptionCode.modelCorrupted,
            'The model response length did not match its pinned size.',
          );
        }
        final total =
            responseLength ?? (sourceSizeBytes > 0 ? sourceSizeBytes : null);
        final builder = temporaryFile == null
            ? BytesBuilder(copy: false)
            : null;
        var received = 0;
        await for (final chunk in response.stream) {
          _throwIfCancelled(cancellation);
          received += chunk.length;
          if (received > maximumBytes) {
            throw const AsrException(
              AsrExceptionCode.modelCorrupted,
              'The model response exceeded its declared size limit.',
            );
          }
          if (temporaryFile == null) {
            builder!.add(chunk);
          } else {
            await temporaryFile.write(chunk);
          }
          onProgress?.call(
            DownloadProgress(
              phase: DownloadPhase.downloading,
              downloadedBytes: received,
              totalBytes: total,
              fraction: total == null || total <= 0
                  ? null
                  : math.min(1, received / total).toDouble(),
            ),
          );
        }
        if (sourceSizeBytes > 0 && received != sourceSizeBytes) {
          throw const AsrException(
            AsrExceptionCode.modelCorrupted,
            'The model response was truncated.',
          );
        }
        return temporaryFile == null
            ? builder!.takeBytes()
            : await temporaryFile.readAll();
      }
    } on AsrException {
      rethrow;
    } on Object catch (error, stackTrace) {
      if (cancellation.isCancelled) {
        throw const AsrException(
          AsrExceptionCode.cancelled,
          'The model download was cancelled.',
        );
      }
      Error.throwWithStackTrace(
        AsrException(
          AsrExceptionCode.downloadFailed,
          'The model artifact could not be downloaded.',
          cause: error.runtimeType.toString(),
        ),
        stackTrace,
      );
    } finally {
      await temporaryFile?.closeAndDelete();
    }
    throw const AsrException(
      AsrExceptionCode.downloadFailed,
      'The model server exceeded the redirect limit.',
    );
  }

  Uint8List _decode(AsrModelArtifact artifact, Uint8List bytes) {
    final maximum = artifact.installedSizeBytes > 0
        ? artifact.installedSizeBytes
        : _maximumCustomInstalledBytes;
    try {
      return switch (artifact.compression) {
        // The fetched bytes are already SDK-owned. Reuse them for the verified
        // installed representation instead of allocating an identical model.
        ModelCompression.none => bytes,
        ModelCompression.gzip => GZipDecoder().decodeBytes(
          bytes,
          verify: true,
          throwOnError: true,
          maxOutputSize: maximum,
        ),
      };
    } on AsrException {
      rethrow;
    } on Object catch (error, stackTrace) {
      Error.throwWithStackTrace(
        AsrException(
          AsrExceptionCode.modelCorrupted,
          'The model artifact is not a valid supported compression stream.',
          cause: error.runtimeType.toString(),
        ),
        stackTrace,
      );
    }
  }
}

bool _isRedirect(int statusCode) =>
    statusCode == 301 ||
    statusCode == 302 ||
    statusCode == 303 ||
    statusCode == 307 ||
    statusCode == 308;

bool _isSafeHttpsUri(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host.isNotEmpty &&
    uri.userInfo.isEmpty &&
    !uri.hasQuery &&
    !uri.hasFragment;

bool _isSafeCustomHttpsUri(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host.isNotEmpty &&
    uri.userInfo.isEmpty &&
    !uri.hasFragment;

bool _isValidDigest(String value) =>
    RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(value);

String _detectedFormat(String name, Uint8List bytes) => switch (name) {
  'recognizer' => String.fromCharCodes(bytes.take(4)),
  'vad' => 'ONNX ModelProto; exact version not encoded',
  'tinylid' => 'TLID v1',
  'tinypar' => 'TPAR4',
  _ => throw const AsrException(
    AsrExceptionCode.invalidModelSource,
    'The custom artifact role is unsupported.',
  ),
};

String _artifactIdentity(AsrModelArtifact artifact, Uri sourceUri) =>
    jsonEncode([
      sourceUri.toString(),
      artifact.sourceSha256,
      artifact.sourceSizeBytes,
      artifact.compression.name,
      artifact.installedSha256,
      artifact.installedSizeBytes,
      artifact.format,
      artifact.version,
    ]);

Uri _resolveSourceUri(Uri source, Uri? sourceBaseUri) {
  if (sourceBaseUri == null) return source;
  if (!_isSafeHttpsUri(sourceBaseUri)) {
    throw const AsrException(
      AsrExceptionCode.invalidModelSource,
      'A model mirror base must be an HTTPS URL without credentials or query data.',
    );
  }
  final prefix = sourceBaseUri.path.endsWith('/')
      ? sourceBaseUri.path
      : '${sourceBaseUri.path}/';
  final path = source.path.startsWith('/')
      ? source.path.substring(1)
      : source.path;
  final resolved = sourceBaseUri.replace(path: '$prefix$path');
  if (!_isSafeHttpsUri(resolved)) {
    throw const AsrException(
      AsrExceptionCode.invalidModelSource,
      'The configured mirror produced an invalid model artifact URL.',
    );
  }
  return resolved;
}

bool _matchesFormat(String format, Uint8List bytes) {
  bool startsWith(List<int> prefix) =>
      bytes.length >= prefix.length &&
      prefix.indexed.every((entry) => bytes[entry.$1] == entry.$2);

  if (format.startsWith('TZF')) {
    return format.length == 4 &&
        format[3].codeUnitAt(0) >= 49 &&
        format[3].codeUnitAt(0) <= 55 &&
        startsWith(format.codeUnits);
  }
  if (format == 'custom:recognizer') {
    return bytes.length >= 4 &&
        String.fromCharCodes(bytes.take(3)) == 'TZF' &&
        bytes[3] >= 49 &&
        bytes[3] <= 55;
  }
  if (format == 'custom:vad') return _isOnnxModelProto(bytes);
  if (format == 'custom:tinylid') {
    return startsWith(const [0x54, 0x4c, 0x49, 0x44, 1, 0, 0, 0]);
  }
  if (format == 'custom:tinypar') {
    return startsWith(const [0x54, 0x50, 0x41, 0x52, 0x34, 0, 0, 0]);
  }
  if (format == 'TLID v1') {
    return startsWith(const [0x54, 0x4c, 0x49, 0x44, 1, 0, 0, 0]);
  }
  if (format == 'TPAR4') {
    return startsWith(const [0x54, 0x50, 0x41, 0x52, 0x34, 0, 0, 0]);
  }
  if (format.startsWith('ONNX')) {
    return _isOnnxModelProto(bytes);
  }
  return false;
}

bool _isOnnxModelProto(Uint8List bytes) {
  var offset = 0;
  var hasIrVersion = false;
  var hasGraph = false;
  while (offset < bytes.length) {
    final key = _readVarint(bytes, offset);
    if (key == null) return false;
    offset = key.$2;
    final fieldNumber = key.$1 >> 3;
    final wireType = key.$1 & 7;
    if (fieldNumber == 0) return false;
    switch (wireType) {
      case 0:
        final value = _readVarint(bytes, offset);
        if (value == null) return false;
        offset = value.$2;
        if (fieldNumber == 1) hasIrVersion = true;
        break;
      case 1:
        if (bytes.length - offset < 8) return false;
        offset += 8;
        break;
      case 2:
        final length = _readVarint(bytes, offset);
        if (length == null || length.$1 > bytes.length - length.$2)
          return false;
        offset = length.$2 + length.$1;
        if (fieldNumber == 7) hasGraph = length.$1 > 0;
        break;
      case 5:
        if (bytes.length - offset < 4) return false;
        offset += 4;
        break;
      default:
        return false;
    }
  }
  return hasIrVersion && hasGraph;
}

(int, int)? _readVarint(Uint8List bytes, int offset) {
  var value = 0;
  var shift = 0;
  while (offset < bytes.length && shift < 64) {
    final byte = bytes[offset++];
    value |= (byte & 0x7f) << shift;
    if (byte < 0x80) return (value, offset);
    shift += 7;
  }
  return null;
}

void _throwIfCancelled(CancellationToken? cancellation) {
  if (cancellation?.isCancelled ?? false) {
    throw const AsrException(
      AsrExceptionCode.cancelled,
      'The model download was cancelled.',
    );
  }
}

final class _SharedArtifactDownload {
  _SharedArtifactDownload(this._createFuture);

  final Future<DownloadedModelArtifact> Function(
    CancellationToken cancellation,
    DownloadProgressCallback report,
  )
  _createFuture;
  final List<DownloadProgressCallback> _listeners = [];
  final CancellationToken _cancellation = CancellationToken();
  late Future<DownloadedModelArtifact> future;
  int _waiters = 0;
  bool _started = false;
  bool _completed = false;

  void start() {
    if (_started) return;
    _started = true;
    future = _createFuture(_cancellation, report);
    unawaited(
      future.then<void>(
        (_) => _completed = true,
        onError: (Object _, StackTrace __) => _completed = true,
      ),
    );
  }

  Future<DownloadedModelArtifact> wait(
    CancellationToken? cancellation,
    DownloadProgressCallback? onProgress,
  ) async {
    _throwIfCancelled(cancellation);
    _waiters++;
    if (onProgress != null) _listeners.add(onProgress);
    try {
      if (cancellation == null) return await future;
      return await Future.any([
        future,
        cancellation.whenCancelled.then<DownloadedModelArtifact>((_) {
          throw const AsrException(
            AsrExceptionCode.cancelled,
            'The model download was cancelled.',
          );
        }),
      ]);
    } finally {
      if (onProgress != null) {
        final index = _listeners.indexOf(onProgress);
        if (index >= 0) _listeners.removeAt(index);
      }
      _waiters--;
      if (_waiters == 0 && !_completed) _cancellation.cancel();
    }
  }

  void cancel() => _cancellation.cancel();

  void report(DownloadProgress progress) {
    for (final listener in _listeners.toList()) {
      try {
        listener(progress);
      } on Object {
        // A consumer callback cannot interrupt checksum validation or install.
      }
    }
  }
}
