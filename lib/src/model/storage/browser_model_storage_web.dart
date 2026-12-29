import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../../cancellation/cancellation_token.dart';
import '../../errors/asr_exception.dart';
import '../download/artifact_temporary_storage.dart';
import 'browser_model_storage.dart';

const String _databaseName = 'flutter-tinyasr-models-v1';
const String _modelsStore = 'models';
const String _stagingStore = 'staging';
const String _downloadsStore = 'downloads';
const String _payloadsStore = 'payloads';
const String _opfsDirectoryName = 'flutter-tinyasr-models-v1';
const String _lockName = 'flutter-tinyasr-model-storage-v1';

Future<BrowserModelStorage> openBrowserModelStorage({
  required BrowserStoragePreference preference,
  BrowserStorageFaultInjector? faultInjector,
}) async {
  try {
    await web.window.navigator.locks.query().toDart;
  } on Object catch (error) {
    throw AsrException(
      AsrExceptionCode.unsupportedPlatform,
      'Browser model storage requires the Web Locks API for cross-tab safety.',
      cause: _safeCause(error),
    );
  }
  final database = await _openDatabase();
  final indexedDbPayloads = _IndexedDbPayloadBackend(database);
  _PayloadBackend? opfsPayloads;
  try {
    final root = await web.window.navigator.storage.getDirectory().toDart;
    final directory = await root
        .getDirectoryHandle(
          _opfsDirectoryName,
          web.FileSystemGetDirectoryOptions(create: true),
        )
        .toDart;
    opfsPayloads = _OpfsPayloadBackend(directory);
  } on Object {
    // IndexedDB remains the supported persistent fallback.
  }
  final adapter =
      preference == BrowserStoragePreference.indexedDbForTesting ||
          opfsPayloads == null
      ? BrowserStorageAdapter.indexedDb
      : BrowserStorageAdapter.opfs;
  final payloads = adapter == BrowserStorageAdapter.opfs
      ? opfsPayloads!
      : indexedDbPayloads;

  bool? persistenceGranted;
  int? originUsageBytes;
  int? originQuotaBytes;
  try {
    persistenceGranted =
        (await web.window.navigator.storage.persisted().toDart).toDart;
    final estimate = await web.window.navigator.storage.estimate().toDart;
    originUsageBytes = estimate.usage;
    originQuotaBytes = estimate.quota;
  } on Object {
    // Quota reporting is optional and is never represented as device memory.
  }

  final storage = _WebBrowserModelStorage(
    database: database,
    payloads: payloads,
    indexedDbPayloads: indexedDbPayloads,
    opfsPayloads: opfsPayloads,
    info: BrowserStorageInfo(
      adapter: adapter,
      persistenceGranted: persistenceGranted,
      originUsageBytes: originUsageBytes,
      originQuotaBytes: originQuotaBytes,
    ),
    faultInjector: faultInjector,
  );
  try {
    await storage.recover();
    return storage;
  } on Object {
    database.close();
    rethrow;
  }
}

final class _WebBrowserModelStorage implements BrowserModelStorage {
  _WebBrowserModelStorage({
    required _IndexedDbDatabase database,
    required _PayloadBackend payloads,
    required _PayloadBackend indexedDbPayloads,
    required _PayloadBackend? opfsPayloads,
    required this.info,
    required BrowserStorageFaultInjector? faultInjector,
  }) : _database = database,
       _payloads = payloads,
       _indexedDbPayloads = indexedDbPayloads,
       _opfsPayloads = opfsPayloads,
       _faultInjector = faultInjector;

  final _IndexedDbDatabase _database;
  final _PayloadBackend _payloads;
  final _PayloadBackend _indexedDbPayloads;
  final _PayloadBackend? _opfsPayloads;
  final BrowserStorageFaultInjector? _faultInjector;
  bool _closed = false;

  @override
  final BrowserStorageInfo info;

  @override
  Future<ArtifactTemporaryFile> createTemporaryArtifact() =>
      _withLock(() async {
        _ensureOpen();
        final id = web.window.crypto.randomUUID();
        await _database.put(
          _downloadsStore,
          '$id:meta',
          jsonEncode({'createdAt': DateTime.now().toUtc().toIso8601String()}),
        );
        return _BrowserArtifactTemporaryFile(this, id);
      });

