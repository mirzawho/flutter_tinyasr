import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../../cancellation/cancellation_token.dart';
import '../../errors/asr_exception.dart';
import '../../language/asr_language.dart';
import '../../model/asr_model.dart';
import '../../model/catalog/model_catalog.dart';
import '../../model/download/model_artifact_downloader.dart';
import '../../model/download/shared_model_operation.dart';
import '../../model/storage/native_model_storage.dart';
import '../runtime_backend.dart';
import '../../transcribe/transcript.dart'
    show
        DownloadPhase,
        DownloadProgress,
        DownloadProgressCallback,
        ModelCompression;
import '../../transcribe/transcription_session.dart';
import 'native_worker.dart';
import '../runtime_info.dart';

abstract interface class NativeModelRuntime {
  Future<NativeRuntimeModel> load(
    String recognizerPath,
    String vadPath, {
    CancellationToken? cancellation,
  });

  Future<void> unload(NativeRuntimeModel model);

  Future<NativeRuntimeLanguageModel> loadLanguageModel(
    String tinylidPath,
    String vadPath, {
    CancellationToken? cancellation,
  });

  Future<void> unloadLanguageModel(NativeRuntimeLanguageModel model);

  Future<LanguageDetection> detectLanguage(
    NativeRuntimeLanguageModel model,
    Float32List samples, {
    List<String>? candidates,
    CancellationToken? cancellation,
  });

  Future<TranscriptionSession> beginRecognition(
    NativeRuntimeModel model,
    String language, {
    CancellationToken? cancellation,
    String? context,
    Uint8List? paragraphModel,
  });

  Future<LiveTranscriptionSession> beginLiveRecognition(
    NativeRuntimeModel model,
    String language, {
    required bool lowCpu,
    String? context,
    Uint8List? paragraphModel,
  });
}

final class NativeRuntimeModel {
  NativeRuntimeModel({required this.handle, required List<String> languages})
    : languages = List.unmodifiable(languages);

  final Object handle;
  final List<String> languages;
}

final class NativeRuntimeLanguageModel {
  NativeRuntimeLanguageModel({
    required this.handle,
    required List<String> languages,
  }) : languages = List.unmodifiable(languages);

  final Object handle;
  final List<String> languages;
}

final class NativeModelStore extends ModelStore {
  NativeModelStore({
    required Object ownerToken,
    required NativeModelRuntime runtime,
    required Future<NativeModelStorage> Function() storageFactory,
    Future<ModelCatalog> Function()? catalogFactory,
    ModelArtifactDownloader? downloader,
  }) : _ownerToken = ownerToken,
       _runtime = runtime,
       _storageFactory = storageFactory,
       _catalogFactory = catalogFactory ?? loadBundledModelCatalog {
    _downloader =
        downloader ??
        ModelArtifactDownloader(temporaryStorageFactory: _storage);
  }

  final Object _ownerToken;
  final NativeModelRuntime _runtime;
  final Future<NativeModelStorage> Function() _storageFactory;
  final Future<ModelCatalog> Function() _catalogFactory;
  late final ModelArtifactDownloader _downloader;
  final Map<String, _NativeModelRecord> _records = {};
  final Map<String, SharedModelOperation<AsrModel>> _downloads = {};
  Future<ModelCatalog>? _catalogFuture;
  Future<NativeModelStorage>? _storageFuture;
  Completer<void>? _operationSettled;
  Completer<void>? _activeUsesSettled;
  Future<void>? _disposeFuture;
  int _activeUses = 0;
  bool _disposing = false;
  bool _disposed = false;

  @override
  Future<List<AsrModel>> all() => _exclusive(() async {
    final catalog = await _catalog();
    final storage = await _storage();
    final models = <AsrModel>[];
    for (final entry in catalog.models) {
      final manifest = await storage.manifest(entry.id);
      if (manifest == null || !_matchesCatalogEntry(manifest, entry)) {
        models.add(entry.toAsrModel(ownerToken: _ownerToken));
      } else {
        models.add(
          _snapshot(_recordFromManifest(manifest, catalogEntry: entry)),
        );
      }
    }
    return List.unmodifiable(models);
  });

