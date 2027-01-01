import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tinyasr/flutter_tinyasr.dart';
import 'package:record/record.dart';

import 'audio_picker.dart';
import 'custom_model_import_dialog.dart';

part 'recognition_page.dart';
part 'model_library_page.dart';
part 'example_widgets.dart';
part 'example_helpers.dart';
part 'diagnostics_sheet.dart';

void main() => runApp(const TinyAsrExampleApp());

class TinyAsrExampleApp extends StatefulWidget {
  const TinyAsrExampleApp({super.key, this.locale});

  final Locale? locale;

  @override
  State<TinyAsrExampleApp> createState() => _TinyAsrExampleAppState();
}

class _TinyAsrExampleAppState extends State<TinyAsrExampleApp>
    with WidgetsBindingObserver {
  late final FlutterASR _asr;
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  final AudioRecorder _recorder = AudioRecorder();
  final TextEditingController _transcriptController = TextEditingController();
  final BytesBuilder _recordingBytes = BytesBuilder(copy: false);

  List<AsrModel> _catalog = const [];
  List<AsrModel> _installed = const [];
  String? _selectedModelId;
  String _language = '';
  final Map<String, String> _customLanguageByModelId = {};
  bool _automaticLanguage = false;
  String? _languageModelId;
  String? _paragraphModelId;
  String _contextText = '';
  String? _catalogError;
  bool _catalogLoading = true;
  int _tab = 0;
  int _lastWorkflowTab = 0;

  PickedAudio? _audioFile;
  Duration? _audioDuration;
  List<TranscriptWord> _wordTimings = const [];
  Transcript? _latestTranscript;
  Uint8List? _recordedPcm;
  Duration _recordedDuration = Duration.zero;
  bool _recording = false;
  bool _recordingCleanupNeeded = false;
  bool _recordingStopping = false;
  bool _live = false;
  bool _liveRecorderStopConfirmed = false;
  bool _microphoneStarting = false;
  bool _microphoneStartupCancelled = false;
  int _microphoneStartGeneration = 0;
  bool _liveFinishing = false;
  int _liveGeneration = 0;
  int? _liveStopRequestedSession;
  Object? _liveStreamFailure;
  bool _liveFinalReceived = false;
  Stopwatch? _recordingClock;
  Timer? _recordingTicker;
  StreamSubscription<Uint8List>? _recordingSubscription;
  StreamSubscription<TranscriptUpdate>? _liveSubscription;
  Completer<void>? _liveFinished;

  final Map<String, DownloadProgress> _downloads = {};
  final Map<String, CancellationToken> _downloadTokens = {};
  final Map<String, String> _modelErrors = {};
  CancellationToken? _operationCancellation;
  String? _busyModelId;
  String? _operation;
  double? _operationFraction;
  String _operationPhase = '';
  String? _operationError;
  String? _transcriptionDetails;
  bool _working = false;
  String? _streamStatus;
  Duration? _speechEndpoint;
  String _liveCommittedText = '';
  String _livePartialText = '';
  final List<String> _diagnosticEvents = [];

  AsrModel? get _selectedModel {
    final id = _selectedModelId;
    if (id == null) return null;
    for (final model in _installed) {
      if (model.id == id && model.kind == ModelKind.recognizer) return model;
    }
    return null;
  }

  List<AsrModel> get _recognizers => _installed
      .where((model) => model.kind == ModelKind.recognizer)
      .toList(growable: false);

  List<AsrModel> get _languageModels => _installed
      .where((model) => model.kind == ModelKind.languageIdentification)
      .toList(growable: false);

  List<AsrModel> get _paragraphModels => _installed
      .where((model) => model.kind == ModelKind.paragraphFormatting)
      .toList(growable: false);

  AsrModel? get _selectedLanguageModel => _languageModels
      .where((model) => model.id == _languageModelId)
      .firstOrNull;

  AsrModel? get _selectedParagraphModel => _paragraphModels
      .where((model) => model.id == _paragraphModelId)
      .firstOrNull;

  String get _effectiveLanguage => _automaticLanguage ? 'auto' : _language;

  List<String>? get _effectiveCandidates =>
      _automaticLanguage ? _selectedModel?.languages : null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _asr = FlutterASR();
    unawaited(_restorePendingSave());
    unawaited(_refreshModels());
  }

  Future<void> _restorePendingSave() async {
    try {
      final outcome = await FileSaver.instance.retrieveLostSave();
      if (!mounted || outcome == null || outcome is LostSaveCancelled) return;
      _showMessage(
        outcome is LostSaveCompleted
            ? 'The transcript export finished saving.'
            : 'The transcript export could not be saved.',
      );
    } on Object catch (error) {
      _recordDiagnostic(
        'Transcript export recovery failed (${_errorCode(error)})',
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      if (_microphoneStarting) {
        setState(() => _microphoneStartupCancelled = true);
      }
      if (_live || _liveFinishing) {
        unawaited(_cancelLive(showMessage: true));
      } else if (_recording || _recordingCleanupNeeded) {
        unawaited(_stopRecording());
      }
    }
  }

  Future<void> _refreshModels() async {
    if (mounted) {
      setState(() {
        _catalogLoading = true;
        _catalogError = null;
      });
    }
    try {
      // Catalog enumeration is local metadata and does not start a worker or
      // initiate any downloads.
      final catalog = await _asr.model.all();
      final installed = await _asr.model.installed();
      if (!mounted) return;
      setState(() {
        _catalog = catalog;
        _installed = installed;
        _catalogLoading = false;
        final chosen = _selectedModelId;
        if (chosen == null ||
            !installed.any(
              (model) =>
                  model.id == chosen && model.kind == ModelKind.recognizer,
            )) {
          _selectedModelId = _recognizers.isEmpty
              ? null
              : _recognizers.first.id;
          final selected = _selectedModel;
          _language =
              selected?.languages.firstOrNull ??
              _customLanguageByModelId[selected?.id] ??
              '';
          if (selected?.languages.isEmpty == true) {
            _automaticLanguage = false;
          }
        } else if (_selectedModel!.languages.isEmpty &&
            _selectedModel!.sourceKind == ModelSourceKind.customUrl) {
          _language = _customLanguageByModelId[_selectedModelId] ?? '';
        } else if (!_selectedModel!.languages.contains(_language)) {
          _language = _selectedModel!.languages.firstOrNull ?? '';
        }
        if (!_languageModels.any((model) => model.id == _languageModelId)) {
          _languageModelId = _languageModels.firstOrNull?.id;
        }
        if (!_paragraphModels.any((model) => model.id == _paragraphModelId)) {
          _paragraphModelId = _paragraphModels.firstOrNull?.id;
        }
        if (_languageModels.isEmpty) _automaticLanguage = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _catalogError = _friendlyError(error);
        _catalogLoading = false;
      });
    }
  }

  Future<void> _importCustomModel(CustomModelImportRequest request) async {
    if (_downloadTokens.containsKey(request.id)) return;
    final token = CancellationToken();
    setState(() {
      _downloads.remove(request.id);
      _modelErrors.remove(request.id);
      _downloadTokens[request.id] = token;
    });
    try {
      await _asr.model.downloadFromUrl(
        request.modelUri,
        id: request.id,
        sha256: request.modelSha256,
        revision: request.revision,
        vadUri: request.vadUri,
        vadSha256: request.vadSha256,
        cancellation: token,
        onProgress: (progress) {
          if (!mounted || token.isCancelled) return;
          setState(() => _downloads[request.id] = progress);
        },
      );
      _recordDiagnostic('Custom model ${request.id}: imported');
      await _refreshModels();
    } on Object catch (error) {
      final cancelled = token.isCancelled;
      _recordDiagnostic(
        'Custom model ${request.id}: '
        '${cancelled ? 'cancelled' : 'failed (${_errorCode(error)})'}',
      );
      if (!cancelled && mounted) {
        setState(() => _modelErrors[request.id] = _friendlyError(error));
      }
    } finally {
      if (mounted) {
        setState(() {
          _downloadTokens.remove(request.id);
          _downloads.remove(request.id);
        });
      }
    }
  }

  Future<void> _download(AsrModel model) async {
    if (_downloadTokens.containsKey(model.id)) return;
    final token = CancellationToken();
    setState(() {
      _downloads.remove(model.id);
      _modelErrors.remove(model.id);
      _downloadTokens[model.id] = token;
    });
    try {
      await _asr.model.download(
        model.id,
        cancellation: token,
        onProgress: (progress) {
          if (!mounted || token.isCancelled) return;
          setState(() => _downloads[model.id] = progress);
        },
      );
      _recordDiagnostic('Download ${model.id}: completed');
      await _refreshModels();
    } on Object catch (error) {
      _recordDiagnostic(
        'Download ${model.id}: ${token.isCancelled ? 'cancelled' : 'failed (${_errorCode(error)})'}',
      );
      if (!token.isCancelled && mounted) {
        setState(() => _modelErrors[model.id] = _friendlyError(error));
      }
      await _refreshModels();
    } finally {
      if (mounted) {
        setState(() {
          _downloadTokens.remove(model.id);
          _downloads.remove(model.id);
        });
      }
    }
  }

  Future<void> _warmup(AsrModel model) async {
    if (_working) return;
    setState(() {
      _working = true;
      _operation = 'Loading ${model.name}';
      _operationError = null;
    });
    try {
      await _asr.model.warmup(model);
      _recordDiagnostic('Load ${model.id}: completed');
      await _refreshModels();
    } on Object catch (error) {
      _recordDiagnostic('Load ${model.id}: failed (${_errorCode(error)})');
      if (mounted) setState(() => _operationError = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _unload(AsrModel model) async {
    if (_working || model.id == _busyModelId) return;
    setState(() {
      _working = true;
      _operation = 'Unloading ${model.name}';
      _operationError = null;
    });
    try {
      await _asr.model.unload(model);
      _recordDiagnostic('Unload ${model.id}: completed');
      await _refreshModels();
    } on Object catch (error) {
      _recordDiagnostic('Unload ${model.id}: failed (${_errorCode(error)})');
      if (mounted) setState(() => _operationError = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _remove(AsrModel model) async {
    if (model.isLoaded || model.id == _busyModelId || _working) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove model?'),
        content: Text(
          'Remove ${model.name} from TinyASR managed storage? Its downloaded '
          'model files will be deleted. Shared dependencies used by other '
          'models are retained. The source catalog entry remains available '
          'for download.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep model'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _working = true;
      _operation = 'Removing ${model.name}';
      _operationError = null;
    });
    try {
      await _asr.model.remove(model.id);
      _customLanguageByModelId.remove(model.id);
      _recordDiagnostic('Remove ${model.id}: completed');
      await _refreshModels();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${model.name} removed from this device.')),
        );
      }
    } on Object catch (error) {
      _recordDiagnostic('Remove ${model.id}: failed (${_errorCode(error)})');
      if (mounted) setState(() => _operationError = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _pickAudio() async {
    try {
      final picked = await pickWavAudio();
      if (!mounted) return;
      if (picked == null) return;
      final bytes = picked.bytes;
      if (bytes.isEmpty) {
        _showMessage('Could not read this file. Choose a local WAV file.');
        return;
      }
      if (bytes.length > maxPickedAudioBytes) {
        _showMessage('This example accepts WAV files up to 100 MiB.');
        return;
      }
      if (!_isWave(bytes)) {
        _showMessage('The selected file is not a supported WAV file.');
        return;
      }
      setState(() {
        _audioFile = picked;
        _audioDuration = _waveDuration(bytes);
        _wordTimings = const [];
        _transcriptionDetails = null;
        _transcriptController.clear();
        _latestTranscript = null;
        _operationError = null;
      });
    } on Object catch (error) {
      _showMessage(
        error is PickedAudioTooLargeException
            ? error.toString()
            : 'File access failed: ${_friendlyError(error)}',
      );
    }
  }

  Future<void> _transcribeFile() async {
    final file = _audioFile;
    final bytes = file?.bytes;
    final model = _selectedModel;
    if (bytes == null || model == null || _language.isEmpty || _working) return;
    await _transcribeBytes(bytes, model, _language, label: 'Transcribing WAV');
  }

  Future<void> _transcribeRecording() async {
    final pcm = _recordedPcm;
    final model = _selectedModel;
    if (pcm == null || model == null || _language.isEmpty || _working) return;
    final cancellation = CancellationToken();
    setState(() {
      _working = true;
      _busyModelId = model.id;
      _operation = 'Transcribing recording';
      _operationPhase = '';
      _operationFraction = 0;
      _operationError = null;
      _operationCancellation = cancellation;
      _wordTimings = const [];
      _transcriptionDetails = null;
      _transcriptController.clear();
      _latestTranscript = null;
    });
    try {
      final transcript = await _asr.transcribe.fromPcm(
        pcm,
        model: model,
        language: _effectiveLanguage,
        languageModel: _automaticLanguage ? _selectedLanguageModel : null,
        candidates: _effectiveCandidates,
        context: _contextText.trim().isEmpty ? null : _contextText.trim(),
        paragraphModel: _selectedParagraphModel,
        sampleRate: 16000,
        channels: 1,
        options: TranscriptionOptions(
          cancellation: cancellation,
          onProgress: (progress) {
            if (!mounted) return;
            setState(() {
              _operationFraction = progress.fraction;
              _operationPhase =
                  'Processed ${_durationLabel(progress.processedDuration)}';
            });
          },
        ),
      );
      if (mounted && !cancellation.isCancelled) {
        _transcriptController.text = transcript.text;
        setState(() {
          _wordTimings = transcript.words.toList(growable: false);
          _latestTranscript = transcript;
          _transcriptionDetails =
              'Audio ${_durationLabel(transcript.audioDuration)} · '
              'processed in ${_durationLabel(transcript.processingDuration)}';
          _operationPhase =
              'Audio ${_durationLabel(transcript.audioDuration)} · '
              'processed in ${_durationLabel(transcript.processingDuration)}';
        });
      }
      _recordDiagnostic(
        'Record transcription ${model.id}/$_language: completed '
        '(${_durationLabel(transcript.audioDuration)} audio)',
      );
    } on Object catch (error) {
      _recordDiagnostic(
        'Record transcription ${model.id}/$_language: '
        '${cancellation.isCancelled ? 'cancelled' : 'failed (${_errorCode(error)})'}',
      );
      if (mounted && !cancellation.isCancelled) {
        setState(() => _operationError = _friendlyError(error));
      }
    } finally {
      if (mounted) {
        setState(() {
          _working = false;
          _busyModelId = null;
          _operationCancellation = null;
        });
        await _refreshModels();
      }
    }
  }

  Future<void> _transcribeBytes(
    Uint8List bytes,
    AsrModel model,
    String language, {
    required String label,
  }) async {
    final cancellation = CancellationToken();
    setState(() {
      _working = true;
      _busyModelId = model.id;
      _operation = label;
      _operationPhase = '';
      _operationFraction = 0;
      _operationError = null;
      _operationCancellation = cancellation;
      _wordTimings = const [];
      _transcriptionDetails = null;
      _transcriptController.clear();
      _latestTranscript = null;
    });
    try {
      final transcript = await _asr.transcribe.fromBytes(
        bytes,
        model: model,
        language: _automaticLanguage ? 'auto' : language,
        languageModel: _automaticLanguage ? _selectedLanguageModel : null,
        candidates: _automaticLanguage ? model.languages : null,
        context: _contextText.trim().isEmpty ? null : _contextText.trim(),
        paragraphModel: _selectedParagraphModel,
        format: AudioFormat.wav,
        options: TranscriptionOptions(
          cancellation: cancellation,
          onProgress: (progress) {
            if (!mounted) return;
            setState(() {
              _operationFraction = progress.fraction;
              _operationPhase =
                  'Processed ${_durationLabel(progress.processedDuration)}';
            });
          },
        ),
      );
      if (mounted && !cancellation.isCancelled) {
        _transcriptController.text = transcript.text;
        setState(() {
          _audioDuration = transcript.audioDuration;
          _wordTimings = transcript.words.toList(growable: false);
          _latestTranscript = transcript;
          _transcriptionDetails =
              'Audio ${_durationLabel(transcript.audioDuration)} · '
              'processed in ${_durationLabel(transcript.processingDuration)}';
          _operationPhase =
              'Audio ${_durationLabel(transcript.audioDuration)} · '
              'processed in ${_durationLabel(transcript.processingDuration)}';
        });
      }
      _recordDiagnostic(
        'WAV transcription ${model.id}/$language: completed '
        '(${_durationLabel(transcript.audioDuration)} audio)',
      );
    } on Object catch (error) {
      _recordDiagnostic(
        'WAV transcription ${model.id}/$language: '
        '${cancellation.isCancelled ? 'cancelled' : 'failed (${_errorCode(error)})'}',
      );
      if (mounted && !cancellation.isCancelled) {
        setState(() => _operationError = _friendlyError(error));
      }
    } finally {
      if (mounted) {
        setState(() {
          _working = false;
          _busyModelId = null;
          _operationCancellation = null;
        });
        await _refreshModels();
      }
    }
  }

  Future<void> _startRecording() async {
    if (_recording ||
        _recordingCleanupNeeded ||
        _recordingStopping ||
        _live ||
        _microphoneStarting ||
        _liveFinishing ||
        _working) {
      return;
    }
    final startup = ++_microphoneStartGeneration;
    var microphoneStarted = false;
    setState(() {
      _microphoneStarting = true;
      _microphoneStartupCancelled = false;
    });
    try {
      // This call is only made after the user presses Record.
      final allowed = await _recorder.hasPermission();
      if (!mounted ||
          startup != _microphoneStartGeneration ||
          _microphoneStartupCancelled) {
        return;
      }
      if (!allowed) {
        _showMessage(
          'Microphone access is off. Allow it in system settings, then try again.',
        );
        return;
      }
      _recordingBytes.clear();
      _recordingStreamError = null;
      final stream = await _recorder.startStream(_pcmConfig);
      microphoneStarted = true;
      if (!mounted ||
          startup != _microphoneStartGeneration ||
          _microphoneStartupCancelled) {
        await _recorder.stop();
        microphoneStarted = false;
        return;
      }
      _recordingClock = Stopwatch()..start();
      final done = Completer<void>();
      _recordingDone = done;
      if (!mounted) {
        await _recorder.stop();
        microphoneStarted = false;
        return;
      }
      setState(() {
        _recording = true;
        _recordingCleanupNeeded = false;
        _recordedPcm = null;
        _recordedDuration = Duration.zero;
        _wordTimings = const [];
        _transcriptionDetails = null;
        _transcriptController.clear();
        _latestTranscript = null;
        _operationError = null;
      });
      _recordingSubscription = stream.listen(
        (chunk) {
          if (_recordingBytes.length + chunk.length > _maxRecordingBytes) {
            unawaited(_stopRecording());
            _showMessage('Recording stopped at the 10 minute safety limit.');
            return;
          }
          _recordingBytes.add(chunk);
        },
        onError: (Object error, StackTrace stack) {
          _recordingStreamError = error;
          if (!done.isCompleted) done.complete();
          unawaited(_stopRecording());
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
      );
      _recordingTicker?.cancel();
      _recordingTicker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && _recordingClock != null) {
          setState(() => _recordedDuration = _recordingClock!.elapsed);
        }
      });
    } on Object catch (error) {
      if (microphoneStarted && mounted) {
        setState(() {
          _recordingCleanupNeeded = true;
          _operationError =
              'Could not confirm microphone shutdown after recording startup. '
              'Retry Stop before leaving this screen. '
              '${_friendlyError(error)}';
        });
        _recordDiagnostic(
          'Recording startup: microphone stop not confirmed (${_errorCode(error)})',
        );
      } else if (mounted && startup == _microphoneStartGeneration) {
        _showMessage('Could not start recording: ${_friendlyError(error)}');
      }
    } finally {
      if (mounted && startup == _microphoneStartGeneration) {
        setState(() {
          _microphoneStarting = false;
          _microphoneStartupCancelled = false;
        });
      }
    }
  }

  static const int _maxRecordingBytes = 16000 * 2 * 60 * 10;
  static const RecordConfig _pcmConfig = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: 16000,
    numChannels: 1,
    echoCancel: true,
    noiseSuppress: true,
    streamBufferSize: 64 * 1024,
  );

  Completer<void>? _recordingDone;
  Object? _recordingStreamError;

  Future<void> _stopRecording() async {
    if ((!_recording && !_recordingCleanupNeeded) || _recordingStopping) {
      return;
    }
    final cleanupOnly = _recordingCleanupNeeded && !_recording;
    if (mounted) setState(() => _recordingStopping = true);
    if (!cleanupOnly) {
      _recordingTicker?.cancel();
      _recordingClock?.stop();
    }
    var recorderStopSucceeded = false;
    try {
      await _recorder.stop();
      recorderStopSucceeded = true;
      if (cleanupOnly) {
        if (mounted) {
          setState(() {
            _recordingCleanupNeeded = false;
            _operationError = null;
            _recordedPcm = null;
            _recordedDuration = Duration.zero;
          });
        }
        _recordDiagnostic(
          'Recording startup cleanup: microphone stop confirmed',
        );
        return;
      }
      await _recordingDone?.future;
      if (_recordingStreamError case final error?) {
        throw StateError('The microphone stream ended with an error: $error');
      }
      final bytes = _recordingBytes.takeBytes();
      if (!mounted) return;
      setState(() {
        _recording = false;
        _recordingCleanupNeeded = false;
        _recordedPcm = bytes.isEmpty ? null : bytes;
        _operationError = null;
        _recordedDuration = Duration(
          microseconds: (bytes.length / (16000 * 2) * 1000000).round(),
        );
      });
      _recordDiagnostic(
        bytes.isEmpty
            ? 'Recording: stopped with no audio'
            : 'Recording: captured ${_durationLabel(_recordedDuration)} PCM',
      );
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          if (recorderStopSucceeded) {
            _recording = false;
            _recordingCleanupNeeded = false;
            _recordedPcm = null;
            _operationError =
                'Recording could not be finalized: ${_friendlyError(error)}';
          } else {
            _recording = !cleanupOnly;
            _recordingCleanupNeeded = cleanupOnly;
            _operationError =
                'Microphone stop was not confirmed. Retry Stop before leaving this screen. '
                '${_friendlyError(error)}';
          }
        });
      }
      if (!recorderStopSucceeded) {
        _recordDiagnostic(
          'Recording: microphone stop not confirmed (${_errorCode(error)})',
        );
      }
    } finally {
      if (recorderStopSucceeded) {
        await _recordingSubscription?.cancel();
        _recordingSubscription = null;
        _recordingDone = null;
      }
      if (mounted) setState(() => _recordingStopping = false);
    }
  }

  Future<void> _startLive() async {
    final model = _selectedModel;
    if (model == null ||
        _language.isEmpty ||
        _live ||
        _recording ||
        _recordingCleanupNeeded ||
        _recordingStopping ||
        _microphoneStarting ||
        _liveFinishing ||
        _working) {
      return;
    }
    final startup = ++_microphoneStartGeneration;
    var microphoneStarted = false;
    Completer<void>? startingFinished;
    setState(() {
      _microphoneStarting = true;
      _microphoneStartupCancelled = false;
    });
    try {
      final allowed = await _recorder.hasPermission();
      if (!mounted ||
          startup != _microphoneStartGeneration ||
          _microphoneStartupCancelled) {
        return;
      }
      if (!allowed) {
        _showMessage(
          'Microphone access is off. Allow it in system settings, then try again.',
        );
        return;
      }
      final microphone = await _recorder.startStream(_pcmConfig);
      microphoneStarted = true;
      if (!mounted ||
          startup != _microphoneStartGeneration ||
          _microphoneStartupCancelled) {
        await _recorder.stop();
        return;
      }
      final session = ++_liveGeneration;
      final finished = Completer<void>();
      startingFinished = finished;
      _liveFinished = finished;
      _liveStopRequestedSession = null;
      setState(() {
        _live = true;
        _liveRecorderStopConfirmed = false;
        _liveFinishing = false;
        _busyModelId = model.id;
        _streamStatus = 'Listening · speak to see live recognition';
        _speechEndpoint = null;
        _liveCommittedText = '';
        _livePartialText = '';
        _liveStreamFailure = null;
        _liveFinalReceived = false;
        _wordTimings = const [];
        _transcriptionDetails = null;
        _operationError = null;
        _transcriptController.clear();
        _latestTranscript = null;
      });
      final subscription = _asr.transcribe
          .stream(
            microphone,
            model: model,
            language: _effectiveLanguage,
            languageModel: _automaticLanguage ? _selectedLanguageModel : null,
            candidates: _effectiveCandidates,
            context: _contextText.trim().isEmpty ? null : _contextText.trim(),
            paragraphModel: _selectedParagraphModel,
            sampleRate: 16000,
            channels: 1,
            encoding: PcmEncoding.s16le,
          )
          .listen(
            (update) {
              if (!mounted || session != _liveGeneration) return;
              setState(() {
                _transcriptController.text = update.text;
                _liveCommittedText = update.committedText;
                _livePartialText = update.partialText;
                if (update.endOfUtterance != null) {
                  _speechEndpoint = update.endOfUtterance!.at;
                }
                if (update.isFinal) {
                  _latestTranscript = Transcript(
                    text: update.text,
                    words: update.words,
                    language: update.language,
                    audioDuration:
                        update.metrics?.audioDuration ?? Duration.zero,
                    processingDuration:
                        update.metrics?.processingDuration ?? Duration.zero,
                    hasSpeech: update.words.isNotEmpty,
                    metrics: update.metrics,
                  );
                  _liveFinalReceived = true;
                  _streamStatus =
                      'Session finished · final transcript received';
                  _live = false;
                  _liveFinishing = true;
                  _recordDiagnostic(
                    'Live transcription ${model.id}/$_language: final update received',
                  );
                }
              });
            },
            onError: (Object error, StackTrace stack) {
              if (session != _liveGeneration) return;
              _liveStreamFailure = error;
              _recordDiagnostic(
                'Live transcription ${model.id}/$_language: failed (${_errorCode(error)})',
              );
              if (_liveStopRequestedSession == session) {
                if (mounted) {
                  setState(() {
                    _live = false;
                    _liveFinishing = true;
                    _operationError = _friendlyError(error);
                    _streamStatus = _liveFinalReceived
                        ? 'Final transcript received · the stream later reported an error'
                        : 'Live stream failed while finishing · no final transcript was received';
                  });
                }
                if (!finished.isCompleted) finished.complete();
                return;
              }
              if (mounted) {
                setState(() {
                  _operationError = _friendlyError(error);
                  _streamStatus = _liveFinalReceived
                      ? 'Final transcript received · the stream later reported an error'
                      : 'Live session stopped with an error · no final transcript was received';
                  _live = false;
                  _liveFinishing = true;
                });
              }
              _liveStopRequestedSession = session;
              final current = _liveSubscription;
              _liveSubscription = null;
              unawaited(_finishLiveAfterError(session, current, finished));
            },
            onDone: () {
              final stopRequested = _liveStopRequestedSession == session;
              if (mounted && session == _liveGeneration) {
                setState(() {
                  _live = false;
                  if (!stopRequested) {
                    _liveFinishing = false;
                    _busyModelId = null;
                  }
                  _streamStatus ??= 'Input ended';
                });
                if (!stopRequested) unawaited(_refreshModels());
              }
              if (!finished.isCompleted) finished.complete();
            },
            cancelOnError: false,
          );
      _liveSubscription = subscription;
    } on Object catch (error) {
      if (microphoneStarted) {
        final cleanupSession = ++_liveGeneration;
        final finished = startingFinished ?? Completer<void>();
        startingFinished = finished;
        _liveFinished = finished;
        if (!finished.isCompleted) finished.complete();
        _liveStopRequestedSession = cleanupSession;
        if (mounted) {
          setState(() {
            _live = false;
            _liveFinishing = true;
            _liveSubscription = null;
            _busyModelId = model.id;
            _operationError =
                'Could not start live audio: ${_friendlyError(error)}';
          });
        }
        var recorderStopSucceeded = false;
        Object? stopError;
        try {
          await _recorder.stop();
          recorderStopSucceeded = true;
        } on Object catch (caught) {
          stopError = caught;
        }
        if (mounted && cleanupSession == _liveGeneration) {
          setState(() {
            if (recorderStopSucceeded) {
              _live = false;
              _liveRecorderStopConfirmed = false;
              _liveFinishing = false;
              _busyModelId = null;
              _liveStopRequestedSession = null;
              _streamStatus = 'Live setup failed · microphone stopped · no transcript created';
            } else {
              _live = true;
              _liveRecorderStopConfirmed = false;
              _liveFinishing = false;
              _busyModelId = model.id;
              _liveStopRequestedSession = null;
              _streamStatus = 'Microphone stop was not confirmed · retry Stop';
              _operationError =
                  'Could not start live audio, and microphone stop was not '
                  'confirmed. Retry Stop before leaving this screen. '
                  '${_friendlyError(stopError ?? error)}';
            }
          });
          if (recorderStopSucceeded) {
            await _refreshModels();
          }
        }
      } else if (mounted && startup == _microphoneStartGeneration) {
        setState(() {
          _live = false;
          _liveFinishing = false;
          _operationError =
              'Could not start live audio: ${_friendlyError(error)}';
        });
      }
    } finally {
      if (mounted && startup == _microphoneStartGeneration) {
        setState(() {
          _microphoneStarting = false;
          _microphoneStartupCancelled = false;
        });
      }
    }
  }

  Future<void> _finishLiveAfterError(
    int session,
    StreamSubscription<TranscriptUpdate>? subscription,
    Completer<void> finished,
  ) async {
    var subscriptionCancelled = subscription == null;
    var recorderStopSucceeded = false;
    Object? cleanupError;
    try {
      if (subscription != null) {
        await subscription.cancel();
        subscriptionCancelled = true;
      }
    } on Object catch (error) {
      cleanupError = error;
    }
    try {
      await _recorder.stop();
      recorderStopSucceeded = true;
      _liveRecorderStopConfirmed = true;
    } on Object catch (error) {
      cleanupError ??= error;
    }
    if (!finished.isCompleted) finished.complete();
    if (mounted && session == _liveGeneration) {
      final streamFailure = _liveStreamFailure;
      final finalReceived = _liveFinalReceived;
      setState(() {
        if (subscriptionCancelled && recorderStopSucceeded) {
          _live = false;
          _liveFinishing = false;
          _busyModelId = null;
          _liveStopRequestedSession = null;
          _liveSubscription = null;
          _liveRecorderStopConfirmed = false;
          _liveStreamFailure = null;
          _operationError = _friendlyError(
            streamFailure ??
                cleanupError ??
                StateError('live stream ended without a final transcript'),
          );
          _streamStatus = finalReceived
              ? 'Final transcript received · the live stream later reported an error'
              : 'Live session ended after a stream error · no final transcript was received';
        } else {
          _live = true;
          _liveFinishing = false;
          _liveSubscription = subscriptionCancelled ? null : subscription;
          _liveStopRequestedSession = null;
          _liveRecorderStopConfirmed = recorderStopSucceeded;
          _streamStatus = subscriptionCancelled
              ? 'Microphone stop was not confirmed · retry Cancel'
              : 'Stream cleanup was not confirmed · retry Cancel';
          _operationError =
              'The live stream failed, and its cleanup was not confirmed. '
              'Retry Cancel before leaving this screen. '
              '${_friendlyError(cleanupError ?? StateError('unknown stop error'))}';
        }
      });
      if (subscriptionCancelled && recorderStopSucceeded) {
        await _refreshModels();
      }
    }
  }

  Future<void> _stopLive() async {
    if (!_live && !_liveFinishing) return;
    final session = _liveGeneration;
    final canDrainTranscript = _liveSubscription != null;
    _liveStopRequestedSession = session;
    setState(() {
      _liveFinishing = true;
      _streamStatus = 'Finishing the current audio…';
    });
    var recorderStopSucceeded = false;
    try {
      // Stopping the source closes the PCM stream. The SDK drains it and emits
      // its final update before this subscription completes.
      await _recorder.stop();
      recorderStopSucceeded = true;
      _liveRecorderStopConfirmed = true;
      await _liveFinished?.future;
    } on Object catch (error) {
      if (mounted && session == _liveGeneration) {
        setState(() {
          _operationError =
              'Microphone stop was not confirmed. Retry Stop or Cancel. '
              '${_friendlyError(error)}';
          _live = true;
          _liveFinishing = false;
          _liveStopRequestedSession = null;
          _streamStatus = 'Microphone stop was not confirmed';
        });
      }
    } finally {
      if (recorderStopSucceeded && mounted && session == _liveGeneration) {
        final streamFailure = _liveStreamFailure;
        final finalReceived = _liveFinalReceived;
        setState(() {
          _live = false;
          _liveFinishing = false;
          _busyModelId = null;
          _liveRecorderStopConfirmed = false;
          _liveStopRequestedSession = null;
          _operationError = streamFailure != null
              ? _friendlyError(streamFailure)
              : finalReceived
              ? null
              : 'The microphone stopped, but no final transcript was received.';
          _streamStatus = streamFailure != null
              ? finalReceived
                    ? 'Final transcript received · the stream later reported an error'
                    : 'Live stream failed while finishing · no final transcript was received'
              : finalReceived
              ? (_streamStatus ??
                    'Session finished · final transcript received')
              : canDrainTranscript
              ? 'Input ended without a final transcript'
              : 'Microphone stopped · no final transcript was available';
          _liveFinalReceived = false;
          _liveStreamFailure = null;
        });
        await _refreshModels();
      }
    }
  }

  Future<void> _cancelLive({bool showMessage = false}) async {
    if ((!_live && _liveSubscription == null) || _liveFinishing) return;
    final subscription = _liveSubscription;
    _liveSubscription = null;
    final cancellationSession = ++_liveGeneration;
    _liveStopRequestedSession = null;
    if (mounted) {
      setState(() {
        _liveFinishing = true;
        _streamStatus = 'Cancelling live session…';
      });
    }
    var subscriptionCancelled = subscription == null;
    var recorderStopSucceeded = _liveRecorderStopConfirmed;
    Object? cleanupError;
    try {
      if (subscription != null) {
        await subscription.cancel();
        subscriptionCancelled = true;
      }
    } on Object catch (error) {
      cleanupError = error;
    }
    if (!recorderStopSucceeded) {
      try {
        await _recorder.stop();
        recorderStopSucceeded = true;
        _liveRecorderStopConfirmed = true;
      } on Object catch (error) {
        cleanupError ??= error;
      }
    }
    final finished = _liveFinished;
    final finalReceived = _liveFinalReceived;
    if (finished != null && !finished.isCompleted) finished.complete();
    if (mounted && cancellationSession == _liveGeneration) {
      setState(() {
        if (subscriptionCancelled && recorderStopSucceeded) {
          _live = false;
          _liveFinishing = false;
          _busyModelId = null;
          _liveRecorderStopConfirmed = false;
          _operationError = null;
          _liveSubscription = null;
          _liveFinalReceived = false;
          _liveStreamFailure = null;
          _streamStatus = finalReceived
              ? 'Session cancelled after a final update was received'
              : 'Session cancelled · no final result was created';
        } else {
          _live = true;
          _liveFinishing = false;
          _liveSubscription = subscriptionCancelled ? null : subscription;
          _liveRecorderStopConfirmed = recorderStopSucceeded;
          _streamStatus = subscriptionCancelled
              ? 'Microphone stop was not confirmed · retry Cancel'
              : 'Stream cleanup was not confirmed · retry Cancel';
          _operationError =
              'Could not confirm live-session cleanup. Retry Cancel before '
              'leaving this screen. '
              '${_friendlyError(cleanupError ?? StateError('unknown stop error'))}';
        }
      });
      if (subscriptionCancelled && recorderStopSucceeded) {
        _recordDiagnostic(
          finalReceived
              ? 'Live transcription: cancelled after a final update'
              : 'Live transcription: cancelled without a final result',
        );
        if (showMessage) {
          _showMessage(
            'Live recognition stopped when the app left the foreground.',
          );
        }
        await _refreshModels();
      } else {
        _recordDiagnostic(
          'Live transcription: microphone stop not confirmed '
          '(${_errorCode(cleanupError ?? StateError('unknown stop error'))})',
        );
      }
    }
  }

  Future<void> _cancelOperation() async {
    _operationCancellation?.cancel();
    setState(() {
      _operation = 'Cancelling…';
      _operationPhase = 'Waiting for native work to finish';
    });
  }

  void _setLanguage(String value) {
    setState(() {
      _language = value;
      final model = _selectedModel;
      if (model?.sourceKind == ModelSourceKind.customUrl) {
        _customLanguageByModelId[model!.id] = value;
      }
    });
  }

  void _selectModel(AsrModel model) {
    if (_working ||
        _live ||
        _recording ||
        _recordingCleanupNeeded ||
        _recordingStopping ||
        _microphoneStarting ||
        _liveFinishing) {
      return;
    }
    setState(() {
      _selectedModelId = model.id;
      _language =
          model.languages.firstOrNull ??
          _customLanguageByModelId[model.id] ??
          '';
      if (model.languages.isEmpty) _automaticLanguage = false;
      _tab = _lastWorkflowTab;
    });
  }

  void _showMessage(String message) {
    if (!mounted) return;
    final navigatorContext = _navigatorKey.currentContext;
    if (navigatorContext == null) return;
    ScaffoldMessenger.of(navigatorContext)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _openModels() {
    if (_working ||
        _live ||
        _recording ||
        _recordingCleanupNeeded ||
        _recordingStopping ||
        _microphoneStarting ||
        _liveFinishing) {
      _showMessage('Finish the current operation before changing models.');
      return;
    }
    setState(() {
      _lastWorkflowTab = _tab;
      _tab = 3;
    });
  }

  void _recordDiagnostic(String event) {
    _diagnosticEvents.add(
      '${DateTime.now().toUtc().toIso8601String()}  $event',
    );
    if (_diagnosticEvents.length > 12) {
      _diagnosticEvents.removeRange(0, _diagnosticEvents.length - 12);
    }
  }

  void _showDiagnostics() {
    final navigatorContext = _navigatorKey.currentContext;
    if (navigatorContext == null) return;
    Navigator.of(navigatorContext).push(
      MaterialPageRoute<void>(
        builder: (context) => _DiagnosticsPage(
          asr: _asr,
          catalogCount: _catalog.length,
          installedModels: List.of(_installed),
          selectedModel: _selectedModel,
          selectedLanguage: _language,
          recentAppEvents: List.of(_diagnosticEvents),
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _microphoneStartGeneration++;
    _liveGeneration++;
    _recordingTicker?.cancel();
    _operationCancellation?.cancel();
    unawaited(_recordingSubscription?.cancel());
    unawaited(_liveSubscription?.cancel());
    unawaited(_recorder.dispose());
    unawaited(_asr.dispose());
    _transcriptController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      _RecognitionPage(
        mode: _RecognitionMode.file,
        onShowDiagnostics: _showDiagnostics,
        model: _selectedModel,
        recognizers: _recognizers,
        language: _language,
        onModelChanged: _selectModel,
        onLanguageChanged: _setLanguage,
        automaticLanguage: _automaticLanguage,
        onAutomaticLanguageChanged: (value) =>
            setState(() => _automaticLanguage = value),
        languageModels: _languageModels,
        languageModelId: _languageModelId,
        onLanguageModelChanged: (id) => setState(() => _languageModelId = id),
        contextText: _contextText,
        onContextChanged: (value) => _contextText = value,
        paragraphModels: _paragraphModels,
        paragraphModelId: _paragraphModelId,
        onParagraphModelChanged: (id) => setState(() => _paragraphModelId = id),
        onOpenModels: _openModels,
        transcript: _transcriptController,
        transcriptWords: _wordTimings,
        working: _working,
        resultDetails: _transcriptionDetails,
        microphoneStarting: _microphoneStarting,
        recordingCleanupNeeded: _recordingCleanupNeeded,
        recordingStopping: _recordingStopping,
        isLiveFinishing: _liveFinishing,
        operation: _operation,
        operationPhase: _operationPhase,
        operationFraction: _operationFraction,
        operationError: _operationError,
        onCancelOperation: _cancelOperation,
        audioFile: _audioFile,
        audioDuration: _audioDuration,
        onPickAudio: _pickAudio,
        onTranscribeFile: _transcribeFile,
        onClearTranscript: () {
          setState(() {
            _audioFile = null;
            _audioDuration = null;
            _wordTimings = const [];
            _transcriptionDetails = null;
            _transcriptController.clear();
            _latestTranscript = null;
          });
        },
        onCopyTranscript: _copyTranscript,
        onExportTranscript: _copyTranscriptExport,
        hasTranscriptExport: _latestTranscript != null,
      ),
      _RecognitionPage(
        mode: _RecognitionMode.record,
        onShowDiagnostics: _showDiagnostics,
        model: _selectedModel,
        recognizers: _recognizers,
        language: _language,
        onModelChanged: _selectModel,
        onLanguageChanged: _setLanguage,
        automaticLanguage: _automaticLanguage,
        onAutomaticLanguageChanged: (value) =>
            setState(() => _automaticLanguage = value),
        languageModels: _languageModels,
        languageModelId: _languageModelId,
        onLanguageModelChanged: (id) => setState(() => _languageModelId = id),
        contextText: _contextText,
        onContextChanged: (value) => _contextText = value,
        paragraphModels: _paragraphModels,
        paragraphModelId: _paragraphModelId,
        onParagraphModelChanged: (id) => setState(() => _paragraphModelId = id),
        onOpenModels: _openModels,
        transcript: _transcriptController,
        transcriptWords: _wordTimings,
        working: _working,
        resultDetails: _transcriptionDetails,
        microphoneStarting: _microphoneStarting,
        recordingCleanupNeeded: _recordingCleanupNeeded,
        recordingStopping: _recordingStopping,
        isLiveFinishing: _liveFinishing,
        operation: _operation,
        operationPhase: _operationPhase,
        operationFraction: _operationFraction,
        operationError: _operationError,
        onCancelOperation: _cancelOperation,
        isRecording: _recording || _recordingCleanupNeeded,
        recordedBytes: _recordedPcm?.length,
        recordedDuration: _recordedDuration,
        onStartRecording: _startRecording,
        onStopRecording: _stopRecording,
        onDiscardRecording: () => setState(() {
          _recordedPcm = null;
          _recordedDuration = Duration.zero;
          _wordTimings = const [];
          _transcriptionDetails = null;
          _transcriptController.clear();
          _latestTranscript = null;
        }),
        onTranscribeRecording: _transcribeRecording,
        onCopyTranscript: _copyTranscript,
        onExportTranscript: _copyTranscriptExport,
        hasTranscriptExport: _latestTranscript != null,
      ),
      _RecognitionPage(
        mode: _RecognitionMode.live,
        onShowDiagnostics: _showDiagnostics,
        model: _selectedModel,
        recognizers: _recognizers,
        language: _language,
        onModelChanged: _selectModel,
        onLanguageChanged: _setLanguage,
        automaticLanguage: _automaticLanguage,
        onAutomaticLanguageChanged: (value) =>
            setState(() => _automaticLanguage = value),
        languageModels: _languageModels,
        languageModelId: _languageModelId,
        onLanguageModelChanged: (id) => setState(() => _languageModelId = id),
        contextText: _contextText,
        onContextChanged: (value) => _contextText = value,
        paragraphModels: _paragraphModels,
        paragraphModelId: _paragraphModelId,
        onParagraphModelChanged: (id) => setState(() => _paragraphModelId = id),
        onOpenModels: _openModels,
        transcript: _transcriptController,
        transcriptWords: const [],
        working: _working,
        resultDetails: null,
        microphoneStarting: _microphoneStarting,
        recordingCleanupNeeded: _recordingCleanupNeeded,
        recordingStopping: _recordingStopping,
        isLiveFinishing: _liveFinishing,
        liveRecorderStopConfirmed: _liveRecorderStopConfirmed,
        operationError: _operationError,
        isLive: _live,
        streamStatus: _streamStatus,
        speechEndpoint: _speechEndpoint,
        liveCommittedText: _liveCommittedText,
        livePartialText: _livePartialText,
        onStartLive: _startLive,
        onStopLive: _stopLive,
        onCancelLive: _cancelLive,
        onCopyTranscript: _copyTranscript,
        onExportTranscript: _copyTranscriptExport,
        hasTranscriptExport: _latestTranscript != null,
      ),
      _ModelLibraryPage(
        onShowDiagnostics: _showDiagnostics,
        loading: _catalogLoading,
        error: _catalogError,
        catalog: _catalog,
        installed: _installed,
        selectedId: _selectedModelId,
        downloads: _downloads,
        downloadTokens: _downloadTokens,
        modelErrors: _modelErrors,
        working: _working,
        operation: _operation,
        operationError: _operationError,
        busyModelId: _busyModelId,
        onRefresh: _refreshModels,
        onDownload: _download,
        onImportCustom: _importCustomModel,
        onCancelDownload: (id) => _downloadTokens[id]?.cancel(),
        onSelect: _selectModel,
        onWarmup: _warmup,
        onUnload: _unload,
        onRemove: _remove,
      ),
    ];
    void selectTab(int index) {
      if (_working ||
          _live ||
          _recording ||
          _recordingCleanupNeeded ||
          _recordingStopping ||
          _microphoneStarting ||
          _liveFinishing) {
        _showMessage('Finish the current operation before changing screens.');
        return;
      }
      setState(() {
        if (index == 3 && _tab < 3) _lastWorkflowTab = _tab;
        _tab = index;
      });
      if (index == 3) unawaited(_refreshModels());
    }

    return MaterialApp(
      navigatorKey: _navigatorKey,
      locale: widget.locale,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('fa')],
      title: 'Flutter TinyASR',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff176f67)),
        useMaterial3: true,
        visualDensity: VisualDensity.standard,
      ),
      home: LayoutBuilder(
        builder: (context, constraints) {
          final useRail = constraints.maxWidth >= 840;
          return Scaffold(
            body: SafeArea(
              child: useRail
                  ? Row(
                      children: [
                        NavigationRail(
                          selectedIndex: _tab,
                          labelType: NavigationRailLabelType.all,
                          onDestinationSelected: selectTab,
                          destinations: const [
                            NavigationRailDestination(
                              icon: Icon(Icons.audio_file_outlined),
                              selectedIcon: Icon(Icons.audio_file),
                              label: Text('File'),
                            ),
                            NavigationRailDestination(
                              icon: Icon(Icons.mic_none),
                              selectedIcon: Icon(Icons.mic),
                              label: Text('Record'),
                            ),
                            NavigationRailDestination(
                              icon: Icon(Icons.graphic_eq),
                              selectedIcon: Icon(Icons.multitrack_audio),
                              label: Text('Live'),
                            ),
                            NavigationRailDestination(
                              icon: Icon(Icons.library_music_outlined),
                              selectedIcon: Icon(Icons.library_music),
                              label: Text('Models'),
                            ),
                          ],
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(child: pages[_tab]),
                      ],
                    )
                  : pages[_tab],
            ),
            bottomNavigationBar: useRail
                ? null
                : NavigationBar(
                    selectedIndex: _tab,
                    onDestinationSelected: selectTab,
                    destinations: const [
                      NavigationDestination(
                        icon: Icon(Icons.audio_file_outlined),
                        selectedIcon: Icon(Icons.audio_file),
                        label: 'File',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.mic_none),
                        selectedIcon: Icon(Icons.mic),
                        label: 'Record',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.graphic_eq),
                        selectedIcon: Icon(Icons.multitrack_audio),
                        label: 'Live',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.library_music_outlined),
                        selectedIcon: Icon(Icons.library_music),
                        label: 'Models',
                      ),
                    ],
                  ),
          );
        },
      ),
    );
  }

  Future<void> _copyTranscriptExport(String action) async {
    final transcript = _latestTranscript;
    if (transcript == null) return;
    final parts = action.split(':');
    if (parts.length != 2) return;
    final format = parts[1];
    final (text, label, extension, mimeType) = switch (format) {
      'json' => (
        const JsonEncoder.withIndent('  ').convert(transcript.toJson()),
        'JSON',
        'json',
        'application/json',
      ),
      'srt' => (transcript.toSrt(), 'SubRip', 'srt', 'application/x-subrip'),
      'vtt' => (transcript.toVtt(), 'WebVTT', 'vtt', 'text/vtt'),
      _ => throw ArgumentError.value(format, 'format'),
    };
    if (parts[0] == 'save') {
      try {
        final saved = await FileSaver.instance.saveAs(
          name: 'tinyasr-transcript',
          bytes: Uint8List.fromList(utf8.encode(text)),
          fileExtension: extension,
          mimeType: MimeType.custom,
          customMimeType: mimeType,
          dialogTitle: 'Save $label transcript',
        );
        if (saved != null) _showMessage('$label transcript saved.');
      } on Object catch (error) {
        if (mounted) {
          _showMessage(
            'Could not save the $label transcript: ${_friendlyError(error)}',
          );
        }
      }
      return;
    }
    if (parts[0] != 'copy') return;
    await Clipboard.setData(ClipboardData(text: text));
    _showMessage('$label transcript copied to clipboard.');
  }

  Future<void> _copyTranscript() async {
    final text = _transcriptController.text.trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    _showMessage('Transcript copied to clipboard.');
  }
}
