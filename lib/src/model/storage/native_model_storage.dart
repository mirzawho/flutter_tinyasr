import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../cancellation/cancellation_token.dart';
import '../../errors/asr_exception.dart';
import '../asr_model.dart';
import '../download/artifact_temporary_storage.dart';

const String _storageDirectoryName = 'flutter_tinyasr_models_v1';

enum NativeModelStorageWriteBoundary {
  afterStagingRecord,
  afterArtifactWrite,
  beforeManifestCommit,
  afterManifestCommit,
}

typedef NativeModelStorageFaultInjector = Future<void> Function(
  NativeModelStorageWriteBoundary boundary,
  int artifactIndex,
);

@immutable
final class NativeModelArtifactInput {
  NativeModelArtifactInput({
    required this.name,
    required this.sha256,
    required Uint8List bytes,
    this.descriptor,
  }) : _bytes = Uint8List.fromList(bytes),
       _returnsOwnedBytes = false;

  /// Accepts an SDK-owned buffer whose ownership is transferred to storage.
  ///
  /// The caller must not read or modify [bytes] after this call. External
  /// caller-owned model inputs continue to use the defensive-copying default
  /// constructor.
  NativeModelArtifactInput.fromOwnedBytes({
    required this.name,
    required this.sha256,
    required Uint8List bytes,
    this.descriptor,
  }) : _bytes = bytes,
       _returnsOwnedBytes = true;

  final String name;
  final String sha256;
  final Uint8List _bytes;
  final bool _returnsOwnedBytes;
  final AsrModelArtifact? descriptor;

  Uint8List get bytes =>
      _returnsOwnedBytes ? _bytes : Uint8List.fromList(_bytes);
}

@immutable
final class NativeManagedModelInstallation {
  NativeManagedModelInstallation({
    required this.id,
    required this.sourceKind,
    required this.kind,
    required this.revision,
    required List<String> languages,
    required List<NativeModelArtifactInput> artifacts,
    this.runtimeCompatibility,
  }) : languages = List.unmodifiable(languages),
       artifacts = List.unmodifiable(artifacts) {
    if (sourceKind != ModelSourceKind.catalog &&
        sourceKind != ModelSourceKind.customUrl) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'Native managed installs must be catalog or custom URL models.',
      );
    }
    if (id.trim().isEmpty || id.length > 256 || revision.trim().isEmpty) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'A native model install needs a stable id and revision.',
      );
    }
    if (artifacts.isEmpty ||
        artifacts.map((artifact) => artifact.name).toSet().length !=
            artifacts.length) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'A native model install must contain uniquely named artifacts.',
      );
    }
  }

  final String id;
  final ModelSourceKind sourceKind;
  final ModelKind kind;
  final String revision;
  final String? runtimeCompatibility;
  final List<String> languages;
  final List<NativeModelArtifactInput> artifacts;
}

@immutable
final class NativeModelArtifactReference {
  const NativeModelArtifactReference({
    required this.name,
    required this.sha256,
    required this.sizeBytes,
    this.descriptor,
  });

  final String name;
  final String sha256;
  final int sizeBytes;
  final AsrModelArtifact? descriptor;

  Map<String, Object> toJson() => {
    'name': name,
    'sha256': sha256,
    'sizeBytes': sizeBytes,
    if (descriptor != null) 'descriptor': descriptor!.toJson(),
  };

  factory NativeModelArtifactReference.fromJson(Map<String, Object?> json) {
    final rawDescriptor = json['descriptor'];
    final descriptor = rawDescriptor == null
        ? null
        : AsrModelArtifact.fromJson(
            (rawDescriptor as Map).cast<String, Object?>(),
          );
    final reference = NativeModelArtifactReference(
      name: json['name']! as String,
      sha256: json['sha256']! as String,
      sizeBytes: json['sizeBytes']! as int,
      descriptor: descriptor,
    );
    if (descriptor != null &&
        (descriptor.name != reference.name ||
            descriptor.installedSha256 != reference.sha256 ||
            descriptor.installedSizeBytes != reference.sizeBytes)) {
      throw const FormatException('Artifact provenance does not match bytes.');
    }
    return reference;
  }
}

@immutable
final class NativeModelManifest {
  NativeModelManifest({
    required this.schemaVersion,
    required this.id,
    required this.sourceKind,
    required this.kind,
    required this.revision,
    required List<String> languages,
    required List<NativeModelArtifactReference> artifacts,
    required this.committedAt,
    this.runtimeCompatibility,
  }) : languages = List.unmodifiable(languages),
       artifacts = List.unmodifiable(artifacts);

