import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import '../../errors/asr_exception.dart';
import 'tinyasr_bindings_generated.dart' as tinyasr;

@pragma('vm:entry-point')
void nativeWorkerMain(List<SendPort> bootstrap) {
  final commandPort = ReceivePort();
  final worker = _NativeWorker(bootstrap[1]);
  bootstrap[0].send(commandPort.sendPort);
  commandPort.listen((message) {
    if (message is! Map<Object?, Object?>) return;
    if (message['control'] == 'cancel') {
      final id = message['id'];
      if (id is int) worker.cancel(id);
      return;
    }
    unawaited(worker.handle(message));
  });
}

final class _NativeWorker {
  _NativeWorker(this._responses);

  final SendPort _responses;
  final Map<int, ffi.Pointer<tinyasr.tinyasr_models>> _models = {};
  final Map<int, _NativeRecognition> _recognitions = {};
  final Map<int, _NativeLiveSession> _liveSessions = {};
  final Set<int> _cancelled = {};
  int _nextModelId = 0;
  int _nextRecognitionId = 0;
  int _nextLiveSessionId = 0;
  int? _activeRequestId;

  void cancel(int id) {
    if (_activeRequestId == id) _cancelled.add(id);
  }

  Future<void> handle(Map<Object?, Object?> message) async {
    final id = message['id'];
    final method = message['method'];
    final arguments = message['arguments'];
    if (id is! int || method is! String || arguments is! Map) return;
    if (_activeRequestId != null) {
      _failure(
        id,
        const AsrException(
          AsrExceptionCode.resourceBusy,
          'The native worker already has an active request.',
        ),
      );
      return;
    }

    _activeRequestId = id;
    try {
      final value = switch (method) {
        'version' => tinyasr.tinyasr_version(),
        'loadModel' => await _loadModel(id, arguments),
        'modelLanguages' => _modelLanguages(arguments),
        'transcribePcm' => await _transcribePcm(id, arguments),
        'beginRecognition' => await _beginRecognition(id, arguments),
        'pushRecognition' => await _pushRecognition(id, arguments),
        'finishRecognition' => await _finishRecognition(id, arguments),
        'cancelRecognition' => _cancelRecognition(arguments),
        'beginLiveSession' => await _beginLiveSession(id, arguments),
        'pushLiveSession' => await _pushLiveSession(id, arguments),
        'finishLiveSession' => await _finishLiveSession(id, arguments),
        'cancelLiveSession' => _cancelLiveSession(arguments),
        'unloadModel' => _unloadModel(arguments),
        'shutdown' => _shutdown(),
        _ => throw const AsrException(
          AsrExceptionCode.nativeError,
          'The native worker received an unsupported request.',
        ),
      };
      _success(id, value);
      if (method == 'shutdown') Isolate.exit();
    } on AsrException catch (error) {
      _failure(id, error);
    } on ArgumentError {
      _failure(
        id,
        const AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'The native TinyASR library or a required symbol is unavailable.',
        ),
      );
    } on UnsupportedError {
      _failure(
        id,
        const AsrException(
          AsrExceptionCode.runtimeUnavailable,
          'The native TinyASR library is unavailable on this target.',
        ),
      );
    } on Object {
      _failure(
        id,
        const AsrException(
          AsrExceptionCode.nativeError,
          'The native library rejected the operation.',
        ),
      );
    } finally {
      _cancelled.remove(id);
      _activeRequestId = null;
    }
  }

  Future<int> _loadModel(int requestId, Map arguments) async {
    _ensureCompatible();
    final recognizerPath = arguments['recognizerPath'];
    final vadPath = arguments['vadPath'];
    if (recognizerPath is! String || vadPath is! String) {
      throw const AsrException(
        AsrExceptionCode.invalidModelSource,
        'Both recognizer and VAD paths are required.',
      );
    }

    final recognizer = recognizerPath.toNativeUtf8(allocator: calloc);
    final vad = vadPath.toNativeUtf8(allocator: calloc);
    final errorBuffer = calloc<ffi.Char>(512);
    ffi.Pointer<tinyasr.tinyasr_models> model = ffi.nullptr;
    try {
      model = tinyasr.tinyasr_load_file(
        recognizer.cast<ffi.Char>(),
        vad.cast<ffi.Char>(),
        errorBuffer,
        512,
      );
    } finally {
      calloc.free(recognizer);
      calloc.free(vad);
      calloc.free(errorBuffer);
    }
    if (model == ffi.nullptr) {
      throw const AsrException(
        AsrExceptionCode.modelIncompatible,
        'TinyASR could not load the selected model and VAD.',
      );
    }

    try {
      // Let a cancellation message run before publishing the new handle.
      await Future<void>.delayed(Duration.zero);
      _checkCancelled(requestId);
      final modelId = ++_nextModelId;
      _models[modelId] = model;
      return modelId;
    } on Object {
      tinyasr.tinyasr_free(model);
      rethrow;
    }
  }

  Future<List<String>> _transcribePcm(int requestId, Map arguments) async {
    _ensureCompatible();
    final modelId = arguments['modelId'];
    final language = arguments['language'];
    final transferred = arguments['pcm'];
    if (modelId is! int ||
        language is! String ||
        transferred is! TransferableTypedData) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'The native worker received invalid PCM input.',
      );
    }
    final model = _models[modelId];
    if (model == null) {
      throw const AsrException(
        AsrExceptionCode.modelNotOwned,
        'The native worker does not own this model handle.',
      );
    }
    final pcm = transferred.materialize().asFloat32List();
    if (pcm.isEmpty ||
        pcm.any((sample) => !sample.isFinite || sample.abs() > 1)) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'PCM must contain finite mono samples in the range from -1 to 1.',
      );
    }

    final languagePointer = language.toNativeUtf8(allocator: calloc);
    final errorBuffer = calloc<ffi.Char>(512);
    ffi.Pointer<tinyasr.tinyasr_file> file = ffi.nullptr;
    try {
      file = tinyasr.tinyasr_file_new(
        model,
        languagePointer.cast<ffi.Char>(),
        1,
        errorBuffer,
        512,
      );
    } finally {
      calloc.free(languagePointer);
      calloc.free(errorBuffer);
    }
    if (file == ffi.nullptr) {
      throw const AsrException(
        AsrExceptionCode.unsupportedLanguage,
        'The selected model does not support this language.',
      );
    }

    try {
      final results = <String>[];
      const chunkSamples = 4000;
      for (var start = 0; start < pcm.length; start += chunkSamples) {
        _checkCancelled(requestId);
        final count = (pcm.length - start).clamp(0, chunkSamples);
        final nativePcm = calloc<ffi.Float>(count);
        try {
          nativePcm.asTypedList(count).setRange(0, count, pcm, start);
          tinyasr.tinyasr_file_push(file, nativePcm, count);
        } finally {
          calloc.free(nativePcm);
        }
        _drain(file, results);
        await Future<void>.delayed(Duration.zero);
      }
      _checkCancelled(requestId);
      tinyasr.tinyasr_file_finish(file);
      _drain(file, results);
      return results;
    } finally {
      tinyasr.tinyasr_file_free(file);
    }
  }

  Future<int> _beginRecognition(int requestId, Map arguments) async {
    _ensureCompatible();
    if (_recognitions.isNotEmpty) {
      throw const AsrException(
        AsrExceptionCode.resourceBusy,
        'The native worker already has an active recognition session.',
      );
    }
    final modelId = arguments['modelId'];
    final language = arguments['language'];
    if (modelId is! int || language is! String || language.trim().isEmpty) {
      throw const AsrException(
        AsrExceptionCode.unsupportedLanguage,
        'An explicit model and recognition language are required.',
      );
    }
    final model = _models[modelId];
    if (model == null) {
      throw const AsrException(
        AsrExceptionCode.modelNotOwned,
        'The native worker does not own this model handle.',
      );
    }

    final languagePointer = language.toNativeUtf8(allocator: calloc);
    final errorBuffer = calloc<ffi.Char>(512);
    ffi.Pointer<tinyasr.tinyasr_file> file = ffi.nullptr;
    try {
      file = tinyasr.tinyasr_file_new(
        model,
        languagePointer.cast<ffi.Char>(),
        1,
        errorBuffer,
        512,
      );
    } finally {
      calloc.free(languagePointer);
      calloc.free(errorBuffer);
    }
    if (file == ffi.nullptr) {
      throw const AsrException(
        AsrExceptionCode.unsupportedLanguage,
        'The selected model does not support this language.',
      );
    }

    try {
      await Future<void>.delayed(Duration.zero);
      _checkCancelled(requestId);
      final recognitionId = ++_nextRecognitionId;
      _recognitions[recognitionId] = _NativeRecognition(modelId, file);
      return recognitionId;
    } on Object {
      tinyasr.tinyasr_file_free(file);
      rethrow;
    }
  }

  Future<List<Map<String, Object?>>> _pushRecognition(
    int requestId,
    Map arguments,
  ) async {
    _ensureCompatible();
    final recognitionId = arguments['recognitionId'];
    final transferred = arguments['pcm'];
    if (recognitionId is! int || transferred is! TransferableTypedData) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'The native worker received invalid recognition input.',
      );
    }
    final recognition = _recognitions[recognitionId];
    if (recognition == null) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The native recognition session is no longer active.',
      );
    }
    final pcm = transferred.materialize().asFloat32List();
    if (pcm.isEmpty ||
        pcm.length > 32000 ||
        pcm.any((sample) => !sample.isFinite || sample.abs() > 1)) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'A native chunk must contain at most 32,000 finite normalized samples.',
      );
    }
    _checkCancelled(requestId);
    final nativePcm = calloc<ffi.Float>(pcm.length);
    try {
      nativePcm.asTypedList(pcm.length).setRange(0, pcm.length, pcm);
      tinyasr.tinyasr_file_push(recognition.file, nativePcm, pcm.length);
    } finally {
      calloc.free(nativePcm);
    }
    await Future<void>.delayed(Duration.zero);
    _checkCancelled(requestId);
    return _drainWords(recognition.file);
  }

  Future<List<Map<String, Object?>>> _finishRecognition(
    int requestId,
    Map arguments,
  ) async {
    _ensureCompatible();
    final recognitionId = arguments['recognitionId'];
    if (recognitionId is! int) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The native recognition session is no longer active.',
      );
    }
    final recognition = _recognitions[recognitionId];
    if (recognition == null) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The native recognition session is no longer active.',
      );
    }
    try {
      _checkCancelled(requestId);
      tinyasr.tinyasr_file_finish(recognition.file);
      await Future<void>.delayed(Duration.zero);
      _checkCancelled(requestId);
      return _drainWords(recognition.file);
    } finally {
      _freeRecognition(recognitionId);
    }
  }

  Object? _cancelRecognition(Map arguments) {
    final recognitionId = arguments['recognitionId'];
    if (recognitionId is! int) return null;
    _freeRecognition(recognitionId);
    return null;
  }

  Future<int> _beginLiveSession(int requestId, Map arguments) async {
    _ensureCompatible();
    if (_recognitions.isNotEmpty || _liveSessions.isNotEmpty) {
      throw const AsrException(
        AsrExceptionCode.resourceBusy,
        'The native worker already has an active recognition session.',
      );
    }
    final modelId = arguments['modelId'];
    final language = arguments['language'];
    final lowCpu = arguments['lowCpu'];
    if (modelId is! int || language is! String || language.trim().isEmpty) {
      throw const AsrException(
        AsrExceptionCode.unsupportedLanguage,
        'An explicit model and recognition language are required.',
      );
    }
    if (lowCpu is! bool) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'The native worker received an invalid live-session option.',
      );
    }
    final model = _models[modelId];
    if (model == null) {
      throw const AsrException(
        AsrExceptionCode.modelNotOwned,
        'The native worker does not own this model handle.',
      );
    }

    final languagePointer = language.toNativeUtf8(allocator: calloc);
    final errorBuffer = calloc<ffi.Char>(512);
    ffi.Pointer<tinyasr.tinyasr_session> session = ffi.nullptr;
    try {
      session = tinyasr.tinyasr_session_new(
        model,
        languagePointer.cast<ffi.Char>(),
        ffi.nullptr,
        0,
        lowCpu ? 1 : 0,
        errorBuffer,
        512,
      );
    } finally {
      calloc.free(languagePointer);
      calloc.free(errorBuffer);
    }
    if (session == ffi.nullptr) {
      throw const AsrException(
        AsrExceptionCode.unsupportedLanguage,
        'The selected model does not support this language.',
      );
    }
    try {
      await Future<void>.delayed(Duration.zero);
      _checkCancelled(requestId);
      final sessionId = ++_nextLiveSessionId;
      _liveSessions[sessionId] = _NativeLiveSession(modelId, session);
      return sessionId;
    } on Object {
      tinyasr.tinyasr_session_free(session);
      rethrow;
    }
  }

  Future<List<Object?>> _pushLiveSession(int requestId, Map arguments) async {
    _ensureCompatible();
    final sessionId = arguments['sessionId'];
    final transferred = arguments['pcm'];
    if (sessionId is! int || transferred is! TransferableTypedData) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'The native worker received invalid live PCM input.',
      );
    }
    final liveSession = _liveSessions[sessionId];
    if (liveSession == null) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The native live session is no longer active.',
      );
    }
    final pcm = transferred.materialize().asFloat32List();
    if (pcm.isEmpty ||
        pcm.length > 32000 ||
        pcm.any((sample) => !sample.isFinite || sample.abs() > 1)) {
      throw const AsrException(
        AsrExceptionCode.invalidAudio,
        'A live PCM chunk must contain at most 32,000 finite normalized samples.',
      );
    }
    _checkCancelled(requestId);
    final nativePcm = calloc<ffi.Float>(pcm.length);
    ffi.Pointer<ffi.Char> encoded = ffi.nullptr;
    try {
      nativePcm.asTypedList(pcm.length).setRange(0, pcm.length, pcm);
      encoded = tinyasr.tinyasr_session_push(
        liveSession.session,
        nativePcm,
        pcm.length,
      );
    } finally {
      calloc.free(nativePcm);
    }
    await Future<void>.delayed(Duration.zero);
    _checkCancelled(requestId);
    return _decodeEvents(encoded);
  }

  Future<List<Object?>> _finishLiveSession(int requestId, Map arguments) async {
    _ensureCompatible();
    final sessionId = arguments['sessionId'];
    if (sessionId is! int) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The native live session is no longer active.',
      );
    }
    final liveSession = _liveSessions[sessionId];
    if (liveSession == null) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The native live session is no longer active.',
      );
    }
    try {
      _checkCancelled(requestId);
      final encoded = tinyasr.tinyasr_session_finish(liveSession.session);
      await Future<void>.delayed(Duration.zero);
      _checkCancelled(requestId);
      return _decodeEvents(encoded);
    } finally {
      _freeLiveSession(sessionId);
    }
  }

  Object? _cancelLiveSession(Map arguments) {
    final sessionId = arguments['sessionId'];
    if (sessionId is! int) return null;
    _freeLiveSession(sessionId);
    return null;
  }

  List<Object?> _decodeEvents(ffi.Pointer<ffi.Char> encoded) {
    if (encoded == ffi.nullptr) return const [];
    final decoded = jsonDecode(encoded.cast<Utf8>().toDartString());
    if (decoded is! List) {
      throw const AsrException(
        AsrExceptionCode.nativeError,
        'TinyASR returned malformed live transcript events.',
      );
    }
    return decoded.cast<Object?>();
  }

  void _freeLiveSession(int sessionId) {
    final liveSession = _liveSessions.remove(sessionId);
    if (liveSession != null) {
      tinyasr.tinyasr_session_free(liveSession.session);
    }
  }

  List<Map<String, Object?>> _drainWords(
    ffi.Pointer<tinyasr.tinyasr_file> file,
  ) {
    final words = <Map<String, Object?>>[];
    while (true) {
      final result = tinyasr.tinyasr_file_next(file);
      if (result == ffi.nullptr) return words;
      final encoded = result.cast<Utf8>().toDartString();
      final decoded = jsonDecode(encoded);
      if (decoded is! List) {
        throw const AsrException(
          AsrExceptionCode.nativeError,
          'TinyASR returned malformed transcript data.',
        );
      }
      for (final item in decoded) {
        if (item is! Map ||
            item['text'] is! String ||
            item['start'] is! num ||
            item['end'] is! num) {
          throw const AsrException(
            AsrExceptionCode.nativeError,
            'TinyASR returned an invalid transcript word.',
          );
        }
        words.add({
          'text': item['text'],
          'start': item['start'],
          'end': item['end'],
          'join': item['join'] == true,
        });
      }
    }
  }

  void _freeRecognition(int recognitionId) {
    final recognition = _recognitions.remove(recognitionId);
    if (recognition != null) tinyasr.tinyasr_file_free(recognition.file);
  }

  List<String> _modelLanguages(Map arguments) {
    _ensureCompatible();
    final modelId = arguments['modelId'];
    if (modelId is! int) {
      throw const AsrException(
        AsrExceptionCode.modelNotOwned,
        'The native worker does not own this model handle.',
      );
    }
    final model = _models[modelId];
    if (model == null) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The native model handle is no longer active.',
      );
    }
    final count = tinyasr.tinyasr_lang_count(model);
    if (count < 0 || count > 256) {
      throw const AsrException(
        AsrExceptionCode.modelCorrupted,
        'TinyASR returned an invalid language count.',
      );
    }
    final languages = <String>[];
    for (var index = 0; index < count; index++) {
      final pointer = tinyasr.tinyasr_lang(model, index);
      if (pointer == ffi.nullptr) {
        throw const AsrException(
          AsrExceptionCode.modelCorrupted,
          'TinyASR returned incomplete model language metadata.',
        );
      }
      final language = pointer.cast<Utf8>().toDartString();
      if (language.trim().isEmpty || languages.contains(language)) {
        throw const AsrException(
          AsrExceptionCode.modelCorrupted,
          'TinyASR returned invalid model language metadata.',
        );
      }
      languages.add(language);
    }
    return List.unmodifiable(languages);
  }

  void _drain(ffi.Pointer<tinyasr.tinyasr_file> file, List<String> results) {
    while (true) {
      final result = tinyasr.tinyasr_file_next(file);
      if (result == ffi.nullptr) return;
      // The C API invalidates this borrowed string on the next call.
      results.add(result.cast<Utf8>().toDartString());
    }
  }

  Object? _unloadModel(Map arguments) {
    _ensureCompatible();
    final modelId = arguments['modelId'];
    if (modelId is! int || !_models.containsKey(modelId)) {
      throw const AsrException(
        AsrExceptionCode.sessionClosed,
        'The native model handle is no longer active.',
      );
    }
    final model = _models.remove(modelId)!;
    tinyasr.tinyasr_free(model);
    return null;
  }

  Object? _shutdown() {
    for (final sessionId in _liveSessions.keys.toList()) {
      _freeLiveSession(sessionId);
    }
    for (final recognitionId in _recognitions.keys.toList()) {
      _freeRecognition(recognitionId);
    }
    for (final model in _models.values) {
      tinyasr.tinyasr_free(model);
    }
    _models.clear();
    return null;
  }

  void _ensureCompatible() {
    final version = tinyasr.tinyasr_version();
    if (version != 10) {
      throw const AsrException(
        AsrExceptionCode.runtimeUnavailable,
        'The TinyASR library API version is incompatible with this SDK.',
      );
    }
  }

  void _checkCancelled(int requestId) {
    if (_cancelled.contains(requestId)) {
      throw const AsrException(
        AsrExceptionCode.cancelled,
        'The native operation was cancelled.',
      );
    }
  }

  void _success(int id, Object? value) {
    _responses.send({'id': id, 'ok': true, 'value': value});
  }

  void _failure(int id, AsrException error) {
    _responses.send({
      'id': id,
      'ok': false,
      'code': error.code.name,
      'message': error.message,
    });
  }
}

final class _NativeRecognition {
  const _NativeRecognition(this.modelId, this.file);

  final int modelId;
  final ffi.Pointer<tinyasr.tinyasr_file> file;
}

final class _NativeLiveSession {
  const _NativeLiveSession(this.modelId, this.session);

  final int modelId;
  final ffi.Pointer<tinyasr.tinyasr_session> session;
}
