import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../../cancellation/cancellation_token.dart';
import '../../errors/asr_exception.dart';
import '../../model/asr_model.dart';
import '../../model/storage/native_model_storage.dart';
import '../runtime_backend.dart';
import '../../transcribe/transcript.dart'
    show DownloadProgressCallback, ModelCompression;
import 'native_worker.dart';

abstract interface class NativeModelRuntime {
  Future<NativeRuntimeModel> load(
    String recognizerPath,
    String vadPath, {
    CancellationToken? cancellation,
  });

  Future<void> unload(NativeRuntimeModel model);
}

final class NativeRuntimeModel {
  NativeRuntimeModel({required this.handle, required List<String> languages})
    : languages = List.unmodifiable(languages);

  final Object handle;
  final List<String> languages;
}

final class NativeModelStore extends ModelStore {
  NativeModelStore({
    required Object ownerToken,
    required NativeModelRuntime runtime,
    required Future<NativeModelStorage> Function() storageFactory,
  }) : _ownerToken = ownerToken,
       _runtime = runtime,
       _storageFactory = storageFactory;

  final Object _ownerToken;
  final NativeModelRuntime _runtime;
  final Future<NativeModelStorage> Function() _storageFactory;
  final Map<String, _NativeModelRecord> _records = {};
  Future<NativeModelStorage>? _storageFuture;
  Completer<void>? _operationSettled;
  Completer<void>? _activeUsesSettled;
  Future<void>? _disposeFuture;
  int _activeUses = 0;
  bool _disposing = false;
  bool _disposed = false;

  @override
  Future<List<AsrModel>> all() async {
    _ensureActive();
    return _notImplemented();
  }

  @override
  Future<AsrModel> get(String id) async {
    return _exclusive(() async {
      final registered = _records[id];
      if (registered != null) return _snapshot(registered);
      final manifest = await (await _storage()).manifest(id);
      if (manifest == null) {
        throw const AsrException(
          AsrExceptionCode.modelNotInstalled,
          'The model is not registered or installed.',
        );
      }
      return _snapshot(_recordFromManifest(manifest));
    });
  }

  @override
  Future<AsrModel> download(
    String id, {
    DownloadProgressCallback? onProgress,
    CancellationToken? cancellation,
  }) async {
    _ensureActive();
    return _notImplemented();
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
    return _notImplemented();
  }

  @override
  Future<AsrModel> load(
    XFile file, {
    required XFile vad,
    String? id,
    CancellationToken? cancellation,
  }) => _loadExternal(
    file,
    vad: vad,
    id: id,
    sourceKind: ModelSourceKind.selectedFile,
    cancellation: cancellation,
  );

  @override
  Future<AsrModel> loadFromAsset(
    String assetKey, {
    required String vadAssetKey,
    String? package,
    String? id,
    CancellationToken? cancellation,
  }) async {
    return _exclusive(() async {
      _throwIfCancelled(cancellation);
      if (assetKey.trim().isEmpty || vadAssetKey.trim().isEmpty) {
        throw const AsrException(
          AsrExceptionCode.invalidModelSource,
          'Explicit recognizer and VAD asset keys are required.',
        );
      }
      try {
        final recognizer = await _readAsset(assetKey, package);
        final vad = await _readAsset(vadAssetKey, package);
        final prepared = await _prepareBytes(
          recognizer,
          vad,
          recognizerName: _assetName(assetKey),
        );
        return await _registerPrepared(
          prepared,
          id: id,
          sourceKind: ModelSourceKind.asset,
          cancellation: cancellation,
        );
      } on AsrException {
        rethrow;
      } on Object catch (error) {
        throw AsrException(
          AsrExceptionCode.invalidModelSource,
          'A requested Flutter model asset could not be read.',
          cause: error.runtimeType.toString(),
        );
      }
    });
  }