  @override
  Future<BrowserModelManifest?> manifest(String id) => _withLock(() async {
    _ensureOpen();
    final value = await _database.get(_modelsStore, id);
    if (value == null) return null;
    try {
      final manifest = _decodeManifest(_metadataString(value));
      if (manifest.id != id) {
        await _database.delete(_modelsStore, id);
        await _cleanUnreferenced(
          manifest.artifacts.map(
            (artifact) =>
                (adapter: manifest.storageAdapter, sha256: artifact.sha256),
          ),
        );
        return null;
      }
      if (!await _verifyManifest(manifest)) {
        await _discardManifest(manifest);
        return null;
      }
      return manifest;
    } on AsrException catch (error) {
      if (error.code == AsrExceptionCode.unsupportedPlatform) rethrow;
      await _database.delete(_modelsStore, id);
      return null;
    }
  });

  @override
  Future<List<BrowserModelManifest>> installed() => _withLock(() async {
    _ensureOpen();
    final records = await _database.getAll(_modelsStore);
    final installed = <BrowserModelManifest>[];
    for (final record in records) {
      BrowserModelManifest? manifest;
      try {
        manifest = _decodeManifest(record.value);
        if (manifest.id != record.key) {
          await _database.delete(_modelsStore, record.key);
          await _cleanUnreferenced(
            manifest.artifacts.map(
              (artifact) =>
                  (adapter: manifest!.storageAdapter, sha256: artifact.sha256),
            ),
          );
          continue;
        }
        if (await _verifyManifest(manifest)) {
          installed.add(manifest);
        } else {
          await _discardManifest(manifest);
        }
      } on AsrException catch (error) {
        if (error.code == AsrExceptionCode.unsupportedPlatform) rethrow;
        await _database.delete(_modelsStore, record.key);
      }
    }
    installed.sort((left, right) => left.id.compareTo(right.id));
    return List.unmodifiable(installed);
  });

  @override
  Future<bool> isInstalled(String id) async => await manifest(id) != null;

  @override
  Future<BrowserModelManifest> install(
    BrowserModelInstallation installation, {
    CancellationToken? cancellation,
  }) => _withLock(() async {
    _ensureOpen();
    _throwIfCancelled(cancellation);
    final validated = <(BrowserModelArtifactInput, String, Uint8List)>[];
    for (final artifact in installation.artifacts) {
      if (!_validArtifactName(artifact.name)) {
        throw const AsrException(
          AsrExceptionCode.invalidModelSource,
          'Browser model artifact names must use simple file names.',
        );
      }
      final bytes = artifact.bytes;
      final expected = artifact.sha256.toLowerCase();
      if (!_validDigest(expected) ||
          await _sha256(bytes) != expected ||
          (artifact.descriptor != null &&
              (artifact.descriptor!.name != artifact.name ||
                  artifact.descriptor!.installedSha256 != expected ||
                  artifact.descriptor!.installedSizeBytes != bytes.length))) {
        throw const AsrException(
          AsrExceptionCode.modelCorrupted,
          'Browser model artifact did not match its declared SHA-256.',
        );
      }
      validated.add((artifact, expected, bytes));
    }

    final stageId = web.window.crypto.randomUUID();
    final oldManifestValue = await _database.get(_modelsStore, installation.id);
    BrowserModelManifest? oldManifest;
    if (oldManifestValue != null) {
      try {
        oldManifest = _decodeManifest(_metadataString(oldManifestValue));
      } on AsrException {
        await _database.delete(_modelsStore, installation.id);
      }
    }
    final artifactRefs = <BrowserModelArtifactReference>[
      for (final (artifact, digest, bytes) in validated)
        BrowserModelArtifactReference(
          name: artifact.name,
          sha256: digest,
          sizeBytes: bytes.length,
          descriptor: artifact.descriptor,
        ),
    ];
    final stageJson = jsonEncode({
      'id': installation.id,
      'adapter': info.adapter.name,
      'artifactHashes': artifactRefs
          .map((artifact) => artifact.sha256)
          .toList(),
    });
    await _database.put(_stagingStore, stageId, stageJson);
    try {
      await _runFault(BrowserStorageWriteBoundary.afterStagingRecord, -1);
      for (var index = 0; index < validated.length; index++) {
        _throwIfCancelled(cancellation);
        final (_, digest, bytes) = validated[index];
        await _payloads.put(digest, bytes);
        await _runFault(BrowserStorageWriteBoundary.afterArtifactWrite, index);
      }
      _throwIfCancelled(cancellation);
      final committed = BrowserModelManifest(
        schemaVersion: BrowserModelManifest.currentSchemaVersion,
        id: installation.id,
        sourceKind: installation.sourceKind,
        storageAdapter: info.adapter,
        kind: installation.kind,
        languages: installation.languages,
        revision: installation.revision,
        runtimeCompatibility: installation.runtimeCompatibility,
        artifacts: List.unmodifiable(artifactRefs),
        committedAt: DateTime.now().toUtc(),
      );
      await _runFault(BrowserStorageWriteBoundary.beforeManifestCommit, -1);
      await _database.putManyAndDelete(
        _modelsStore,
        installation.id,
        jsonEncode(committed.toJson()),
        _stagingStore,
        stageId,
      );
      final previousManifest = oldManifest;
      if (previousManifest != null) {
        await _cleanUnreferenced(
          previousManifest.artifacts.map(
            (item) =>
                (adapter: previousManifest.storageAdapter, sha256: item.sha256),
          ),
        );
      }
      return committed;
    } on Object catch (error, stackTrace) {
      await _database.delete(_stagingStore, stageId).catchError((_) {});
      await _cleanUnreferenced(
        artifactRefs.map(
          (item) => (adapter: info.adapter, sha256: item.sha256),
        ),
      );
      Error.throwWithStackTrace(_mappedFailure(error), stackTrace);
    }
  });

