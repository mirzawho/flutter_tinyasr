import 'dart:async';
import 'dart:convert';

import 'package:cross_file/cross_file.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../../cancellation/cancellation_token.dart';
import '../../errors/asr_exception.dart';
import '../../model/asr_model.dart';
import '../../model/storage/browser_model_storage.dart';
import '../../runtime/runtime_backend.dart';
import '../../transcribe/transcript.dart'
    show DownloadProgressCallback, ModelCompression;
import 'web_worker_client.dart';

/// Web model lifecycle backed by package-pinned worker/Wasm assets.
///
/// External model bytes stay in SDK-owned memory while the model is registered
/// so unload/warmup can be repeated without taking ownership of the caller's
/// file. Managed model bytes stay in BrowserModelStorage and are read only for
/// runtime warmup.
final class WebModelStore extends ModelStore {
  WebModelStore({
    required Object ownerToken,
    Future<BrowserModelStorage> Function()? storageFactory,
    Future<WebWorkerClient> Function()? workerFactory,
  }) : _ownerToken = ownerToken,
       _storageFactory = storageFactory ?? BrowserModelStorage.open,
       _workerFactory = workerFactory ?? WebWorkerClient.startPackaged;

  final Object _ownerToken;
  final Future<BrowserModelStorage> Function() _storageFactory;
  final Future<WebWorkerClient> Function() _workerFactory;
  final Map<String, _WebModelRecord> _records = {};
  Future<BrowserModelStorage>? _storageFuture;
  Completer<void>? _operationSettled;
  Completer<void>? _activeUsesSettled;
  Future<void>? _disposeFuture;
  int _activeUses = 0;
  bool _disposing = false;
  bool _disposed = false;

  @override
  Future<List<AsrModel>> all() async {
    _ensureActive();
    return _catalogUnavailable();
  }

