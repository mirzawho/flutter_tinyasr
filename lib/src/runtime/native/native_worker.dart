import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import '../../cancellation/cancellation_token.dart';
import '../../errors/asr_exception.dart';
import '../../language/asr_language.dart';
import '../../transcribe/transcript.dart';
import '../../transcribe/transcription_events.dart';
import '../../transcribe/transcription_session.dart';
import 'native_worker_entrypoint.dart';

const int tinyAsrApiVersion = 10;
const int _maxCompressedAudioBytes = 16 * 1024 * 1024;

/// A model identity owned by one [NativeWorkerClient]. It never contains an
/// FFI pointer; the corresponding pointer stays inside the worker isolate.
final class NativeModelHandle {
  NativeModelHandle._(this._ownerToken, this._id);

  final Object _ownerToken;
  final int _id;
  bool _released = false;
}

final class NativeWorkerLanguageModelHandle {
  NativeWorkerLanguageModelHandle._(this._ownerToken, this._id, this.languages);

  final Object _ownerToken;
  final int _id;
  final List<String> languages;
  bool _released = false;
}

final class NativeWorkerRecognitionHandle {
  NativeWorkerRecognitionHandle._(this._ownerToken, this._id, this._modelId);

  final Object _ownerToken;
  final int _id;
  final int _modelId;
  bool _released = false;
}

final class NativeWorkerLiveSessionHandle {
  NativeWorkerLiveSessionHandle._(this._ownerToken, this._id, this._modelId);

  final Object _ownerToken;
  final int _id;
  final int _modelId;
  bool _released = false;
}

/// Serializes all native calls through one isolate that owns every FFI handle.
final class NativeWorkerClient {
  NativeWorkerClient._({
    required SendPort commandPort,
    required ReceivePort responsePort,
    required ReceivePort errorPort,
    required ReceivePort exitPort,
  }) : _commandPort = commandPort,
       _responsePort = responsePort,
       _errorPort = errorPort,
       _exitPort = exitPort {
    _responsePort.listen(_onResponse);
    _errorPort.listen(_onWorkerError);
    _exitPort.listen((_) {
      _isolateExited = true;
      if (!_isDisposed && !_expectExit) {
        _completePending(
          const AsrException(
            AsrExceptionCode.runtimeUnavailable,
            'The native worker stopped unexpectedly.',
          ),
        );
      }
    });
  }

  final Object _ownerToken = Object();
  final SendPort _commandPort;
  final ReceivePort _responsePort;
  final ReceivePort _errorPort;
  final ReceivePort _exitPort;
  int _nextRequestId = 0;
  int? _activeRequestId;
  int? _activeModelId;
  Completer<Object?>? _activeRequest;
  bool _isClosing = false;
  bool _isDisposed = false;
  bool _expectExit = false;
  bool _isolateExited = false;
  Future<void>? _disposeFuture;
  NativeWorkerRecognitionHandle? _activeRecognition;
  NativeWorkerLiveSessionHandle? _activeLiveSession;

  static Future<NativeWorkerClient> start() async {
    final readyPort = ReceivePort();
    final responsePort = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();
    Isolate? isolate;
    try {
      isolate = await Isolate.spawn<List<SendPort>>(
        nativeWorkerMain,
        [readyPort.sendPort, responsePort.sendPort],
        errorsAreFatal: true,
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
      );
      final commandPort = await readyPort.first.timeout(
        const Duration(seconds: 10),
      );
      if (commandPort is! SendPort) {
        throw StateError('The native worker did not publish a command port.');
      }
      readyPort.close();
      return NativeWorkerClient._(
        commandPort: commandPort,
        responsePort: responsePort,
        errorPort: errorPort,
        exitPort: exitPort,
      );
    } catch (error) {
      isolate?.kill(priority: Isolate.immediate);
      readyPort.close();
      responsePort.close();
      errorPort.close();
      exitPort.close();
      throw AsrException(
        AsrExceptionCode.runtimeUnavailable,
        'The native worker could not start.',
        cause: error,
      );
    }
  }