  @override
  Future<Uint8List> readArtifact(String id, String name) => _withLock(() async {
    _ensureOpen();
    final value = await _database.get(_modelsStore, id);
    if (value == null) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The browser model is not installed.',
      );
    }
    final model = _decodeManifest(_metadataString(value));
    if (model.id != id) {
      await _database.delete(_modelsStore, id);
      await _cleanUnreferenced(
        model.artifacts.map(
          (artifact) =>
              (adapter: model.storageAdapter, sha256: artifact.sha256),
        ),
      );
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'Browser model manifest id did not match its storage key.',
      );
    }
    BrowserModelArtifactReference? reference;
    for (final artifact in model.artifacts) {
      if (artifact.name == name) reference = artifact;
    }
    if (reference == null) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'The requested artifact is not part of this browser model.',
      );
    }
    final bytes = await _payloadBackendFor(model.storageAdapter)
        .get(reference.sha256);
    if (bytes == null ||
        bytes.length != reference.sizeBytes ||
        await _sha256(bytes) != reference.sha256) {
      await _discardManifest(model);
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'A browser model artifact is missing or failed integrity validation.',
      );
    }
    return Uint8List.fromList(bytes);
  });

  @override
  Future<void> remove(String id) => _withLock(() async {
    _ensureOpen();
    final value = await _database.get(_modelsStore, id);
    if (value == null) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The browser model is not installed.',
      );
    }
    final model = _decodeManifest(_metadataString(value));
    if (model.id != id) {
      await _database.delete(_modelsStore, id);
      await _cleanUnreferenced(
        model.artifacts.map(
          (artifact) =>
              (adapter: model.storageAdapter, sha256: artifact.sha256),
        ),
      );
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'Browser model manifest id did not match its storage key.',
      );
    }
    await _database.delete(_modelsStore, id);
    await _cleanUnreferenced(
      model.artifacts.map(
        (item) => (adapter: model.storageAdapter, sha256: item.sha256),
      ),
    );
  });

  @override
  Future<void> recover() => _withLock(() async {
    _ensureOpen();
    await _recoverTemporaryArtifacts();
    final staged = await _database.getAll(_stagingStore);
    final orphanCandidates =
        <({BrowserStorageAdapter adapter, String sha256})>{};
    for (final record in staged) {
      try {
        final raw = jsonDecode(record.value);
        if (raw is Map && raw['artifactHashes'] is List) {
          final adapter = BrowserStorageAdapter.values
              .where((item) => item.name == raw['adapter'])
              .first;
          orphanCandidates.addAll(
            (raw['artifactHashes'] as List).whereType<String>().map(
              (sha256) => (adapter: adapter, sha256: sha256),
            ),
          );
        }
      } on Object {
        // A malformed stage record contains no published installation.
      }
      await _database.delete(_stagingStore, record.key);
    }

    final models = await _database.getAll(_modelsStore);
    for (final record in models) {
      try {
        final manifest = _decodeManifest(record.value);
        if (manifest.id != record.key || !await _verifyManifest(manifest)) {
          orphanCandidates.addAll(
            manifest.artifacts.map(
              (artifact) =>
                  (adapter: manifest.storageAdapter, sha256: artifact.sha256),
            ),
          );
          await _database.delete(_modelsStore, record.key);
        }
      } on AsrException catch (error) {
        if (error.code != AsrExceptionCode.unsupportedPlatform) {
          await _database.delete(_modelsStore, record.key);
        }
      }
    }
    await _cleanUnreferenced(orphanCandidates);
  });

  Future<void> _recoverTemporaryArtifacts() async {
    final expiredBefore = DateTime.now().toUtc().subtract(
      const Duration(days: 7),
    );
    final records = await _database.getAll(_downloadsStore);
    final expiredIds = <String>{};
    final metadataIds = <String>{};
    for (final record in records) {
      final separator = record.key.indexOf(':');
      if (separator <= 0) continue;
      final id = record.key.substring(0, separator);
      if (!record.key.endsWith(':meta')) continue;
      metadataIds.add(id);
      try {
        final value = jsonDecode(record.value);
        final createdAt = value is Map ? value['createdAt'] : null;
        if (createdAt is String &&
            DateTime.parse(createdAt).toUtc().isBefore(expiredBefore)) {
          expiredIds.add(id);
        }
      } on Object {
        // A malformed stage record is removed with its uniquely named chunks.
        expiredIds.add(id);
      }
    }
    final keys = await _database.getAllKeys(_downloadsStore);
    for (final key in keys) {
      final separator = key.indexOf(':');
      if (separator <= 0) continue;
      final id = key.substring(0, separator);
      if (!metadataIds.contains(id) || expiredIds.contains(id)) {
        await _database.delete(_downloadsStore, key);
      }
    }
  }

  Future<void> _writeTemporaryChunk(String id, int index, Uint8List bytes) =>
      _withLock(() async {
        _ensureOpen();
        final metadataKey = '$id:meta';
        final metadata = await _database.get(_downloadsStore, metadataKey);
        if (metadata == null) {
          throw const AsrException(
            AsrExceptionCode.modelCorrupted,
            'The temporary browser model artifact disappeared during download.',
          );
        }
        final chunkKey = '$id:chunk:$index';
        final parsed = jsonDecode(_metadataString(metadata));
        final createdAt = parsed is Map && parsed['createdAt'] is String
            ? parsed['createdAt'] as String
            : DateTime.now().toUtc().toIso8601String();
        await _database.putPair(
          _downloadsStore,
          chunkKey,
          bytes.toJS,
          metadataKey,
          jsonEncode({'createdAt': createdAt, 'count': index + 1}),
        );
      });

  Future<Uint8List> _readTemporaryArtifact(String id, int count) => _withLock(
    () async {
      _ensureOpen();
      final builder = BytesBuilder(copy: false);
      for (var index = 0; index < count; index++) {
        final value = await _database.get(_downloadsStore, '$id:chunk:$index');
        if (value == null) {
          throw const AsrException(
            AsrExceptionCode.modelCorrupted,
            'A temporary browser model chunk is missing or malformed.',
          );
        }
        try {
          builder.add((value as JSUint8Array).toDart);
        } on Object {
          throw const AsrException(
            AsrExceptionCode.modelCorrupted,
            'A temporary browser model chunk is missing or malformed.',
          );
        }
      }
      return builder.takeBytes();
    },
  );

  Future<void> _deleteTemporaryArtifact(String id, int count) =>
      _withLock(() async {
        if (_closed) return;
        for (var index = 0; index < count; index++) {
          await _database.delete(_downloadsStore, '$id:chunk:$index');
        }
        await _database.delete(_downloadsStore, '$id:meta');
      });

  @override
  Future<void> evictArtifactForTesting(String digest) => _withLock(() async {
    _ensureOpen();
    await _payloadBackendFor(info.adapter).delete(digest);
  });

  @override
  Future<void> close() => _withLock(() async {
    if (_closed) return;
    _closed = true;
    _database.close();
  });

  Future<bool> _verifyManifest(BrowserModelManifest manifest) async {
    if (manifest.schemaVersion != BrowserModelManifest.currentSchemaVersion ||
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
      final bytes = await _payloadBackendFor(manifest.storageAdapter)
          .get(artifact.sha256);
      if (bytes == null ||
          bytes.length != artifact.sizeBytes ||
          await _sha256(bytes) != artifact.sha256) {
        return false;
      }
    }
    return true;
  }

  Future<void> _discardManifest(BrowserModelManifest manifest) async {
    await _database.delete(_modelsStore, manifest.id);
    await _cleanUnreferenced(
      manifest.artifacts.map(
        (item) => (adapter: manifest.storageAdapter, sha256: item.sha256),
      ),
    );
  }

  Future<void> _cleanUnreferenced(
    Iterable<({BrowserStorageAdapter adapter, String sha256})> candidates,
  ) async {
    final referenced = <({BrowserStorageAdapter adapter, String sha256})>{};
    for (final record in await _database.getAll(_modelsStore)) {
      try {
        final manifest = _decodeManifest(record.value);
        if (manifest.id != record.key) continue;
        referenced.addAll(
          manifest.artifacts.map(
            (item) => (adapter: manifest.storageAdapter, sha256: item.sha256),
          ),
        );
      } on AsrException {
        // A corrupt manifest is not a valid reference.
      }
    }
    for (final record in await _database.getAll(_stagingStore)) {
      try {
        final raw = jsonDecode(record.value);
        if (raw is Map && raw['artifactHashes'] is List) {
          final adapter = BrowserStorageAdapter.values
              .where((item) => item.name == raw['adapter'])
              .first;
          referenced.addAll(
            (raw['artifactHashes'] as List).whereType<String>().map(
              (sha256) => (adapter: adapter, sha256: sha256),
            ),
          );
        }
      } on Object {
        // Ignore invalid incomplete metadata.
      }
    }
    for (final candidate in candidates.toSet().difference(referenced)) {
      try {
        await _payloadBackendFor(candidate.adapter).delete(candidate.sha256);
      } on AsrException catch (error) {
        if (error.code != AsrExceptionCode.unsupportedPlatform) rethrow;
      }
    }
  }

  BrowserModelManifest _decodeManifest(String json) {
    try {
      return BrowserModelManifest.fromJson(
        (jsonDecode(json) as Map).cast<String, Object?>(),
      );
    } on AsrException {
      rethrow;
    } on Object {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'Browser model manifest could not be decoded.',
      );
    }
  }

  String _metadataString(JSAny value) {
    if (value.typeofEquals('string')) return (value as JSString).toDart;
    throw const AsrException(
      AsrExceptionCode.modelCorrupted,
      'Browser model metadata is not valid text.',
    );
  }

  _PayloadBackend _payloadBackendFor(BrowserStorageAdapter adapter) {
    if (adapter == BrowserStorageAdapter.indexedDb) return _indexedDbPayloads;
    final opfs = _opfsPayloads;
    if (opfs != null) return opfs;
    throw const AsrException(
      AsrExceptionCode.unsupportedPlatform,
      'This browser model references an unavailable storage adapter.',
    );
  }

  Future<void> _runFault(
    BrowserStorageWriteBoundary boundary,
    int artifactIndex,
  ) async {
    await _faultInjector?.call(boundary, artifactIndex);
  }

  Future<T> _withLock<T>(Future<T> Function() operation) async {
    T? value;
    AsrException? operationFailure;
    StackTrace? operationStackTrace;
    try {
      JSAny? runLockedOperation() {
        return operation()
            .then<JSAny?>(
              (result) {
                value = result;
                return null;
              },
              onError: (Object error, StackTrace stackTrace) {
                operationFailure = _mappedFailure(error);
                operationStackTrace = stackTrace;
                return null;
              },
            )
            .toJS;
      }

      final request = web.window.navigator.locks.request(
        _lockName,
        web.LockOptions(mode: 'exclusive'),
        runLockedOperation.toJS,
      );
      await request.toDart;
    } on Object catch (error, stackTrace) {
      Error.throwWithStackTrace(_mappedFailure(error), stackTrace);
    }
    if (operationFailure case final failure?) {
      Error.throwWithStackTrace(
        failure,
        operationStackTrace ?? StackTrace.current,
      );
    }
    return value as T;
  }

  void _ensureOpen() {
    if (_closed) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'Browser model storage is closed.',
      );
    }
  }
}