  @override
  Future<List<AsrModel>> installed() async {
    return _exclusive(() async {
      final manifests = await (await _storage()).installed();
      return List.unmodifiable(
        manifests.map((manifest) => _snapshot(_recordFromManifest(manifest))),
      );
    });
  }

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
    final loaded = record.loaded;
    if (loaded == null) return;
    await _runtime.unload(loaded);
    record.loaded = null;
  });

  @override
  Future<void> remove(String id) => _exclusive(() async {
    final record = _records[id];
    if (record != null && (record.activeUses > 0 || record.loaded != null)) {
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
    _records.remove(id);
    await record?.ownedTemporaryDirectory?.delete(recursive: true);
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
      final loaded = record.loaded;
      if (loaded != null) {
        try {
          await _runtime.unload(loaded);
          record.loaded = null;
        } on Object catch (error) {
          firstFailure ??= error;
        }
      }
      final directory = record.ownedTemporaryDirectory;
      if (directory != null) {
        try {
          await directory.delete(recursive: true);
        } on Object catch (error) {
          firstFailure ??= error;
        }
      }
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

  Future<AsrModel> _loadExternal(
    XFile recognizer, {
    required XFile vad,
    required ModelSourceKind sourceKind,
    String? id,
    CancellationToken? cancellation,
  }) async {
    return _exclusive(() async {
      _throwIfCancelled(cancellation);
      final prepared = await _prepareFiles(recognizer, vad);
      return _registerPrepared(
        prepared,
        id: id,
        sourceKind: sourceKind,
        cancellation: cancellation,
      );
    });
  }

  Future<AsrModel> _registerPrepared(
    _PreparedNativeModelFiles prepared, {
    required ModelSourceKind sourceKind,
    String? id,
    CancellationToken? cancellation,
  }) async {
    try {
      _throwIfCancelled(cancellation);
      final defaultId = 'custom-${prepared.identity.substring(0, 24)}';
      final modelId = id ?? defaultId;
      if (modelId.trim().isEmpty || modelId.length > 256) {
        throw const AsrException(
          AsrExceptionCode.invalidModelSource,
          'A model id must contain between 1 and 256 characters.',
        );
      }
      final existing = _records[modelId];
      if (existing != null) {
        if (existing.fingerprint != prepared.identity ||
            existing.model.sourceKind != sourceKind) {
          throw const AsrException(
            AsrExceptionCode.modelIncompatible,
            'The model id is already registered for different artifact bytes.',
          );
        }
        await _ensureLoaded(existing, cancellation);
        return _snapshot(existing);
      }
      final manifest = await (await _storage()).manifest(modelId);
      if (manifest != null) {
        throw const AsrException(
          AsrExceptionCode.modelIncompatible,
          'The model id is already used by a managed installation.',
        );
      }
      final model = createAsrModel(
        ownerToken: _ownerToken,
        id: modelId,
        name: prepared.recognizerName.isEmpty
            ? modelId
            : prepared.recognizerName,
        kind: ModelKind.recognizer,
        sourceKind: sourceKind,
        languages: const [],
        runtimeCompatibility: 'tinyasr-api-10',
        revision: 'sha256:${prepared.identity}',
        sha256: prepared.recognizerSha256,
        downloadSizeBytes: prepared.recognizerSize + prepared.vadSize,
        isInstalled: false,
      );
      final record = _NativeModelRecord(
        model: model,
        fingerprint: prepared.identity,
        source: _ExternalNativeModelSource(
          recognizerPath: prepared.recognizerPath,
          vadPath: prepared.vadPath,
        ),
        ownedTemporaryDirectory: prepared.ownedTemporaryDirectory,
      );
      final loaded = await _loadRecord(record, cancellation);
      if (_disposing || _disposed) {
        await _runtime.unload(loaded);
        throw const AsrException(
          AsrExceptionCode.engineDisposed,
          'This FlutterASR instance is disposing or disposed.',
        );
      }
      record.loaded = loaded;
      record.languages = loaded.languages;
      _records[modelId] = record;
      prepared.keepTemporaryFiles = true;
      return _snapshot(record);
    } finally {
      if (!prepared.keepTemporaryFiles) {
        await prepared.ownedTemporaryDirectory?.delete(recursive: true);
      }
    }
  }

  Future<NativeRuntimeModel> _loadRecord(
    _NativeModelRecord record,
    CancellationToken? cancellation,
  ) async {
    _throwIfCancelled(cancellation);
    final source = record.source;
    final model = switch (source) {
      _ExternalNativeModelSource() => await _runtime.load(
        source.recognizerPath,
        source.vadPath,
        cancellation: cancellation,
      ),
      _ManagedNativeModelSource() => await (await _storage()).withArtifactPaths(
        record.model.id,
        const ['recognizer', 'vad'],
        (paths) => _runtime.load(
          paths['recognizer']!,
          paths['vad']!,
          cancellation: cancellation,
        ),
      ),
    };
    if (cancellation?.isCancelled ?? false) {
      await _runtime.unload(model);
      throw const AsrException(
        AsrExceptionCode.cancelled,
        'Native model initialization was cancelled.',
      );
    }
    return model;
  }

  Future<void> _ensureLoaded(
    _NativeModelRecord record,
    CancellationToken? cancellation,
  ) async {
    if (record.loaded != null) return;
    if (record.model.kind != ModelKind.recognizer) {
      throw const AsrException(
        AsrExceptionCode.runtimeUnavailable,
        'The native runtime does not expose a standalone auxiliary model handle.',
      );
    }
    final loaded = await _loadRecord(record, cancellation);
    if (_disposing || _disposed) {
      await _runtime.unload(loaded);
      throw const AsrException(
        AsrExceptionCode.engineDisposed,
        'This FlutterASR instance is disposing or disposed.',
      );
    }
    record.loaded = loaded;
    record.languages = loaded.languages;
  }

  Future<_PreparedNativeModelFiles> _prepareFiles(
    XFile recognizer,
    XFile vad,
  ) async {
    Directory? temporaryDirectory;
    try {
      final recognizerName = await recognizer.name() ?? '';
      final recognizerPrepared = await _prepareFile(
        recognizer,
        'recognizer.tzf',
        () async => temporaryDirectory ??= await Directory.systemTemp
            .createTemp('flutter-tinyasr-model-'),
      );
      final vadPrepared = await _prepareFile(
        vad,
        'vad.onnx',
        () async => temporaryDirectory ??= await Directory.systemTemp
            .createTemp('flutter-tinyasr-model-'),
      );
      final fingerprint = sha256
          .convert(utf8.encode('${recognizerPrepared.$2}:${vadPrepared.$2}'))
          .toString();
      return _PreparedNativeModelFiles(
        recognizerPath: recognizerPrepared.$1,
        vadPath: vadPrepared.$1,
        recognizerSha256: recognizerPrepared.$2,
        vadSha256: vadPrepared.$2,
        recognizerSize: recognizerPrepared.$3,
        vadSize: vadPrepared.$3,
        recognizerName: recognizerName,
        identity: fingerprint,
        ownedTemporaryDirectory: temporaryDirectory,
      );
    } on Object catch (error, stackTrace) {
      try {
        await temporaryDirectory?.delete(recursive: true);
      } on Object {
        // Preserve the source-read failure without exposing a temporary path.
      }
      if (error is AsrException) rethrow;
      Error.throwWithStackTrace(
        AsrException(
          AsrExceptionCode.invalidModelSource,
          'A selected model source could not be read.',
          cause: error.runtimeType.toString(),
        ),
        stackTrace,
      );
    }
  }

  Future<(String, String, int)> _prepareFile(
    XFile input,
    String stagedName,
    Future<Directory> Function() createTemporaryDirectory,
  ) async {
    final source = input is FileSystemXFile ? File(input.path) : null;
    final exists = source != null && await source.exists();
    if (exists) {
      final directory = await createTemporaryDirectory();
      final staged = File('${directory.path}/$stagedName');
      await source.copy(staged.path);
      final digest = await sha256.bind(staged.openRead()).first;
      return (staged.path, digest.toString(), await staged.length());
    }
    final digest = await sha256.bind(input.openRead()).first;
    final hash = digest.toString();
    final directory = await createTemporaryDirectory();
    final target = File('${directory.path}/$stagedName');
    final bytes = await input.readAsBytes();
    if (sha256.convert(bytes).toString() != hash) {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'A model input changed while it was being staged.',
      );
    }
    await target.writeAsBytes(bytes, flush: true);
    return (target.path, hash, bytes.length);
  }

  Future<_PreparedNativeModelFiles> _prepareBytes(
    Uint8List recognizer,
    Uint8List vad, {
    required String recognizerName,
  }) async {
    final directory = await Directory.systemTemp.createTemp(
      'flutter-tinyasr-asset-',
    );
    try {
      final recognizerPath = File('${directory.path}/recognizer.tzf');
      final vadPath = File('${directory.path}/vad.onnx');
      await recognizerPath.writeAsBytes(recognizer, flush: true);
      await vadPath.writeAsBytes(vad, flush: true);
      final recognizerHash = sha256.convert(recognizer).toString();
      final vadHash = sha256.convert(vad).toString();
      final identity = sha256
          .convert(utf8.encode('$recognizerHash:$vadHash'))
          .toString();
      return _PreparedNativeModelFiles(
        recognizerPath: recognizerPath.path,
        vadPath: vadPath.path,
        recognizerSha256: recognizerHash,
        vadSha256: vadHash,
        recognizerSize: recognizer.length,
        vadSize: vad.length,
        recognizerName: recognizerName,
        identity: identity,
        ownedTemporaryDirectory: directory,
      );
    } on Object {
      await directory.delete(recursive: true);
      rethrow;
    }
  }

  Future<Uint8List> _readAsset(String key, String? package) async {
    if (package == null) {
      final data = await rootBundle.load(key);
      return Uint8List.fromList(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    }
    final data = await rootBundle.load('packages/$package/$key');
    return Uint8List.fromList(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  }

  _NativeModelRecord _recordFromManifest(NativeModelManifest manifest) {
    final existing = _records[manifest.id];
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
    final record = _NativeModelRecord(
      model: createAsrModel(
        ownerToken: _ownerToken,
        id: manifest.id,
        name: manifest.id,
        kind: manifest.kind,
        sourceKind: manifest.sourceKind,
        languages: manifest.languages,
        runtimeCompatibility: manifest.runtimeCompatibility,
        revision: manifest.revision,
        sha256: manifest.artifacts
            .where((artifact) => artifact.name == 'recognizer')
            .firstOrNull
            ?.sha256,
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
      source: const _ManagedNativeModelSource(),
      languages: manifest.languages,
    );
    _records[manifest.id] = record;
    return record;
  }

  Future<_NativeModelRecord> _recordFor(AsrModel model) async {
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

  AsrModel _snapshot(_NativeModelRecord record) => createAsrModel(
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
    isLoaded: record.loaded != null,
  );

  Future<NativeModelStorage> _storage() => _storageFuture ??= _storageFactory();

  Future<T> _exclusive<T>(Future<T> Function() operation) async {
    _ensureActive();
    if (_operationSettled != null) {
      // The store deliberately has no unbounded lifecycle-operation queue.
      // Callers can retry after the current load, warmup, unload or remove.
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
}

final class NativeWorkerModelRuntime implements NativeModelRuntime {
  NativeWorkerModelRuntime(this._worker);

  final Future<NativeWorkerClient> Function() _worker;

  @override
  Future<NativeRuntimeModel> load(
    String recognizerPath,
    String vadPath, {
    CancellationToken? cancellation,
  }) async {
    final worker = await _worker();
    final handle = await worker.loadModel(
      recognizerPath,
      vadPath,
      cancellation: cancellation,
    );
    try {
      return NativeRuntimeModel(
        handle: handle,
        languages: await worker.modelLanguages(handle),
      );
    } on Object {
      await worker.unloadModel(handle);
      rethrow;
    }
  }

  @override
  Future<void> unload(NativeRuntimeModel model) async {
    final handle = model.handle;
    if (handle is! NativeModelHandle) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The native runtime received an invalid model handle.',
      );
    }
    await (await _worker()).unloadModel(handle);
  }
}

sealed class _NativeModelSource {
  const _NativeModelSource();
}

final class _ExternalNativeModelSource extends _NativeModelSource {
  const _ExternalNativeModelSource({
    required this.recognizerPath,
    required this.vadPath,
  });

  final String recognizerPath;
  final String vadPath;
}

final class _ManagedNativeModelSource extends _NativeModelSource {
  const _ManagedNativeModelSource();
}

final class _NativeModelRecord {
  _NativeModelRecord({
    required this.model,
    required this.fingerprint,
    required this.source,
    this.ownedTemporaryDirectory,
    List<String> languages = const [],
  }) : languages = List.unmodifiable(languages);

  final AsrModel model;
  final String fingerprint;
  final _NativeModelSource source;
  final Directory? ownedTemporaryDirectory;
  List<String> languages;
  NativeRuntimeModel? loaded;
  int activeUses = 0;
}

final class _PreparedNativeModelFiles {
  _PreparedNativeModelFiles({
    required this.recognizerPath,
    required this.vadPath,
    required this.recognizerSha256,
    required this.vadSha256,
    required this.recognizerSize,
    required this.vadSize,
    required this.recognizerName,
    required this.identity,
    required this.ownedTemporaryDirectory,
  });

  final String recognizerPath;
  final String vadPath;
  final String recognizerSha256;
  final String vadSha256;
  final int recognizerSize;
  final int vadSize;
  final String recognizerName;
  final String identity;
  final Directory? ownedTemporaryDirectory;
  bool keepTemporaryFiles = false;
}

String _assetName(String key) {
  final parts = key.split('/');
  return parts.isEmpty || parts.last.isEmpty ? 'model.bin' : parts.last;
}

Never _notImplemented() => throw const AsrException(
  AsrExceptionCode.runtimeUnavailable,
  'The native model catalog and downloader are not implemented yet.',
);

void _throwIfCancelled(CancellationToken? cancellation) {
  if (cancellation?.isCancelled ?? false) {
    throw const AsrException(
      AsrExceptionCode.cancelled,
      'Native model initialization was cancelled.',
    );
  }
}
