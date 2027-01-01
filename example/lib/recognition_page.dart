part of 'main.dart';

class _RecognitionPage extends StatelessWidget {
  const _RecognitionPage({
    required this.mode,
    required this.onShowDiagnostics,
    required this.model,
    required this.recognizers,
    required this.language,
    required this.onModelChanged,
    required this.onLanguageChanged,
    required this.automaticLanguage,
    required this.onAutomaticLanguageChanged,
    required this.languageModels,
    required this.languageModelId,
    required this.onLanguageModelChanged,
    required this.contextText,
    required this.onContextChanged,
    required this.paragraphModels,
    required this.paragraphModelId,
    required this.onParagraphModelChanged,
    required this.onOpenModels,
    required this.transcript,
    this.transcriptWords = const [],
    required this.onCopyTranscript,
    required this.onExportTranscript,
    required this.hasTranscriptExport,
    this.working = false,
    this.resultDetails,
    this.microphoneStarting = false,
    this.recordingCleanupNeeded = false,
    this.recordingStopping = false,
    this.isLiveFinishing = false,
    this.liveRecorderStopConfirmed = false,
    this.operation,
    this.operationPhase = '',
    this.operationFraction,
    this.operationError,
    this.onCancelOperation,
    this.audioFile,
    this.audioDuration,
    this.onPickAudio,
    this.onTranscribeFile,
    this.onClearTranscript,
    this.isRecording = false,
    this.recordedBytes,
    this.recordedDuration = Duration.zero,
    this.onStartRecording,
    this.onStopRecording,
    this.onDiscardRecording,
    this.onTranscribeRecording,
    this.isLive = false,
    this.streamStatus,
    this.speechEndpoint,
    this.liveCommittedText = '',
    this.livePartialText = '',
    this.onStartLive,
    this.onStopLive,
    this.onCancelLive,
  });