abstract interface class _PayloadBackend {
  Future<void> put(String digest, Uint8List bytes);
  Future<Uint8List?> get(String digest);
  Future<void> delete(String digest);
}

final class _OpfsPayloadBackend implements _PayloadBackend {
  _OpfsPayloadBackend(this._directory);

  final web.FileSystemDirectoryHandle _directory;

  @override
  Future<void> put(String digest, Uint8List bytes) async {
    try {
      final file = await _directory
          .getFileHandle(digest, web.FileSystemGetFileOptions(create: true))
          .toDart;
      final writable = await file.createWritable().toDart;
      await writable.write(bytes.toJS).toDart;
      await writable.close().toDart;
    } on Object catch (error) {
      throw _mappedFailure(error);
    }
  }

  @override
  Future<Uint8List?> get(String digest) async {
    try {
      final file = await _directory.getFileHandle(digest).toDart;
      final blob = await file.getFile().toDart;
      final buffer = await blob.arrayBuffer().toDart;
      return Uint8List.fromList(buffer.toDart.asUint8List());
    } on Object catch (error) {
      if (_isMissing(error)) return null;
      throw _mappedFailure(error);
    }
  }

  @override
  Future<void> delete(String digest) async {
    try {
      await _directory.removeEntry(digest).toDart;
    } on Object catch (error) {
      if (!_isMissing(error)) throw _mappedFailure(error);
    }
  }
}