  Future<int> apiVersion() async {
    final value = await _request('version');
    if (value is! int) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The native worker returned an invalid API version.',
      );
    }
    return value;
  }

  Future<bool> hasCompressedAudioDecoder() async {
    final value = await _request('decoderAvailable');
    if (value is! bool) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The native worker returned an invalid decoder capability.',
      );
    }
    return value;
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
    if (cancellation?.isCancelled ?? false) _throwCancelled();
    final request = _request(
      'decodeAudio',
      arguments: {
        'encoded': TransferableTypedData.fromList([encoded]),
      },
    );
    final stopWatching = _watchCancellation(cancellation);
    try {
      final value = await request;
      if (value is! TransferableTypedData) {
        throw const AsrException(
          AsrExceptionCode.nativeError,
          'The native worker returned invalid decoded audio.',
        );
      }
      final samples = value.materialize().asFloat32List();
      if (samples.isEmpty || samples.length > 16_000 * 60) {
        throw const AsrException(
          AsrExceptionCode.nativeError,
          'The native worker returned decoded audio outside the supported bound.',
        );
      }
      return samples;
    } finally {
      stopWatching();
    }
  }

  Future<NativeModelHandle> loadModel(
    String recognizerPath,
    String vadPath, {
    CancellationToken? cancellation,
  }) async {
    if (cancellation?.isCancelled ?? false) _throwCancelled();
    final request = _request(
      'loadModel',
      arguments: {'recognizerPath': recognizerPath, 'vadPath': vadPath},
    );
    final stopWatching = _watchCancellation(cancellation);
    try {
      final value = await request;
      if (value is! int) {
        throw const AsrException(
          AsrExceptionCode.nativeError,
          'The native worker returned an invalid model handle.',
        );
      }
      return NativeModelHandle._(_ownerToken, value);
    } finally {
      stopWatching();
    }
  }

  Future<List<String>> modelLanguages(NativeModelHandle model) async {
    _checkModel(model);
    final value = await _request(
      'modelLanguages',
      arguments: {'modelId': model._id},
    );
    if (value is! List<Object?> || value.any((item) => item is! String)) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The native worker returned invalid model language metadata.',
      );
    }
    return List.unmodifiable(value.cast<String>());
  }

  Future<NativeWorkerLanguageModelHandle> loadLanguageModel(
    String tinylidPath,
    String vadPath, {
    CancellationToken? cancellation,
  }) async {
    if (cancellation?.isCancelled ?? false) _throwCancelled();
    final request = _request(
      'loadLanguageModel',
      arguments: {'tinylidPath': tinylidPath, 'vadPath': vadPath},
    );
    final stopWatching = _watchCancellation(cancellation);
    try {
      final value = await request;
      if (value is! Map<Object?, Object?> || value['modelId'] is! int) {
        throw const AsrException(
          AsrExceptionCode.nativeError,
          'The native worker returned an invalid TinyLID handle.',
        );
      }
      final modelId = value['modelId'] as int;
      final rawLanguages = value['languages'];
      if (rawLanguages is! List<Object?> ||
          rawLanguages.isEmpty ||
          rawLanguages.any((item) => item is! String || item.isEmpty)) {
        await _request('unloadLanguageModel', arguments: {'modelId': modelId});
        throw const AsrException(
          AsrExceptionCode.nativeError,
          'The native worker returned invalid TinyLID language metadata.',
        );
      }
      final handle = NativeWorkerLanguageModelHandle._(
        _ownerToken,
        modelId,
        List.unmodifiable(rawLanguages.cast<String>()),
      );
      if (cancellation?.isCancelled ?? false) {
        await unloadLanguageModel(handle);
        _throwCancelled();
      }
      return handle;
    } finally {
      stopWatching();
    }
  }

  Future<LanguageDetection> detectLanguage(
    NativeWorkerLanguageModelHandle model,
    Float32List samples, {
    List<String>? candidates,
    CancellationToken? cancellation,
  }) async {
    _checkLanguageModel(model);
    if (cancellation?.isCancelled ?? false) _throwCancelled();
    if (samples.isEmpty ||
        samples.length > 30 * 16000 ||
        samples.any((sample) => !sample.isFinite || sample.abs() > 1)) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'TinyLID requires up to 30 seconds of finite normalized mono PCM.',
      );
    }
    final request = _request(
      'detectLanguage',
      arguments: {
        'modelId': model._id,
        'pcm': TransferableTypedData.fromList([Float32List.fromList(samples)]),
        if (candidates != null) 'candidates': candidates.join(','),
      },
    );
    final stopWatching = _watchCancellation(cancellation);
    try {
      final value = await request;
      if (value is! Map<Object?, Object?> ||
          value['hasSpeech'] is! bool ||
          (value['language'] != null && value['language'] is! String) ||
          (value['probability'] != null && value['probability'] is! num)) {
        throw const AsrException(
          AsrExceptionCode.nativeError,
          'The native worker returned an invalid language detection result.',
        );
      }
      final probability = value['probability'] as num?;
      return LanguageDetection(
        language: value['language'] as String?,
        probability: probability?.toDouble(),
        hasSpeech: value['hasSpeech'] as bool,
      );
    } finally {
      stopWatching();
    }
  }

  Future<void> unloadLanguageModel(
    NativeWorkerLanguageModelHandle model,
  ) async {
    _checkLanguageModel(model);
    await _request('unloadLanguageModel', arguments: {'modelId': model._id});
    model._released = true;
  }

  void _checkLanguageModel(
    NativeWorkerLanguageModelHandle model, {
    bool allowClosing = false,
  }) {
    if (!allowClosing) _ensureOpen();
    if (!identical(model._ownerToken, _ownerToken)) {
      throw const AsrException(
        AsrExceptionCode.modelNotOwned,
        'The TinyLID handle belongs to a different worker.',
      );
    }
    if (model._released) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The TinyLID handle is no longer active.',
      );
    }
  }

  Future<List<String>> transcribePcm(
    NativeModelHandle model,
    String language,
    Float32List pcm, {
    CancellationToken? cancellation,
  }) async {
    _checkModel(model);
    if (cancellation?.isCancelled ?? false) _throwCancelled();
    final transfer = TransferableTypedData.fromList([
      Float32List.fromList(pcm),
    ]);
    final request = _request(
      'transcribePcm',
      arguments: {'modelId': model._id, 'language': language, 'pcm': transfer},
      activeModelId: model._id,
    );
    final stopWatching = _watchCancellation(cancellation);
    try {
      final value = await request;
      if (value is! List<Object?> || value.any((item) => item is! String)) {
        throw const AsrException(
          AsrExceptionCode.nativeError,
          'The native worker returned an invalid transcription result.',
        );
      }
      return value.cast<String>();
    } finally {
      stopWatching();
    }
  }

  Future<NativeWorkerRecognitionSession> beginRecognition(
    NativeModelHandle model,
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
    if (_activeRecognition != null) {
      throw const AsrException(
        AsrExceptionCode.resourceBusy,
        'The native worker already has an active recognition session.',
      );
    }
    if (cancellation?.isCancelled ?? false) _throwCancelled();
    final request = _request(
      'beginRecognition',
      arguments: {
        'modelId': model._id,
        'language': language,
        if (context != null) 'context': context,
        if (paragraphModel != null)
          'paragraphModel': TransferableTypedData.fromList([
            Uint8List.fromList(paragraphModel),
          ]),
      },
      activeModelId: model._id,
    );
    final stopWatching = _watchCancellation(cancellation);
    try {
      final value = await request;
      if (value is! int || value <= 0) {
        throw const AsrException(
          AsrExceptionCode.nativeError,
          'The native worker returned an invalid recognition handle.',
        );
      }
      final handle = NativeWorkerRecognitionHandle._(
        _ownerToken,
        value,
        model._id,
      );
      _activeRecognition = handle;
      if (cancellation?.isCancelled ?? false) {
        await cancelRecognition(handle);
        _throwCancelled();
      }
      return NativeWorkerRecognitionSession._(this, handle);
    } finally {
      stopWatching();
    }
  }

  Future<NativeWorkerLiveSession> beginLiveSession(
    NativeModelHandle model,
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
    if (_activeRecognition != null || _activeLiveSession != null) {
      throw const AsrException(
        AsrExceptionCode.resourceBusy,
        'The native worker already has an active recognition session.',
      );
    }
    final value = await _request(
      'beginLiveSession',
      arguments: {
        'modelId': model._id,
        'language': language,
        'lowCpu': lowCpu,
        if (context != null) 'context': context,
        if (paragraphModel != null)
          'paragraphModel': TransferableTypedData.fromList([
            Uint8List.fromList(paragraphModel),
          ]),
      },
      activeModelId: model._id,
    );
    if (value is! int || value <= 0) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The native worker returned an invalid live-session handle.',
      );
    }
    final handle = NativeWorkerLiveSessionHandle._(
      _ownerToken,
      value,
      model._id,
    );
    _activeLiveSession = handle;
    return NativeWorkerLiveSession._(this, handle);
  }

  Future<List<TranscriptionEvent>> pushLiveSession(
    NativeWorkerLiveSessionHandle session,
    Float32List samples,
  ) async {
    _checkLiveSession(session);
    if (samples.isEmpty || samples.length > 32000) {
      throw AsrException(
        AsrExceptionCode.bufferOverflow,
        'A live recognition chunk must contain between 1 and 32,000 samples.',
        diagnostic: AsrDiagnosticData(
          stage: AsrDiagnosticStage.nativeRequestLimit,
          inputBytes: samples.length * 4,
          inFlightSamples: samples.length,
        ),
      );
    }
    final value = await _request(
      'pushLiveSession',
      arguments: {
        'sessionId': session._id,
        'pcm': TransferableTypedData.fromList([Float32List.fromList(samples)]),
      },
      activeModelId: session._modelId,
    );
    return TranscriptionEvent.parseList(value);
  }

  Future<List<TranscriptionEvent>> finishLiveSession(
    NativeWorkerLiveSessionHandle session,
  ) async {
    _checkLiveSession(session);
    try {
      final value = await _request(
        'finishLiveSession',
        arguments: {'sessionId': session._id},
        activeModelId: session._modelId,
      );
      return TranscriptionEvent.parseList(value);
    } finally {
      session._released = true;
      if (identical(_activeLiveSession, session)) _activeLiveSession = null;
    }
  }

  Future<void> cancelLiveSession(NativeWorkerLiveSessionHandle session) async {
    if (session._released || _isDisposed || _isolateExited) return;
    _checkLiveSession(session, allowClosing: true);
    try {
      await _request(
        'cancelLiveSession',
        arguments: {'sessionId': session._id},
        activeModelId: session._modelId,
      );
    } finally {
      session._released = true;
      if (identical(_activeLiveSession, session)) _activeLiveSession = null;
    }
  }

  Future<List<TranscriptWord>> pushRecognition(
    NativeWorkerRecognitionHandle recognition,
    Float32List samples, {
    CancellationToken? cancellation,
  }) async {
    _checkRecognition(recognition);
    if (samples.isEmpty || samples.length > 32000) {
      throw AsrException(
        AsrExceptionCode.bufferOverflow,
        'A native recognition chunk must contain between 1 and 32,000 samples.',
        diagnostic: AsrDiagnosticData(
          stage: AsrDiagnosticStage.nativeRequestLimit,
          inputBytes: samples.length * 4,
          inFlightSamples: samples.length,
        ),
      );
    }
    if (cancellation?.isCancelled ?? false) _throwCancelled();
    final request = _request(
      'pushRecognition',
      arguments: {
        'recognitionId': recognition._id,
        'pcm': TransferableTypedData.fromList([Float32List.fromList(samples)]),
      },
      activeModelId: recognition._modelId,
    );
    final stopWatching = _watchCancellation(cancellation);
    try {
      return _parseSegments(await request);
    } finally {
      stopWatching();
    }
  }

  Future<List<TranscriptWord>> finishRecognition(
    NativeWorkerRecognitionHandle recognition, {
    CancellationToken? cancellation,
  }) async {
    _checkRecognition(recognition);
    if (cancellation?.isCancelled ?? false) _throwCancelled();
    final request = _request(
      'finishRecognition',
      arguments: {'recognitionId': recognition._id},
      activeModelId: recognition._modelId,
    );
    final stopWatching = _watchCancellation(cancellation);
    try {
      final words = _parseSegments(await request);
      recognition._released = true;
      if (identical(_activeRecognition, recognition)) _activeRecognition = null;
      return words;
    } finally {
      stopWatching();
    }
  }

  Future<void> cancelRecognition(
    NativeWorkerRecognitionHandle recognition,
  ) async {
    if (recognition._released || _isDisposed || _isolateExited) return;
    _checkRecognition(recognition, allowClosing: true);
    try {
      await _request(
        'cancelRecognition',
        arguments: {'recognitionId': recognition._id},
        activeModelId: recognition._modelId,
      );
    } finally {
      recognition._released = true;
      if (identical(_activeRecognition, recognition)) _activeRecognition = null;
    }
  }

  Future<void> unloadModel(NativeModelHandle model) async {
    _checkModel(model);
    if (_activeModelId == model._id ||
        _activeRecognition?._modelId == model._id ||
        _activeLiveSession?._modelId == model._id) {
      throw const AsrException(
        AsrExceptionCode.modelInUse,
        'The native model is being used by an active operation.',
      );
    }
    await _request('unloadModel', arguments: {'modelId': model._id});
    model._released = true;
  }

  void _checkModel(NativeModelHandle model) {
    if (_isClosing || _isDisposed) {
      throw const AsrException(
        AsrExceptionCode.engineDisposed,
        'The native worker is disposing or disposed.',
      );
    }
    if (!identical(model._ownerToken, _ownerToken)) {
      throw const AsrException(
        AsrExceptionCode.modelNotOwned,
        'The native model belongs to a different SDK instance.',
      );
    }
    if (model._released) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The native model handle is no longer active.',
      );
    }
  }

  void _checkRecognition(
    NativeWorkerRecognitionHandle recognition, {
    bool allowClosing = false,
  }) {
    if (!allowClosing) _ensureOpen();
    if (!identical(recognition._ownerToken, _ownerToken)) {
      throw const AsrException(
        AsrExceptionCode.modelNotOwned,
        'The native recognition session belongs to a different worker.',
      );
    }
    if (recognition._released || !identical(_activeRecognition, recognition)) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The native recognition session is no longer active.',
      );
    }
  }

  void _checkLiveSession(
    NativeWorkerLiveSessionHandle session, {
    bool allowClosing = false,
  }) {
    if (!allowClosing) _ensureOpen();
    if (!identical(session._ownerToken, _ownerToken)) {
      throw const AsrException(
        AsrExceptionCode.modelNotOwned,
        'The native live session belongs to a different worker.',
      );
    }
    if (session._released || !identical(_activeLiveSession, session)) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The native live session is no longer active.',
      );
    }
  }

  void _ensureOpen() {
    if (_isClosing || _isDisposed) {
      throw const AsrException(
        AsrExceptionCode.engineDisposed,
        'The native worker is disposing or disposed.',
      );
    }
    if (_isolateExited) {
      throw const AsrException(
        AsrExceptionCode.runtimeUnavailable,
        'The native worker is no longer running.',
      );
    }
  }

  static List<TranscriptWord> _parseSegments(Object? value) {
    if (value is! List<Object?>) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The native worker returned invalid transcript segments.',
      );
    }
    return value
        .map((segment) {
          if (segment is! Map<Object?, Object?> ||
              segment['text'] is! String ||
              segment['start'] is! num ||
              segment['end'] is! num) {
            throw const AsrException(
              AsrExceptionCode.nativeError,
              'The native worker returned an invalid transcript word.',
            );
          }
          final start = (segment['start'] as num).toDouble();
          final end = (segment['end'] as num).toDouble();
          if (!start.isFinite || !end.isFinite || start < 0 || end < start) {
            throw const AsrException(
              AsrExceptionCode.nativeError,
              'The native worker returned invalid transcript timestamps.',
            );
          }
          return TranscriptWord(
            text: segment['text'] as String,
            start: Duration(microseconds: (start * 1000000).round()),
            end: Duration(microseconds: (end * 1000000).round()),
            join: segment['join'] == true,
          );
        })
        .toList(growable: false);
  }

  void Function() _watchCancellation(CancellationToken? cancellation) {
    if (cancellation == null) return () {};
    var stopped = false;
    unawaited(
      cancellation.whenCancelled.then((_) {
        if (!stopped) _cancelActiveRequest();
      }),
    );
    return () {
      stopped = true;
    };
  }

  void _cancelActiveRequest() {
    final id = _activeRequestId;
    if (id != null && !_isolateExited) {
      _commandPort.send({'control': 'cancel', 'id': id});
    }
  }

  Future<Object?> _request(
    String method, {
    Map<String, Object?> arguments = const {},
    int? activeModelId,
  }) {
    if (_isDisposed || _isClosing) {
      return Future<Object?>.error(
        const AsrException(
          AsrExceptionCode.engineDisposed,
          'The native worker is disposing or disposed.',
        ),
      );
    }
    if (_activeRequestId != null) {
      return Future<Object?>.error(
        const AsrException(
          AsrExceptionCode.resourceBusy,
          'The native worker already has an active request.',
        ),
      );
    }
    return _sendRequest(method, arguments, activeModelId: activeModelId);
  }

  Future<Object?> _sendRequest(
    String method,
    Map<String, Object?> arguments, {
    int? activeModelId,
  }) {
    if (_isolateExited) {
      return Future<Object?>.error(
        const AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'The native worker is no longer running.',
        ),
      );
    }
    final id = ++_nextRequestId;
    final completer = Completer<Object?>();
    _activeRequestId = id;
    _activeModelId = activeModelId;
    _activeRequest = completer;
    _commandPort.send({'id': id, 'method': method, 'arguments': arguments});
    return completer.future;
  }

  void _onResponse(Object? message) {
    if (message is! Map<Object?, Object?>) return;
    final id = message['id'];
    if (id != _activeRequestId) return;
    final completer = _activeRequest;
    _activeRequest = null;
    _activeRequestId = null;
    _activeModelId = null;
    if (completer == null || completer.isCompleted) return;
    if (message['ok'] == true) {
      completer.complete(message['value']);
      return;
    }
    final codeName = message['code'];
    final code = AsrExceptionCode.values.firstWhere(
      (candidate) => candidate.name == codeName,
      orElse: () => AsrExceptionCode.nativeError,
    );
    final text = message['message'];
    completer.completeError(
      AsrException(
        code,
        text is String ? text : 'The native request failed.',
        diagnostic: code == AsrExceptionCode.bufferOverflow
            ? const AsrDiagnosticData(
                stage: AsrDiagnosticStage.workerDecodeLimit,
              )
            : null,
      ),
    );
  }

  void _onWorkerError(Object? message) {
    _completePending(
      AsrException(
        AsrExceptionCode.runtimeUnavailable,
        'The native worker stopped after an internal error.',
        cause: message,
      ),
    );
  }

  void _completePending(AsrException error) {
    final completer = _activeRequest;
    _activeRequest = null;
    _activeRequestId = null;
    _activeModelId = null;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(error);
    }
  }

  Future<void> dispose() => _disposeFuture ??= _dispose();

  Future<void> _dispose() async {
    _isClosing = true;
    final activeId = _activeRequestId;
    final activeRequest = _activeRequest?.future;
    if (activeId != null) _cancelActiveRequest();
    if (activeRequest != null) {
      try {
        await activeRequest;
      } on Object {
        // Shutdown still owns and releases all handles after active work settles.
      }
    }

    try {
      if (!_isolateExited) {
        _expectExit = true;
        final response = _sendRequest('shutdown', const {});
        await response;
      }
    } finally {
      _isDisposed = true;
      _responsePort.close();
      _errorPort.close();
      _exitPort.close();
    }
  }
}

