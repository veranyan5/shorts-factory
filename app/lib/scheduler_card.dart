import 'package:flutter/material.dart';

import 'scheduler_service.dart';
import 'theme.dart';

/// Controls for the background upload job.
///
/// Kept apart from the Upload button because the two answer different
/// questions. That button means "send these now, while I watch". This means
/// "keep sending them without me" — which is the only form that survives a
/// closed laptop, and the only one the channel's rolling limit is happy with.
class SchedulerCard extends StatefulWidget {
  const SchedulerCard({super.key, required this.scheduler});

  final SchedulerService scheduler;

  @override
  State<SchedulerCard> createState() => _SchedulerCardState();
}

class _SchedulerCardState extends State<SchedulerCard> {
  int _every = 60;
  int _perRun = 2;
  String _privacy = 'public';
  String? _message;

  @override
  void initState() {
    super.initState();
    widget.scheduler.addListener(_adopt);
    widget.scheduler.refresh();
  }

  @override
  void dispose() {
    widget.scheduler.removeListener(_adopt);
    super.dispose();
  }

  /// Takes the settings from the installed job, so the controls describe what
  /// is running rather than what was last typed.
  void _adopt() {
    if (!mounted || !widget.scheduler.installed) return;
    setState(() {
      _every = widget.scheduler.everyMinutes;
      _perRun = widget.scheduler.perRun;
      _privacy = widget.scheduler.privacy;
    });
  }

  Future<void> _install() async {
    final output = await widget.scheduler.install(
      everyMinutes: _every,
      perRun: _perRun,
      privacy: _privacy,
    );
    if (mounted) setState(() => _message = output);
  }

  Future<void> _uninstall() async {
    final output = await widget.scheduler.uninstall();
    if (mounted) setState(() => _message = output);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheduler = widget.scheduler;
    final perDay = (24 * 60 / _every * _perRun).floor();

    return Container(
      padding: const EdgeInsets.all(Ui.gapM),
      decoration: BoxDecoration(
        border: Border.all(color: theme.dividerColor),
        borderRadius: BorderRadius.circular(Ui.radius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                scheduler.installed ? Icons.autorenew : Icons.schedule,
                size: 18,
                color: scheduler.installed
                    ? theme.colorScheme.primary
                    : theme.disabledColor,
              ),
              const SizedBox(width: Ui.gapS),
              Text('Keep uploading without me',
                  style: theme.textTheme.titleSmall),
              const Spacer(),
              if (scheduler.busy)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else if (scheduler.installed) ...[
                TextButton(
                  onPressed: scheduler.runNow,
                  child: const Text('Run now'),
                ),
                const SizedBox(width: Ui.gapS),
                OutlinedButton(
                  onPressed: _uninstall,
                  child: const Text('Turn off'),
                ),
              ] else
                FilledButton(
                  onPressed: _install,
                  child: const Text('Turn on'),
                ),
            ],
          ),
          const SizedBox(height: Ui.gapS),
          Text(
            'A background job sends a few at a time and exits, so the queue '
            'survives this window being closed. It cannot wake a sleeping '
            'Mac.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: Ui.gapM),
          Wrap(
            spacing: Ui.gapM,
            runSpacing: Ui.gapS,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _Field(
                label: 'Every',
                child: DropdownButton<int>(
                  value: _every,
                  isDense: true,
                  onChanged: scheduler.busy
                      ? null
                      : (v) => setState(() => _every = v ?? 60),
                  items: const [
                    DropdownMenuItem(value: 15, child: Text('15 min')),
                    DropdownMenuItem(value: 30, child: Text('30 min')),
                    DropdownMenuItem(value: 60, child: Text('hour')),
                    DropdownMenuItem(value: 120, child: Text('2 hours')),
                    DropdownMenuItem(value: 180, child: Text('3 hours')),
                  ],
                ),
              ),
              _Field(
                label: 'Send',
                child: DropdownButton<int>(
                  value: _perRun,
                  isDense: true,
                  onChanged: scheduler.busy
                      ? null
                      : (v) => setState(() => _perRun = v ?? 2),
                  items: const [
                    DropdownMenuItem(value: 1, child: Text('1')),
                    DropdownMenuItem(value: 2, child: Text('2')),
                    DropdownMenuItem(value: 3, child: Text('3')),
                    DropdownMenuItem(value: 5, child: Text('5')),
                  ],
                ),
              ),
              _Field(
                label: 'As',
                child: DropdownButton<String>(
                  value: _privacy,
                  isDense: true,
                  onChanged: scheduler.busy
                      ? null
                      : (v) => setState(() => _privacy = v ?? 'public'),
                  items: const [
                    DropdownMenuItem(value: 'public', child: Text('Public')),
                    DropdownMenuItem(
                        value: 'unlisted', child: Text('Unlisted')),
                    DropdownMenuItem(value: 'private', child: Text('Private')),
                  ],
                ),
              ),
              Text('up to $perDay a day', style: theme.textTheme.bodySmall),
            ],
          ),
          if (_privacy == 'public') ...[
            const SizedBox(height: Ui.gapS),
            Text(
              'Public means live as each upload finishes. The configured '
              'slots are ignored — YouTube only accepts a publish time on a '
              'private video.',
              style: theme.textTheme.bodySmall,
            ),
          ],
          if (scheduler.blockedByPrivacy) ...[
            const SizedBox(height: Ui.gapM),
            _Blocked(path: scheduler.binaryPath),
          ],
          if (scheduler.lastRun.isNotEmpty) ...[
            const SizedBox(height: Ui.gapM),
            Text('Last run', style: theme.textTheme.labelSmall),
            const SizedBox(height: Ui.gapXs),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(Ui.gapS),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(Ui.radius / 2),
              ),
              child: SelectableText(
                scheduler.lastRun.join('\n'),
                style: Ui.mono,
              ),
            ),
          ],
          if (_message != null && _message!.isNotEmpty) ...[
            const SizedBox(height: Ui.gapS),
            SelectableText(_message!, style: Ui.mono),
          ],
        ],
      ),
    );
  }
}

/// A labelled control, so the row reads as a sentence rather than as three
/// unexplained dropdowns.
class _Field extends StatelessWidget {
  const _Field({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(width: Ui.gapXs),
          child,
        ],
      );
}

/// The one failure the window cannot fix for you.
class _Blocked extends StatelessWidget {
  const _Blocked({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.all(Ui.gapS),
      decoration: BoxDecoration(
        color: theme.colorScheme.error.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(Ui.radius / 2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'macOS is refusing the job access to this project. Open System '
            'Settings > Privacy & Security > Full Disk Access, press +, and '
            'add this file:',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: Ui.gapXs),
          SelectableText(path, style: Ui.mono),
        ],
      ),
    );
  }
}