final class _IndexedDbPayloadBackend implements _PayloadBackend {
  _IndexedDbPayloadBackend(this._database);

  final _IndexedDbDatabase _database;

  @override
  Future<void> put(String digest, Uint8List bytes) =>
      _database.put(_payloadsStore, digest, bytes.toJS);

  @override
  Future<Uint8List?> get(String digest) async {
    final value = await _database.get(_payloadsStore, digest);
    if (value == null) return null;
    try {
      return Uint8List.fromList((value as JSUint8Array).toDart);
    } on Object {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'IndexedDB model artifact is not a byte array.',
      );
    }
  }

  @override
  Future<void> delete(String digest) =>
      _database.delete(_payloadsStore, digest);
}

final class _IndexedDbDatabase {
  _IndexedDbDatabase(this._database);

  final web.IDBDatabase _database;

  static Future<_IndexedDbDatabase> open() async {
    try {
      final request = web.window.indexedDB.open(_databaseName, 2);
      request.onupgradeneeded = ((web.Event _) {
        final database = request.result as web.IDBDatabase;
        if (!database.objectStoreNames.contains(_modelsStore)) {
          database.createObjectStore(_modelsStore);
        }
        if (!database.objectStoreNames.contains(_stagingStore)) {
          database.createObjectStore(_stagingStore);
        }
        if (!database.objectStoreNames.contains(_payloadsStore)) {
          database.createObjectStore(_payloadsStore);
        }
        if (!database.objectStoreNames.contains(_downloadsStore)) {
          database.createObjectStore(_downloadsStore);
        }
      }).toJS;
      await _requestResult(request);
      final database = request.result as web.IDBDatabase;
      database.onversionchange = ((web.Event _) => database.close()).toJS;
      return _IndexedDbDatabase(database);
    } on Object catch (error) {
      final reason = error is AsrException
          ? error.cause?.toString().toLowerCase() ?? error.message.toLowerCase()
          : error.toString().toLowerCase();
      final code = reason.contains('quota')
          ? AsrExceptionCode.insufficientStorage
          : reason.contains('versionerror')
          ? AsrExceptionCode.modelCorrupted
          : AsrExceptionCode.unsupportedPlatform;
      throw AsrException(code, switch (code) {
        AsrExceptionCode.insufficientStorage =>
          'Browser IndexedDB quota was exhausted.',
        AsrExceptionCode.modelCorrupted =>
          'Browser IndexedDB schema version is incompatible.',
        _ => 'Browser IndexedDB storage is unavailable.',
      }, cause: _safeCause(error));
    }
  }

