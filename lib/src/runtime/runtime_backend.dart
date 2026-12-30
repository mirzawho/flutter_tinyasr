import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';

import '../audio/audio_source.dart';
import '../cancellation/cancellation_token.dart';
import '../errors/asr_exception.dart';
import '../language/asr_language.dart';
import '../logs/asr_log_event.dart';
import '../model/asr_model.dart';
import '../monitor/asr_snapshot.dart';
import '../runtime/runtime_info.dart';
import '../transcribe/transcript.dart';

abstract interface class RuntimeBackend {
  Object get ownerToken;
  RuntimeBackendKind get kind;
  ModelStore get modelStore;
  TranscriptionBackend get transcriber;
  LanguageBackend get languages;
  MetricsSource get metrics;
  LogSource get logs;

  Future<RuntimeInfo> getInfo();

  /// Stops streams and settles active work before releasing backend resources.
  Future<void> dispose();
}

final class ModelUseLease {
  ModelUseLease(this._onRelease);

  final Future<void> Function() _onRelease;
  Future<void>? _releaseFuture;

  Future<void> release() => _releaseFuture ??= _onRelease();

  static ModelUseLease noop() => ModelUseLease(() async {});
}

abstract class ModelStore {
  Future<List<AsrModel>> all();
  Future<AsrModel> get(String id);
  Future<AsrModel> download(
    String id, {
    Uri? sourceBaseUri,
    DownloadProgressCallback? onProgress,
    CancellationToken? cancellation,
  });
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
  });
  Future<AsrModel> load(
    XFile file, {
    required XFile vad,
    String? id,
    CancellationToken? cancellation,
  });
  Future<AsrModel> loadFromAsset(
    String assetKey, {
    required String vadAssetKey,
    String? package,
    String? id,
    CancellationToken? cancellation,
  });
  Future<List<AsrModel>> installed();
  Future<bool> isInstalled(String id);
  Future<void> warmup(AsrModel model, {CancellationToken? cancellation});
  Future<void> unload(AsrModel model);
  Future<void> remove(String id);
  Future<ModelUseLease> acquireForOperation(AsrModel model);
  Future<List<AsrLanguageInfo>> languageInfo({AsrModel? model}) async {
    final models = model == null ? await all() : [model];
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

  Future<LanguageDetection> detectNormalizedAudio(
    Float32List samples, {
    required AsrModel model,
    List<String>? candidates,
    CancellationToken? cancellation,
  }) async => throw const AsrException(
    AsrExceptionCode.runtimeUnavailable,
    'Language identification is unavailable on this runtime.',
  );

  Future<void> dispose();
}

abstract interface class TranscriptionBackend {
  Future<Transcript> transcribe(
    AudioSource source, {
    required AsrModel model,
    required String language,
    TranscriptionOptions options = const TranscriptionOptions(),
  });

  Stream<TranscriptUpdate> stream(
    PcmStreamAudioSource source, {
    required AsrModel model,
    required String language,
    bool lowCpu = false,
    String? context,
    AsrModel? paragraphModel,
  });
}

abstract interface class LanguageBackend {
  Future<List<AsrLanguageInfo>> all({AsrModel? model});
  Future<LanguageDetection> detect(
    AudioSource source, {
    required AsrModel model,
    List<String>? candidates,
    CancellationToken? cancellation,
  });
}

abstract interface class MetricsSource {
  Future<AsrSnapshot> snapshot({AsrModel? model});
  Stream<AsrSnapshot> stream({
    Duration interval = const Duration(seconds: 1),
    AsrModel? model,
  });
}

abstract interface class LogSource {
  Stream<AsrLogEvent> stream();
}

class UnavailableRuntimeBackend implements RuntimeBackend {
  UnavailableRuntimeBackend(
    this.info, {
    Object? ownerToken,
    TranscriptionBackend? transcriber,
    LogSource? logs,
  }) : modelStore = _UnavailableModelStore(),
       ownerToken = ownerToken ?? Object(),
       transcriber = transcriber ?? _UnavailableTranscriptionBackend(),
       languages = _UnavailableLanguageBackend(),
       metrics = _UnavailableMetricsSource(),
       logs = logs ?? _UnavailableLogSource();