  static const currentSchemaVersion = 1;

  final int schemaVersion;
  final String id;
  final ModelSourceKind sourceKind;
  final ModelKind kind;
  final String revision;
  final String? runtimeCompatibility;
  final List<String> languages;
  final List<NativeModelArtifactReference> artifacts;
  final DateTime committedAt;

  Map<String, Object?> toJson() => {
    'schemaVersion': schemaVersion,
    'id': id,
    'sourceKind': sourceKind.name,
    'kind': kind.name,
    'revision': revision,
    'runtimeCompatibility': runtimeCompatibility,
    'languages': languages,
    'artifacts': artifacts.map((artifact) => artifact.toJson()).toList(),
    'committedAt': committedAt.toUtc().toIso8601String(),
  };

  factory NativeModelManifest.fromJson(Map<String, Object?> json) {
    final sourceKind = ModelSourceKind.values
        .where((item) => item.name == json['sourceKind'])
        .firstOrNull;
    final rawKind = json['kind'];
    final kind = ModelKind.values
        .where((item) => item.name == rawKind)
        .firstOrNull;
    final rawLanguages = json['languages'] ?? const <Object?>[];
    final rawArtifacts = json['artifacts'];
    final rawCommittedAt = json['committedAt'];
    if (json['schemaVersion'] != currentSchemaVersion ||
        (sourceKind != ModelSourceKind.catalog &&
            sourceKind != ModelSourceKind.customUrl) ||
        (rawKind != null && kind == null) ||
        rawLanguages is! List ||
        rawLanguages.any((language) => language is! String) ||
        rawArtifacts is! List ||
        rawCommittedAt is! String) {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'Native model manifest schema or fields are unsupported.',
      );
    }
    try {
      return NativeModelManifest(
        schemaVersion: currentSchemaVersion,
        id: json['id']! as String,
        sourceKind: sourceKind!,
        kind: kind ?? ModelKind.recognizer,
        revision: json['revision']! as String,
        runtimeCompatibility: json['runtimeCompatibility'] as String?,
        languages: rawLanguages.cast<String>(),
        artifacts: rawArtifacts
            .map(
              (artifact) => NativeModelArtifactReference.fromJson(
                (artifact as Map).cast<String, Object?>(),
              ),
            )
            .toList(),
        committedAt: DateTime.parse(rawCommittedAt).toUtc(),
      );
    } on Object {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'Native model manifest could not be decoded.',
      );
    }
  }
}

/// Application-support storage for verified, SDK-owned native model bytes.
///
/// External XFiles and Flutter assets are never installed here unless a caller
/// explicitly constructs a managed installation from owned bytes.
final class NativeModelStorage implements ArtifactTemporaryStorage {
  NativeModelStorage._({required Directory root, required this._faultInjector})
    : _manifests = Directory('${root.path}/manifests'),
      _payloads = Directory('${root.path}/payloads'),
      _staging = Directory('${root.path}/staging'),
      _downloads = Directory('${root.path}/downloads'),
      _lockFile = File('${root.path}/storage.lock');

  static final Set<String> _locallyLockedPaths = {};
  static final Random _random = Random.secure();

  final Directory _manifests;
  final Directory _payloads;
  final Directory _staging;
  final Directory _downloads;
  final File _lockFile;
  final NativeModelStorageFaultInjector? _faultInjector;
  int _nextStageId = 0;
  bool _closed = false;

  static Future<NativeModelStorage> open({
    @visibleForTesting Directory? root,
    @visibleForTesting NativeModelStorageFaultInjector? faultInjector,
  }) async {
    final storageRoot =
        root ??
        Directory(
          '${(await getApplicationSupportDirectory()).path}/$_storageDirectoryName',
        );
    await storageRoot.create(recursive: true);
    final storage = NativeModelStorage._(
      root: storageRoot,
      faultInjector: faultInjector,
    );
    await storage._manifests.create(recursive: true);
    await storage._payloads.create(recursive: true);
    await storage._staging.create(recursive: true);
    await storage._downloads.create(recursive: true);
    await storage.recover();
    await storage._removeExpiredTemporaryArtifacts();
    return storage;
  }