  Future<JSAny?> get(String storeName, String key) async {
    final transaction = _database.transaction(storeName.toJS, 'readonly');
    final finished = _transactionFinished(transaction);
    final request = transaction.objectStore(storeName).get(key.toJS);
    final result = await _requestResult(request);
    await finished;
    return result;
  }

  Future<List<({String key, String value})>> getAll(String storeName) async {
    final transaction = _database.transaction(storeName.toJS, 'readonly');
    final finished = _transactionFinished(transaction);
    final request = transaction.objectStore(storeName).openCursor();
    final records = <({String key, String value})>[];
    var cursorValue = await _requestResult(request);
    while (cursorValue != null) {
      final cursor = cursorValue as web.IDBCursorWithValue;
      final key = cursor.primaryKey;
      final value = cursor.value;
      if (key.typeofEquals('string') && value.typeofEquals('string')) {
        records.add((
          key: (key as JSString).toDart,
          value: (value as JSString).toDart,
        ));
      }
      cursor.continue_();
      cursorValue = await _requestResult(request);
    }
    await finished;
    return records;
  }

  Future<List<String>> getAllKeys(String storeName) async {
    final transaction = _database.transaction(storeName.toJS, 'readonly');
    final finished = _transactionFinished(transaction);
    final request = transaction.objectStore(storeName).openKeyCursor();
    final keys = <String>[];
    var cursorValue = await _requestResult(request);
    while (cursorValue != null) {
      final cursor = cursorValue as web.IDBCursor;
      final key = cursor.primaryKey;
      if (key.typeofEquals('string')) keys.add((key as JSString).toDart);
      cursor.continue_();
      cursorValue = await _requestResult(request);
    }
    await finished;
    return keys;
  }