  final _RecognitionMode mode;
  final VoidCallback onShowDiagnostics;
  final AsrModel? model;
  final List<AsrModel> recognizers;
  final String language;
  final ValueChanged<AsrModel> onModelChanged;
  final ValueChanged<String> onLanguageChanged;
  final bool automaticLanguage;
  final ValueChanged<bool> onAutomaticLanguageChanged;
  final List<AsrModel> languageModels;
  final String? languageModelId;
  final ValueChanged<String?> onLanguageModelChanged;
  final String contextText;
  final ValueChanged<String> onContextChanged;
  final List<AsrModel> paragraphModels;
  final String? paragraphModelId;
  final ValueChanged<String?> onParagraphModelChanged;
  final VoidCallback onOpenModels;
  final TextEditingController transcript;
  final List<TranscriptWord> transcriptWords;
  final VoidCallback onCopyTranscript;
  final ValueChanged<String> onExportTranscript;
  final bool hasTranscriptExport;
  final bool working;
  final String? resultDetails;
  final bool microphoneStarting;
  final bool recordingCleanupNeeded;
  final bool recordingStopping;
  final bool isLiveFinishing;
  final bool liveRecorderStopConfirmed;
  final String? operation;
  final String operationPhase;
  final double? operationFraction;
  final String? operationError;
  final VoidCallback? onCancelOperation;
  final PickedAudio? audioFile;
  final Duration? audioDuration;
  final VoidCallback? onPickAudio;
  final VoidCallback? onTranscribeFile;
  final VoidCallback? onClearTranscript;
  final bool isRecording;
  final int? recordedBytes;
  final Duration recordedDuration;
  final VoidCallback? onStartRecording;
  final VoidCallback? onStopRecording;
  final VoidCallback? onDiscardRecording;
  final VoidCallback? onTranscribeRecording;
  final bool isLive;
  final String? streamStatus;
  final Duration? speechEndpoint;
  final String liveCommittedText;
  final String livePartialText;
  final VoidCallback? onStartLive;
  final VoidCallback? onStopLive;
  final VoidCallback? onCancelLive;

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      slivers: [
        SliverAppBar(
          title: const Text('TinyASR'),
          floating: true,
          actions: [
            IconButton(
              tooltip: 'Diagnostics and test report',
              onPressed: onShowDiagnostics,
              icon: const Icon(Icons.bug_report_outlined),
            ),
          ],
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          sliver: SliverList.list(
            children: [
              Text(
                switch (mode) {
                  _RecognitionMode.file => 'Transcribe a WAV file',
                  _RecognitionMode.record => 'Record, then transcribe',
                  _RecognitionMode.live => 'Live transcription',
                },
                style: Theme.of(context).textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                switch (mode) {
                  _RecognitionMode.file =>
                    'Choose your own WAV audio and review the result.',
                  _RecognitionMode.record =>
                    'Capture speech on this device, then run one pass.',
                  _RecognitionMode.live => 'See partial speech as it arrives, then finish the session.',
                },
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 18),
              _modelChooser(context),
              const SizedBox(height: 8),
              _advancedOptions(context),
              const SizedBox(height: 16),
              if (mode == _RecognitionMode.file) _fileControls(context),
              if (mode == _RecognitionMode.record) _recordControls(context),
              if (mode == _RecognitionMode.live) _liveControls(context),
              if (operation != null && working) ...[
                const SizedBox(height: 14),
                _ProgressCard(
                  title: operation!,
                  phase: operationPhase,
                  fraction: operationFraction,
                  onCancel: onCancelOperation,
                ),
              ],
              if (resultDetails != null &&
                  mode != _RecognitionMode.live &&
                  !working) ...[
                const SizedBox(height: 12),
                _StatusCard(
                  icon: Icons.check_circle_outline,
                  title: 'Transcription complete',
                  detail: resultDetails!,
                  active: false,
                ),
              ],
              if (operationError != null) ...[
                const SizedBox(height: 12),
                _ErrorCard(message: operationError!),
              ],
              if (mode == _RecognitionMode.live && streamStatus != null) ...[
                const SizedBox(height: 12),
                _StatusCard(
                  icon: isLive ? Icons.graphic_eq : Icons.info_outline,
                  title: streamStatus!,
                  detail: speechEndpoint == null
                      ? 'The microphone remains on this device.'
                      : 'End of utterance at ${_durationLabel(speechEndpoint!)} · session may continue',
                  active: isLive,
                ),
              ],
              if (transcript.text.isNotEmpty ||
                  mode != _RecognitionMode.live) ...[
                const SizedBox(height: 16),
                _TranscriptCard(
                  controller: transcript,
                  words: transcriptWords,
                  onCopy: onCopyTranscript,
                  onExport: onExportTranscript,
                  hasExport: hasTranscriptExport,
                  label: mode == _RecognitionMode.live
                      ? 'Live transcript'
                      : 'Transcript',
                  rtl: _containsRtl(transcript.text),
                ),
              ],
              const SizedBox(height: 20),
              _PrivacyNote(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _advancedOptions(BuildContext context) {
    final locked = _controlsLocked;
    return Card(
      child: ExpansionTile(
        leading: const Icon(Icons.tune),
        title: const Text('Advanced recognition'),
        subtitle: const Text('Optional language, context and formatting'),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Detect language automatically'),
            subtitle: Text(
              languageModels.isEmpty
                  ? 'Install TinyLID in Models to enable automatic selection.'
                  : 'TinyLID selects one supported language before recognition.',
            ),
            value: automaticLanguage,
            onChanged: locked || languageModels.isEmpty
                ? null
                : onAutomaticLanguageChanged,
          ),
          if (languageModels.isNotEmpty)
            DropdownButtonFormField<String>(
              initialValue: languageModelId ?? languageModels.first.id,
              decoration: const InputDecoration(labelText: 'TinyLID model'),
              items: languageModels
                  .map(
                    (item) => DropdownMenuItem(
                      value: item.id,
                      child: Text(item.name, overflow: TextOverflow.ellipsis),
                    ),
                  )
                  .toList(growable: false),
              onChanged: locked ? null : onLanguageModelChanged,
            )
          else
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: locked ? null : onOpenModels,
                icon: const Icon(Icons.library_music_outlined),
                label: const Text('Open Models'),
              ),
            ),
          const SizedBox(height: 8),
          TextFormField(
            initialValue: contextText,
            enabled: !locked,
            minLines: 1,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: 'Context words (optional)',
              hintText: 'Names or terms to guide recognition',
              border: OutlineInputBorder(),
            ),
            onChanged: onContextChanged,
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            initialValue: paragraphModelId ?? 'none',
            decoration: const InputDecoration(
              labelText: 'Paragraph formatting',
            ),
            items: [
              const DropdownMenuItem(value: 'none', child: Text('Off')),
              ...paragraphModels.map(
                (item) => DropdownMenuItem(
                  value: item.id,
                  child: Text(item.name, overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
            onChanged: locked
                ? null
                : (id) => onParagraphModelChanged(id == 'none' ? null : id),
          ),
          if (paragraphModels.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'TinyPar stays off until you install it in Models.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _modelChooser(BuildContext context) {
    if (recognizers.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('No installed recognizer'),
              const SizedBox(height: 4),
              const Text('Download an available model to run this workflow.'),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: onOpenModels,
                icon: const Icon(Icons.library_music_outlined),
                label: const Text('Open model library'),
              ),
            ],
          ),
        ),
      );
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            DropdownButtonFormField<String>(
              initialValue: model?.id,
              decoration: const InputDecoration(
                labelText: 'Installed recognizer',
                prefixIcon: Icon(Icons.memory_outlined),
                border: OutlineInputBorder(),
              ),
              items: recognizers
                  .map(
                    (item) => DropdownMenuItem(
                      value: item.id,
                      child: Text(item.name, overflow: TextOverflow.ellipsis),
                    ),
                  )
                  .toList(growable: false),
              onChanged: _controlsLocked
                  ? null
                  : (id) {
                      final selected = recognizers.where(
                        (item) => item.id == id,
                      );
                      if (selected.isNotEmpty) onModelChanged(selected.first);
                    },
            ),
            const SizedBox(height: 12),
            if (model?.languages.isNotEmpty == true)
              DropdownButtonFormField<String>(
                initialValue: model?.languages.contains(language) == true
                    ? language
                    : model?.languages.firstOrNull,
                decoration: const InputDecoration(
                  labelText: 'Language',
                  prefixIcon: Icon(Icons.translate),
                  border: OutlineInputBorder(),
                ),
                items: model?.languages
                    .map(
                      (code) =>
                          DropdownMenuItem(value: code, child: Text(code)),
                    )
                    .toList(growable: false),
                onChanged: _controlsLocked
                    ? null
                    : (value) {
                        if (value != null) onLanguageChanged(value);
                      },
              )
            else
              TextFormField(
                key: ValueKey('custom-language-${model?.id}'),
                initialValue: language,
                enabled: !_controlsLocked,
                decoration: const InputDecoration(
                  labelText: 'Language code for custom model',
                  hintText: 'For example, en or fa',
                  prefixIcon: Icon(Icons.translate),
                  border: OutlineInputBorder(),
                ),
                onChanged: onLanguageChanged,
              ),
            if (model case final selected?) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  selected.isLoaded
                      ? 'Loaded in memory'
                      : 'Installed · not loaded',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: selected.isLoaded
                        ? Theme.of(context).colorScheme.primary
                        : Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  bool get _controlsLocked =>
      working ||
      microphoneStarting ||
      recordingCleanupNeeded ||
      recordingStopping ||
      isRecording ||
      isLive ||
      isLiveFinishing;

  Widget _fileControls(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (audioFile == null) ...[
              const Icon(Icons.audio_file_outlined, size: 32),
              const SizedBox(height: 8),
              const Text('Supported input: WAV · PCM16 or float32'),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: working ? null : onPickAudio,
                icon: const Icon(Icons.folder_open),
                label: const Text('Choose audio file'),
              ),
            ] else ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const CircleAvatar(child: Icon(Icons.graphic_eq)),
                title: Text(audioFile!.name, maxLines: 2),
                subtitle: Text(
                  '${_byteLabel(audioFile!.size)}${audioDuration == null ? '' : ' · ${_durationLabel(audioDuration!)}'}',
                ),
                trailing: IconButton(
                  tooltip: 'Choose another file',
                  onPressed: working ? null : onPickAudio,
                  icon: const Icon(Icons.swap_horiz),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: model == null || working || isLive
                          ? null
                          : onTranscribeFile,
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Transcribe WAV'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: 'Clear selected file',
                    onPressed: working ? null : onClearTranscript,
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _recordControls(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  recordingCleanupNeeded
                      ? Icons.warning_amber_outlined
                      : isRecording
                      ? Icons.fiber_manual_record
                      : Icons.mic_none,
                  color: isRecording
                      ? Theme.of(context).colorScheme.error
                      : null,
                  size: 32,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    recordingCleanupNeeded
                        ? 'Microphone stop needs retry'
                        : recordingStopping
                        ? 'Stopping recording…'
                        : microphoneStarting && !isRecording
                        ? 'Starting microphone…'
                        : isRecording
                        ? 'Recording · ${_durationLabel(recordedDuration)}'
                        : recordedBytes == null
                        ? 'Ready to record'
                        : 'Recording ready · ${_durationLabel(recordedDuration)}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text('Microphone audio is kept on this device.'),
            const SizedBox(height: 14),
            if (recordedBytes != null && !isRecording) ...[
              Text('${_byteLabel(recordedBytes!)} · PCM16 · 16 kHz mono'),
              const SizedBox(height: 12),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!isRecording && recordedBytes == null)
                  FilledButton.icon(
                    onPressed:
                        working ||
                            microphoneStarting ||
                            recordingStopping ||
                            isLiveFinishing
                        ? null
                        : onStartRecording,
                    icon: microphoneStarting || recordingStopping
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.mic),
                    label: Text(
                      recordingStopping
                          ? 'Stopping…'
                          : microphoneStarting
                          ? 'Starting…'
                          : 'Start recording',
                    ),
                  ),
                if (isRecording)
                  FilledButton.icon(
                    onPressed: recordingStopping ? null : onStopRecording,
                    icon: const Icon(Icons.stop),
                    label: Text(
                      recordingCleanupNeeded
                          ? 'Retry microphone stop'
                          : recordingStopping
                          ? 'Stopping…'
                          : 'Stop recording',
                    ),
                  ),
                if (recordedBytes != null && !isRecording) ...[
                  FilledButton.icon(
                    onPressed: model == null || working || recordingStopping
                        ? null
                        : onTranscribeRecording,
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Transcribe recording'),
                  ),
                  OutlinedButton.icon(
                    onPressed: working || recordingStopping
                        ? null
                        : onDiscardRecording,
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Discard'),
                  ),
                  OutlinedButton.icon(
                    onPressed:
                        working || recordingStopping || microphoneStarting
                        ? null
                        : onStartRecording,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Record again'),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Records 16 kHz mono PCM16, supported by the one-shot API. Maximum 10 minutes per take.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  Widget _liveControls(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Live input · PCM16 · 16 kHz · mono'),
            const SizedBox(height: 8),
            const Text(
              'Partial and committed text arrive during speech. Stop ends the input and waits for the final update.',
            ),
            const SizedBox(height: 12),
            _LiveSegments(
              committedText: liveCommittedText,
              partialText: livePartialText,
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              children: [
                if (!isLive)
                  FilledButton.icon(
                    onPressed:
                        model == null ||
                            working ||
                            microphoneStarting ||
                            isLiveFinishing
                        ? null
                        : onStartLive,
                    icon: microphoneStarting
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.graphic_eq),
                    label: Text(
                      isLiveFinishing
                          ? 'Finishing live session…'
                          : microphoneStarting
                          ? 'Starting…'
                          : 'Start live',
                    ),
                  ),
                if (isLive) ...[
                  FilledButton.icon(
                    onPressed: isLiveFinishing || liveRecorderStopConfirmed
                        ? null
                        : onStopLive,
                    icon: const Icon(Icons.stop),
                    label: Text(
                      isLiveFinishing
                          ? 'Finalizing…'
                          : liveRecorderStopConfirmed
                          ? 'Microphone stopped'
                          : 'Stop and finalize',
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: isLiveFinishing ? null : onCancelLive,
                    icon: const Icon(Icons.close),
                    label: const Text('Cancel session'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

enum _RecognitionMode { file, record, live }
