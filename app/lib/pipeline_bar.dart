import 'package:flutter/material.dart';

import 'pipeline_runner.dart';
import 'theme.dart';

/// The production controls: the topic, the stages, and what is running.
class PipelineBar extends StatefulWidget {
  const PipelineBar({
    super.key,
    required this.runner,
    required this.onFinished,
  });

  final PipelineRunner runner;

  /// Called after a stage ends, so the batch on screen catches up with disk.
  final VoidCallback onFinished;

  @override
  State<PipelineBar> createState() => _PipelineBarState();
}

class _PipelineBarState extends State<PipelineBar> {
  final _topic = TextEditingController();

  @override
  void dispose() {
    _topic.dispose();
    super.dispose();
  }

  /// What the topic field means for the run.
  ///
  /// Empty means "choose one", not "use whatever is in config.yaml". The file
  /// holds whatever topic was set last, so falling back to it silently
  /// repeated an earlier batch — same subjects, different wording, and
  /// nothing to say it had happened.
  ///
  /// A typed topic is passed as a flag rather than written into the file, so
  /// the one the user maintains by hand is left alone.
  List<String> get _topicArgs {
    final text = _topic.text.trim();
    return text.isEmpty ? const ['--auto-topic'] : ['--topic', text];
  }

  Future<void> _run(Future<void> Function() action) async {
    await action();
    widget.onFinished();
  }

  @override
  Widget build(BuildContext context) {
    final runner = widget.runner;
    final busy = runner.isRunning;

    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          Ui.gapL,
          Ui.gapM,
          Ui.gapL,
          Ui.gapM,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final tight = constraints.maxWidth < Ui.tightBar;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _topic,
                        enabled: !busy,
                        style: Theme.of(context).textTheme.bodyMedium,
                        decoration: const InputDecoration(
                          labelText: 'Topic for the next batch',
                          hintText: 'Leave empty for a video from each field',
                        ),
                      ),
                    ),
                    const SizedBox(width: Ui.gapM),
                    if (busy)
                      OutlinedButton.icon(
                        onPressed: runner.cancel,
                        icon: const Icon(Icons.stop, size: 18),
                        label: const Text('Cancel'),
                      )
                    else
                      FilledButton.icon(
                        onPressed: () =>
                            _run(() => runner.runAll(extraArgs: _topicArgs)),
                        icon: const Icon(Icons.play_arrow, size: 18),
                        label: Text(tight ? 'Run' : 'Make a batch'),
                      ),
                  ],
                ),
                const SizedBox(height: Ui.gapM),

                // Wrapped rather than a fixed Row: five stages with labels do
                // not fit a narrow window, and a row that cannot fit its
                // children paints a striped overflow bar over the interface.
                Wrap(
                  spacing: Ui.gapXs,
                  runSpacing: Ui.gapXs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (var i = 0; i < pipelineStages.length; i++) ...[
                      _StageButton(
                        stage: pipelineStages[i],
                        index: i + 1,
                        running: runner.runningStage == pipelineStages[i].id,
                        queued: runner.queued.contains(pipelineStages[i]),
                        enabled: !busy,
                        compact: tight,
                        onPressed: () => _run(() => runner.run(
                              pipelineStages[i],
                              extraArgs: pipelineStages[i].id == 'ideas'
                                  ? _topicArgs
                                  : const [],
                            )),
                      ),
                      if (i < pipelineStages.length - 1)
                        Icon(
                          Icons.chevron_right,
                          size: 14,
                          color: Theme.of(context).colorScheme.outlineVariant,
                        ),
                    ],
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _StageButton extends StatelessWidget {
  const _StageButton({
    required this.stage,
    required this.index,
    required this.running,
    required this.queued,
    required this.enabled,
    required this.compact,
    required this.onPressed,
  });

  final PipelineStage stage;
  final int index;
  final bool running;
  final bool queued;
  final bool enabled;

  /// Drops the label for a number, so five stages still fit a narrow window.
  final bool compact;

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = compact ? '$index' : stage.label;

    return Tooltip(
      message: compact ? '${stage.label} — ${stage.description}'
          : stage.description,
      child: TextButton(
        onPressed: enabled ? onPressed : null,
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 34),
          padding: const EdgeInsets.symmetric(horizontal: Ui.gapM),
          foregroundColor: queued ? scheme.primary : null,
          backgroundColor:
              running ? scheme.primaryContainer.withValues(alpha: 0.6) : null,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Ui.radius),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (running) ...[
              const SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: Ui.gapS),
            ],
            Text(label, style: Theme.of(context).textTheme.labelLarge),
          ],
        ),
      ),
    );
  }
}
