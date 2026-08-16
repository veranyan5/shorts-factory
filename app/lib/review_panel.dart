import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'batch_store.dart';
import 'theme.dart';

/// The video beside everything needed to judge it.
class ReviewPanel extends StatefulWidget {
  const ReviewPanel({super.key, required this.store, this.videoBuilder});

  final BatchStore store;

  /// Draws the video surface. Replaceable because media_kit needs native
  /// libraries that a widget test does not have, and a window that cannot be
  /// laid out in a test is a window whose overflows are found by the user.
  final Widget Function(BuildContext context)? videoBuilder;

  @override
  State<ReviewPanel> createState() => _ReviewPanelState();
}

class _ReviewPanelState extends State<ReviewPanel> {
  late final Player? _player = widget.videoBuilder == null ? Player() : null;
  late final VideoController? _controller =
      _player == null ? null : VideoController(_player);

  String? _openPath;
  String? _wantedPath;
  bool _opening = false;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onStoreChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onStoreChanged());
  }

  @override
  void dispose() {
    _disposed = true;
    widget.store.removeListener(_onStoreChanged);
    _player?.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    final path = widget.store.selected?.videoPath;
    if (path == _wantedPath) return;

    _wantedPath = path;
    unawaited(_applyWantedPath());
  }

  /// Opens whatever is currently selected, one open at a time.
  ///
  /// Two things caused a hard crash inside mpv before this. Opening from
  /// build() meant a file could be loaded in the middle of painting a frame,
  /// and clicking quickly down the list started a second open while the first
  /// was still setting up its stream. Both are avoided by opening off the
  /// frame and by refusing to start an open while one is in flight — the loop
  /// below picks up whatever the selection became meanwhile.
  Future<void> _applyWantedPath() async {
    final player = _player;
    if (player == null || _opening) return;
    _opening = true;

    try {
      while (!_disposed && _wantedPath != _openPath) {
        final target = _wantedPath;
        _openPath = target;

        if (target == null) {
          await player.stop();
        } else if (File(target).existsSync()) {
          await player.open(Media(target), play: false);
        }
      }
    } on Object catch (error) {
      // A file the player cannot read must not take the window down with it.
      debugPrint('Could not open $_openPath: $error');
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.store.selected;
    if (video == null) {
      return const Center(child: Text('Select a video'));
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // The video is 9:16. Sizing the column from the available height
        // rather than fixing its width keeps the frame as large as the window
        // allows instead of leaving it stranded in a narrow strip — but never
        // wider than the window can spare for it, or the details beside it
        // have nothing left.
        const controlsHeight = 76.0;
        final playerHeight = (constraints.maxHeight - Ui.gapXl - controlsHeight)
            .clamp(180.0, double.infinity);
        final playerWidth = (playerHeight * 9 / 16)
            .clamp(160.0, (constraints.maxWidth - 260).clamp(160.0, 420.0));

        return Padding(
          padding: const EdgeInsets.all(Ui.gapL),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: playerWidth,
                child: Column(
                  children: [
                    Expanded(
                      child: video.isRendered
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(Ui.radius),
                              child: widget.videoBuilder?.call(context) ??
                                  Video(
                                    controller: _controller!,
                                    controls: AdaptiveVideoControls,
                                  ),
                            )
                          : const _NoFile(),
                    ),
                    const SizedBox(height: Ui.gapM),
                    _Decision(store: widget.store, video: video),
                  ],
                ),
              ),
              const SizedBox(width: Ui.gapXl),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          _StatePill(video: video),
                          const SizedBox(width: 10),
                          Text(
                            '#${video.scriptId}',
                            style: Theme.of(context).textTheme.labelMedium,
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SelectableText(
                        video.title,
                        style: Theme.of(context)
                            .textTheme
                            .headlineSmall
                            ?.copyWith(height: 1.25),
                      ),
                      const SizedBox(height: 20),

                      // Above the description on purpose: this is the one
                      // thing on screen that can stop a video being published.
                      if (video.concerns.isNotEmpty)
                        _Concerns(concerns: video.concerns),

                      const _Label('Narration'),
                      SelectableText(
                        video.narration,
                        style: const TextStyle(height: 1.5),
                      ),
                      const SizedBox(height: 22),
                      const _Label('Description'),
                      SelectableText(
                        video.description,
                        style: const TextStyle(height: 1.5),
                      ),
                      const SizedBox(height: 22),
                      const _Label('Tags'),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final tag in video.tags)
                            Chip(
                              label: Text(tag),
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                            ),
                        ],
                      ),
                      if (video.isPublished) ...[
                        const SizedBox(height: 22),
                        const _Label('Published'),
                        SelectableText(video.published!.url),
                      ],
                      const SizedBox(height: 20),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The decision this video already carries, if any.