  Future<void> put(String storeName, String key, Object value) async {
    final transaction = _database.transaction(storeName.toJS, 'readwrite');
    final finished = _transactionFinished(transaction);
    final jsValue = value is String ? value.toJS : value as JSAny;
    transaction.objectStore(storeName).put(jsValue, key.toJS);
    await finished;
  }

  Future<void> putPair(
    String storeName,
    String firstKey,
    Object firstValue,
    String secondKey,
    Object secondValue,
  ) async {
    final transaction = _database.transaction(storeName.toJS, 'readwrite');
    final finished = _transactionFinished(transaction);
    final store = transaction.objectStore(storeName);
    JSAny jsValue(Object value) =>
        value is String ? value.toJS : value as JSAny;
    store.put(jsValue(firstValue), firstKey.toJS);
    store.put(jsValue(secondValue), secondKey.toJS);
    await finished;
  }

  Future<void> putManyAndDelete(
    String putStore,
    String putKey,
    String putValue,
    String deleteStore,
    String deleteKey,
  ) async {
    final transaction = _database.transaction(
      <JSString>[putStore.toJS, deleteStore.toJS].toJS,
      'readwrite',
    );
    final finished = _transactionFinished(transaction);
    transaction.objectStore(putStore).put(putValue.toJS, putKey.toJS);
    transaction.objectStore(deleteStore).delete(deleteKey.toJS);
    await finished;
  }