  Future<ArtifactTemporaryFile> createTemporaryArtifact() async {
    _ensureOpen();
    try {
      final file = File('${_downloads.path}/download-${_newStageId()}.part');
      final handle = await file.open(mode: FileMode.writeOnlyAppend);
      return _NativeArtifactTemporaryFile(file, handle);
    } on Object catch (error, stackTrace) {
      Error.throwWithStackTrace(_mappedFailure(error), stackTrace);
    }
  }

  Future<NativeModelManifest?> manifest(String id) => _withLock(() async {
    _ensureOpen();
    final file = _manifestFile(id);
    if (!await file.exists()) return null;
    try {
      final manifest = _decodeManifest(await file.readAsString());
      if (manifest.id != id || !await _verifyManifest(manifest)) {
        await file.delete();
        await _cleanUnreferenced(
          manifest.artifacts.map((artifact) => artifact.sha256),
        );
        return null;
      }
      return manifest;
    } on AsrException catch (error) {
      if (error.code == AsrExceptionCode.unsupportedPlatform) rethrow;
      await file.delete();
      return null;
    }
  });

  Future<List<NativeModelManifest>> installed() => _withLock(() async {
    _ensureOpen();
    final manifests = <NativeModelManifest>[];
    await for (final entity in _manifests.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final manifest = _decodeManifest(await entity.readAsString());
        if (!_isManifestFileFor(manifest.id, entity) ||
            !await _verifyManifest(manifest)) {
          await entity.delete();
          await _cleanUnreferenced(
            manifest.artifacts.map((artifact) => artifact.sha256),
          );
          continue;
        }
        manifests.add(manifest);
      } on AsrException catch (error) {
        if (error.code == AsrExceptionCode.unsupportedPlatform) rethrow;
        await entity.delete();
      }
    }
    manifests.sort((left, right) => left.id.compareTo(right.id));
    return List.unmodifiable(manifests);
  });

  Future<bool> isInstalled(String id) async => await manifest(id) != null;

  Future<NativeModelManifest> install(
    NativeManagedModelInstallation installation, {
    CancellationToken? cancellation,
  }) => _withLock(() async {
    _ensureOpen();
    _throwIfCancelled(cancellation);
    final validated = <(NativeModelArtifactInput, String, Uint8List)>[];
    for (final artifact in installation.artifacts) {
      if (!_validArtifactName(artifact.name)) {
        throw const AsrException(
          AsrExceptionCode.invalidModelSource,
          'Native model artifact names must use simple file names.',
        );
      }
      final bytes = artifact.bytes;
      final expected = artifact.sha256.toLowerCase();
      if (!_validDigest(expected) ||
          sha256.convert(bytes).toString() != expected ||
          (artifact.descriptor != null &&
              (artifact.descriptor!.name != artifact.name ||
                  artifact.descriptor!.installedSha256 != expected ||
                  artifact.descriptor!.installedSizeBytes != bytes.length))) {
        throw const AsrException(
          AsrExceptionCode.modelCorrupted,
          'Native model artifact did not match its declared SHA-256.',
        );
      }
      validated.add((artifact, expected, bytes));
    }

    final stageId = _newStageId();
    final previous = await _readManifestFile(_manifestFile(installation.id));
    final references = <NativeModelArtifactReference>[
      for (final (artifact, digest, bytes) in validated)
        NativeModelArtifactReference(
          name: artifact.name,
          sha256: digest,
          sizeBytes: bytes.length,
          descriptor: artifact.descriptor,
        ),
    ];
    final stage = File('${_staging.path}/$stageId.json');
    await stage.writeAsString(
      jsonEncode({
        'newHashes': references.map((artifact) => artifact.sha256).toList(),
        'previousHashes': previous?.artifacts
            .map((artifact) => artifact.sha256)
            .toList(),
      }),
      flush: true,
    );
    final candidates = <String>{
      ...references.map((artifact) => artifact.sha256),
      ...?previous?.artifacts.map((artifact) => artifact.sha256),
    };
    try {
      await _runFault(NativeModelStorageWriteBoundary.afterStagingRecord, -1);
      for (var index = 0; index < validated.length; index++) {
        _throwIfCancelled(cancellation);
        final (_, digest, bytes) = validated[index];
        await _writePayload(digest, bytes);
        await _runFault(
          NativeModelStorageWriteBoundary.afterArtifactWrite,
          index,
        );
      }
      _throwIfCancelled(cancellation);
      final manifest = NativeModelManifest(
        schemaVersion: NativeModelManifest.currentSchemaVersion,
        id: installation.id,
        sourceKind: installation.sourceKind,
        kind: installation.kind,
        revision: installation.revision,
        runtimeCompatibility: installation.runtimeCompatibility,
        languages: installation.languages,
        artifacts: references,
        committedAt: DateTime.now().toUtc(),
      );
      await _runFault(NativeModelStorageWriteBoundary.beforeManifestCommit, -1);
      await _writeManifestAtomic(manifest);
      try {
        await _runFault(
          NativeModelStorageWriteBoundary.afterManifestCommit,
          -1,
        );
        await stage.delete();
        await _cleanUnreferenced(candidates);
      } on Object {
        // The atomic manifest publish is the commit point. Stale stage records
        // and unreferenced payloads are safe and will be removed on recovery.
      }
      return manifest;
    } on Object catch (error, stackTrace) {
      if (await stage.exists()) await stage.delete();
      await _cleanUnreferenced(candidates);
      Error.throwWithStackTrace(_mappedFailure(error), stackTrace);
    }
  });

  Future<Uint8List> readArtifact(String id, String name) => _withLock(() async {
    _ensureOpen();
    final value = await _readManifestFile(_manifestFile(id));
    if (value == null || value.id != id || !await _verifyManifest(value)) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The native managed model is not installed or failed verification.',
      );
    }
    final reference = value.artifacts
        .where((artifact) => artifact.name == name)
        .firstOrNull;
    if (reference == null) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'The requested artifact is not part of this native model.',
      );
    }
    final bytes = await _payloadFile(reference.sha256).readAsBytes();
    if (sha256.convert(bytes).toString() != reference.sha256 ||
        bytes.length != reference.sizeBytes) {
      await _discardManifest(value);
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'A native managed artifact failed integrity validation.',
      );
    }
    return Uint8List.fromList(bytes);
  });

  Future<String> artifactPath(String id, String name) => _withLock(() async {
    _ensureOpen();
    final value = await _readManifestFile(_manifestFile(id));
    if (value == null || value.id != id || !await _verifyManifest(value)) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The native managed model is not installed or failed verification.',
      );
    }
    final reference = value.artifacts
        .where((artifact) => artifact.name == name)
        .firstOrNull;
    if (reference == null) {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'The native managed model is missing a required artifact.',
      );
    }
    return _payloadFile(reference.sha256).path;
  });

  Future<T> withArtifactPaths<T>(
    String id,
    Iterable<String> names,
    Future<T> Function(Map<String, String> paths) operation,
  ) => _withLock(() async {
    _ensureOpen();
    final value = await _readManifestFile(_manifestFile(id));
    if (value == null || value.id != id || !await _verifyManifest(value)) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The native managed model is not installed or failed verification.',
      );
    }
    final paths = <String, String>{};
    for (final name in names) {
      final reference = value.artifacts
          .where((artifact) => artifact.name == name)
          .firstOrNull;
      if (reference == null) {
        throw const AsrException(
          AsrExceptionCode.modelCorrupted,
          'The native managed model is missing a required artifact.',
        );
      }
      paths[name] = _payloadFile(reference.sha256).path;
    }
    return operation(Map.unmodifiable(paths));
  });

  Future<void> remove(String id) => _withLock(() async {
    _ensureOpen();
    final file = _manifestFile(id);
    if (!await file.exists()) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The native managed model is not installed.',
      );
    }
    final manifest = await _readManifestFile(file);
    await file.delete();
    if (manifest != null) {
      await _cleanUnreferenced(
        manifest.artifacts.map((artifact) => artifact.sha256),
      );
    }
  });

  Future<void> recover() => _withLock(() async {
    _ensureOpen();
    final candidates = <String>{};
    await for (final entity in _staging.list(followLinks: false)) {
      if (entity is File) {
        try {
          final raw = jsonDecode(await entity.readAsString());
          if (raw is Map) {
            for (final key in ['newHashes', 'previousHashes']) {
              if (raw[key] is List) {
                candidates.addAll((raw[key] as List).whereType<String>());
              }
            }
          }
        } on Object {
          // A malformed stage does not identify a published manifest.
        }
        await entity.delete();
      }
    }
    await for (final entity in _manifests.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final manifest = _decodeManifest(await entity.readAsString());
        if (!_isManifestFileFor(manifest.id, entity) ||
            !await _verifyManifest(manifest)) {
          candidates.addAll(
            manifest.artifacts.map((artifact) => artifact.sha256),
          );
          await entity.delete();
        }
      } on AsrException catch (error) {
        if (error.code == AsrExceptionCode.unsupportedPlatform) rethrow;
        await entity.delete();
      }
    }
    await _cleanUnreferenced(candidates);
  });

  Future<void> close() async => _closed = true;

  Future<void> _removeExpiredTemporaryArtifacts() async {
    final expiredBefore = DateTime.now().subtract(const Duration(days: 7));
    await for (final entity in _downloads.list(followLinks: false)) {
      if (entity is! File ||
          !entity.uri.pathSegments.last.startsWith('download-')) {
        continue;
      }
      try {
        if ((await entity.stat()).modified.isBefore(expiredBefore)) {
          await entity.delete();
        }
      } on FileSystemException {
        // A temporary artifact may have been removed by another SDK instance.
      }
    }
  }

  Future<void> _writePayload(String digest, Uint8List bytes) async {
    final target = _payloadFile(digest);
    if (await target.exists()) {
      final existing = await target.readAsBytes();
      if (existing.length == bytes.length &&
          sha256.convert(existing).toString() == digest) {
        return;
      }
      await target.delete();
    }
    final stage = File('${_staging.path}/$digest.${_newStageId()}.bin');
    await stage.writeAsBytes(bytes, flush: true);
    await stage.rename(target.path);
  }

  Future<void> _writeManifestAtomic(NativeModelManifest manifest) async {
    final temporary = File('${_staging.path}/${_newStageId()}.manifest');
    await temporary.writeAsString(jsonEncode(manifest.toJson()), flush: true);
    await temporary.rename(_manifestFile(manifest.id).path);
  }

  Future<bool> _verifyManifest(NativeModelManifest manifest) async {
    if (manifest.schemaVersion != NativeModelManifest.currentSchemaVersion ||
        manifest.id.trim().isEmpty ||
        manifest.revision.trim().isEmpty ||
        manifest.artifacts.isEmpty ||
        manifest.artifacts.map((item) => item.name).toSet().length !=
            manifest.artifacts.length) {
      return false;
    }
    for (final artifact in manifest.artifacts) {
      if (!_validArtifactName(artifact.name) ||
          !_validDigest(artifact.sha256) ||
          artifact.sizeBytes < 0) {
        return false;
      }
      final file = _payloadFile(artifact.sha256);
      if (!await file.exists()) return false;
      final bytes = await file.readAsBytes();
      if (bytes.length != artifact.sizeBytes ||
          sha256.convert(bytes).toString() != artifact.sha256) {
        return false;
      }
    }
    return true;
  }

  Future<void> _discardManifest(NativeModelManifest manifest) async {
    final file = _manifestFile(manifest.id);
    if (await file.exists()) await file.delete();
    await _cleanUnreferenced(
      manifest.artifacts.map((artifact) => artifact.sha256),
    );
  }

  Future<void> _cleanUnreferenced(Iterable<String> candidates) async {
    final referenced = <String>{};
    await for (final entity in _manifests.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final manifest = _decodeManifest(await entity.readAsString());
        if (_isManifestFileFor(manifest.id, entity)) {
          referenced.addAll(
            manifest.artifacts.map((artifact) => artifact.sha256),
          );
        }
      } on AsrException {
        // A corrupt manifest is not a valid reference.
      }
    }
    await for (final entity in _staging.list(followLinks: false)) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      try {
        final raw = jsonDecode(await entity.readAsString());
        if (raw is Map) {
          for (final key in ['newHashes', 'previousHashes']) {
            if (raw[key] is List) {
              referenced.addAll((raw[key] as List).whereType<String>());
            }
          }
        }
      } on Object {
        // Ignore invalid incomplete metadata.
      }
    }
    for (final digest in candidates.toSet().difference(referenced)) {
      if (_validDigest(digest)) {
        final file = _payloadFile(digest);
        if (await file.exists()) await file.delete();
      }
    }
  }

  Future<NativeModelManifest?> _readManifestFile(File file) async {
    if (!await file.exists()) return null;
    try {
      return _decodeManifest(await file.readAsString());
    } on AsrException {
      return null;
    }
  }

  NativeModelManifest _decodeManifest(String json) {
    try {
      return NativeModelManifest.fromJson(
        (jsonDecode(json) as Map).cast<String, Object?>(),
      );
    } on AsrException {
      rethrow;
    } on Object {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'Native model manifest could not be decoded.',
      );
    }
  }

  File _manifestFile(String id) =>
      File('${_manifests.path}/${sha256.convert(utf8.encode(id))}.json');

  bool _isManifestFileFor(String id, File file) {
    final actualSegments = file.uri.pathSegments;
    final expectedSegments = _manifestFile(id).uri.pathSegments;
    return actualSegments.isNotEmpty &&
        expectedSegments.isNotEmpty &&
        actualSegments.last == expectedSegments.last;
  }

  File _payloadFile(String digest) => File('${_payloads.path}/$digest');

  String _newStageId() =>
      '${DateTime.now().microsecondsSinceEpoch}-${_nextStageId++}-${_random.nextInt(1 << 32)}';

  Future<T> _withLock<T>(Future<T> Function() operation) async {
    _ensureOpen();
    final key = _lockFile.absolute.path;
    if (!_locallyLockedPaths.add(key)) {
      throw const AsrException(
        AsrExceptionCode.resourceBusy,
        'Native model storage already has an active mutation or read.',
      );
    }
    RandomAccessFile? lock;
    try {
      lock = await _lockFile.open(mode: FileMode.append);
      await lock.lock(FileLock.exclusive);
      return await operation();
    } on AsrException {
      rethrow;
    } on Object catch (error, stackTrace) {
      Error.throwWithStackTrace(_mappedFailure(error), stackTrace);
    } finally {
      if (lock != null) {
        try {
          await lock.unlock();
        } on Object {
          // Closing the descriptor releases the advisory lock.
        }
        await lock.close();
      }
      _locallyLockedPaths.remove(key);
    }
  }

  Future<void> _runFault(
    NativeModelStorageWriteBoundary boundary,
    int artifactIndex,
  ) async {
    await _faultInjector?.call(boundary, artifactIndex);
  }

  void _ensureOpen() {
    if (_closed) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'Native model storage is closed.',
      );
    }
  }
}