  @override
  Future<AsrModel> get(String id) async {
    return _exclusive(() async {
      final registered = _records[id];
      final entry = (await _catalog())[id];
      if (registered != null) {
        if (entry != null &&
            registered.model.sourceKind != ModelSourceKind.catalog) {
          throw const AsrException(
            AsrExceptionCode.modelIncompatible,
            'A registered model id conflicts with the pinned catalog.',
          );
        }
        if (registered.model.sourceKind != ModelSourceKind.catalog) {
          return _snapshot(registered);
        }
        if (entry != null && entry.revision != registered.model.revision) {
          return entry.toAsrModel(ownerToken: _ownerToken);
        }
        final current = await (await _storage()).manifest(id);
        if (current?.revision == registered.model.revision &&
            (entry == null || _matchesCatalogEntry(current!, entry))) {
          return _snapshot(registered);
        }
        if (entry != null) return entry.toAsrModel(ownerToken: _ownerToken);
        throw const AsrException(
          AsrExceptionCode.modelNotInstalled,
          'The catalog model revision is no longer installed.',
        );
      }
      final manifest = await (await _storage()).manifest(id);
      if (manifest == null) {
        if (entry != null) return entry.toAsrModel(ownerToken: _ownerToken);
        throw const AsrException(
          AsrExceptionCode.modelNotInstalled,
          'The model is not registered or installed.',
        );
      }
      if (entry != null && !_matchesCatalogEntry(manifest, entry)) {
        return entry.toAsrModel(ownerToken: _ownerToken);
      }
      return _snapshot(_recordFromManifest(manifest, catalogEntry: entry));
    });
  }

  @override
  Future<AsrModel> download(
    String id, {
    Uri? sourceBaseUri,
    DownloadProgressCallback? onProgress,
    CancellationToken? cancellation,
  }) async {
    _ensureActive();
    _throwIfCancelled(cancellation);
    final operationKey = jsonEncode([id, sourceBaseUri?.toString()]);
    var operation = _downloads[operationKey];
    if (operation == null) {
      operation = SharedModelOperation<AsrModel>(
        (sharedCancellation, reportProgress) => _downloadCatalogModel(
          id,
          sourceBaseUri: sourceBaseUri,
          cancellation: sharedCancellation,
          reportProgress: reportProgress,
        ),
      );
      _downloads[operationKey] = operation;
      operation.start();
      final started = operation;
      unawaited(
        started.future.then<void>(
          (_) => _removeDownloadIfCurrent(operationKey, started),
          onError: (Object _, StackTrace __) =>
              _removeDownloadIfCurrent(operationKey, started),
        ),
      );
    }
    return operation.wait(cancellation: cancellation, onProgress: onProgress);
  }

