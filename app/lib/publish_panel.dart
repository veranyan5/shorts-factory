import 'package:flutter/material.dart';
import 'package:shorts_factory/shorts_factory.dart';

import 'batch_store.dart';
import 'scheduler_card.dart';
import 'scheduler_service.dart';

/// The upload queue: what will go up, how it went, and what went wrong.
class PublishPanel extends StatefulWidget {
  const PublishPanel({super.key, required this.store, this.scheduler});

  final BatchStore store;

  /// Injected so a widget test can hold one that does not start processes.
  /// The real one shells out to launchctl the moment it is built, which a
  /// test has no way to answer.
  final SchedulerService? scheduler;

  @override
  State<PublishPanel> createState() => _PublishPanelState();
}

class _PublishPanelState extends State<PublishPanel> {
  String _privacy = 'private';
  bool _scheduled = true;

  /// Minutes left between uploads. The channel's limit tightens on bursts,
  /// and a queue sent as fast as the network allows is a burst.
  int _paceMinutes = 15;

  /// Whether a full channel pauses the queue rather than ending it.
  bool _waitForSlot = true;

  /// The background job, which keeps uploading after this window is closed.
  late final SchedulerService _scheduler = widget.scheduler ??
      SchedulerService(projectRoot: widget.store.projectRoot);

  /// Only the one this panel made is this panel's to dispose.
  late final bool _ownsScheduler = widget.scheduler == null;

  @override
  void dispose() {
    if (_ownsScheduler) _scheduler.dispose();
    super.dispose();
  }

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

    // One scroll for the whole panel rather than a fixed head over a
    // scrolling list: the controls grew past the height of a laptop window,
    // and a head that cannot scroll simply loses its last row.
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
          // Wrapped rather than a Row: at 900px the title, the privacy
          // dropdown and a button reading "Stop after this one" do not fit
          // side by side, and a Spacer cannot make room that is not there.
          Wrap(
            spacing: 12,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Ready to upload',
                  style: Theme.of(context).textTheme.titleLarge),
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
                            pace: _paceMinutes > 0
                                ? Duration(minutes: _paceMinutes)
                                : null,
                            waitForSlot: _waitForSlot,
                          ),
                  icon: const Icon(Icons.cloud_upload),
                  label: Text('Upload ${queue.length}'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          _ChannelWindow(store: store),
          const SizedBox(height: 12),
          ListenableBuilder(
            listenable: _scheduler,
            builder: (context, _) => SchedulerCard(scheduler: _scheduler),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Text('Leave'),
              const SizedBox(width: 8),
              DropdownButton<int>(
                value: _paceMinutes,
                onChanged: store.isPublishing
                    ? null
                    : (value) => setState(() => _paceMinutes = value ?? 15),
                items: const [
                  DropdownMenuItem(value: 0, child: Text('no gap')),
                  DropdownMenuItem(value: 5, child: Text('5 min')),
                  DropdownMenuItem(value: 15, child: Text('15 min')),
                  DropdownMenuItem(value: 30, child: Text('30 min')),
                  DropdownMenuItem(value: 60, child: Text('1 hour')),
                ],
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text('between uploads. Sending a batch all at once is '
                    'what makes the channel tighten its limit.'),
              ),
            ],
          ),
          Row(
            children: [
              Switch(
                value: _waitForSlot,
                onChanged: store.isPublishing
                    ? null
                    : (value) => setState(() => _waitForSlot = value),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text('When the channel is full, wait for the next '
                    'place instead of stopping.'),
              ),
            ],
          ),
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
          if (queue.isEmpty && store.uploads.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(child: Text('Nothing approved is waiting.')),
            )
          else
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

/// What the channel will accept right now.
///
/// Shown before the button is pressed rather than discovered by being
/// refused. The limit is on the channel, not on this app: uploading from
/// here, from the command line or from youtube.com fills the same bucket.
class _ChannelWindow extends StatelessWidget {
  const _ChannelWindow({required this.store});

  final BatchStore store;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final waiting = store.waitingUntil;
    final free = store.channelFreesAt;
    final inWindow = store.uploadsInWindow;
    final limit = store.channelLimit;

    final (icon, colour, message) = switch ((waiting, free)) {
      (final until?, _) => (
          Icons.hourglass_top,
          theme.colorScheme.primary,
          'Waiting until ${_hhmm(until.toLocal())} — the queue carries on by '
              'itself. Stop is still available.',
        ),
      (_, final opens?) => (
          Icons.block,
          theme.colorScheme.error,
          'The channel is full: $inWindow upload(s) in the last 24 hours, and '
              'it last allowed $limit. The next place opens at '
              '${_hhmm(opens.toLocal())}.',
        ),
      _ => (
          Icons.check_circle_outline,
          theme.colorScheme.primary,
          '$inWindow upload(s) in the last 24 hours; the channel last allowed '
              '$limit.',
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colour.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: colour),
          const SizedBox(width: 10),
          Expanded(child: Text(message, style: theme.textTheme.bodySmall)),
        ],
      ),
    );
  }

  static String _hhmm(DateTime local) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(local.hour)}:${two(local.minute)}';
  }
}
