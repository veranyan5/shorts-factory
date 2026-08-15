import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'batch_store.dart';

/// The video beside everything needed to judge it.
class ReviewPanel extends StatefulWidget {
  const ReviewPanel({super.key, required this.store});

  final BatchStore store;

  @override
  State<ReviewPanel> createState() => _ReviewPanelState();
}

class _ReviewPanelState extends State<ReviewPanel> {
  late final Player _player = Player();
  late final VideoController _controller = VideoController(_player);
  String? _openPath;

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  void _syncPlayer() {
    final path = widget.store.selected?.videoPath;
    if (path == _openPath) return;

    _openPath = path;
    if (path == null) {
      _player.stop();
    } else {
      _player.open(Media(path));
    }
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.store.selected;
    if (video == null) {
      return const Center(child: Text('Select a video'));
    }

    // Opening happens during build because the selection is what drives it;
    // the guard above makes it a no-op unless the selection actually changed.
    _syncPlayer();

    return Padding(
      padding: const EdgeInsets.all(20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 300,
            child: Column(
              children: [
                Expanded(
                  child: video.isRendered
                      ? ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Video(controller: _controller),
                        )
                      : const _NoFile(),
                ),
                const SizedBox(height: 14),
                _Decision(store: widget.store, scriptId: video.scriptId),
              ],
            ),
          ),
          const SizedBox(width: 24),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(
                    video.title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 16),

                  // Placed above the description on purpose: this is the one
                  // thing on screen that can stop a video being published.
                  if (video.concerns.isNotEmpty)
                    _Concerns(concerns: video.concerns),

                  const _Label('Narration'),
                  SelectableText(video.narration),
                  const SizedBox(height: 18),
                  const _Label('Description'),
                  SelectableText(video.description),
                  const SizedBox(height: 18),
                  const _Label('Tags'),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final tag in video.tags) Chip(label: Text(tag)),
                    ],
                  ),
                  if (video.isPublished) ...[
                    const SizedBox(height: 18),
                    const _Label('Published'),
                    SelectableText(video.published!.url),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Concerns extends StatelessWidget {
  const _Concerns({required this.concerns});

  final List<String> concerns;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 20),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.help_outline, size: 18, color: scheme.tertiary),
              const SizedBox(width: 8),
              Text(
                'Unverified claims — listen for these',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final concern in concerns)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: SelectableText(
                concern,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }
}

class _Decision extends StatelessWidget {
  const _Decision({required this.store, required this.scriptId});

  final BatchStore store;
  final int scriptId;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            onPressed: () => store.decide(scriptId, approved: true),
            icon: const Icon(Icons.check),
            label: const Text('Approve  A'),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () => store.decide(scriptId, approved: false),
            icon: const Icon(Icons.close),
            label: const Text('Reject  R'),
          ),
        ),
        const SizedBox(width: 8),
        IconButton(
          tooltip: 'Skip for now  (S)',
          onPressed: store.skip,
          icon: const Icon(Icons.skip_next),
        ),
      ],
    );
  }
}

class _NoFile extends StatelessWidget {
  const _NoFile();

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(10),
        ),
        child: const Center(child: Text('Not rendered')),
      );
}

class _Label extends StatelessWidget {
  const _Label(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(
          text.toUpperCase(),
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                letterSpacing: 1.1,
                color: Theme.of(context).colorScheme.outline,
              ),
        ),
      );
}
