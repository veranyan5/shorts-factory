import 'package:flutter/material.dart';
import 'package:shorts_factory/shorts_factory.dart';

import 'batch_store.dart';

/// The upload queue: what will go up, how it went, and what went wrong.
class PublishPanel extends StatefulWidget {
  const PublishPanel({super.key, required this.store});

  final BatchStore store;

  @override
  State<PublishPanel> createState() => _PublishPanelState();
}

class _PublishPanelState extends State<PublishPanel> {
  String _privacy = 'private';
  bool _scheduled = true;

  /// Slots the operator can spread a batch across, in local time.
  ///
  /// Publishing ten videos in the same second puts them in competition with
  /// each other, and reads as automated to viewers as much as to YouTube.
  static const _defaultSlots = [
    '14:30', '16:00', '19:30', '21:00', '23:00',
    '00:30', '02:00', '03:30', '05:00', '06:30',
  ];

  List<DateTime> _slotsFor(int count) => _scheduled
      ? PublishSchedule.parse(_defaultSlots)
          .nextSlots(count, from: DateTime.now())
      : const [];

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final queue = store.pendingUpload;

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('Ready to upload',
                  style: Theme.of(context).textTheme.titleLarge),
              const Spacer(),
              DropdownButton<String>(
                value: _privacy,
                onChanged: store.isPublishing
                    ? null
                    : (value) => setState(() => _privacy = value ?? 'private'),
                items: const [
                  DropdownMenuItem(value: 'private', child: Text('Private')),
                  DropdownMenuItem(value: 'unlisted', child: Text('Unlisted')),
                  DropdownMenuItem(value: 'public', child: Text('Public')),
                ],
              ),
              const SizedBox(width: 12),
              if (store.isPublishing)
                OutlinedButton.icon(
                  onPressed: store.cancelPublishing,
                  icon: const Icon(Icons.stop),
                  label: const Text('Stop after this one'),
                )
              else
                FilledButton.icon(
                  onPressed: queue.isEmpty
                      ? null
                      : () => store.publishApproved(
                            privacy: _privacy,
                            slots: _slotsFor(queue.length),
                          ),
                  icon: const Icon(Icons.cloud_upload),
                  label: Text('Upload ${queue.length}'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Switch(
                value: _scheduled,
                onChanged: store.isPublishing
                    ? null
                    : (value) => setState(() => _scheduled = value),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Release on a schedule'),
                    Text(
                      _scheduled && queue.isNotEmpty
                          ? 'First at ${_describe(_slotsFor(queue.length).first)}'
                            ', then one per slot.'
                          : 'All of them go live as soon as they finish '
                            'uploading.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Scheduling does not lift the channel\'s own daily upload limit — '
            'the video is still uploaded now, only released later. An API '
            'project that has not passed Google\'s audit also has every '
            'upload forced to private.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 20),
          Expanded(
            child: queue.isEmpty && store.uploads.isEmpty
                ? const Center(child: Text('Nothing approved is waiting.'))
                : ListView(
                    children: [
                      for (final video in store.videos)
                        if (video.isPendingUpload ||
                            store.uploads.containsKey(video.scriptId))
                          _QueueRow(
                            title: video.title,
                            state: store.uploads[video.scriptId],
                            error: store.uploadErrors[video.scriptId],
                            url: video.published?.url,
                          ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

String _describe(DateTime at) {
  String two(int n) => n.toString().padLeft(2, '0');
  final today = DateTime.now();
  final sameDay = at.year == today.year &&
      at.month == today.month &&
      at.day == today.day;

  final time = '${two(at.hour)}:${two(at.minute)}';
  return sameDay ? time : '$time on ${two(at.day)}.${two(at.month)}';
}

class _QueueRow extends StatelessWidget {
  const _QueueRow({
    required this.title,
    required this.state,
    required this.error,
    required this.url,
  });

  final String title;
  final UploadState? state;
  final String? error;
  final String? url;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 28, child: _StateIcon(state: state)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title),
                if (url != null && url!.startsWith('http'))
                  SelectableText(
                    url!,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                // Shown in full rather than as "failed": the core already
                // translates these into something actionable, and hiding it
                // would send the reader back to the terminal.
                if (error != null)
                  SelectableText(
                    error!,
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.error),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StateIcon extends StatelessWidget {
  const _StateIcon({required this.state});

  final UploadState? state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return switch (state) {
      UploadState.uploading => const SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      UploadState.done => const Icon(Icons.check_circle,
          size: 18, color: Colors.green),
      UploadState.failed =>
        Icon(Icons.error_outline, size: 18, color: scheme.error),
      _ => Icon(Icons.circle_outlined, size: 18, color: scheme.outline),
    };
  }
}