  final RuntimeInfo info;

  @override
  final Object ownerToken;

  @override
  RuntimeBackendKind get kind => info.backend;

  @override
  final ModelStore modelStore;

  @override
  final TranscriptionBackend transcriber;

  @override
  final LanguageBackend languages;

  @override
  final MetricsSource metrics;

  @override
  final LogSource logs;

  @override
  Future<RuntimeInfo> getInfo() async => info;

  @override
  Future<void> dispose() async {}
}

Never _runtimeUnavailable() => throw const AsrException(
  AsrExceptionCode.runtimeUnavailable,
  'The TinyASR runtime is not available in this package build.',
);

Stream<T> _unavailableStream<T>() => Stream<T>.error(
  const AsrException(
    AsrExceptionCode.runtimeUnavailable,
    'The TinyASR runtime is not available in this package build.',
  ),
);

final class _UnavailableModelStore extends ModelStore {
  @override
  Future<List<AsrModel>> all() async => _runtimeUnavailable();

  @override
  Future<AsrModel> get(String id) async => _runtimeUnavailable();

  @override
  Future<AsrModel> download(
    String id, {
    Uri? sourceBaseUri,
    DownloadProgressCallback? onProgress,
    CancellationToken? cancellation,
  }) async => _runtimeUnavailable();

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
  }) async => _runtimeUnavailable();

  @override
  Future<AsrModel> load(
    XFile file, {
    required XFile vad,
    String? id,
    CancellationToken? cancellation,
  }) async => _runtimeUnavailable();

  @override
  Future<AsrModel> loadFromAsset(
    String assetKey, {
    required String vadAssetKey,
    String? package,
    String? id,
    CancellationToken? cancellation,
  }) async => _runtimeUnavailable();

  @override
  Future<List<AsrModel>> installed() async => _runtimeUnavailable();

  @override
  Future<bool> isInstalled(String id) async => _runtimeUnavailable();

  @override
  Future<void> warmup(
    AsrModel model, {
    CancellationToken? cancellation,
  }) async => _runtimeUnavailable();

  @override
  Future<void> unload(AsrModel model) async => _runtimeUnavailable();

  @override
  Future<void> remove(String id) async => _runtimeUnavailable();

  @override
  Future<ModelUseLease> acquireForOperation(AsrModel model) async =>
      ModelUseLease.noop();

  @override
  Future<void> dispose() async {}
}

final class _UnavailableTranscriptionBackend implements TranscriptionBackend {
  @override
  Future<Transcript> transcribe(
    AudioSource source, {
    required AsrModel model,
    required String language,
    TranscriptionOptions options = const TranscriptionOptions(),
  }) async => _runtimeUnavailable();

  @override
  Stream<TranscriptUpdate> stream(
    PcmStreamAudioSource source, {
    required AsrModel model,
    required String language,
    bool lowCpu = false,
    String? context,
    AsrModel? paragraphModel,
  }) => _unavailableStream();
}

final class _UnavailableLanguageBackend implements LanguageBackend {
  @override
  Future<List<AsrLanguageInfo>> all({AsrModel? model}) async =>
      _runtimeUnavailable();

  @override
  Future<LanguageDetection> detect(
    AudioSource source, {
    required AsrModel model,
    List<String>? candidates,
    CancellationToken? cancellation,
  }) async => _runtimeUnavailable();
}

final class _UnavailableMetricsSource implements MetricsSource {
  @override
  Future<AsrSnapshot> snapshot({AsrModel? model}) async =>
      _runtimeUnavailable();

  @override
  Stream<AsrSnapshot> stream({
    Duration interval = const Duration(seconds: 1),
    AsrModel? model,
  }) => _unavailableStream();
}

final class _UnavailableLogSource implements LogSource {
  @override
  Stream<AsrLogEvent> stream() => _unavailableStream();
}