final class _NativeArtifactTemporaryFile implements ArtifactTemporaryFile {
  _NativeArtifactTemporaryFile(this._file, this._handle);

  final File _file;
  final RandomAccessFile _handle;
  var _closed = false;

  @override
  Future<void> write(List<int> bytes) async {
    if (_closed) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The temporary model artifact is closed.',
      );
    }
    try {
      await _handle.writeFrom(bytes);
    } on Object catch (error, stackTrace) {
      Error.throwWithStackTrace(_mappedFailure(error), stackTrace);
    }
  }

  @override
  Future<Uint8List> readAll() async {
    if (_closed) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The temporary model artifact is closed.',
      );
    }
    try {
      await _handle.flush();
      return await _file.readAsBytes();
    } on Object catch (error, stackTrace) {
      Error.throwWithStackTrace(_mappedFailure(error), stackTrace);
    }
  }

  @override
  Future<void> closeAndDelete() async {
    if (_closed) return;
    _closed = true;
    try {
      await _handle.close();
      if (await _file.exists()) await _file.delete();
    } on Object catch (error, stackTrace) {
      Error.throwWithStackTrace(_mappedFailure(error), stackTrace);
    }
  }
}

bool _validArtifactName(String name) =>
    RegExp(r'^[A-Za-z0-9._-]{1,128}$').hasMatch(name);

bool _validDigest(String digest) => RegExp(r'^[0-9a-f]{64}$').hasMatch(digest);

void _throwIfCancelled(CancellationToken? cancellation) {
  if (cancellation?.isCancelled ?? false) {
    throw const AsrException(
      AsrExceptionCode.cancelled,
      'Native model storage operation was cancelled.',
    );
  }
}

AsrException _mappedFailure(Object error) {
  if (error is AsrException) return error;
  final reason = error.toString().toLowerCase();
  final code =
      reason.contains('no space left') ||
          reason.contains('disk full') ||
          reason.contains('quota')
      ? AsrExceptionCode.insufficientStorage
      : AsrExceptionCode.nativeError;
  return AsrException(
    code,
    code == AsrExceptionCode.insufficientStorage
        ? 'Native model storage is full.'
        : 'A native model storage operation failed.',
    cause: error.runtimeType.toString(),
  );
}
