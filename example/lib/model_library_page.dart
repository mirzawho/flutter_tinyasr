part of 'main.dart';

class _ModelLibraryPage extends StatefulWidget {
  const _ModelLibraryPage({
    required this.onShowDiagnostics,
    required this.loading,
    required this.error,
    required this.catalog,
    required this.installed,
    required this.selectedId,
    required this.downloads,
    required this.downloadTokens,
    required this.modelErrors,
    required this.working,
    required this.operation,
    required this.operationError,
    required this.busyModelId,
    required this.onRefresh,
    required this.onDownload,
    required this.onImportCustom,
    required this.onCancelDownload,
    required this.onSelect,
    required this.onWarmup,
    required this.onUnload,
    required this.onRemove,
  });

  final bool loading;
  final VoidCallback onShowDiagnostics;
  final String? error;
  final List<AsrModel> catalog;
  final List<AsrModel> installed;
  final String? selectedId;
  final Map<String, DownloadProgress> downloads;
  final Map<String, CancellationToken> downloadTokens;
  final Map<String, String> modelErrors;
  final bool working;
  final String? operation;
  final String? operationError;
  final String? busyModelId;
  final Future<void> Function() onRefresh;
  final Future<void> Function(AsrModel) onDownload;
  final Future<void> Function(CustomModelImportRequest) onImportCustom;
  final ValueChanged<String> onCancelDownload;
  final ValueChanged<AsrModel> onSelect;
  final Future<void> Function(AsrModel) onWarmup;
  final Future<void> Function(AsrModel) onUnload;
  final Future<void> Function(AsrModel) onRemove;

  @override
  State<_ModelLibraryPage> createState() => _ModelLibraryPageState();
}

