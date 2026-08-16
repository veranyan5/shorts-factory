import 'package:flutter/material.dart';

import 'pipeline_runner.dart';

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
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _topic,
                    enabled: !busy,
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                      labelText: 'Topic for the next batch',
                      hintText: 'Leave empty and one will be chosen for you',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                if (busy)
                  OutlinedButton.icon(
                    onPressed: runner.cancel,
                    icon: const Icon(Icons.stop),
                    label: const Text('Cancel'),
                  )
                else
                  FilledButton.icon(
                    onPressed: () =>
                        _run(() => runner.runAll(extraArgs: _topicArgs)),
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('Make a batch'),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                for (final stage in pipelineStages) ...[
                  _StageButton(
                    stage: stage,
                    running: runner.runningStage == stage.id,
                    queued: runner.queued.contains(stage),
                    enabled: !busy,
                    onPressed: () => _run(() => runner.run(
                          stage,
                          extraArgs:
                              stage.id == 'ideas' ? _topicArgs : const [],
                        )),
                  ),
                  if (stage != pipelineStages.last)
                    Icon(
                      Icons.chevron_right,
                      size: 16,
                      color: Theme.of(context).colorScheme.outlineVariant,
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

class _StageButton extends StatelessWidget {
  const _StageButton({
    required this.stage,
    required this.running,
    required this.queued,
    required this.enabled,
    required this.onPressed,
  });

  final PipelineStage stage;
  final bool running;
  final bool queued;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Tooltip(
      message: stage.description,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: running
            ? FilledButton.tonalIcon(
                onPressed: null,
                icon: const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                label: Text(stage.label),
              )
            : TextButton(
                onPressed: enabled ? onPressed : null,
                style: TextButton.styleFrom(
                  foregroundColor: queued ? scheme.primary : null,
                ),
                child: Text(stage.label),
              ),
      ),
    );
  }
}
