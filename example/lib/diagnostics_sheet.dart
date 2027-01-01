part of 'main.dart';

class _DiagnosticsPage extends StatefulWidget {
  const _DiagnosticsPage({
    required this.asr,
    required this.catalogCount,
    required this.installedModels,
    required this.selectedModel,
    required this.selectedLanguage,
    required this.recentAppEvents,
  });

  final FlutterASR asr;
  final int catalogCount;
  final List<AsrModel> installedModels;
  final AsrModel? selectedModel;
  final String selectedLanguage;
  final List<String> recentAppEvents;

  @override
  State<_DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<_DiagnosticsPage> {
  static const _allModels = '*';
  static const _maxVisibleLogEvents = 32;

  RuntimeInfo? _runtime;
  String? _runtimeError;
  bool _runtimeLoading = true;
  AsrSnapshot? _snapshot;
  String? _snapshotError;
  bool _snapshotLoading = false;
  String _selectedFilterId = _allModels;
  StreamSubscription<AsrSnapshot>? _monitorSubscription;
  StreamSubscription<AsrLogEvent>? _logSubscription;
  final List<AsrLogEvent> _logEvents = [];
  String? _monitorError;
  String? _logError;

  AsrModel? get _filterModel {
    if (_selectedFilterId == _allModels) return null;
    for (final model in widget.installedModels) {
      if (model.id == _selectedFilterId) return model;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadRuntime());
  }

  Future<void> _loadRuntime() async {
    try {
      final runtime = await widget.asr.runtime.info();
      if (!mounted) return;
      setState(() {
        _runtime = runtime;
        _runtimeLoading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _runtimeError = _errorCode(error);
        _runtimeLoading = false;
      });
    }
  }

  Future<void> _refreshSnapshot() async {
    if (_snapshotLoading) return;
    setState(() {
      _snapshotLoading = true;
      _snapshotError = null;
    });
    try {
      final snapshot = await widget.asr.monitor.snapshot(model: _filterModel);
      if (!mounted) return;
      setState(() => _snapshot = snapshot);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _snapshotError = _errorCode(error));
    } finally {
      if (mounted) setState(() => _snapshotLoading = false);
    }
  }

  Future<void> _selectModelFilter(String? id) async {
    if (id == null || id == _selectedFilterId) return;
    final resumeMonitoring = _monitorSubscription != null;
    await _stopMonitoring();
    if (!mounted) return;
    setState(() => _selectedFilterId = id);
    if (_snapshot != null) unawaited(_refreshSnapshot());
    if (resumeMonitoring) _startMonitoring();
  }

  void _startMonitoring() {
    if (_monitorSubscription != null) return;
    try {
      final subscription = widget.asr.monitor
          .stream(model: _filterModel)
          .listen(
            (snapshot) {
              if (!mounted) return;
              setState(() {
                _snapshot = snapshot;
                _snapshotError = null;
              });
            },
            onError: (Object error, StackTrace _) {
              if (!mounted) return;
              setState(() => _monitorError = _errorCode(error));
            },
            onDone: () {
              if (!mounted) return;
              setState(() => _monitorSubscription = null);
            },
          );
      setState(() {
        _monitorSubscription = subscription;
        _monitorError = null;
        _snapshotError = null;
      });
    } on Object catch (error) {
      setState(() => _monitorError = _errorCode(error));
    }
  }

  Future<void> _stopMonitoring() async {
    final subscription = _monitorSubscription;
    if (subscription == null) return;
    setState(() => _monitorSubscription = null);
    await subscription.cancel();
  }

  void _startLogCapture() {
    if (_logSubscription != null) return;
    try {
      final subscription = widget.asr.logs.stream().listen(
        (event) {
          if (!mounted) return;
          setState(() {
            _logEvents.add(event);
            if (_logEvents.length > _maxVisibleLogEvents) {
              _logEvents.removeRange(
                0,
                _logEvents.length - _maxVisibleLogEvents,
              );
            }
            _logError = null;
          });
        },
        onError: (Object error, StackTrace _) {
          if (!mounted) return;
          setState(() => _logError = _errorCode(error));
        },
        onDone: () {
          if (!mounted) return;
          setState(() => _logSubscription = null);
        },
      );
      setState(() {
        _logSubscription = subscription;
        _logError = null;
      });
    } on Object catch (error) {
      setState(() => _logError = _errorCode(error));
    }
  }

  Future<void> _stopLogCapture() async {
    final subscription = _logSubscription;
    if (subscription == null) return;
    setState(() => _logSubscription = null);
    await subscription.cancel();
  }