final class NativeWorkerRecognitionSession implements TranscriptionSession {
  NativeWorkerRecognitionSession._(this._worker, this._handle);

  final NativeWorkerClient _worker;
  final NativeWorkerRecognitionHandle _handle;

  @override
  Future<List<TranscriptWord>> push(
    Float32List samples, {
    CancellationToken? cancellation,
  }) => _worker.pushRecognition(_handle, samples, cancellation: cancellation);

  @override
  Future<List<TranscriptWord>> finish({CancellationToken? cancellation}) =>
      _worker.finishRecognition(_handle, cancellation: cancellation);

  @override
  Future<void> cancel() => _worker.cancelRecognition(_handle);
}

final class NativeWorkerLiveSession implements LiveTranscriptionSession {
  NativeWorkerLiveSession._(this._worker, this._handle);

  final NativeWorkerClient _worker;
  final NativeWorkerLiveSessionHandle _handle;

  @override
  Future<List<TranscriptionEvent>> push(Float32List samples) =>
      _worker.pushLiveSession(_handle, samples);

  @override
  Future<List<TranscriptionEvent>> finish() =>
      _worker.finishLiveSession(_handle);

  @override
  Future<void> cancel() => _worker.cancelLiveSession(_handle);
}

Never _throwCancelled() => throw const AsrException(
  AsrExceptionCode.cancelled,
  'The native operation was cancelled.',
);