  @override
  Future<AsrModel> downloadFromUrl(
    Uri uri, {
    required String id,
    required String sha256,
    required String revision,
    Uri? vadUri,
    String? vadSha256,
    ModelKind kind = ModelKind.recognizer,
    Uri? tinylidUri,
    String? tinylidSha256,
    Uri? tinyparUri,
    String? tinyparSha256,
    ModelCompression compression = ModelCompression.none,
    DownloadProgressCallback? onProgress,
    CancellationToken? cancellation,
  }) async {
    _ensureActive();
    _throwIfCancelled(cancellation);
    _validateCustomModelIdentity(id, revision);
    if ((vadUri == null) != (vadSha256 == null) ||
        (tinylidUri == null) != (tinylidSha256 == null) ||
        (tinyparUri == null) != (tinyparSha256 == null)) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'Each supplied VAD, TinyLID or TinyPar source needs its SHA-256.',
      );
    }
    if (kind == ModelKind.paragraphFormatting &&
        (vadUri != null || tinylidUri != null || tinyparUri != null)) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'A standalone custom TinyPar model uses its primary URL and cannot include VAD or nested auxiliary artifacts.',
      );
    }
    if (kind != ModelKind.paragraphFormatting && vadUri == null) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'A custom recognizer or TinyLID model needs an explicit VAD URL and SHA-256.',
      );
    }
    if (kind == ModelKind.languageIdentification &&
        (tinylidUri != null || tinyparUri != null)) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'A custom TinyLID model uses its primary URL and a required VAD; TinyPar is not a standalone language model.',
      );
    }
    final artifacts = <(String, Uri, String)>[
      (
        kind == ModelKind.languageIdentification
            ? 'tinylid'
            : kind == ModelKind.paragraphFormatting
            ? 'tinypar'
            : 'recognizer',
        uri,
        sha256,
      ),
      if (vadUri != null && vadSha256 != null) ('vad', vadUri, vadSha256),
      if (tinylidUri != null && tinylidSha256 != null)
        ('tinylid', tinylidUri, tinylidSha256),
      if (tinyparUri != null && tinyparSha256 != null)
        ('tinypar', tinyparUri, tinyparSha256),
    ];
    if (artifacts.any((artifact) => !_isValidCustomArtifactRequest(artifact))) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'Each custom artifact needs a safe HTTPS URL and a SHA-256 digest.',
      );
    }
    final operationKey = jsonEncode([
      'custom-url',
      id,
      revision,
      kind.name,
      compression.name,
      for (final (name, source, digest) in artifacts)
        [name, source.toString(), digest.toLowerCase()],
    ]);
    var operation = _downloads[operationKey];
    if (operation == null) {
      operation = SharedModelOperation<AsrModel>(
        (sharedCancellation, reportProgress) => _downloadCustomModel(
          id,
          kind: kind,
          revision: revision,
          artifacts: artifacts,
          compression: compression,
          cancellation: sharedCancellation,
          reportProgress: reportProgress,
        ),
      );
      _downloads[operationKey] = operation;
      operation.start();
      final started = operation;
      unawaited(
        started.future.then<void>(
          (_) => _removeDownloadIfCurrent(operationKey, started),
          onError: (Object _, StackTrace __) =>
              _removeDownloadIfCurrent(operationKey, started),
        ),
      );
    }
    return operation.wait(cancellation: cancellation, onProgress: onProgress);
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
      final catalog = await _catalog();
      final manifests = await (await _storage()).installed();
      final installed = <AsrModel>[];
      for (final manifest in manifests) {
        final entry = catalog[manifest.id];
        if (entry != null &&
            manifest.revision == entry.revision &&
            !_matchesCatalogEntry(manifest, entry)) {
          continue;
        }
        installed.add(
          _snapshot(_recordFromManifest(manifest, catalogEntry: entry)),
        );
      }
      return List.unmodifiable(installed);
    });
  }

  @override
  Future<bool> isInstalled(String id) => _exclusive(() async {
    final catalogEntry = (await _catalog())[id];
    final manifest = await (await _storage()).manifest(id);
    return manifest != null &&
        (catalogEntry == null || _matchesCatalogEntry(manifest, catalogEntry));
  });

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
    final loadedLanguage = record.loadedLanguage;
    if (loaded != null) {
      await _runtime.unload(loaded);
      record.loaded = null;
    }
    if (loadedLanguage != null) {
      await _runtime.unloadLanguageModel(loadedLanguage);
      record.loadedLanguage = null;
    }
  });

  @override
  Future<void> remove(String id) => _exclusive(() async {
    final record = _records[id];
    if (record != null &&
        (record.activeUses > 0 ||
            record.loaded != null ||
            record.loadedLanguage != null)) {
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
  Future<List<AsrLanguageInfo>> languageInfo({AsrModel? model}) async {
    final models = model == null ? await all() : [await get(model.id)];
    final languages = <String, AsrLanguageInfo>{};
    for (final item in models) {
      for (final code in item.languages) {
        languages.putIfAbsent(
          code,
          () => AsrLanguageInfo(code: code, name: code, modelId: item.id),
        );
      }
    }
    return List.unmodifiable(languages.values);
  }

  @override
  Future<LanguageDetection> detectNormalizedAudio(
    Float32List samples, {
    required AsrModel model,
    List<String>? candidates,
    CancellationToken? cancellation,
  }) async {
    _throwIfCancelled(cancellation);
    final record = await _recordFor(model);
    final loaded = record.loadedLanguage;
    if (model.kind != ModelKind.languageIdentification || loaded == null) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'The TinyLID model must be loaded before detection.',
      );
    }
    return _runtime.detectLanguage(
      loaded,
      samples,
      candidates: candidates,
      cancellation: cancellation,
    );
  }

  /// Starts a private recognition session while the caller holds a use lease.
  Future<TranscriptionSession> beginRecognition(
    AsrModel model,
    String language, {
    CancellationToken? cancellation,
    String? context,
    AsrModel? paragraphModel,
  }) => _exclusive(() async {
    _throwIfCancelled(cancellation);
    final record = await _recordFor(model);
    final loaded = record.loaded;
    if (record.activeUses <= 0 || loaded == null) {
      throw const AsrException(
        AsrExceptionCode.modelInUse,
        'The recognizer must be held by an active operation lease.',
      );
    }
    final paragraphBytes = await _paragraphModelBytes(
      model,
      paragraphModel,
      language,
    );
    return _runtime.beginRecognition(
      loaded,
      language,
      cancellation: cancellation,
      context: context,
      paragraphModel: paragraphBytes,
    );
  });

  Future<LiveTranscriptionSession> beginLiveRecognition(
    AsrModel model,
    String language, {
    required bool lowCpu,
    String? context,
    AsrModel? paragraphModel,
  }) => _exclusive(() async {
    final record = await _recordFor(model);
    final loaded = record.loaded;
    if (record.activeUses <= 0 || loaded == null) {
      throw const AsrException(
        AsrExceptionCode.modelInUse,
        'The recognizer must be held by an active operation lease.',
      );
    }
    final paragraphBytes = await _paragraphModelBytes(
      model,
      paragraphModel,
      language,
    );
    return _runtime.beginLiveRecognition(
      loaded,
      language,
      lowCpu: lowCpu,
      context: context,
      paragraphModel: paragraphBytes,
    );
  });

  @override
  Future<void> dispose() => _disposeFuture ??= _dispose();

  Future<void> _dispose() async {
    if (_disposed) return;
    _disposing = true;
    final downloads = _downloads.values.toList();
    for (final download in downloads) {
      download.cancel();
    }
    await Future.wait<void>(
      downloads.map(
        (download) => download.future.then<void>(
          (_) {},
          onError: (Object _, StackTrace __) {},
        ),
      ),
    );
    _downloads.clear();
    final operation = _operationSettled;
    if (operation != null) await operation.future;
    while (_activeUses > 0) {
      await _activeUsesSettled?.future;
    }
    Object? firstFailure;
    for (final record in _records.values) {
      final loadedLanguage = record.loadedLanguage;
      if (loadedLanguage != null) {
        try {
          await _runtime.unloadLanguageModel(loadedLanguage);
          record.loadedLanguage = null;
        } on Object catch (error) {
          firstFailure ??= error;
        }
      }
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
    await _downloader.close();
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
      if ((await _catalog())[modelId] != null) {
        throw const AsrException(
          AsrExceptionCode.invalidModelSource,
          'A selected model id cannot replace a pinned catalog entry.',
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
        runtimeCompatibility: tinyAsrPinnedCompatibility,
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
    if (record.model.kind == ModelKind.languageIdentification) {
      if (record.loadedLanguage != null) return;
      final languageModel = await (await _storage()).withArtifactPaths(
        record.model.id,
        const ['tinylid', 'vad'],
        (paths) => _runtime.loadLanguageModel(
          paths['tinylid']!,
          paths['vad']!,
          cancellation: cancellation,
        ),
      );
      if (_disposing || _disposed || (cancellation?.isCancelled ?? false)) {
        await _runtime.unloadLanguageModel(languageModel);
        if (cancellation?.isCancelled ?? false) {
          throw const AsrException(
            AsrExceptionCode.cancelled,
            'TinyLID initialization was cancelled.',
          );
        }
        throw const AsrException(
          AsrExceptionCode.engineDisposed,
          'This FlutterASR instance is disposing or disposed.',
        );
      }
      record.loadedLanguage = languageModel;
      record.languages = languageModel.languages;
      return;
    }
    if (record.model.kind == ModelKind.paragraphFormatting) {
      await _paragraphModelBytes(null, record.model, null);
      return;
    }
    if (record.model.kind != ModelKind.recognizer) {
      throw const AsrException(
        AsrExceptionCode.runtimeUnavailable,
        'The native runtime does not expose a standalone TinyPar model handle.',
      );
    }
    if (record.loaded != null) return;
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

  Future<Uint8List?> _paragraphModelBytes(
    AsrModel? recognizer,
    AsrModel? paragraphModel,
    String? language,
  ) async {
    if (paragraphModel == null) return null;
    if (paragraphModel.kind != ModelKind.paragraphFormatting) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'paragraphModel must be a TinyPar model.',
      );
    }
    if (recognizer != null &&
        recognizer.runtimeCompatibility != null &&
        paragraphModel.runtimeCompatibility != null &&
        recognizer.runtimeCompatibility !=
            paragraphModel.runtimeCompatibility) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'The TinyPar model is pinned for a different TinyASR runtime.',
      );
    }
    if (language != null &&
        paragraphModel.languages.isNotEmpty &&
        !paragraphModel.languages.contains(language) &&
        !paragraphModel.languages.contains('unk')) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'The TinyPar model does not list the requested recognition language.',
      );
    }
    final record = await _recordFor(paragraphModel);
    if (!record.model.artifacts.any((artifact) => artifact.name == 'tinypar')) {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'The paragraph model is missing its TinyPar artifact.',
      );
    }
    final bytes = await (await _storage()).readArtifact(
      record.model.id,
      'tinypar',
    );
    if (bytes.length < 8 ||
        String.fromCharCodes(bytes.take(5)) != 'TPAR4' ||
        bytes[5] != 0 ||
        bytes[6] != 0 ||
        bytes[7] != 0) {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'The installed paragraph artifact does not have a valid TPAR4 header.',
      );
    }
    return bytes;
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
    final directory = await createTemporaryDirectory();
    final target = File('${directory.path}/$stagedName');
    final handle = await target.open(mode: FileMode.writeOnly);
    try {
      await for (final chunk in input.openRead()) {
        await handle.writeFrom(chunk);
      }
      await handle.flush();
    } finally {
      await handle.close();
    }
    // Hash the exact staged snapshot. Streaming avoids a second full-size
    // Uint8List for memory-backed XFiles and detects incomplete staging writes.
    final digest = await sha256.bind(target.openRead()).first;
    return (target.path, digest.toString(), await target.length());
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

  Future<ModelCatalog> _catalog() => _catalogFuture ??= _catalogFactory();

  Future<AsrModel> _downloadCatalogModel(
    String id, {
    required Uri? sourceBaseUri,
    required CancellationToken cancellation,
    required DownloadProgressCallback reportProgress,
  }) async {
    final catalogEntry = (await _catalog())[id];
    if (catalogEntry == null) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'The requested id is not present in the pinned offline model catalog.',
      );
    }
    _throwIfCancelled(cancellation);
    final storage = await _storage();
    final installed = await _exclusiveAfterCurrent(() => storage.manifest(id));
    if (installed != null && installed.sourceKind != ModelSourceKind.catalog) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'The catalog id is already used by another managed model source.',
      );
    }
    if (installed != null && _matchesCatalogEntry(installed, catalogEntry)) {
      return _exclusiveAfterCurrent(() async {
        return _snapshot(
          _recordFromManifest(installed, catalogEntry: catalogEntry),
        );
      });
    }

    final downloads =
        <(ModelCatalogArtifactBinding, DownloadedModelArtifact)>[];
    var completedBytes = 0;
    for (final binding in catalogEntry.artifacts) {
      _throwIfCancelled(cancellation);
      final downloaded = await _downloader.download(
        binding.artifact,
        sourceBaseUri: sourceBaseUri,
        cancellation: cancellation,
        onProgress: reportProgress,
        completedBytes: completedBytes,
        totalBytes: catalogEntry.downloadSizeBytes,
      );
      completedBytes += downloaded.sourceSizeBytes;
      downloads.add((binding, downloaded));
    }

    return _exclusiveAfterCurrent(() async {
      _throwIfCancelled(cancellation);
      final current = await storage.manifest(id);
      if (current != null && _matchesCatalogEntry(current, catalogEntry)) {
        return _snapshot(
          _recordFromManifest(current, catalogEntry: catalogEntry),
        );
      }
      final previousRecord = _records[id];
      if (previousRecord != null &&
          previousRecord.model.revision != catalogEntry.revision &&
          (previousRecord.loaded != null ||
              previousRecord.loadedLanguage != null ||
              previousRecord.activeUses > 0)) {
        throw const AsrException(
          AsrExceptionCode.modelInUse,
          'Unload and release the installed model before replacing its revision.',
        );
      }
      reportProgress(
        DownloadProgress(
          phase: DownloadPhase.installing,
          downloadedBytes: completedBytes,
          totalBytes: catalogEntry.downloadSizeBytes,
          fraction: 1,
        ),
      );
      final manifest = await storage.install(
        NativeManagedModelInstallation(
          id: catalogEntry.id,
          sourceKind: ModelSourceKind.catalog,
          kind: catalogEntry.kind,
          revision: catalogEntry.revision,
          runtimeCompatibility: catalogEntry.runtimeCompatibility,
          languages: catalogEntry.languages,
          artifacts: [
            for (final (binding, downloaded) in downloads)
              NativeModelArtifactInput.fromOwnedBytes(
                name: binding.installName,
                sha256: downloaded.installedSha256,
                bytes: downloaded.bytes,
              ),
          ],
        ),
        cancellation: cancellation,
      );
      return _snapshot(
        _recordFromManifest(manifest, catalogEntry: catalogEntry),
      );
    });
  }

  Future<AsrModel> _downloadCustomModel(
    String id, {
    required ModelKind kind,
    required String revision,
    required List<(String, Uri, String)> artifacts,
    required ModelCompression compression,
    required CancellationToken cancellation,
    required DownloadProgressCallback reportProgress,
  }) async {
    final catalog = await _catalog();
    if (catalog[id] != null) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'A custom model id cannot replace a pinned catalog entry.',
      );
    }
    final storage = await _storage();
    final existing = await _exclusiveAfterCurrent(() async {
      final manifest = await storage.manifest(id);
      final record = _records[id];
      if (record != null && manifest == null) {
        throw const AsrException(
          AsrExceptionCode.modelIncompatible,
          'The custom model id is already registered for another source.',
        );
      }
      if (manifest == null) return null;
      if (manifest.sourceKind == ModelSourceKind.customUrl &&
          _matchesCustomRequest(manifest, revision, artifacts, compression)) {
        return _snapshot(_recordFromManifest(manifest));
      }
      if (record != null &&
          (record.loaded != null ||
              record.loadedLanguage != null ||
              record.activeUses > 0)) {
        throw const AsrException(
          AsrExceptionCode.modelInUse,
          'Unload and finish operations before changing this model identity.',
        );
      }
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'The custom model id is already installed with a different revision or source.',
      );
    });
    if (existing != null) return existing;

    final downloaded = <DownloadedModelArtifact>[];
    var completedBytes = 0;
    for (final (name, source, digest) in artifacts) {
      _throwIfCancelled(cancellation);
      final artifact = await _downloader.downloadCustom(
        source,
        name: name,
        sourceSha256: digest,
        compression: compression,
        cancellation: cancellation,
        onProgress: reportProgress,
        completedBytes: completedBytes,
      );
      completedBytes += artifact.sourceSizeBytes;
      downloaded.add(artifact);
    }

    return _exclusiveAfterCurrent(() async {
      _throwIfCancelled(cancellation);
      final current = await storage.manifest(id);
      if (current != null) {
        if (current.sourceKind == ModelSourceKind.customUrl &&
            _matchesCustomRequest(current, revision, artifacts, compression)) {
          return _snapshot(_recordFromManifest(current));
        }
        throw const AsrException(
          AsrExceptionCode.modelIncompatible,
          'The custom model id was installed by a conflicting operation.',
        );
      }
      if (_records.containsKey(id)) {
        throw const AsrException(
          AsrExceptionCode.modelIncompatible,
          'The custom model id is already registered for another source.',
        );
      }
      reportProgress(
        DownloadProgress(
          phase: DownloadPhase.installing,
          downloadedBytes: completedBytes,
          totalBytes: completedBytes,
          fraction: 1,
        ),
      );
      final manifest = await storage.install(
        NativeManagedModelInstallation(
          id: id,
          sourceKind: ModelSourceKind.customUrl,
          kind: kind,
          revision: revision,
          runtimeCompatibility: tinyAsrPinnedCompatibility,
          languages: const [],
          artifacts: [
            for (final artifact in downloaded)
              NativeModelArtifactInput.fromOwnedBytes(
                name: artifact.descriptor.name,
                sha256: artifact.installedSha256,
                bytes: artifact.bytes,
                descriptor: artifact.descriptor,
              ),
          ],
        ),
        cancellation: cancellation,
      );
      return _snapshot(_recordFromManifest(manifest));
    });
  }

  Future<T> _exclusiveAfterCurrent<T>(Future<T> Function() operation) async {
    while (_operationSettled != null) {
      final settled = _operationSettled!;
      await settled.future;
      _ensureActive();
    }
    return _exclusive(operation);
  }

  void _removeDownloadIfCurrent(
    String key,
    SharedModelOperation<AsrModel> operation,
  ) {
    if (identical(_downloads[key], operation)) {
      _downloads.remove(key);
    }
  }

  _NativeModelRecord _recordFromManifest(
    NativeModelManifest manifest, {
    ModelCatalogEntry? catalogEntry,
  }) {
    if (catalogEntry != null && catalogEntry.revision != manifest.revision) {
      catalogEntry = null;
    } else if (catalogEntry != null &&
        !_matchesCatalogEntry(manifest, catalogEntry)) {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'The installed catalog artifacts do not match their pinned manifest.',
      );
    }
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
        if (existing.loaded != null ||
            existing.loadedLanguage != null ||
            existing.activeUses > 0) {
          throw const AsrException(
            AsrExceptionCode.modelIncompatible,
            'A registered model id conflicts with its managed installation.',
          );
        }
        _records.remove(manifest.id);
      } else {
        return existing;
      }
    }
    final catalogModel = catalogEntry?.toAsrModel(
      ownerToken: _ownerToken,
      isInstalled: true,
    );
    final primaryArtifact =
        manifest.artifacts
            .where(
              (artifact) =>
                  artifact.name == 'recognizer' ||
                  artifact.name == 'tinylid' ||
                  artifact.name == 'tinypar',
            )
            .firstOrNull ??
        manifest.artifacts.firstOrNull;
    final installedSize = manifest.artifacts.fold<int>(
      0,
      (sum, artifact) => sum + artifact.sizeBytes,
    );
    final modelLanguages = catalogEntry?.languages ?? manifest.languages;
    final record = _NativeModelRecord(
      model: createAsrModel(
        ownerToken: _ownerToken,
        id: manifest.id,
        name: catalogModel?.name ?? manifest.id,
        kind: catalogEntry?.kind ?? manifest.kind,
        sourceKind: manifest.sourceKind,
        languages: modelLanguages,
        runtimeCompatibility: manifest.runtimeCompatibility,
        revision: manifest.revision,
        sha256: primaryArtifact?.sha256,
        downloadSizeBytes: catalogEntry?.downloadSizeBytes ?? installedSize,
        installedSizeBytes: installedSize,
        artifacts:
            catalogModel?.artifacts ??
            [
              for (final artifact in manifest.artifacts)
                if (artifact.descriptor case final descriptor?) descriptor,
            ],
        isInstalled: true,
      ),
      fingerprint: fingerprint,
      source: const _ManagedNativeModelSource(),
      languages: modelLanguages,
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
      if (record.model.sourceKind == ModelSourceKind.catalog) {
        final manifest = await (await _storage()).manifest(model.id);
        final entry = (await _catalog())[model.id];
        if (manifest == null ||
            manifest.revision != model.revision ||
            (entry != null &&
                entry.revision == model.revision &&
                !_matchesCatalogEntry(manifest, entry))) {
          throw const AsrException(
            AsrExceptionCode.modelNotInstalled,
            'The catalog model revision is no longer installed.',
          );
        }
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
    final catalogEntry = model.sourceKind == ModelSourceKind.catalog
        ? (await _catalog())[model.id]
        : null;
    if (catalogEntry != null &&
        catalogEntry.revision == manifest.revision &&
        !_matchesCatalogEntry(manifest, catalogEntry)) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The pinned catalog installation is incomplete or has been replaced.',
      );
    }
    return _recordFromManifest(manifest, catalogEntry: catalogEntry);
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
    artifacts: record.model.artifacts,
    isInstalled: record.model.isInstalled,
    isLoaded:
        record.loaded != null ||
        record.loadedLanguage != null ||
        (record.model.kind == ModelKind.paragraphFormatting &&
            record.activeUses > 0),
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

  @override
  Future<NativeRuntimeLanguageModel> loadLanguageModel(
    String tinylidPath,
    String vadPath, {
    CancellationToken? cancellation,
  }) async {
    final handle = await (await _worker()).loadLanguageModel(
      tinylidPath,
      vadPath,
      cancellation: cancellation,
    );
    return NativeRuntimeLanguageModel(
      handle: handle,
      languages: handle.languages,
    );
  }

  @override
  Future<void> unloadLanguageModel(NativeRuntimeLanguageModel model) async {
    final handle = model.handle;
    if (handle is! NativeWorkerLanguageModelHandle) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The native runtime received an invalid TinyLID handle.',
      );
    }
    await (await _worker()).unloadLanguageModel(handle);
  }

  @override
  Future<LanguageDetection> detectLanguage(
    NativeRuntimeLanguageModel model,
    Float32List samples, {
    List<String>? candidates,
    CancellationToken? cancellation,
  }) async {
    final handle = model.handle;
    if (handle is! NativeWorkerLanguageModelHandle) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The native runtime received an invalid TinyLID handle.',
      );
    }
    return (await _worker()).detectLanguage(
      handle,
      samples,
      candidates: candidates,
      cancellation: cancellation,
    );
  }

  @override
  Future<TranscriptionSession> beginRecognition(
    NativeRuntimeModel model,
    String language, {
    CancellationToken? cancellation,
    String? context,
    Uint8List? paragraphModel,
  }) async {
    final handle = model.handle;
    if (handle is! NativeModelHandle) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The native runtime received an invalid model handle.',
      );
    }
    return (await _worker()).beginRecognition(
      handle,
      language,
      cancellation: cancellation,
      context: context,
      paragraphModel: paragraphModel,
    );
  }

  @override
  Future<LiveTranscriptionSession> beginLiveRecognition(
    NativeRuntimeModel model,
    String language, {
    required bool lowCpu,
    String? context,
    Uint8List? paragraphModel,
  }) async {
    final handle = model.handle;
    if (handle is! NativeModelHandle) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The native runtime received an invalid model handle.',
      );
    }
    return (await _worker()).beginLiveSession(
      handle,
      language,
      lowCpu: lowCpu,
      context: context,
      paragraphModel: paragraphModel,
    );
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
  NativeRuntimeLanguageModel? loadedLanguage;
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

