import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

import '../../cancellation/cancellation_token.dart';
import '../../errors/asr_exception.dart';
import '../../language/asr_language.dart';
import '../../transcribe/transcript.dart';
import '../../transcribe/transcription_events.dart';
import '../../transcribe/transcription_session.dart';
import 'web_runtime_assets.dart';

const int _protocolVersion = 1;
const int _tinyAsrApiVersion = 10;
const int _maxPcmSamples = 32000;
const int _maxCompressedAudioBytes = 16 * 1024 * 1024;
const int _maxCompressedAudioSamples = 16000 * 60;

/// A dedicated JS typed-array buffer that the client may transfer to its worker.
///
/// The copy from [source] happens before posting the message. The buffer is
/// private to this operation, so transferring it cannot detach caller-owned
/// data. Constructing the view over a JS-owned buffer also avoids the extra
/// typed-data conversion clone used by the Dart-Wasm compiler.
final class _WebTransferBuffer {
  const _WebTransferBuffer(this.value, this.buffer);

  factory _WebTransferBuffer.bytes(Uint8List source) {
    final buffer = JSArrayBuffer(source.length);
    final view = JSUint8Array(buffer);
    view.toDart.setRange(0, source.length, source);
    return _WebTransferBuffer(view, buffer);
  }

  factory _WebTransferBuffer.floats(
    Float32List source, {
    int start = 0,
    int? end,
  }) {
    final stop = end ?? source.length;
    final length = stop - start;
    final buffer = JSArrayBuffer(length * Float32List.bytesPerElement);
    final view = JSFloat32Array(buffer);
    view.toDart.setRange(0, length, source, start);
    return _WebTransferBuffer(view, buffer);
  }

  final JSAny value;
  final JSArrayBuffer buffer;
}

/// A capability snapshot that does not start a worker or load an artifact.
final class WebRuntimeCapabilities {
  const WebRuntimeCapabilities({
    required this.workerAvailable,
    required this.simd128Available,
    required this.secureContext,
  });

  final bool workerAvailable;
  final bool simd128Available;
  final bool secureContext;
}

/// A handle whose identity is scoped to one [WebWorkerClient].
final class WebWorkerModelHandle {
  WebWorkerModelHandle._(this._ownerToken, this._id, List<String> languages)
    : languages = List.unmodifiable(languages);

  final Object _ownerToken;
  final int _id;
  final List<String> languages;
  bool _released = false;
}

/// A TinyLID model identity owned by one [WebWorkerClient].
final class WebWorkerLanguageModelHandle {
  WebWorkerLanguageModelHandle._(
    this._ownerToken,
    this._id,
    List<String> languages,
  ) : languages = List.unmodifiable(languages);

  final Object _ownerToken;
  final int _id;
  final List<String> languages;
  bool _released = false;
}

/// A recognition operation owned by one [WebWorkerClient].
final class WebWorkerRecognitionHandle {
  WebWorkerRecognitionHandle._(this._ownerToken, this._id, this._modelId);

  final Object _ownerToken;
  final String _id;
  final int _modelId;
  bool _released = false;
}

final class WebWorkerSegment {
  const WebWorkerSegment({
    required this.text,
    required this.start,
    required this.end,
    this.join = false,
  });

  final String text;
  final double start;
  final double end;
  final bool join;
}