  @override
  Future<AsrModel> get(String id) => _exclusive(() async {
    final registered = _records[id];
    if (registered != null && !registered.managed) {
      return _snapshot(registered);
    }
    final manifest = await (await _storage()).manifest(id);
    if (manifest == null) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The model is not registered or installed.',
      );
    }
    return _snapshot(_recordFromManifest(manifest));
  });

  @override
  Future<AsrModel> download(
    String id, {
    DownloadProgressCallback? onProgress,
    CancellationToken? cancellation,
  }) async {
    _ensureActive();
    return _catalogUnavailable();
  }

  @override
  Future<AsrModel> downloadFromUrl(
    Uri uri, {
    required String id,
    required String sha256,
    required String revision,
    required Uri vadUri,
    required String vadSha256,
    ModelCompression compression = ModelCompression.none,
    DownloadProgressCallback? onProgress,
    CancellationToken? cancellation,
  }) async {
    _ensureActive();
    return _catalogUnavailable();
  }

  @override
  Future<AsrModel> load(
    XFile file, {
    required XFile vad,
    String? id,
    CancellationToken? cancellation,
  }) => _exclusive(() async {
    _throwIfCancelled(cancellation);
    try {
      final recognizerBytes = await file.readAsBytes();
      _throwIfCancelled(cancellation);
      final vadBytes = await vad.readAsBytes();
      return await _registerExternal(
        recognizerBytes,
        vadBytes,
        name: await file.name() ?? 'recognizer',
        sourceKind: ModelSourceKind.selectedFile,
        id: id,
        cancellation: cancellation,
      );
    } on AsrException {
      rethrow;
    } on Object catch (error, stackTrace) {
      Error.throwWithStackTrace(
        AsrException(
          AsrExceptionCode.invalidModelSource,
          'A selected model source could not be read.',
          cause: error.runtimeType.toString(),
        ),
        stackTrace,
      );
    }
  });

  @override
  Future<AsrModel> loadFromAsset(
    String assetKey, {
    required String vadAssetKey,
    String? package,
    String? id,
    CancellationToken? cancellation,
  }) => _exclusive(() async {
    _throwIfCancelled(cancellation);
    if (assetKey.trim().isEmpty || vadAssetKey.trim().isEmpty) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'Explicit recognizer and VAD asset keys are required.',
      );
    }
    try {
      final recognizer = await _readAsset(assetKey, package);
      _throwIfCancelled(cancellation);
      final vad = await _readAsset(vadAssetKey, package);
      return await _registerExternal(
        recognizer,
        vad,
        name: _assetName(assetKey),
        sourceKind: ModelSourceKind.asset,
        id: id,
        cancellation: cancellation,
      );
    } on AsrException {
      rethrow;
    } on Object catch (error, stackTrace) {
      Error.throwWithStackTrace(
        AsrException(
          AsrExceptionCode.invalidModelSource,
          'A requested Flutter model asset could not be read.',
          cause: error.runtimeType.toString(),
        ),
        stackTrace,
      );
    }
  });

  @override
  Future<List<AsrModel>> installed() => _exclusive(() async {
    final manifests = await (await _storage()).installed();
    return List.unmodifiable(
      manifests.map((manifest) => _snapshot(_recordFromManifest(manifest))),
    );
  });

  @override
  Future<bool> isInstalled(String id) =>
      _exclusive(() async => (await _storage()).isInstalled(id));

  @override
  Future<void> warmup(AsrModel model, {CancellationToken? cancellation}) =>
      _exclusive(() async {
        final record = await _recordFor(model);
        await _ensureLoaded(record, cancellation);
      });

  @override
  Future<void> unload(AsrModel model) => _exclusive(() async {
    final record = await _recordFor(model);
    if (record.activeUses > 0) {
      throw const AsrException(
        AsrExceptionCode.modelInUse,
        'The model is used by an active operation.',
      );
    }
    await _releaseRuntime(record);
  });

  @override
  Future<void> remove(String id) => _exclusive(() async {
    final record = _records[id];
    if (record != null && (record.activeUses > 0 || record.runtime != null)) {
      throw const AsrException(
        AsrExceptionCode.modelInUse,
        'Unload the model and wait for its active operations before removal.',
      );
    }
    final storage = await _storage();
    final manifest = await storage.manifest(id);
    if (manifest != null) {
      await storage.remove(id);
    } else if (record == null) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The model is not registered or installed.',
      );
    }
    // Removing a selected file or asset only unregisters the SDK's in-memory
    // copy. The original source remains owned by its caller.
    _records.remove(id);
  });

  @override
  Future<ModelUseLease> acquireForOperation(AsrModel model) =>
      _exclusive(() async {
        final record = await _recordFor(model);
        await _ensureLoaded(record, null);
        if (_disposing || _disposed) {
          throw const AsrException(
            AsrExceptionCode.engineDisposed,
            'This FlutterASR instance is disposing or disposed.',
          );
        }
        if (_activeUses == 0) _activeUsesSettled = Completer<void>();
        _activeUses++;
        record.activeUses++;
        return ModelUseLease(() async {
          if (record.activeUses > 0) record.activeUses--;
          if (_activeUses > 0) _activeUses--;
          if (_activeUses == 0) {
            final settled = _activeUsesSettled;
            _activeUsesSettled = null;
            if (settled != null && !settled.isCompleted) settled.complete();
          }
        });
      });

  @override
  Future<void> dispose() => _disposeFuture ??= _dispose();

  Future<void> _dispose() async {
    if (_disposed) return;
    _disposing = true;
    final operation = _operationSettled;
    if (operation != null) await operation.future;
    while (_activeUses > 0) {
      await _activeUsesSettled?.future;
    }
    Object? firstFailure;
    for (final record in _records.values) {
      try {
        await _releaseRuntime(record);
      } on Object catch (error) {
        firstFailure ??= error;
      }
      record.recognizerBytes = null;
      record.vadBytes = null;
    }
    _records.clear();
    final storageFuture = _storageFuture;
    if (storageFuture != null) {
      try {
        await (await storageFuture).close();
      } on Object catch (error) {
        firstFailure ??= error;
      }
    }
    _disposed = true;
    if (firstFailure != null) throw firstFailure;
  }

  Future<AsrModel> _registerExternal(
    Uint8List recognizerBytes,
    Uint8List vadBytes, {
    required String name,
    required ModelSourceKind sourceKind,
    String? id,
    CancellationToken? cancellation,
  }) async {
    _throwIfCancelled(cancellation);
    final recognizer = Uint8List.fromList(recognizerBytes);
    final vad = Uint8List.fromList(vadBytes);
    if (recognizer.isEmpty || vad.isEmpty) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'Recognizer and VAD model bytes must not be empty.',
      );
    }
    final recognizerHash = sha256.convert(recognizer).toString();
    final vadHash = sha256.convert(vad).toString();
    final fingerprint = sha256
        .convert(utf8.encode('$recognizerHash:$vadHash'))
        .toString();
    final modelId = id ?? 'custom-${fingerprint.substring(0, 24)}';
    if (modelId.trim().isEmpty || modelId.length > 256) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'A model id must contain between 1 and 256 characters.',
      );
    }
    final existing = _records[modelId];
    if (existing != null) {
      if (existing.fingerprint != fingerprint ||
          existing.model.sourceKind != sourceKind) {
        throw const AsrException(
          AsrExceptionCode.modelIncompatible,
          'The model id is already registered for different artifact bytes.',
        );
      }
      await _ensureLoaded(existing, cancellation);
      return _snapshot(existing);
    }
    if (await (await _storage()).manifest(modelId) != null) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'The model id is already used by a managed installation.',
      );
    }
    final record = _WebModelRecord(
      model: createAsrModel(
        ownerToken: _ownerToken,
        id: modelId,
        name: name.isEmpty ? modelId : name,
        kind: ModelKind.recognizer,
        sourceKind: sourceKind,
        languages: const [],
        runtimeCompatibility: 'tinyasr-api-10',
        revision: 'sha256:$fingerprint',
        sha256: recognizerHash,
        downloadSizeBytes: recognizer.length + vad.length,
        isInstalled: false,
      ),
      fingerprint: fingerprint,
      recognizerBytes: recognizer,
      vadBytes: vad,
    );
    await _ensureLoaded(record, cancellation);
    if (_disposing || _disposed) {
      await _releaseRuntime(record);
      throw const AsrException(
        AsrExceptionCode.engineDisposed,
        'This FlutterASR instance is disposing or disposed.',
      );
    }
    _records[modelId] = record;
    return _snapshot(record);
  }

  Future<void> _ensureLoaded(
    _WebModelRecord record,
    CancellationToken? cancellation,
  ) async {
    if (record.runtime != null) return;
    _throwIfCancelled(cancellation);
    if (record.model.kind != ModelKind.recognizer) {
      throw const AsrException(
        AsrExceptionCode.runtimeUnavailable,
        'The Web runtime does not expose a standalone auxiliary model handle.',
      );
    }
    Uint8List? recognizer = record.recognizerBytes;
    Uint8List? vad = record.vadBytes;
    if (record.managed) {
      final storage = await _storage();
      recognizer = await storage.readArtifact(record.model.id, 'recognizer');
      vad = await storage.readArtifact(record.model.id, 'vad');
    }
    if (recognizer == null || vad == null) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The registered model source is no longer available.',
      );
    }
    final runtime = await _loadRuntime(recognizer, vad, cancellation);
    if (_disposing || _disposed) {
      await _unloadRuntime(runtime);
      throw const AsrException(
        AsrExceptionCode.engineDisposed,
        'This FlutterASR instance is disposing or disposed.',
      );
    }
    record.runtime = runtime;
    record.languages = runtime.handle.languages;
  }

  Future<_WebRuntimeModel> _loadRuntime(
    Uint8List recognizer,
    Uint8List vad,
    CancellationToken? cancellation,
  ) async {
    _throwIfCancelled(cancellation);
    final worker = await _workerFactory();
    try {
      final handle = await worker.loadModel(
        recognizer,
        vad,
        cancellation: cancellation,
      );
      return _WebRuntimeModel(worker: worker, handle: handle);
    } on Object {
      await worker.dispose();
      rethrow;
    }
  }

  Future<void> _releaseRuntime(_WebModelRecord record) async {
    final runtime = record.runtime;
    if (runtime == null) return;
    await _unloadRuntime(runtime);
    record.runtime = null;
  }

  Future<void> _unloadRuntime(_WebRuntimeModel runtime) async {
    try {
      await runtime.worker.unloadModel(runtime.handle);
    } on Object {
      // Disposing this worker still frees its owned Wasm model if explicit
      // unload could not complete.
      await runtime.worker.dispose();
      return;
    }
    await runtime.worker.dispose();
  }

  _WebModelRecord _recordFromManifest(BrowserModelManifest manifest) {
    final existing = _records[manifest.id];
    final recognizer = manifest.artifacts
        .where((artifact) => artifact.name == 'recognizer')
        .firstOrNull;
    final vad = manifest.artifacts
        .where((artifact) => artifact.name == 'vad')
        .firstOrNull;
    if (recognizer == null || vad == null) {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'The installed model is missing its recognizer or VAD artifact.',
      );
    }
    final fingerprint = sha256
        .convert(
          utf8.encode(
            '${manifest.revision}:${manifest.artifacts.map((item) => item.sha256).join(':')}',
          ),
        )
        .toString();
    if (existing != null) {
      if (existing.model.revision != manifest.revision ||
          existing.model.sourceKind != manifest.sourceKind) {
        throw const AsrException(
          AsrExceptionCode.modelIncompatible,
          'A registered model id conflicts with its managed installation.',
        );
      }
      return existing;
    }
    final record = _WebModelRecord(
      model: createAsrModel(
        ownerToken: _ownerToken,
        id: manifest.id,
        name: manifest.id,
        kind: ModelKind.recognizer,
        sourceKind: manifest.sourceKind,
        languages: const [],
        runtimeCompatibility: manifest.runtimeCompatibility,
        revision: manifest.revision,
        sha256: recognizer.sha256,
        downloadSizeBytes: manifest.artifacts.fold<int>(
          0,
          (sum, artifact) => sum + artifact.sizeBytes,
        ),
        installedSizeBytes: manifest.artifacts.fold<int>(
          0,
          (sum, artifact) => sum + artifact.sizeBytes,
        ),
        isInstalled: true,
      ),
      fingerprint: fingerprint,
      managed: true,
    );
    _records[manifest.id] = record;
    return record;
  }

  Future<_WebModelRecord> _recordFor(AsrModel model) async {
    _ensureActive();
    if (!isAsrModelOwnedBy(model, _ownerToken)) {
      throw const AsrException(
        AsrExceptionCode.modelNotOwned,
        'The model handle belongs to a different FlutterASR instance.',
      );
    }
    final record = _records[model.id];
    if (record != null) {
      if (record.model.revision != model.revision ||
          record.model.kind != model.kind ||
          record.model.sourceKind != model.sourceKind) {
        throw const AsrException(
          AsrExceptionCode.modelIncompatible,
          'The model handle no longer matches its registered identity.',
        );
      }
      return record;
    }
    final manifest = await (await _storage()).manifest(model.id);
    if (manifest == null || manifest.revision != model.revision) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The model is not registered or its managed installation is missing.',
      );
    }
    return _recordFromManifest(manifest);
  }

  AsrModel _snapshot(_WebModelRecord record) => createAsrModel(
    ownerToken: _ownerToken,
    id: record.model.id,
    name: record.model.name,
    kind: record.model.kind,
    sourceKind: record.model.sourceKind,
    languages: record.languages,
    runtimeCompatibility: record.model.runtimeCompatibility,
    revision: record.model.revision,
    sha256: record.model.sha256,
    downloadSizeBytes: record.model.downloadSizeBytes,
    installedSizeBytes: record.model.installedSizeBytes,
    isInstalled: record.model.isInstalled,
    isLoaded: record.runtime != null,
  );

  Future<BrowserModelStorage> _storage() =>
      _storageFuture ??= _storageFactory();

  Future<T> _exclusive<T>(Future<T> Function() operation) async {
    _ensureActive();
    if (_operationSettled != null) {
      throw const AsrException(
        AsrExceptionCode.resourceBusy,
        'The model store already has a lifecycle operation in progress.',
      );
    }
    final settled = Completer<void>();
    _operationSettled = settled;
    try {
      return await operation();
    } finally {
      if (identical(_operationSettled, settled)) _operationSettled = null;
      if (!settled.isCompleted) settled.complete();
    }
  }

  void _ensureActive() {
    if (_disposing || _disposed) {
      throw const AsrException(
        AsrExceptionCode.engineDisposed,
        'The model store is disposing or disposed.',
      );
    }
  }

  Future<Uint8List> _readAsset(String key, String? package) async {
    final data = await rootBundle.load(
      package == null ? key : 'packages/$package/$key',
    );
    return Uint8List.fromList(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  }
}

final class _WebRuntimeModel {
  const _WebRuntimeModel({required this.worker, required this.handle});

  final WebWorkerClient worker;
  final WebWorkerModelHandle handle;
}

final class _WebModelRecord {
  _WebModelRecord({
    required this.model,
    required this.fingerprint,
    this.managed = false,
    this.recognizerBytes,
    this.vadBytes,
  });

  final AsrModel model;
  final String fingerprint;
  final bool managed;
  Uint8List? recognizerBytes;
  Uint8List? vadBytes;
  List<String> languages = const [];
  _WebRuntimeModel? runtime;
  int activeUses = 0;
}

String _assetName(String key) {
  final parts = key.split('/');
  return parts.isEmpty || parts.last.isEmpty ? 'model.bin' : parts.last;
}

Never _catalogUnavailable() => throw const AsrException(
  AsrExceptionCode.runtimeUnavailable,
  'The Web model catalog and downloader are not implemented yet.',
);

void _throwIfCancelled(CancellationToken? cancellation) {
  if (cancellation?.isCancelled ?? false) {
    throw const AsrException(
      AsrExceptionCode.cancelled,
      'The model operation was cancelled.',
    );
  }
}