void _validateCustomModelIdentity(String id, String revision) {
  if (id.trim() != id ||
      id.isEmpty ||
      id.length > 256 ||
      RegExp(r'[\x00-\x1f]').hasMatch(id) ||
      revision.trim() != revision ||
      revision.isEmpty ||
      revision.length > 256 ||
      RegExp(r'[\x00-\x1f]').hasMatch(revision)) {
    throw const AsrException(
      AsrExceptionCode.invalidModelSource,
      'A custom model needs a stable id and revision of at most 256 characters.',
    );
  }
}

bool _isValidCustomArtifactRequest((String, Uri, String) artifact) {
  final (name, uri, digest) = artifact;
  return const {'recognizer', 'vad', 'tinylid', 'tinypar'}.contains(name) &&
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment &&
      RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(digest);
}

bool _matchesCustomRequest(
  NativeModelManifest manifest,
  String revision,
  List<(String, Uri, String)> requested,
  ModelCompression compression,
) {
  if (manifest.revision != revision ||
      manifest.sourceKind != ModelSourceKind.customUrl ||
      manifest.artifacts.length != requested.length) {
    return false;
  }
  final byName = {
    for (final reference in manifest.artifacts) reference.name: reference,
  };
  for (final (name, sourceUri, sourceSha256) in requested) {
    final descriptor = byName[name]?.descriptor;
    if (descriptor == null ||
        descriptor.sourceUri != stripModelUriQuery(sourceUri) ||
        descriptor.sourceSha256 != sourceSha256.toLowerCase() ||
        descriptor.compression != compression) {
      return false;
    }
  }
  return true;
}

