part of 'main.dart';

class _ProgressCard extends StatelessWidget {
  const _ProgressCard({
    required this.title,
    required this.phase,
    required this.fraction,
    this.onCancel,
  });
  final String title;
  final String phase;
  final double? fraction;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: fraction),
          if (phase.isNotEmpty) ...[const SizedBox(height: 6), Text(phase)],
          if (onCancel != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton.icon(
                onPressed: onCancel,
                icon: const Icon(Icons.close),
                label: const Text('Cancel'),
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

class _TranscriptCard extends StatelessWidget {
  const _TranscriptCard({
    required this.controller,
    this.words = const [],
    required this.onCopy,
    required this.onExport,
    required this.hasExport,
    required this.label,
    required this.rtl,
  });
  final TextEditingController controller;
  final List<TranscriptWord> words;
  final VoidCallback onCopy;
  final ValueChanged<String> onExport;
  final bool hasExport;
  final String label;
  final bool rtl;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              IconButton(
                tooltip: 'Copy transcript',
                onPressed: controller.text.isEmpty ? null : onCopy,
                icon: const Icon(Icons.copy_outlined),
              ),
              PopupMenuButton<String>(
                tooltip: 'Export transcript',
                enabled: hasExport,
                onSelected: onExport,
                itemBuilder: (context) => const [
                  PopupMenuItem(value: 'copy:json', child: Text('Copy JSON')),
                  PopupMenuItem(
                    value: 'save:json',
                    child: Text('Save JSON file'),
                  ),
                  PopupMenuItem(
                    value: 'copy:srt',
                    child: Text('Copy SubRip (.srt)'),
                  ),
                  PopupMenuItem(
                    value: 'save:srt',
                    child: Text('Save SubRip file'),
                  ),
                  PopupMenuItem(
                    value: 'copy:vtt',
                    child: Text('Copy WebVTT (.vtt)'),
                  ),
                  PopupMenuItem(
                    value: 'save:vtt',
                    child: Text('Save WebVTT file'),
                  ),
                ],
              ),
            ],
          ),
          TextField(
            controller: controller,
            minLines: 4,
            maxLines: 12,
            textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
            textAlign: rtl ? TextAlign.right : TextAlign.left,
            decoration: const InputDecoration(
              hintText: 'Your transcript will appear here.',
              border: OutlineInputBorder(),
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Editable on this device · not uploaded',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (words.isNotEmpty) ...[
            const SizedBox(height: 8),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text('Word timestamps (${words.length})'),
              children: [
                SizedBox(
                  height: 220,
                  child: ListView.separated(
                    itemCount: words.length,
                    separatorBuilder: (context, index) =>
                        const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final word = words[index];
                      final start = (word.start.inMicroseconds / 1000000)
                          .toStringAsFixed(2);
                      final end = (word.end.inMicroseconds / 1000000)
                          .toStringAsFixed(2);
                      return ListTile(
                        dense: true,
                        title: Text(
                          word.text,
                          textDirection: _containsRtl(word.text)
                              ? TextDirection.rtl
                              : TextDirection.ltr,
                        ),
                        trailing: Text('$start–$end s'),
                      );
                    },
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    ),
  );
}

class _LiveSegments extends StatelessWidget {
  const _LiveSegments({required this.committedText, required this.partialText});

  final String committedText;
  final String partialText;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Committed', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 4),
        Text(
          committedText.isEmpty
              ? 'Waiting for recognized speech…'
              : committedText,
          textDirection: _containsRtl(committedText)
              ? TextDirection.rtl
              : TextDirection.ltr,
        ),
        const SizedBox(height: 12),
        Text('Current partial', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 4),
        Text(
          partialText.isEmpty ? 'Listening…' : partialText,
          textDirection: _containsRtl(partialText)
              ? TextDirection.rtl
              : TextDirection.ltr,
        ),
      ],
    ),
  );
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.icon,
    required this.title,
    required this.detail,
    this.active = false,
  });
  final IconData icon;
  final String title;
  final String detail;
  final bool active;

  @override
  Widget build(BuildContext context) => Card(
    color: active ? Theme.of(context).colorScheme.secondaryContainer : null,
    child: ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(detail),
    ),
  );
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) => Card(
    color: Theme.of(context).colorScheme.errorContainer,
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error),
          const SizedBox(width: 10),
          Expanded(child: Text(message)),
        ],
      ),
    ),
  );
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard({
    required this.icon,
    required this.title,
    required this.message,
  });
  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          Icon(icon, size: 30),
          const SizedBox(height: 8),
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(message, textAlign: TextAlign.center),
        ],
      ),
    ),
  );
}

class _StatePill extends StatelessWidget {
  const _StatePill({required this.label, required this.icon});
  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Chip(
    avatar: Icon(icon, size: 16),
    label: Text(label),
    visualDensity: VisualDensity.compact,
    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );
}

class _PrivacyNote extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Icon(Icons.phonelink_lock, size: 18),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          'Recognition and audio processing run on this device. This example does not upload audio or transcripts.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
    ],
  );
}