  Future<void> delete(String storeName, String key) async {
    final transaction = _database.transaction(storeName.toJS, 'readwrite');
    final finished = _transactionFinished(transaction);
    transaction.objectStore(storeName).delete(key.toJS);
    await finished;
  }

  void close() => _database.close();
}

final class _BrowserArtifactTemporaryFile implements ArtifactTemporaryFile {
  _BrowserArtifactTemporaryFile(this._storage, this._id);

  final _WebBrowserModelStorage _storage;
  final String _id;
  var _chunkCount = 0;
  var _closed = false;

  @override
  Future<void> write(List<int> bytes) async {
    _ensureOpen();
    await _storage._writeTemporaryChunk(
      _id,
      _chunkCount,
      Uint8List.fromList(bytes),
    );
    _chunkCount++;
  }

  @override
  Future<Uint8List> readAll() {
    _ensureOpen();
    return _storage._readTemporaryArtifact(_id, _chunkCount);
  }

  @override
  Future<void> closeAndDelete() async {
    if (_closed) return;
    _closed = true;
    await _storage._deleteTemporaryArtifact(_id, _chunkCount);
  }

  void _ensureOpen() {
    if (_closed) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The temporary browser model artifact is closed.',
      );
    }
  }
}

Future<_IndexedDbDatabase> _openDatabase() => _IndexedDbDatabase.open();

Future<JSAny?> _requestResult(web.IDBRequest request) {
  final completed = Completer<JSAny?>();
  request.onsuccess = ((web.Event _) {
    if (!completed.isCompleted) completed.complete(request.result);
  }).toJS;
  request.onerror = ((web.Event _) {
    if (!completed.isCompleted) {
      completed.completeError(
        _mappedFailure(
          request.error ?? StateError('IndexedDB request failed.'),
        ),
      );
    }
  }).toJS;
  return completed.future;
}

Future<void> _transactionFinished(web.IDBTransaction transaction) {
  final completed = Completer<void>();
  transaction.oncomplete = ((web.Event _) {
    if (!completed.isCompleted) completed.complete();
  }).toJS;
  transaction.onabort = ((web.Event _) {
    if (!completed.isCompleted) {
      completed.completeError(
        _mappedFailure(
          transaction.error ?? StateError('IndexedDB transaction aborted.'),
        ),
      );
    }
  }).toJS;
  transaction.onerror = ((web.Event _) {
    if (!completed.isCompleted) {
      completed.completeError(
        _mappedFailure(
          transaction.error ?? StateError('IndexedDB transaction failed.'),
        ),
      );
    }
  }).toJS;
  return completed.future;
}

bool _validArtifactName(String name) =>
    RegExp(r'^[A-Za-z0-9._-]{1,128}$').hasMatch(name);

bool _validDigest(String digest) => RegExp(r'^[0-9a-f]{64}$').hasMatch(digest);

Future<String> _sha256(Uint8List bytes) async {
  final digest = await web.window.crypto.subtle
      .digest('SHA-256'.toJS, bytes.toJS)
      .toDart;
  final digestBytes = (digest as JSArrayBuffer).toDart.asUint8List();
  return digestBytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
}

void _throwIfCancelled(CancellationToken? cancellation) {
  if (cancellation?.isCancelled ?? false) {
    throw const AsrException(
      AsrExceptionCode.cancelled,
      'Browser model storage operation was cancelled.',
    );
  }
}

bool _isMissing(Object error) =>
    error.toString().toLowerCase().contains('notfounderror') ||
    error.toString().toLowerCase().contains('not found');

AsrException _mappedFailure(Object error) {
  if (error is AsrException) return error;
  final reason = error.toString().toLowerCase();
  final code = reason.contains('quota')
      ? AsrExceptionCode.insufficientStorage
      : AsrExceptionCode.nativeError;
  return AsrException(
    code,
    code == AsrExceptionCode.insufficientStorage
        ? 'Browser storage quota was exhausted.'
        : 'A browser storage operation failed.',
    cause: _safeCause(error),
  );
}

String _safeCause(Object error) {
  final text = error.toString();
  return text.length > 200 ? text.substring(0, 200) : text;
}
