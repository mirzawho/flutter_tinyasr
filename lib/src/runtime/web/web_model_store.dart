import 'dart:async';
import 'dart:convert';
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
import '../../model/storage/browser_model_storage.dart';
import '../../runtime/runtime_backend.dart';
import '../../transcribe/transcript.dart'
    show
        DownloadPhase,
        DownloadProgress,
        DownloadProgressCallback,
        ModelCompression;
import '../../transcribe/transcription_session.dart';
import 'web_worker_client.dart';
import '../runtime_info.dart';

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
    Future<ModelCatalog> Function()? catalogFactory,
    ModelArtifactDownloader? downloader,
    void Function()? onRuntimeStarting,
    void Function(WebWorkerClient worker)? onRuntimeReady,
    void Function(Object error)? onRuntimeFailure,
  }) : _ownerToken = ownerToken,
       _storageFactory = storageFactory ?? BrowserModelStorage.open,
       _workerFactory = workerFactory ?? WebWorkerClient.startPackaged,
       _catalogFactory = catalogFactory ?? loadBundledModelCatalog,
       _onRuntimeStarting = onRuntimeStarting,
       _onRuntimeReady = onRuntimeReady,
       _onRuntimeFailure = onRuntimeFailure {
    _downloader =
        downloader ??
        ModelArtifactDownloader(temporaryStorageFactory: _storage);
  }

  final Object _ownerToken;
  final Future<BrowserModelStorage> Function() _storageFactory;
  final Future<WebWorkerClient> Function() _workerFactory;
  final Future<ModelCatalog> Function() _catalogFactory;
  final void Function()? _onRuntimeStarting;
  final void Function(WebWorkerClient worker)? _onRuntimeReady;
  final void Function(Object error)? _onRuntimeFailure;
  late final ModelArtifactDownloader _downloader;
  final Map<String, _WebModelRecord> _records = {};
  final Map<String, SharedModelOperation<AsrModel>> _downloads = {};
  Future<BrowserModelStorage>? _storageFuture;
  Future<ModelCatalog>? _catalogFuture;
  Completer<void>? _operationSettled;
  Completer<void>? _activeUsesSettled;
  Future<void>? _disposeFuture;
  int _activeUses = 0;
  bool _disposing = false;
  bool _disposed = false;

  /// Returns the most recently worker-reported allocated Wasm memory across
  /// live runtime workers without sending a command to inference workers.
  Future<int?> readWasmLinearMemoryBytes() async {
    final workers = <WebWorkerClient>{};
    for (final record in _records.values) {
      final runtime = record.runtime;
      if (runtime != null) workers.add(runtime.worker);
      final languageRuntime = record.languageRuntime;
      if (languageRuntime != null) workers.add(languageRuntime.worker);
    }
    if (workers.isEmpty) return null;

    var totalBytes = 0;
    for (final worker in workers) {
      final bytes = await worker.readWasmLinearMemoryBytes();
      if (bytes == null) return null;
      totalBytes += bytes;
    }
    return totalBytes;
  }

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
  Future<AsrModel> get(String id) => _exclusive(() async {
    final entry = (await _catalog())[id];
    final registered = _records[id];
    if (registered != null && !registered.managed) {
      if (entry != null) {
        throw const AsrException(
          AsrExceptionCode.modelIncompatible,
          'A registered model id conflicts with the pinned catalog.',
        );
      }
      return _snapshot(registered);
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
  }) => _exclusive(() async {
    _throwIfCancelled(cancellation);
    late final Uint8List recognizerBytes;
    late final Uint8List vadBytes;
    late final String name;
    try {
      recognizerBytes = await file.readAsBytes();
      _throwIfCancelled(cancellation);
      vadBytes = await vad.readAsBytes();
      name = await file.name() ?? 'recognizer';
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
    return _registerExternal(
      recognizerBytes,
      vadBytes,
      name: name,
      sourceKind: ModelSourceKind.selectedFile,
      id: id,
      cancellation: cancellation,
    );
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
    await _releaseRuntime(record);
  });

  @override
  Future<void> remove(String id) => _exclusive(() async {
    final record = _records[id];
    if (record != null &&
        (record.activeUses > 0 ||
            record.runtime != null ||
            record.languageRuntime != null)) {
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
    final loaded = record.languageRuntime;
    if (model.kind != ModelKind.languageIdentification || loaded == null) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'The TinyLID model must be loaded before detection.',
      );
    }
    return loaded.worker.detectLanguage(
      loaded.handle,
      samples,
      candidates: candidates,
      cancellation: cancellation,
    );
  }

  /// Starts a private worker recognition session while the caller holds a
  /// model-use lease.
  Future<TranscriptionSession> beginRecognition(
    AsrModel model,
    String language, {
    CancellationToken? cancellation,
    String? context,
    AsrModel? paragraphModel,
  }) => _exclusive(() async {
    _throwIfCancelled(cancellation);
    final record = await _recordFor(model);
    final runtime = record.runtime;
    if (record.activeUses <= 0 || runtime == null) {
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
    return runtime.worker.startRecognition(
      runtime.handle,
      language,
      cancellation: cancellation,
      context: context,
      paragraphModel: paragraphBytes,
    );
  });

  Future<Float32List> decodeAudio(
    Uint8List encoded, {
    required AsrModel model,
    CancellationToken? cancellation,
  }) => _exclusive(() async {
    _throwIfCancelled(cancellation);
    final record = await _recordFor(model);
    final runtime = record.runtime;
    if (record.activeUses <= 0 || runtime == null) {
      throw const AsrException(
        AsrExceptionCode.modelInUse,
        'The recognizer must be held by an active operation lease.',
      );
    }
    return runtime.worker.decodeAudio(encoded, cancellation: cancellation);
  });

  Future<LiveTranscriptionSession> beginLiveRecognition(
    AsrModel model,
    String language, {
    required bool lowCpu,
    String? context,
    AsrModel? paragraphModel,
  }) => _exclusive(() async {
    final record = await _recordFor(model);
    final runtime = record.runtime;
    if (record.activeUses <= 0 || runtime == null) {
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
    return runtime.worker.startLiveSession(
      runtime.handle,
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
    await _downloader.close();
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
    if ((await _catalog())[modelId] != null) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'A selected model id cannot replace a pinned catalog entry.',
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
        runtimeCompatibility: tinyAsrPinnedCompatibility,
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
    if (record.model.kind == ModelKind.languageIdentification) {
      if (record.languageRuntime != null) return;
      _throwIfCancelled(cancellation);
      if (record.managed &&
          const ['tinylid', 'vad'].any(
            (requiredName) => !record.model.artifacts.any(
              (artifact) => artifact.name == requiredName,
            ),
          )) {
        throw const AsrException(
          AsrExceptionCode.modelCorrupted,
          'The TinyLID model or its required VAD is missing from the managed install.',
        );
      }
      Uint8List? tinylid;
      Uint8List? vad;
      if (record.managed) {
        final storage = await _storage();
        tinylid = await storage.readArtifact(record.model.id, 'tinylid');
        vad = await storage.readArtifact(record.model.id, 'vad');
      }
      if (tinylid == null || vad == null) {
        throw const AsrException(
          AsrExceptionCode.modelNotInstalled,
          'The TinyLID model or its required VAD is not installed.',
        );
      }
      final runtime = await _loadLanguageRuntime(tinylid, vad, cancellation);
      if (_disposing || _disposed || (cancellation?.isCancelled ?? false)) {
        await _unloadLanguageRuntime(runtime);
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
      record.languageRuntime = runtime;
      record.languages = runtime.handle.languages;
      return;
    }
    if (record.model.kind == ModelKind.paragraphFormatting) {
      await _paragraphModelBytes(null, record.model, null);
      return;
    }
    if (record.runtime != null) return;
    _throwIfCancelled(cancellation);
    if (record.model.kind != ModelKind.recognizer) {
      throw const AsrException(
        AsrExceptionCode.runtimeUnavailable,
        'The Web runtime does not expose a standalone TinyPar model handle.',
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
    if (!record.managed ||
        !record.model.artifacts.any((artifact) => artifact.name == 'tinypar')) {
      throw const AsrException(
        AsrExceptionCode.modelNotInstalled,
        'The selected TinyPar model does not have a verified managed artifact.',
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

  Future<_WebRuntimeModel> _loadRuntime(
    Uint8List recognizer,
    Uint8List vad,
    CancellationToken? cancellation,
  ) async {
    _throwIfCancelled(cancellation);
    _onRuntimeStarting?.call();
    late final WebWorkerClient worker;
    try {
      worker = await _workerFactory();
      _onRuntimeReady?.call(worker);
    } on Object catch (error) {
      _onRuntimeFailure?.call(error);
      rethrow;
    }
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

  Future<_WebRuntimeLanguageModel> _loadLanguageRuntime(
    Uint8List tinylid,
    Uint8List vad,
    CancellationToken? cancellation,
  ) async {
    _throwIfCancelled(cancellation);
    _onRuntimeStarting?.call();
    late final WebWorkerClient worker;
    try {
      worker = await _workerFactory();
      _onRuntimeReady?.call(worker);
    } on Object catch (error) {
      _onRuntimeFailure?.call(error);
      rethrow;
    }
    try {
      final handle = await worker.loadLanguageModel(
        tinylid,
        vad,
        cancellation: cancellation,
      );
      return _WebRuntimeLanguageModel(worker: worker, handle: handle);
    } on Object {
      await worker.dispose();
      rethrow;
    }
  }

  Future<void> _releaseRuntime(_WebModelRecord record) async {
    final runtime = record.runtime;
    if (runtime != null) {
      await _unloadRuntime(runtime);
      record.runtime = null;
    }
    final languageRuntime = record.languageRuntime;
    if (languageRuntime != null) {
      await _unloadLanguageRuntime(languageRuntime);
      record.languageRuntime = null;
    }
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

  Future<void> _unloadLanguageRuntime(_WebRuntimeLanguageModel runtime) async {
    try {
      await runtime.worker.unloadLanguageModel(runtime.handle);
    } on Object {
      await runtime.worker.dispose();
      return;
    }
    await runtime.worker.dispose();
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
          (previousRecord.runtime != null ||
              previousRecord.languageRuntime != null ||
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
        BrowserModelInstallation(
          id: catalogEntry.id,
          sourceKind: ModelSourceKind.catalog,
          kind: catalogEntry.kind,
          languages: catalogEntry.languages,
          revision: catalogEntry.revision,
          runtimeCompatibility: catalogEntry.runtimeCompatibility,
          artifacts: [
            for (final (binding, downloaded) in downloads)
              BrowserModelArtifactInput(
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
      if (record != null && !record.managed) {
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
          (record.runtime != null ||
              record.languageRuntime != null ||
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
        BrowserModelInstallation(
          id: id,
          sourceKind: ModelSourceKind.customUrl,
          kind: kind,
          languages: const [],
          revision: revision,
          runtimeCompatibility: tinyAsrPinnedCompatibility,
          artifacts: [
            for (final artifact in downloaded)
              BrowserModelArtifactInput(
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

  _WebModelRecord _recordFromManifest(
    BrowserModelManifest manifest, {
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
    final artifactNames = manifest.artifacts
        .map((artifact) => artifact.name)
        .toSet();
    final requiredArtifactNames = switch (manifest.kind) {
      ModelKind.recognizer => const ['recognizer', 'vad'],
      ModelKind.languageIdentification => const ['tinylid', 'vad'],
      ModelKind.paragraphFormatting => const ['tinypar'],
    };
    if (catalogEntry == null &&
        requiredArtifactNames.any((name) => !artifactNames.contains(name))) {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'The installed model is missing artifacts required by its kind.',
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
        if (existing.runtime != null ||
            existing.languageRuntime != null ||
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
    final languages = catalogEntry?.languages ?? manifest.languages;
    final record = _WebModelRecord(
      model: createAsrModel(
        ownerToken: _ownerToken,
        id: manifest.id,
        name: catalogModel?.name ?? manifest.id,
        kind: catalogEntry?.kind ?? manifest.kind,
        sourceKind: manifest.sourceKind,
        languages: languages,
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
      managed: true,
      languages: languages,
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
      if (record.managed) {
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
    artifacts: record.model.artifacts,
    isInstalled: record.model.isInstalled,
    isLoaded:
        record.runtime != null ||
        record.languageRuntime != null ||
        (record.model.kind == ModelKind.paragraphFormatting &&
            record.activeUses > 0),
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

final class _WebRuntimeLanguageModel {
  const _WebRuntimeLanguageModel({required this.worker, required this.handle});

  final WebWorkerClient worker;
  final WebWorkerLanguageModelHandle handle;
}

final class _WebModelRecord {
  _WebModelRecord({
    required this.model,
    required this.fingerprint,
    this.managed = false,
    this.recognizerBytes,
    this.vadBytes,
    List<String> languages = const [],
  }) : languages = List.unmodifiable(languages);

  final AsrModel model;
  final String fingerprint;
  final bool managed;
  Uint8List? recognizerBytes;
  Uint8List? vadBytes;
  List<String> languages;
  _WebRuntimeModel? runtime;
  _WebRuntimeLanguageModel? languageRuntime;
  int activeUses = 0;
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
  BrowserModelManifest manifest,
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
  BrowserModelManifest manifest,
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
      'The model operation was cancelled.',
    );
  }
}