class _StatePill extends StatelessWidget {
  const _StatePill({required this.video});

  final dynamic video;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    final (String text, Color color) = switch (video) {
      final v when v.isPublished as bool => ('Published', scheme.primary),
      final v when v.isApproved as bool => ('Approved', Colors.green),
      final v when v.isRejected as bool => ('Rejected', scheme.error),
      _ => ('Not judged yet', scheme.outline),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        border: Border.all(color: color.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: Theme.of(context)
            .textTheme
            .labelSmall
            ?.copyWith(color: color, letterSpacing: 0.3),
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
      margin: const EdgeInsets.only(bottom: 24),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer.withValues(alpha: 0.55),
        border: Border(
          left: BorderSide(color: scheme.tertiary, width: 3),
        ),
        borderRadius: const BorderRadius.horizontal(
          right: Radius.circular(10),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            concerns.length == 1
                ? '1 unverified claim — listen for it'
                : '${concerns.length} unverified claims — listen for these',
            style: Theme.of(context)
                .textTheme
                .titleSmall
                ?.copyWith(color: scheme.onTertiaryContainer),
          ),
          const SizedBox(height: 10),
          for (final concern in concerns)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: SelectableText(
                concern,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(height: 1.45),
              ),
            ),
        ],
      ),
    );
  }
}

class _Decision extends StatelessWidget {
  const _Decision({required this.store, required this.video});

  final BatchStore store;
  final dynamic video;

  @override
  Widget build(BuildContext context) {
    final id = video.scriptId as int;

    // Below this there is no room for words, and a button that cannot fit its
    // own label paints a striped overflow bar across the interface.
    return LayoutBuilder(
      builder: (context, constraints) {
        final iconsOnly = constraints.maxWidth < 260;

        return Row(
          children: [
            Expanded(
              child: _KeyButton(
                filled: true,
                icon: Icons.check,
                label: 'Approve',
                shortcut: 'A',
                iconsOnly: iconsOnly,
                onPressed: () => store.decide(id, approved: true),
              ),
            ),
            const SizedBox(width: Ui.gapS),
            Expanded(
              child: _KeyButton(
                filled: false,
                icon: Icons.close,
                label: 'Reject',
                shortcut: 'R',
                iconsOnly: iconsOnly,
                onPressed: () => store.decide(id, approved: false),
              ),
            ),
            const SizedBox(width: Ui.gapS),
            Tooltip(
              message: 'Skip for now  (S)',
              child: IconButton.outlined(
                onPressed: store.skip,
                icon: const Icon(Icons.skip_next, size: 18),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// A button that shows its keyboard shortcut without crowding the label.
class _KeyButton extends StatelessWidget {
  const _KeyButton({
    required this.filled,
    required this.icon,
    required this.label,
    required this.shortcut,
    required this.iconsOnly,
    required this.onPressed,
  });

  final bool filled;
  final IconData icon;
  final String label;
  final String shortcut;

  /// Drops everything but the icon when the column is too narrow for words.
  final bool iconsOnly;

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, size: 18),
        if (!iconsOnly) ...[
          const SizedBox(width: Ui.gapS),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
            ),
          ),
          const SizedBox(width: Ui.gapS),
          Opacity(
            opacity: 0.55,
            child: Text(shortcut, style: Ui.mono.copyWith(fontSize: 10.5)),
          ),
        ],
      ],
    );

    final style = ButtonStyle(
      padding: WidgetStateProperty.all(
        const EdgeInsets.symmetric(horizontal: Ui.gapS, vertical: Ui.gapM),
      ),
    );

    return Tooltip(
      message: iconsOnly ? '$label  ($shortcut)' : '',
      child: filled
          ? FilledButton(onPressed: onPressed, style: style, child: content)
          : OutlinedButton(onPressed: onPressed, style: style, child: content),
    );
  }
}

class _NoFile extends StatelessWidget {
  const _NoFile();

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.videocam_off,
                  color: Theme.of(context).colorScheme.outline),
              const SizedBox(height: 8),
              const Text('Not rendered'),
            ],
          ),
        ),
      );
}

class _Label extends StatelessWidget {
  const _Label(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          text.toUpperCase(),
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                letterSpacing: 1.2,
                color: Theme.of(context).colorScheme.outline,
              ),
        ),
      );
}
