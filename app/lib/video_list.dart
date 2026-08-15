import 'package:flutter/material.dart';
import 'package:shorts_factory/shorts_factory.dart';

import 'batch_store.dart';

/// The batch, with each video's state visible at a glance.
class VideoList extends StatelessWidget {
  const VideoList({super.key, required this.store});

  final BatchStore store;

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      itemCount: store.videos.length,
      itemBuilder: (context, i) {
        final video = store.videos[i];
        final selected = video.scriptId == store.selectedId;

        return _VideoTile(
          video: video,
          selected: selected,
          onTap: () => store.select(video.scriptId),
        );
      },
    );
  }
}

class _VideoTile extends StatelessWidget {
  const _VideoTile({
    required this.video,
    required this.selected,
    required this.onTap,
  });

  final BatchVideo video;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Material(
      color: selected
          ? scheme.primaryContainer.withValues(alpha: 0.5)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                width: 3,
                color: selected ? scheme.primary : Colors.transparent,
              ),
            ),
          ),
          padding: const EdgeInsets.fromLTRB(11, 12, 14, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _StateDot(video: video),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      video.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Text(
                          '#${video.scriptId}',
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                        if (!video.isRendered) ...[
                          const SizedBox(width: 8),
                          Text(
                            'not rendered',
                            style: Theme.of(context)
                                .textTheme
                                .labelSmall
                                ?.copyWith(color: scheme.error),
                          ),
                        ],
                        if (video.concerns.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          // The count, not just a mark: three unverified
                          // claims deserve more attention than one.
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 1),
                            decoration: BoxDecoration(
                              color: scheme.tertiary.withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              '${video.concerns.length} unverified',
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(color: scheme.tertiary),
                            ),
                          ),
                        ],
                      ],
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
}

/// State as a colour, so the shape of the batch reads without labels.
class _StateDot extends StatelessWidget {
  const _StateDot({required this.video});

  final BatchVideo video;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    final (IconData icon, Color color, String label) = switch (video) {
      final v when v.isPublished => (Icons.cloud_done, scheme.primary, 'live'),
      final v when v.isApproved => (Icons.check_circle, Colors.green, 'ok'),
      final v when v.isRejected => (Icons.cancel, scheme.error, 'no'),
      _ => (Icons.circle_outlined, scheme.outline, 'waiting'),
    };

    return Tooltip(
      message: label,
      child: Icon(icon, size: 18, color: color),
    );
  }
}