bool _matchesCatalogEntry(
  NativeModelManifest manifest,
  ModelCatalogEntry entry,
) {
  if (manifest.id != entry.id ||
      manifest.sourceKind != ModelSourceKind.catalog ||
      manifest.kind != entry.kind ||
      manifest.revision != entry.revision ||
      manifest.runtimeCompatibility != entry.runtimeCompatibility ||
      manifest.languages.length != entry.languages.length ||
      manifest.artifacts.length != entry.artifacts.length) {
    return false;
  }
  for (var index = 0; index < entry.languages.length; index++) {
    if (manifest.languages[index] != entry.languages[index]) return false;
  }
  final artifacts = {
    for (final artifact in manifest.artifacts) artifact.name: artifact,
  };
  for (final binding in entry.artifacts) {
    final artifact = artifacts[binding.installName];
    if (artifact == null ||
        artifact.sha256 != binding.artifact.installedSha256 ||
        artifact.sizeBytes != binding.artifact.installedSizeBytes) {
      return false;
    }
  }
  return true;
}

void _throwIfCancelled(CancellationToken? cancellation) {
  if (cancellation?.isCancelled ?? false) {
    throw const AsrException(
      AsrExceptionCode.cancelled,
      'Native model initialization was cancelled.',
    );
  }
}