  Future<void> _copyReport() async {
    final report = StringBuffer()
      ..writeln('Flutter TinyASR local diagnostics')
      ..writeln('Observed: ${DateTime.now().toUtc().toIso8601String()}')
      ..writeln('Catalog entries: ${widget.catalogCount}')
      ..writeln('Installed models: ${widget.installedModels.length}')
      ..writeln('Selected model: ${widget.selectedModel?.id ?? 'none'}')
      ..writeln(
        'Selected language: ${widget.selectedLanguage.isEmpty ? 'none' : widget.selectedLanguage}',
      )
      ..writeln('Audio and transcript content: omitted');
    final runtime = _runtime;
    if (runtime != null) {
      report
        ..writeln('Platform: ${runtime.platform.name}')
        ..writeln('Backend: ${runtime.backend.name}')
        ..writeln('Runtime state: ${runtime.state.name}')
        ..writeln('Runtime available: ${runtime.runtimeAvailable}')
        ..writeln('API version: ${runtime.apiVersion ?? 'unavailable'}')
        ..writeln('Runtime version: ${runtime.runtimeVersion ?? 'unavailable'}')
        ..writeln('Artifact: ${runtime.selectedArtifact ?? 'unavailable'}');
    } else {
      report.writeln('Runtime inspection: ${_runtimeError ?? 'pending'}');
    }
    final snapshot = _snapshot;
    if (snapshot != null) {
      report
        ..writeln(
          'Process RSS bytes: ${snapshot.process.memoryBytes ?? 'unavailable'}',
        )
        ..writeln(
          'Process CPU percent: ${snapshot.process.cpuPercent ?? 'unavailable'}',
        )
        ..writeln(
          'Device available memory bytes: ${snapshot.device.availableMemoryBytes ?? 'unavailable'}',
        )
        ..writeln(
          'Wasm linear memory bytes: ${snapshot.wasmLinearMemoryBytes ?? 'unavailable'}',
        )
        ..writeln('Active operation count: ${snapshot.activeOperationCount}')
        ..writeln(
          'Model details: ${snapshot.models.length}; truncated=${snapshot.modelsTruncated}',
        )
        ..writeln(
          'Active operation details: ${snapshot.activeTranscriptions.length}; truncated=${snapshot.operationsTruncated}',
        );
    }
    report.writeln('Recent SDK log codes:');
    if (_logEvents.isEmpty) {
      report.writeln('  none captured');
    } else {
      for (final event in _logEvents) {
        report.writeln(
          '  ${event.component.name}.${event.eventCode.name} level=${event.level.name} error=${event.errorCode ?? '-'}',
        );
      }
    }
    await Clipboard.setData(ClipboardData(text: report.toString()));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Local diagnostics copied. Audio and transcripts are omitted.',
          ),
        ),
      );
    }
  }

  @override
  void dispose() {
    unawaited(_monitorSubscription?.cancel());
    unawaited(_logSubscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final monitoring = _monitorSubscription != null;
    final capturingLogs = _logSubscription != null;
    return Scaffold(
      appBar: AppBar(title: const Text('Diagnostics and monitoring')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Runtime information does not load a model. Monitoring and logs start only when requested and stay on this device.',
              ),
              const SizedBox(height: 12),
              Expanded(
                child: ListView(
                  children: [
                    _section(
                      context,
                      title: 'Runtime and capabilities',
                      children: [
                        if (_runtimeLoading) const LinearProgressIndicator(),
                        if (_runtimeError != null)
                          _metric('Inspection', _runtimeError!),
                        if (_runtime case final runtime?) ...[
                          _metric(
                            'Platform / backend',
                            '${runtime.platform.name} / ${runtime.backend.name}',
                          ),
                          _metric(
                            'Runtime state',
                            '${runtime.state.name} · available ${runtime.runtimeAvailable}',
                          ),
                          _metric(
                            'Engine revision',
                            runtime.engineRevision ?? 'Unavailable',
                          ),
                          _metric(
                            'C API / runtime version',
                            '${runtime.apiVersion ?? 'unavailable'} / ${runtime.runtimeVersion ?? 'unavailable'}',
                          ),
                          _metric(
                            'Selected artifact',
                            runtime.selectedArtifact ?? 'Unavailable',
                          ),
                          _metric(
                            'Web probes',
                            'Worker ${runtime.workerApiAvailable ?? 'unavailable'} · secure ${runtime.secureContext ?? 'unavailable'} · SIMD128 ${runtime.webAssemblySimd128Available ?? 'unavailable'}',
                          ),
                          _metric(
                            'Effective threads',
                            runtime.effectiveThreads?.toString() ??
                                'Unavailable',
                          ),
                          _metric(
                            'Model capabilities',
                            'Recognizer ${runtime.recognizerModelStatus.name} · TinyLID ${runtime.languageIdentificationModelStatus.name} · TinyPar ${runtime.paragraphFormattingModelStatus.name}',
                          ),
                          _metric(
                            'Audio capabilities',
                            'WAV ${runtime.wavInputStatus.name} · PCM16 ${runtime.pcmS16LeInputStatus.name} · PCM float ${runtime.pcmF32LeInputStatus.name} · MP3 ${runtime.mp3InputStatus.name} · M4A ${runtime.aacM4aInputStatus.name} · Ogg/Opus ${runtime.oggOpusInputStatus.name} · WebM/Opus ${runtime.webmOpusInputStatus.name} · FLAC ${runtime.flacInputStatus.name}',
                          ),
                        ],
                      ],
                    ),
                    _section(
                      context,
                      title: 'Monitoring snapshot',
                      children: [
                        DropdownButtonFormField<String>(
                          initialValue: _selectedFilterId,
                          decoration: const InputDecoration(
                            labelText: 'Model detail filter',
                          ),
                          items: [
                            const DropdownMenuItem(
                              value: _allModels,
                              child: Text('All tracked models'),
                            ),
                            for (final model in widget.installedModels)
                              DropdownMenuItem(
                                value: model.id,
                                child: Text(
                                  '${model.name} (${model.kind.name})',
                                ),
                              ),
                          ],
                          onChanged: _selectModelFilter,
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: _snapshotLoading
                                  ? null
                                  : _refreshSnapshot,
                              icon: _snapshotLoading
                                  ? const SizedBox.square(
                                      dimension: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.refresh),
                              label: const Text('Refresh snapshot'),
                            ),
                            FilledButton.tonalIcon(
                              onPressed: monitoring
                                  ? _stopMonitoring
                                  : _startMonitoring,
                              icon: Icon(
                                monitoring
                                    ? Icons.stop
                                    : Icons.monitor_heart_outlined,
                              ),
                              label: Text(
                                monitoring
                                    ? 'Stop monitoring'
                                    : 'Start monitoring',
                              ),
                            ),
                          ],
                        ),
                        if (_monitorError != null)
                          _metric('Monitoring error', _monitorError!),
                        if (_snapshotError != null)
                          _metric('Snapshot error', _snapshotError!),
                        if (_snapshot case final snapshot?)
                          _snapshotDetails(context, snapshot)
                        else
                          const Padding(
                            padding: EdgeInsets.only(top: 8),
                            child: Text(
                              'No snapshot requested yet. Process values describe the whole app; WebAssembly memory is shown separately.',
                            ),
                          ),
                      ],
                    ),
                    _section(
                      context,
                      title: 'Opt-in local SDK logs',
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.tonalIcon(
                              onPressed: capturingLogs
                                  ? _stopLogCapture
                                  : _startLogCapture,
                              icon: Icon(
                                capturingLogs
                                    ? Icons.stop
                                    : Icons.receipt_long_outlined,
                              ),
                              label: Text(
                                capturingLogs
                                    ? 'Stop log capture'
                                    : 'Start log capture',
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: _logEvents.isEmpty
                                  ? null
                                  : () => setState(_logEvents.clear),
                              icon: const Icon(Icons.delete_outline),
                              label: const Text('Clear captured events'),
                            ),
                          ],
                        ),
                        if (_logError != null)
                          _metric('Log stream error', _logError!),
                        Text(
                          '${_logEvents.length} of $_maxVisibleLogEvents recent events',
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                        if (_logEvents.isEmpty)
                          const Text('No SDK log events captured.'),
                        for (final event in _logEvents.reversed)
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              '${event.component.name}.${event.eventCode.name}',
                            ),
                            subtitle: Text(
                              '${event.level.name} · ${event.timestamp.toLocal()}${event.errorCode == null ? '' : ' · ${event.errorCode}'}',
                            ),
                          ),
                      ],
                    ),
                    _section(
                      context,
                      title: 'Recent app operations',
                      children: [
                        if (widget.recentAppEvents.isEmpty)
                          const Text(
                            'No app operations recorded this session.',
                          ),
                        for (final event in widget.recentAppEvents.reversed)
                          Text(event),
                      ],
                    ),
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text(
                        'Audio and transcripts are not included in this report. Unavailable measurements remain unavailable; process values are not attributed to an individual model.',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton.icon(
                        onPressed: _copyReport,
                        icon: const Icon(Icons.copy_outlined),
                        label: const Text('Copy local report'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _snapshotDetails(BuildContext context, AsrSnapshot snapshot) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 24),
        Text(
          'Sample ${snapshot.timestamp.toLocal()} · interval ${snapshot.sampleInterval.inMilliseconds} ms',
          style: Theme.of(context).textTheme.labelMedium,
        ),
        Text('Process wide · not per-model'),
        _metric('Resident memory', _bytes(snapshot.process.memoryBytes)),
        _metric(
          'Peak resident memory',
          _bytes(snapshot.process.peakMemoryBytes),
        ),
        _metric('CPU time', _duration(snapshot.process.cpuTime)),
        _metric('CPU use', _percent(snapshot.process.cpuPercent)),
        const Divider(height: 24),
        Text('Device and process headroom'),
        _metric(
          'Logical CPU cores',
          snapshot.device.cpuCores?.toString() ?? 'Unavailable',
        ),
        _metric(
          'Available device memory',
          _bytes(snapshot.device.availableMemoryBytes),
        ),
        _metric(
          'Process memory headroom',
          _bytes(snapshot.device.processMemoryHeadroomBytes),
        ),
        _metric('Thermal state', snapshot.device.thermalState ?? 'Unavailable'),
        _metric(
          'Low-power mode',
          snapshot.device.isLowPowerMode?.toString() ?? 'Unavailable',
        ),
        const Divider(height: 24),
        Text('WebAssembly memory · separate from process RSS'),
        _metric(
          'Allocated Wasm memory',
          _bytes(snapshot.wasmLinearMemoryBytes),
        ),
        const Divider(height: 24),
        Text(
          'Models (${snapshot.models.length}${snapshot.modelsTruncated ? ', details truncated' : ''})',
        ),
        if (snapshot.models.isEmpty) const Text('No tracked model details.'),
        for (final model in snapshot.models)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${model.id} · ${model.kind}'),
                  _metric('Lifecycle', model.state.name),
                  _metric(
                    'Loaded / processing',
                    '${model.isLoaded} / ${model.isProcessing}',
                  ),
                  _metric('Active sessions', model.activeSessions.toString()),
                  _metric(
                    'Successful transcriptions',
                    model.totalTranscriptions?.toString() ?? 'Unavailable',
                  ),
                  _metric(
                    'Configured threads',
                    model.configuredThreads?.toString() ?? 'Unavailable',
                  ),
                  _metric(
                    'Most recent load',
                    model.loadedAt?.toLocal().toString() ?? 'Unavailable',
                  ),
                  _metric(
                    'Most recent load duration',
                    _duration(model.loadDuration),
                  ),
                  _metric(
                    'Model memory estimate',
                    _bytes(model.estimatedMemoryBytes),
                  ),
                  if (model.memoryEstimateBasis != null)
                    _metric('Estimate basis', model.memoryEstimateBasis!),
                  _metric('Managed disk size', _bytes(model.diskSizeBytes)),
                ],
              ),
            ),
          ),
        const Divider(height: 24),
        Text(
          'Active operations (${snapshot.activeOperationCount}${snapshot.operationsTruncated ? ', details truncated' : ''})',
        ),
        if (snapshot.activeTranscriptions.isEmpty)
          const Text('No active operation details.'),
        for (final operation in snapshot.activeTranscriptions)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text('${operation.modelId} · ${operation.state}'),
            subtitle: Text(
              'Language ${operation.language ?? 'unavailable'} · progress ${_percent(operation.progress == null ? null : operation.progress! * 100)} · audio ${_duration(operation.audioDuration)} · processed ${_duration(operation.processedAudioDuration)} · elapsed ${_duration(operation.elapsedDuration)} · processing ${_duration(operation.processingDuration)} · inference ${_duration(operation.inferenceDuration)} · realtime factor ${operation.realtimeFactor?.toStringAsFixed(2) ?? 'unavailable'}',
            ),
          ),
      ],
    );
  }

  Widget _section(
    BuildContext context, {
    required String title,
    required List<Widget> children,
  }) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    ),
  );

  Widget _metric(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Text('$label: $value'),
  );

  String _bytes(int? value) {
    if (value == null) return 'Unavailable';
    return '${_byteLabel(value)} ($value bytes)';
  }

  String _duration(Duration? value) {
    if (value == null) return 'Unavailable';
    return '${value.inMicroseconds} μs';
  }

  String _percent(double? value) {
    if (value == null || !value.isFinite) return 'Unavailable';
    return '${value.toStringAsFixed(1)}%';
  }
}