/// Private static-JS-interop client for the TinyASR classic Web Worker.
///
/// The UI isolate only copies at most two seconds of PCM into each request.
/// The worker owns Wasm memory, C API pointers, model handles and file handles.
final class WebWorkerClient {
  WebWorkerClient._({required web.Worker worker, required String instanceId})
    : _worker = worker,
      _instanceId = instanceId {
    _worker.onmessage = ((web.MessageEvent event) {
      _onMessage(event.data);
    }).toJS;
    _worker.onerror = ((web.Event _) {
      _failWorker(
        const AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'The TinyASR Web Worker stopped unexpectedly.',
        ),
      );
    }).toJS;
    _worker.onmessageerror = ((web.MessageEvent _) {
      _failWorker(
        const AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'The TinyASR Web Worker returned an unreadable message.',
        ),
      );
    }).toJS;
  }

  final web.Worker _worker;
  final String _instanceId;
  final Object _ownerToken = Object();
  final Map<int, Completer<Object?>> _pending = {};
  int _nextRequestId = 0;
  bool _busy = false;
  bool _closing = false;
  bool _disposed = false;
  bool _workerFailed = false;
  int? _initialWasmMemoryBytes;
  int? _wasmMemoryBytesAfterLoad;
  int? _apiVersion;
  int? _effectiveThreads;
  String? _artifact;
  bool? _compressedAudioDecoderAvailable;
  Future<void>? _disposeFuture;
  Completer<void>? _busySettled;
  WebWorkerRecognitionHandle? _activeRecognition;
  final Set<WebWorkerModelHandle> _models = {};
  final Set<WebWorkerLanguageModelHandle> _languageModels = {};

  int? get apiVersion => _apiVersion;
  int? get effectiveThreads => _effectiveThreads;
  String? get artifact => _artifact;
  bool? get compressedAudioDecoderAvailable => _compressedAudioDecoderAvailable;

  static WebRuntimeCapabilities detectCapabilities() => WebRuntimeCapabilities(
    workerAvailable: globalContext.has('Worker'),
    simd128Available: web.WebAssembly.validate(_simdProbe.toJS),
    secureContext: web.window.isSecureContext,
  );

  /// Starts the baseline single-thread SIMD128 worker and checks the actual
  /// artifact's C API version before returning a client.
  static Future<WebWorkerClient> start({
    required Uri workerUrl,
    required Uri wasmUrl,
    String? expectedWorkerBuildId,
    String? expectedWasmSha256,
    @visibleForTesting WebRuntimeCapabilities? capabilitiesForTesting,
  }) async {
    final capabilities = capabilitiesForTesting ?? detectCapabilities();
    if (!capabilities.workerAvailable) {
      throw const AsrException(
        AsrExceptionCode.unsupportedPlatform,
        'This browser does not provide dedicated Web Workers.',
      );
    }
    if (!capabilities.simd128Available) {
      throw const AsrException(
        AsrExceptionCode.unsupportedPlatform,
        'The pinned TinyASR Wasm artifact requires SIMD128.',
      );
    }

    final instanceId = _newInstanceId();
    web.Worker worker;
    try {
      worker = web.Worker(
        workerUrl.toString().toJS,
        web.WorkerOptions(type: 'classic', name: 'flutter-tinyasr'),
      );
    } catch (error) {
      throw AsrException(
        AsrExceptionCode.runtimeUnavailable,
        'The TinyASR Web Worker could not start.',
        cause: error,
      );
    }

    final client = WebWorkerClient._(worker: worker, instanceId: instanceId);
    try {
      final arguments = <String, JSAny?>{'wasmUrl': wasmUrl.toString().toJS};
      if (expectedWorkerBuildId case final buildId?) {
        arguments['expectedWorkerBuildId'] = buildId.toJS;
      }
      if (expectedWasmSha256 case final wasmSha256?) {
        arguments['expectedWasmSha256'] = wasmSha256.toJS;
      }
      final response = await client
          ._send('initialize', arguments: arguments)
          .timeout(const Duration(seconds: 30));
      final value = _map(response);
      final apiVersion = _integer(value['apiVersion']);
      if (apiVersion != _tinyAsrApiVersion) {
        throw const AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'The TinyASR Wasm API version did not match the pinned API.',
        );
      }
      final effectiveThreads = _integer(value['effectiveThreads']);
      if (effectiveThreads != 1 || value['artifact'] != 'tinyasr.wasm') {
        throw const AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'The TinyASR Web Worker selected an unsupported runtime artifact.',
        );
      }
      final compressedAudioDecoderAvailable =
          value['compressedAudioDecoderAvailable'];
      if (compressedAudioDecoderAvailable is! bool) {
        throw AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'The TinyASR Web Worker returned an invalid decoder capability type (${compressedAudioDecoderAvailable.runtimeType}).',
        );
      }
      if ((expectedWorkerBuildId != null &&
              value['workerBuildId'] != expectedWorkerBuildId) ||
          (expectedWasmSha256 != null &&
              value['wasmSha256'] != expectedWasmSha256)) {
        throw const AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'The TinyASR Web runtime assets did not match the package manifest.',
        );
      }
      client._apiVersion = apiVersion;
      client._effectiveThreads = effectiveThreads;
      client._artifact = value['artifact'] as String;
      client._compressedAudioDecoderAvailable = compressedAudioDecoderAvailable;
      client._initialWasmMemoryBytes = _integer(value['memoryBytes']);
      return client;
    } catch (error) {
      client._worker.terminate();
      client._disposed = true;
      if (error is AsrException) rethrow;
      throw AsrException(
        AsrExceptionCode.runtimeUnavailable,
        'The TinyASR Web Worker could not initialize.',
        cause: error,
      );
    }
  }

  /// Starts the versioned worker and Wasm assets shipped by this package.
  static Future<WebWorkerClient> startPackaged({Uri? applicationBase}) async {
    final assets = await WebRuntimeAssets.load(
      applicationBase: applicationBase,
    );
    return start(
      workerUrl: assets.workerUrl,
      wasmUrl: assets.wasmUrl,
      expectedWorkerBuildId: assets.workerBuildId,
      expectedWasmSha256: assets.wasmSha256,
    );
  }

  Future<Float32List> decodeAudio(
    Uint8List encoded, {
    CancellationToken? cancellation,
  }) async {
    if (encoded.isEmpty) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'Encoded audio must contain at least one byte.',
      );
    }
    if (encoded.length > _maxCompressedAudioBytes) {
      throw AsrException(
        AsrExceptionCode.bufferOverflow,
        'Encoded audio is over the 16 MiB complete-file limit.',
        diagnostic: AsrDiagnosticData(
          stage: AsrDiagnosticStage.encodedInputLimit,
          inputBytes: encoded.length,
        ),
      );
    }
    _enterCommand();
    try {
      if (cancellation?.isCancelled ?? false) _throwCancelled();
      if (_compressedAudioDecoderAvailable == false) {
        throw const AsrException(
          AsrExceptionCode.unsupportedAudioFormat,
          'This Web runtime does not include compressed audio decoding.',
        );
      }
      final encodedTransfer = _WebTransferBuffer.bytes(encoded);
      final response = _map(
        await _send(
          'decodeAudio',
          arguments: {'encoded': encodedTransfer.value},
          transferables: [encodedTransfer.buffer],
        ),
      );
      if (cancellation?.isCancelled ?? false) _throwCancelled();
      final rawSamples = response['samples'];
      final Float32List samples;
      if (rawSamples is Float32List) {
        samples = rawSamples;
      } else if (rawSamples is List<Object?> &&
          rawSamples.every((sample) => sample is num)) {
        samples = Float32List.fromList(
          rawSamples.cast<num>().map((sample) => sample.toDouble()).toList(),
        );
      } else {
        throw const AsrException(
          AsrExceptionCode.nativeError,
          'The Web worker returned invalid decoded audio.',
        );
      }
      if (samples.isEmpty || samples.length > _maxCompressedAudioSamples) {
        throw const AsrException(
          AsrExceptionCode.nativeError,
          'The Web worker returned decoded audio outside the supported bound.',
        );
      }
      return samples;
    } finally {
      _leaveCommand();
    }
  }

  Future<WebWorkerModelHandle> loadModel(
    Uint8List recognizer,
    Uint8List vad, {
    CancellationToken? cancellation,
  }) async {
    _enterCommand();
    try {
      if (cancellation?.isCancelled ?? false) _throwCancelled();
      if (_models.isNotEmpty) {
        throw const AsrException(
          AsrExceptionCode.resourceBusy,
          'This Web Worker already owns a loaded model.',
        );
      }
      // Dedicated SDK-owned buffers preserve caller ownership and can be
      // transferred without a second structured-clone copy.
      final recognizerTransfer = _WebTransferBuffer.bytes(recognizer);
      final vadTransfer = _WebTransferBuffer.bytes(vad);
      final value = await _send(
        'loadModel',
        arguments: {
          'recognizer': recognizerTransfer.value,
          'vad': vadTransfer.value,
        },
        transferables: [recognizerTransfer.buffer, vadTransfer.buffer],
      );
      final response = _map(value);
      final modelId = _integer(response['modelId']);
      final languages = _strings(response['languages']);
      _wasmMemoryBytesAfterLoad = _integer(response['memoryBytes']);
      if (cancellation?.isCancelled ?? false) {
        final model = WebWorkerModelHandle._(_ownerToken, modelId, languages);
        await _send('unloadModel', arguments: {'modelId': model._id.toJS});
        _throwCancelled();
      }
      final model = WebWorkerModelHandle._(_ownerToken, modelId, languages);
      _models.add(model);
      return model;
    } finally {
      _leaveCommand();
    }
  }

  Future<WebWorkerLanguageModelHandle> loadLanguageModel(
    Uint8List tinylid,
    Uint8List vad, {
    CancellationToken? cancellation,
  }) async {
    _enterCommand();
    try {
      if (cancellation?.isCancelled ?? false) _throwCancelled();
      if (tinylid.isEmpty || vad.isEmpty) {
        throw const AsrException(
          AsrExceptionCode.invalidModelSource,
          'TinyLID and VAD model bytes must not be empty.',
        );
      }
      final tinylidTransfer = _WebTransferBuffer.bytes(tinylid);
      final vadTransfer = _WebTransferBuffer.bytes(vad);
      final value = await _send(
        'loadLanguageModel',
        arguments: {'tinylid': tinylidTransfer.value, 'vad': vadTransfer.value},
        transferables: [tinylidTransfer.buffer, vadTransfer.buffer],
      );
      final response = _map(value);
      final modelId = _integer(response['modelId']);
      final languages = _strings(response['languages']);
      if (languages.isEmpty) {
        throw const AsrException(
          AsrExceptionCode.modelCorrupted,
          'TinyLID returned no language codes.',
        );
      }
      final model = WebWorkerLanguageModelHandle._(
        _ownerToken,
        modelId,
        languages,
      );
      if (cancellation?.isCancelled ?? false) {
        await _send(
          'unloadLanguageModel',
          arguments: {'modelId': modelId.toJS},
        );
        _throwCancelled();
      }
      _languageModels.add(model);
      return model;
    } finally {
      _leaveCommand();
    }
  }

  Future<LanguageDetection> detectLanguage(
    WebWorkerLanguageModelHandle model,
    Float32List samples, {
    List<String>? candidates,
    CancellationToken? cancellation,
  }) async {
    _checkLanguageModel(model);
    if (samples.isEmpty || samples.length > 30 * 16000) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'TinyLID requires up to 30 seconds of normalized mono PCM.',
      );
    }
    _enterCommand();
    try {
      if (cancellation?.isCancelled ?? false) _throwCancelled();
      final samplesTransfer = _WebTransferBuffer.floats(samples);
      final value = await _send(
        'detectLanguage',
        arguments: {
          'modelId': model._id.toJS,
          'samples': samplesTransfer.value,
          if (candidates != null) 'candidates': candidates.join(',').toJS,
        },
        transferables: [samplesTransfer.buffer],
      );
      final result = _map(value);
      if (cancellation?.isCancelled ?? false) _throwCancelled();
      final rawLanguage = result['language'];
      final rawProbability = result['probability'];
      final hasSpeech = result['hasSpeech'];
      if ((rawLanguage != null && rawLanguage is! String) ||
          (rawProbability != null && rawProbability is! num) ||
          hasSpeech is! bool) {
        throw const AsrException(
          AsrExceptionCode.nativeError,
          'The Web worker returned an invalid language detection result.',
        );
      }
      return LanguageDetection(
        language: rawLanguage as String?,
        probability: (rawProbability as num?)?.toDouble(),
        hasSpeech: hasSpeech,
      );
    } finally {
      _leaveCommand();
    }
  }

  Future<void> unloadLanguageModel(WebWorkerLanguageModelHandle model) async {
    _checkLanguageModel(model);
    _enterCommand();
    try {
      await _send(
        'unloadLanguageModel',
        arguments: {'modelId': model._id.toJS},
      );
      model._released = true;
      _languageModels.remove(model);
    } finally {
      _leaveCommand();
    }
  }

  Future<List<WebWorkerSegment>> recognizePcm(
    WebWorkerModelHandle model,
    String language,
    Float32List pcm, {
    CancellationToken? cancellation,
  }) async {
    _checkModel(model);
    if (language.trim().isEmpty) {
      throw const AsrException(
        AsrExceptionCode.unsupportedLanguage,
        'An explicit recognition language is required.',
      );
    }
    if (pcm.isEmpty) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'PCM input must contain at least one sample.',
      );
    }

    _enterCommand();
    WebWorkerRecognitionHandle? recognition;
    var stoppedWatching = false;
    try {
      if (cancellation?.isCancelled ?? false) _throwCancelled();
      final begin = await _send(
        'beginRecognition',
        arguments: {'modelId': model._id.toJS, 'language': language.toJS},
      );
      recognition = WebWorkerRecognitionHandle._(
        _ownerToken,
        _string(_map(begin)['operationId']),
        model._id,
      );
      _activeRecognition = recognition;

      if (cancellation != null) {
        unawaited(
          cancellation.whenCancelled.then((_) {
            if (!stoppedWatching && !recognition!._released) {
              _cancelRecognitionInBackground(recognition);
            }
          }),
        );
      }

      final segments = <WebWorkerSegment>[];
      for (var start = 0; start < pcm.length; start += _maxPcmSamples) {
        if (cancellation?.isCancelled ?? false) _throwCancelled();
        final end = (start + _maxPcmSamples < pcm.length)
            ? start + _maxPcmSamples
            : pcm.length;
        final chunkTransfer = _WebTransferBuffer.floats(
          pcm,
          start: start,
          end: end,
        );
        final result = await _send(
          'pushPcm',
          arguments: {
            'operationId': recognition._id.toJS,
            'samples': chunkTransfer.value,
          },
          transferables: [chunkTransfer.buffer],
        );
        segments.addAll(_segments(_map(result)['segments']));
      }
      if (cancellation?.isCancelled ?? false) _throwCancelled();
      final finished = await _send(
        'finishRecognition',
        arguments: {'operationId': recognition._id.toJS},
      );
      segments.addAll(_segments(_map(finished)['segments']));
      recognition._released = true;
      _activeRecognition = null;
      return segments;
    } catch (error) {
      if (recognition != null && !recognition._released && !_workerFailed) {
        try {
          await _cancelRecognition(recognition);
        } on Object {
          // The original recognition error is the useful failure.
        }
      }
      rethrow;
    } finally {
      stoppedWatching = true;
      _leaveCommand();
    }
  }

  Future<WebWorkerTranscriptionSession> startRecognition(
    WebWorkerModelHandle model,
    String language, {
    CancellationToken? cancellation,
    String? context,
    Uint8List? paragraphModel,
  }) async {
    _checkModel(model);
    if (language.trim().isEmpty) {
      throw const AsrException(
        AsrExceptionCode.unsupportedLanguage,
        'An explicit recognition language is required.',
      );
    }
    if (cancellation?.isCancelled ?? false) _throwCancelled();
    _enterCommand();
    try {
      if (_activeRecognition != null) {
        throw const AsrException(
          AsrExceptionCode.resourceBusy,
          'The Web worker already has an active recognition session.',
        );
      }
      final paragraphTransfer = paragraphModel == null
          ? null
          : _WebTransferBuffer.bytes(paragraphModel);
      final begin = await _send(
        'beginRecognition',
        arguments: {
          'modelId': model._id.toJS,
          'language': language.toJS,
          if (context != null) 'context': context.toJS,
          if (paragraphTransfer != null)
            'paragraphModel': paragraphTransfer.value,
        },
        transferables: [
          if (paragraphTransfer != null) paragraphTransfer.buffer,
        ],
      );
      final recognition = WebWorkerRecognitionHandle._(
        _ownerToken,
        _string(_map(begin)['operationId']),
        model._id,
      );
      _activeRecognition = recognition;
      if (cancellation?.isCancelled ?? false) {
        await _cancelRecognition(recognition);
        _throwCancelled();
      }
      return WebWorkerTranscriptionSession._(this, recognition);
    } finally {
      _leaveCommand();
    }
  }

  Future<WebWorkerLiveSession> startLiveSession(
    WebWorkerModelHandle model,
    String language, {
    required bool lowCpu,
    String? context,
    Uint8List? paragraphModel,
  }) async {
    _checkModel(model);
    if (language.trim().isEmpty) {
      throw const AsrException(
        AsrExceptionCode.unsupportedLanguage,
        'An explicit recognition language is required.',
      );
    }
    if (_activeRecognition != null) {
      throw const AsrException(
        AsrExceptionCode.resourceBusy,
        'The Web worker already has an active recognition session.',
      );
    }
    _enterCommand();
    try {
      final paragraphTransfer = paragraphModel == null
          ? null
          : _WebTransferBuffer.bytes(paragraphModel);
      final begin = await _send(
        'beginLiveSession',
        arguments: {
          'modelId': model._id.toJS,
          'language': language.toJS,
          'lowCpu': lowCpu.toJS,
          if (context != null) 'context': context.toJS,
          if (paragraphTransfer != null)
            'paragraphModel': paragraphTransfer.value,
        },
        transferables: [
          if (paragraphTransfer != null) paragraphTransfer.buffer,
        ],
      );
      final recognition = WebWorkerRecognitionHandle._(
        _ownerToken,
        _string(_map(begin)['operationId']),
        model._id,
      );
      _activeRecognition = recognition;
      return WebWorkerLiveSession._(this, recognition);
    } finally {
      _leaveCommand();
    }
  }

  Future<List<TranscriptionEvent>> pushLiveSession(
    WebWorkerRecognitionHandle recognition,
    Float32List samples,
  ) async {
    _checkRecognition(recognition);
    if (samples.isEmpty || samples.length > _maxPcmSamples) {
      throw AsrException(
        AsrExceptionCode.bufferOverflow,
        'A Web live PCM chunk must contain between 1 and 32,000 samples.',
        diagnostic: AsrDiagnosticData(
          stage: AsrDiagnosticStage.webRequestLimit,
          inputBytes: samples.length * 4,
          inFlightSamples: samples.length,
        ),
      );
    }
    _enterCommand();
    try {
      final chunkTransfer = _WebTransferBuffer.floats(samples);
      final value = await _send(
        'pushLivePcm',
        arguments: {
          'operationId': recognition._id.toJS,
          'samples': chunkTransfer.value,
        },
        transferables: [chunkTransfer.buffer],
      );
      return TranscriptionEvent.parseList(_map(value)['events']);
    } catch (error) {
      if (!recognition._released && !_workerFailed) {
        try {
          await _cancelRecognition(recognition);
        } on Object {
          // Keep the request failure visible while releasing the session.
        }
      }
      rethrow;
    } finally {
      _leaveCommand();
    }
  }

  Future<List<TranscriptionEvent>> finishLiveSession(
    WebWorkerRecognitionHandle recognition,
  ) async {
    _checkRecognition(recognition);
    _enterCommand();
    try {
      final value = await _send(
        'finishLiveSession',
        arguments: {'operationId': recognition._id.toJS},
      );
      return TranscriptionEvent.parseList(_map(value)['events']);
    } catch (error) {
      if (!recognition._released && !_workerFailed) {
        try {
          await _cancelRecognition(recognition);
        } on Object {
          // Keep the request failure visible while releasing the session.
        }
      }
      rethrow;
    } finally {
      recognition._released = true;
      if (identical(_activeRecognition, recognition)) _activeRecognition = null;
      _leaveCommand();
    }
  }

  Future<void> cancelLiveSession(WebWorkerRecognitionHandle recognition) =>
      _cancelRecognition(recognition);

  Future<List<WebWorkerSegment>> pushRecognition(
    WebWorkerRecognitionHandle recognition,
    Float32List samples, {
    CancellationToken? cancellation,
  }) async {
    _checkRecognition(recognition);
    if (samples.isEmpty || samples.length > _maxPcmSamples) {
      throw AsrException(
        AsrExceptionCode.bufferOverflow,
        'A Web recognition chunk must contain between 1 and 32,000 samples.',
        diagnostic: AsrDiagnosticData(
          stage: AsrDiagnosticStage.webRequestLimit,
          inputBytes: samples.length * 4,
          inFlightSamples: samples.length,
        ),
      );
    }
    if (cancellation?.isCancelled ?? false) _throwCancelled();
    _enterCommand();
    var stoppedWatching = false;
    try {
      if (cancellation != null) {
        unawaited(
          cancellation.whenCancelled.then((_) {
            if (!stoppedWatching && !recognition._released) {
              _cancelRecognitionInBackground(recognition);
            }
          }),
        );
      }
      final chunkTransfer = _WebTransferBuffer.floats(samples);
      final result = await _send(
        'pushPcm',
        arguments: {
          'operationId': recognition._id.toJS,
          'samples': chunkTransfer.value,
        },
        transferables: [chunkTransfer.buffer],
      );
      if (cancellation?.isCancelled ?? false) _throwCancelled();
      return _segments(_map(result)['segments']);
    } catch (error) {
      if (!recognition._released && !_workerFailed) {
        try {
          await _cancelRecognition(recognition);
        } on Object {
          // Keep the request failure visible while releasing the session.
        }
      }
      rethrow;
    } finally {
      stoppedWatching = true;
      _leaveCommand();
    }
  }

  Future<List<WebWorkerSegment>> finishRecognition(
    WebWorkerRecognitionHandle recognition, {
    CancellationToken? cancellation,
  }) async {
    _checkRecognition(recognition);
    if (cancellation?.isCancelled ?? false) _throwCancelled();
    _enterCommand();
    var stoppedWatching = false;
    try {
      if (cancellation != null) {
        unawaited(
          cancellation.whenCancelled.then((_) {
            if (!stoppedWatching && !recognition._released) {
              _cancelRecognitionInBackground(recognition);
            }
          }),
        );
      }
      final result = await _send(
        'finishRecognition',
        arguments: {'operationId': recognition._id.toJS},
      );
      if (cancellation?.isCancelled ?? false) _throwCancelled();
      final segments = _segments(_map(result)['segments']);
      recognition._released = true;
      if (identical(_activeRecognition, recognition)) _activeRecognition = null;
      return segments;
    } catch (error) {
      if (!recognition._released && !_workerFailed) {
        try {
          await _cancelRecognition(recognition);
        } on Object {
          // Keep the request failure visible while releasing the session.
        }
      }
      rethrow;
    } finally {
      stoppedWatching = true;
      _leaveCommand();
    }
  }

  Future<void> cancelRecognition(WebWorkerRecognitionHandle recognition) =>
      _cancelRecognition(recognition);

  Future<void> unloadModel(WebWorkerModelHandle model) async {
    _checkModel(model);
    if (_activeRecognition?._modelId == model._id) {
      throw const AsrException(
        AsrExceptionCode.modelInUse,
        'The Web model is used by an active recognition operation.',
      );
    }
    _enterCommand();
    try {
      await _send('unloadModel', arguments: {'modelId': model._id.toJS});
      model._released = true;
      _models.remove(model);
    } finally {
      _leaveCommand();
    }
  }

  Future<int?> readWasmLinearMemoryBytes() async {
    return _wasmMemoryBytesAfterLoad ?? _initialWasmMemoryBytes;
  }

  Future<void> _cancelRecognition(
    WebWorkerRecognitionHandle recognition,
  ) async {
    if (recognition._released || _workerFailed || _disposed) return;
    _checkRecognition(recognition, allowClosing: true);
    try {
      await _send(
        'cancel',
        arguments: {'operationId': recognition._id.toJS},
        allowClosing: true,
      );
    } finally {
      recognition._released = true;
      if (identical(_activeRecognition, recognition)) _activeRecognition = null;
    }
  }

  void _cancelRecognitionInBackground(WebWorkerRecognitionHandle recognition) {
    unawaited(
      _cancelRecognition(recognition)
          .then<void>((_) {}, onError: (Object _, StackTrace __) {}),
    );
  }

  Future<void> dispose() => _disposeFuture ??= _dispose();

  /// Local evidence hook used by the browser smoke target.
  int? get initialWasmMemoryBytesForSmoke => _initialWasmMemoryBytes;

  /// Local evidence hook used by the browser smoke target.
  int? get wasmMemoryBytesAfterLoadForSmoke => _wasmMemoryBytesAfterLoad;

  Future<void> _dispose() async {
    if (_disposed) return;
    _closing = true;
    final recognition = _activeRecognition;
    if (recognition != null && !recognition._released && !_workerFailed) {
      try {
        await _cancelRecognition(recognition);
      } on Object {
        // A crash settles the pending requests; disposal still terminates it.
      }
    }
    final busySettled = _busySettled;
    if (busySettled != null) await busySettled.future;
    if (!_workerFailed) {
      try {
        await _send(
          'dispose',
          allowClosing: true,
        ).timeout(const Duration(seconds: 10));
      } on Object {
        _failWorker(
          const AsrException(
            AsrExceptionCode.runtimeUnavailable,
            'The TinyASR Web Worker did not settle during disposal.',
          ),
        );
      }
    }
    _worker.terminate();
    _disposed = true;
    for (final model in _models) {
      model._released = true;
    }
    _models.clear();
    for (final model in _languageModels) {
      model._released = true;
    }
    _languageModels.clear();
  }

  void _enterCommand() {
    _ensureOpen();
    if (_busy) {
      throw const AsrException(
        AsrExceptionCode.resourceBusy,
        'The Web runtime already has an active request.',
      );
    }
    _busy = true;
    _busySettled = Completer<void>();
  }

  void _leaveCommand() {
    _busy = false;
    _busySettled?.complete();
    _busySettled = null;
  }

  void _checkModel(WebWorkerModelHandle model) {
    _ensureOpen();
    if (!identical(model._ownerToken, _ownerToken)) {
      throw const AsrException(
        AsrExceptionCode.modelNotOwned,
        'The Web model belongs to a different SDK instance.',
      );
    }
    if (model._released || !_models.contains(model)) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The Web model handle is no longer active.',
      );
    }
  }

  void _checkLanguageModel(WebWorkerLanguageModelHandle model) {
    _ensureOpen();
    if (!identical(model._ownerToken, _ownerToken)) {
      throw const AsrException(
        AsrExceptionCode.modelNotOwned,
        'The Web TinyLID model belongs to a different SDK instance.',
      );
    }
    if (model._released || !_languageModels.contains(model)) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The Web TinyLID model handle is no longer active.',
      );
    }
  }

  void _checkRecognition(
    WebWorkerRecognitionHandle recognition, {
    bool allowClosing = false,
  }) {
    if (!allowClosing) _ensureOpen();
    if (!identical(recognition._ownerToken, _ownerToken)) {
      throw const AsrException(
        AsrExceptionCode.modelNotOwned,
        'The Web recognition handle belongs to a different SDK instance.',
      );
    }
    if (recognition._released || !identical(_activeRecognition, recognition)) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The Web recognition operation is no longer active.',
      );
    }
  }

  void _ensureOpen() {
    if (_closing || _disposed) {
      throw const AsrException(
        AsrExceptionCode.engineDisposed,
        'The Web runtime is disposing or disposed.',
      );
    }
    if (_workerFailed) {
      throw const AsrException(
        AsrExceptionCode.runtimeUnavailable,
        'The TinyASR Web Worker is no longer running.',
      );
    }
  }

  Future<Object?> _send(
    String method, {
    Map<String, JSAny?> arguments = const {},
    List<JSObject> transferables = const [],
    bool allowClosing = false,
  }) {
    if (!allowClosing) _ensureOpen();
    if (_workerFailed || _disposed) {
      return Future<Object?>.error(
        const AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'The TinyASR Web Worker is no longer running.',
        ),
      );
    }
    final id = ++_nextRequestId;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    final message = JSObject();
    message['protocolVersion'] = _protocolVersion.toJS;
    message['instanceId'] = _instanceId.toJS;
    message['id'] = id.toJS;
    message['method'] = method.toJS;
    for (final entry in arguments.entries) {
      message[entry.key] = entry.value;
    }
    try {
      if (transferables.isEmpty) {
        _worker.postMessage(message);
      } else {
        _worker.postMessage(message, transferables.toJS);
      }
    } catch (error) {
      _pending.remove(id);
      completer.completeError(
        AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'The TinyASR Web Worker request could not be sent.',
          cause: error,
        ),
      );
    }
    return completer.future;
  }

  void _onMessage(JSAny? data) {
    final decoded = data.dartify();
    if (decoded is! Map<Object?, Object?>) {
      _failWorker(
        const AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'The TinyASR Web Worker returned an invalid protocol message.',
        ),
      );
      return;
    }
    final id = _positiveInteger(decoded['id']);
    final completer = id == null ? null : _pending[id];
    if (_positiveInteger(decoded['protocolVersion']) != _protocolVersion ||
        decoded['instanceId'] != _instanceId ||
        id == null ||
        completer == null ||
        decoded['ok'] is! bool) {
      _failWorker(
        const AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'The TinyASR Web Worker returned a mismatched protocol response.',
        ),
      );
      return;
    }
    final memoryBytes = _positiveInteger(decoded['memoryBytes']);
    if (memoryBytes != null) {
      _wasmMemoryBytesAfterLoad = memoryBytes;
    }
    if (decoded['ok'] == true) {
      _pending.remove(id);
      completer.complete(decoded['value']);
      return;
    }
    final error = decoded['error'];
    if (error is! Map<Object?, Object?> || error['code'] is! String) {
      _failWorker(
        const AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'The TinyASR Web Worker returned an invalid error response.',
        ),
      );
      return;
    }
    _pending.remove(id);
    completer.completeError(
      AsrException(
        _errorCode(error['code'] as String),
        error['message'] is String
            ? error['message'] as String
            : 'TinyASR worker request failed.',
        diagnostic:
            _errorCode(error['code'] as String) ==
                AsrExceptionCode.bufferOverflow
            ? const AsrDiagnosticData(
                stage: AsrDiagnosticStage.workerDecodeLimit,
              )
            : null,
      ),
    );
  }

  void _failWorker(AsrException error) {
    if (_workerFailed) return;
    _workerFailed = true;
    _worker.terminate();
    for (final completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
    _pending.clear();
    final recognition = _activeRecognition;
    if (recognition != null) recognition._released = true;
    _activeRecognition = null;
    for (final model in _models) {
      model._released = true;
    }
    _models.clear();
    for (final model in _languageModels) {
      model._released = true;
    }
    _languageModels.clear();
  }

  static AsrExceptionCode _errorCode(String code) => switch (code) {
    'modelNotOwned' => AsrExceptionCode.modelNotOwned,
    'modelCorrupted' => AsrExceptionCode.modelCorrupted,
    'modelIncompatible' => AsrExceptionCode.modelIncompatible,
    'unsupportedLanguage' => AsrExceptionCode.unsupportedLanguage,
    'invalidModelSource' => AsrExceptionCode.invalidModelSource,
    'invalidAudio' => AsrExceptionCode.invalidAudio,
    'resourceBusy' => AsrExceptionCode.resourceBusy,
    'bufferOverflow' => AsrExceptionCode.bufferOverflow,
    'cancelled' => AsrExceptionCode.cancelled,
    'sessionClosed' => AsrExceptionCode.sessionClosed,
    'engineDisposed' => AsrExceptionCode.engineDisposed,
    'unsupportedPlatform' => AsrExceptionCode.unsupportedPlatform,
    'unsupportedAudioFormat' => AsrExceptionCode.unsupportedAudioFormat,
    'runtimeUnavailable' ||
    'protocolMismatch' => AsrExceptionCode.runtimeUnavailable,
    'insufficientStorage' => AsrExceptionCode.insufficientStorage,
    _ => AsrExceptionCode.nativeError,
  };

  static Map<Object?, Object?> _map(Object? value) {
    if (value is Map<Object?, Object?>) return value;
    throw const AsrException(
      AsrExceptionCode.runtimeUnavailable,
      'The TinyASR Web Worker returned an invalid value.',
    );
  }

  static int _integer(Object? value) {
    final integer = _positiveInteger(value);
    if (integer != null) return integer;
    throw const AsrException(
      AsrExceptionCode.runtimeUnavailable,
      'The TinyASR Web Worker returned an invalid positive integer.',
    );
  }

  // JavaScript numbers are doubles after dartify() in Dart Wasm. Accept only
  // exact positive safe integers for protocol IDs, versions, and measurements.
  static int? _positiveInteger(Object? value) {
    if (value is! num ||
        !value.isFinite ||
        value < 1 ||
        value > 9007199254740991) {
      return null;
    }
    final integer = value.toInt();
    return integer == value ? integer : null;
  }

  static List<String> _strings(Object? value) {
    if (value is List<Object?> && value.every((item) => item is String)) {
      return List.unmodifiable(value.cast<String>());
    }
    throw const AsrException(
      AsrExceptionCode.nativeError,
      'The Web worker returned invalid model language metadata.',
    );
  }

  static String _string(Object? value) {
    if (value is String && value.isNotEmpty) return value;
    throw const AsrException(
      AsrExceptionCode.runtimeUnavailable,
      'The TinyASR Web Worker returned an invalid operation identity.',
    );
  }

  static List<WebWorkerSegment> _segments(Object? value) {
    if (value is! List<Object?>) {
      throw const AsrException(
        AsrExceptionCode.runtimeUnavailable,
        'The TinyASR Web Worker returned invalid transcript segments.',
      );
    }
    return value
        .map((item) {
          if (item is! Map<Object?, Object?> ||
              item['text'] is! String ||
              item['start'] is! num ||
              item['end'] is! num) {
            throw const AsrException(
              AsrExceptionCode.runtimeUnavailable,
              'The TinyASR Web Worker returned an invalid transcript segment.',
            );
          }
          final start = (item['start'] as num).toDouble();
          final end = (item['end'] as num).toDouble();
          if (!start.isFinite ||
              !end.isFinite ||
              start < 0 ||
              end < start ||
              (item['join'] != null && item['join'] is! bool)) {
            throw const AsrException(
              AsrExceptionCode.runtimeUnavailable,
              'The TinyASR Web Worker returned invalid transcript metadata.',
            );
          }
          return WebWorkerSegment(
            text: item['text'] as String,
            start: start,
            end: end,
            join: item['join'] == true,
          );
        })
        .toList(growable: false);
  }

  static String _newInstanceId() =>
      'flutter-tinyasr-${DateTime.now().microsecondsSinceEpoch}-${_instanceSequence++}';
}