class _ModelLibraryPageState extends State<_ModelLibraryPage> {
  final TextEditingController _search = TextEditingController();
  String _filter = 'All';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final catalogIds = widget.catalog.map((model) => model.id).toSet();
    final entries = [
      ...widget.catalog,
      ...widget.installed.where(
        (model) =>
            model.sourceKind == ModelSourceKind.customUrl &&
            !catalogIds.contains(model.id),
      ),
    ].where(_matches).toList(growable: false);
    return RefreshIndicator(
      onRefresh: widget.onRefresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverAppBar(
            title: const Text('Model library'),
            floating: true,
            actions: [
              IconButton(
                tooltip: 'Diagnostics and test report',
                onPressed: widget.onShowDiagnostics,
                icon: const Icon(Icons.bug_report_outlined),
              ),
              IconButton(
                tooltip: 'Refresh catalog and installed models',
                onPressed: widget.loading ? null : widget.onRefresh,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
            sliver: SliverList.list(
              children: [
                Text(
                  'Choose and manage models',
                  style: Theme.of(context).textTheme.headlineSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                const Text(
                  'The catalog is read from the bundled SDK index. Nothing downloads until you press Download.',
                ),
                const SizedBox(height: 14),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: widget.working ? null : _importCustom,
                    icon: const Icon(Icons.link),
                    label: const Text('Import custom HTTPS model'),
                  ),
                ),
                if (widget.loading) const LinearProgressIndicator(),
                if (widget.error != null) ...[
                  const SizedBox(height: 12),
                  _ErrorCard(message: widget.error!),
                ],
                if (widget.operationError != null) ...[
                  const SizedBox(height: 12),
                  _ErrorCard(message: widget.operationError!),
                ],
                if (widget.operation != null && widget.working) ...[
                  const SizedBox(height: 12),
                  _StatusCard(
                    icon: Icons.hourglass_top,
                    title: widget.operation!,
                    detail:
                        'Keep this screen open while the operation finishes.',
                    active: true,
                  ),
                ],
                const SizedBox(height: 14),
                TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: 'Search name, ID, or language',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            onPressed: () {
                              _search.clear();
                              setState(() {});
                            },
                            icon: const Icon(Icons.close),
                          ),
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final filter in const [
                        'All',
                        'Recognizers',
                        'Auxiliary',
                        'Installed',
                      ]) ...[
                        if (filter != 'All') const SizedBox(width: 8),
                        FilterChip(
                          label: Text(filter),
                          selected: _filter == filter,
                          onSelected: (_) => setState(() => _filter = filter),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  '${entries.length} models shown | ${widget.installed.length} installed',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const SizedBox(height: 8),
                if (!widget.loading && entries.isEmpty)
                  const _EmptyCard(
                    icon: Icons.search_off,
                    title: 'No matching models',
                    message: 'Try another filter or search term.',
                  ),
                for (final model in entries)
                  _CatalogModelCard(
                    model: model,
                    installed: widget.installed.any(
                      (item) => item.id == model.id,
                    ),
                    selected: model.id == widget.selectedId,
                    progress: widget.downloads[model.id],
                    downloading: widget.downloadTokens.containsKey(model.id),
                    error: widget.modelErrors[model.id],
                    busy: widget.working,
                    inUse: model.id == widget.busyModelId,
                    onDownload: () => widget.onDownload(model),
                    onCancelDownload: () => widget.onCancelDownload(model.id),
                    onSelect: () => widget.onSelect(model),
                    onWarmup: () => widget.onWarmup(model),
                    onUnload: () => widget.onUnload(model),
                    onRemove: () => widget.onRemove(model),
                  ),
                const SizedBox(height: 14),
                _PrivacyNote(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _importCustom() async {
    final request = await showCustomModelImportDialog(context);
    if (request != null && mounted) await widget.onImportCustom(request);
  }

  bool _matches(AsrModel model) {
    final q = _search.text.trim().toLowerCase();
    final textMatch =
        q.isEmpty ||
        model.name.toLowerCase().contains(q) ||
        model.id.toLowerCase().contains(q) ||
        model.languages.any((language) => language.toLowerCase().contains(q));
    if (!textMatch) return false;
    return switch (_filter) {
      'Recognizers' => model.kind == ModelKind.recognizer,
      'Auxiliary' => model.kind != ModelKind.recognizer,
      'Installed' => widget.installed.any((item) => item.id == model.id),
      _ => true,
    };
  }
}

class _CatalogModelCard extends StatelessWidget {
  const _CatalogModelCard({
    required this.model,
    required this.installed,
    required this.selected,
    required this.downloading,
    required this.busy,
    required this.inUse,
    required this.onDownload,
    required this.onCancelDownload,
    required this.onSelect,
    required this.onWarmup,
    required this.onUnload,
    required this.onRemove,
    this.progress,
    this.error,
  });

  final AsrModel model;
  final bool installed;
  final bool selected;
  final DownloadProgress? progress;
  final bool downloading;
  final String? error;
  final bool busy;
  final bool inUse;
  final VoidCallback onDownload;
  final VoidCallback onCancelDownload;
  final VoidCallback onSelect;
  final VoidCallback onWarmup;
  final VoidCallback onUnload;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  backgroundColor: theme.colorScheme.secondaryContainer,
                  child: Icon(
                    model.kind == ModelKind.recognizer
                        ? Icons.graphic_eq
                        : Icons.extension_outlined,
                    color: theme.colorScheme.onSecondaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(model.name, style: theme.textTheme.titleMedium),
                      const SizedBox(height: 2),
                      Text(model.id, style: theme.textTheme.bodySmall),
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _StatePill(
                            label: error != null
                                ? 'Failed'
                                : model.isLoaded
                                ? 'Loaded / ready'
                                : installed
                                ? 'Installed'
                                : downloading
                                ? 'Downloading'
                                : 'Available',
                            icon: model.isLoaded
                                ? Icons.check_circle_outline
                                : installed
                                ? Icons.download_done
                                : downloading
                                ? Icons.downloading
                                : Icons.cloud_download_outlined,
                          ),
                          if (model.sourceKind == ModelSourceKind.customUrl)
                            const _StatePill(
                              label: 'Custom HTTPS',
                              icon: Icons.link,
                            ),
                          if (selected)
                            const _StatePill(
                              label: 'Selected',
                              icon: Icons.play_circle_outline,
                            ),
                          if (inUse)
                            const _StatePill(label: 'In use', icon: Icons.sync),
                        ],
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Model details',
                  onPressed: () => _showDetails(context),
                  icon: const Icon(Icons.info_outline),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              '${_kindLabel(model.kind)} · ${model.languages.isEmpty ? 'No language metadata' : model.languages.join(', ')}',
            ),
            const SizedBox(height: 3),
            Text(
              [
                if (model.revision case final revision?) 'Revision $revision',
                if (model.downloadSizeBytes case final size?)
                  'Download ${_byteLabel(size)}',
                if (model.installedSizeBytes case final size?)
                  'Installed ${_byteLabel(size)}',
              ].join(' · '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (downloading) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: progress?.fraction),
              const SizedBox(height: 5),
              Text(
                '${_phaseLabel(progress?.phase)} · ${_byteLabel(progress?.downloadedBytes ?? 0)}'
                '${progress?.totalBytes == null ? '' : ' of ${_byteLabel(progress!.totalBytes!)}'}',
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (error != null) ...[
              const SizedBox(height: 10),
              _ErrorCard(message: error!),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (!installed && !downloading)
                  FilledButton.tonalIcon(
                    onPressed: busy ? null : onDownload,
                    icon: const Icon(Icons.download),
                    label: const Text('Download'),
                  ),
                if (downloading)
                  OutlinedButton.icon(
                    onPressed: onCancelDownload,
                    icon: const Icon(Icons.close),
                    label: const Text('Cancel download'),
                  ),
                if (installed && model.kind == ModelKind.recognizer)
                  OutlinedButton.icon(
                    onPressed: busy ? null : onSelect,
                    icon: Icon(selected ? Icons.check : Icons.play_arrow),
                    label: Text(selected ? 'Selected' : 'Use in workflows'),
                  ),
                if (installed &&
                    model.kind == ModelKind.recognizer &&
                    !model.isLoaded)
                  OutlinedButton.icon(
                    onPressed: busy || inUse ? null : onWarmup,
                    icon: const Icon(Icons.memory),
                    label: const Text('Load'),
                  ),
                if (model.kind == ModelKind.recognizer && model.isLoaded)
                  OutlinedButton.icon(
                    onPressed: busy || inUse ? null : onUnload,
                    icon: const Icon(Icons.eject),
                    label: const Text('Unload'),
                  ),
                if (installed)
                  OutlinedButton.icon(
                    onPressed: busy || inUse || model.isLoaded
                        ? null
                        : onRemove,
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('Remove'),
                  ),
              ],
            ),
            if (model.isLoaded || inUse) ...[
              const SizedBox(height: 6),
              Text(
                inUse
                    ? 'This model is in an active operation. Stop it before removing or unloading.'
                    : 'Unload this model before removing it.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _showDetails(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  model.name,
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 12),
                _DetailLine(label: 'Stable ID', value: model.id),
                _DetailLine(label: 'Kind', value: _kindLabel(model.kind)),
                _DetailLine(
                  label: 'Languages',
                  value: model.languages.isEmpty
                      ? 'Unavailable'
                      : model.languages.join(', '),
                ),
                _DetailLine(label: 'Source', value: model.sourceKind.name),
                _DetailLine(
                  label: 'Revision',
                  value: model.revision ?? 'Unavailable',
                ),
                _DetailLine(
                  label: 'Runtime compatibility',
                  value: model.runtimeCompatibility ?? 'Unavailable',
                ),
                _DetailLine(
                  label: 'SHA-256',
                  value: model.sha256 ?? 'Unavailable',
                ),
                _DetailLine(
                  label: 'Download size',
                  value: model.downloadSizeBytes == null
                      ? 'Unavailable'
                      : _byteLabel(model.downloadSizeBytes!),
                ),
                _DetailLine(
                  label: 'Installed size',
                  value: model.installedSizeBytes == null
                      ? 'Unavailable'
                      : _byteLabel(model.installedSizeBytes!),
                ),
                _DetailLine(
                  label: 'Required bundle artifacts',
                  value: model.artifacts.isEmpty
                      ? 'Unavailable'
                      : model.artifacts
                            .map((artifact) => artifact.name)
                            .join(', '),
                ),
                _DetailLine(
                  label: 'Installation state',
                  value: model.isLoaded
                      ? 'Loaded / ready'
                      : model.isInstalled
                      ? 'Installed'
                      : 'Available',
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DetailLine extends StatelessWidget {
  const _DetailLine({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 140,
          child: Text(label, style: Theme.of(context).textTheme.labelLarge),
        ),
        Expanded(child: SelectableText(value)),
      ],
    ),
  );
}