final class WebWorkerTranscriptionSession implements TranscriptionSession {
  WebWorkerTranscriptionSession._(this._worker, this._recognition);

  final WebWorkerClient _worker;
  final WebWorkerRecognitionHandle _recognition;

  @override
  Future<List<TranscriptWord>> push(
    Float32List samples, {
    CancellationToken? cancellation,
  }) async => _transcriptWords(
    await _worker.pushRecognition(
      _recognition,
      samples,
      cancellation: cancellation,
    ),
  );

  @override
  Future<List<TranscriptWord>> finish({
    CancellationToken? cancellation,
  }) async => _transcriptWords(
    await _worker.finishRecognition(_recognition, cancellation: cancellation),
  );

  @override
  Future<void> cancel() => _worker.cancelRecognition(_recognition);

  static List<TranscriptWord> _transcriptWords(
    List<WebWorkerSegment> segments,
  ) => segments
      .map(
        (segment) => TranscriptWord(
          text: segment.text,
          start: Duration(microseconds: (segment.start * 1000000).round()),
          end: Duration(microseconds: (segment.end * 1000000).round()),
          join: segment.join,
        ),
      )
      .toList(growable: false);
}

final class WebWorkerLiveSession implements LiveTranscriptionSession {
  WebWorkerLiveSession._(this._worker, this._recognition);

  final WebWorkerClient _worker;
  final WebWorkerRecognitionHandle _recognition;

  @override
  Future<List<TranscriptionEvent>> push(Float32List samples) =>
      _worker.pushLiveSession(_recognition, samples);

  @override
  Future<List<TranscriptionEvent>> finish() =>
      _worker.finishLiveSession(_recognition);

  @override
  Future<void> cancel() => _worker.cancelLiveSession(_recognition);
}

int _instanceSequence = 0;

void _throwCancelled() => throw const AsrException(
  AsrExceptionCode.cancelled,
  'The TinyASR Web operation was cancelled.',
);

// WebAssembly v1 module containing v128.const. This detects the baseline
// SIMD128 feature required by the pinned upstream web/build.sh.
final Uint8List _simdProbe = Uint8List.fromList([
  0x00,
  0x61,
  0x73,
  0x6d,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x05,
  0x01,
  0x60,
  0x00,
  0x01,
  0x7b,
  0x03,
  0x02,
  0x01,
  0x00,
  0x0a,
  0x16,
  0x01,
  0x14,
  0x00,
  0xfd,
  0x0c,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x0b,
]);
