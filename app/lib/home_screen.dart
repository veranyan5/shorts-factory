import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'batch_store.dart';
import 'scheduler_service.dart';
import 'log_sink.dart';
import 'pipeline_bar.dart';
import 'pipeline_runner.dart';
import 'publish_panel.dart';
import 'review_panel.dart';
import 'theme.dart';
import 'video_list.dart';

/// One window: the batch on one side, the work on the other.
///
/// Paging through a uniform task is faster than steering between screens, so
/// there is no navigation to speak of. The layout collapses to a single
/// column on a narrow window rather than squeezing two.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.store,
    required this.logSink,
    required this.runner,
    this.videoBuilder,
    this.scheduler,
  });

  final BatchStore store;
  final LogSink logSink;
  final PipelineRunner runner;

  /// Passed through to the review panel so the window can be laid out in a
  /// test, where the real player's native libraries are absent.
  final Widget Function(BuildContext context)? videoBuilder;

  /// Injected in tests, which cannot answer a launchctl call.
  final SchedulerService? scheduler;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  bool _showPublish = false;
  bool _showLog = true;
  bool _showListOnNarrow = true;
  double _logHeight = 150;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The CLI may have generated or rendered while the window was in the
    // background; re-reading on return is cheaper than watching the disk.
    if (state == AppLifecycleState.resumed) widget.store.refresh();
  }

  void _handleKey(KeyEvent event) {
    if (event is! KeyDownEvent || _showPublish) return;
    final selected = widget.store.selected;
    if (selected == null) return;

    switch (event.logicalKey) {
      case LogicalKeyboardKey.keyA:
        widget.store.decide(selected.scriptId, approved: true);
      case LogicalKeyboardKey.keyR:
        widget.store.decide(selected.scriptId, approved: false);
      case LogicalKeyboardKey.keyS:
        widget.store.skip();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
        final store = widget.store;

        return Scaffold(
          body: KeyboardListener(
            focusNode: FocusNode()..requestFocus(),
            onKeyEvent: _handleKey,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final narrow = constraints.maxWidth < Ui.narrowWindow;

                return Column(
                  children: [
                    AnimatedBuilder(
                      animation: widget.runner,
                      builder: (context, _) => PipelineBar(
                        runner: widget.runner,
                        onFinished: widget.store.refresh,
                      ),
                    ),
                    const Divider(),
                    _StatusStrip(
                      store: store,
                      narrow: narrow,
                      showPublish: _showPublish,
                      showLog: _showLog,
                      showList: _showListOnNarrow,
                      onTogglePublish: () =>
                          setState(() => _showPublish = !_showPublish),
                      onToggleLog: () => setState(() => _showLog = !_showLog),
                      onToggleList: () => setState(
                          () => _showListOnNarrow = !_showListOnNarrow),
                    ),
                    const Divider(),
                    Expanded(
                      child: store.videos.isEmpty
                          ? const _EmptyBatch()
                          : _Body(
                              store: store,
                              narrow: narrow,
                              showPublish: _showPublish,
                              showList: _showListOnNarrow,
                              videoBuilder: widget.videoBuilder,
                              scheduler: widget.scheduler,
                            ),
                    ),
                    if (_showLog)
                      _LogPanel(
                        sink: widget.logSink,
                        // Never more than a third of a short window: the log
                        // is a reference, and the batch is the work. Left
                        // fixed, it pushed the body off the bottom of a small
                        // window entirely.
                        height: _logHeight
                            .clamp(80.0, constraints.maxHeight / 3),
                        // Dragged rather than fixed: a failing stage needs
                        // room to read, a quiet one is better out of the way.
                        onResize: (delta) => setState(() {
                          _logHeight = (_logHeight - delta).clamp(80.0, 460.0);
                        }),
                      ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }
}

class _Body extends StatelessWidget {
  const _Body({
    required this.store,
    required this.narrow,
    required this.showPublish,
    required this.showList,
    this.videoBuilder,
    this.scheduler,
  });

  final BatchStore store;
  final bool narrow;
  final bool showPublish;
  final bool showList;
  final Widget Function(BuildContext context)? videoBuilder;

  /// Injected in tests, which cannot answer a launchctl call.
  final SchedulerService? scheduler;

  @override
  Widget build(BuildContext context) {
    final work = showPublish
        ? PublishPanel(store: store, scheduler: scheduler)
        : ReviewPanel(store: store, videoBuilder: videoBuilder);

    // On a narrow window the list and the work take turns rather than sharing
    // a width neither can use. Two columns at 700px means a player the size
    // of a stamp beside text three words wide.
    if (narrow) {
      return showList ? VideoList(store: store) : work;
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(width: 330, child: VideoList(store: store)),
        const VerticalDivider(),
        Expanded(child: work),
      ],
    );
  }
}

class _StatusStrip extends StatelessWidget {
  const _StatusStrip({
    required this.store,
    required this.narrow,
    required this.showPublish,
    required this.showLog,
    required this.showList,
    required this.onTogglePublish,
    required this.onToggleLog,
    required this.onToggleList,
  });

  final BatchStore store;
  final bool narrow;
  final bool showPublish;
  final bool showLog;
  final bool showList;
  final VoidCallback onTogglePublish;
  final VoidCallback onToggleLog;
  final VoidCallback onToggleList;

  @override
  Widget build(BuildContext context) {
    final pending = store.pendingUpload.length;

    return Material(
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Ui.gapL,
          vertical: Ui.gapS,
        ),
        child: Row(
          children: [
            if (narrow)
              IconButton(
                tooltip: showList ? 'Show the video' : 'Show the batch',
                onPressed: onToggleList,
                icon: Icon(showList ? Icons.play_circle_outline : Icons.list),
              ),

            // Flexible, not Expanded: the topic gives back what it does not
            // need, and never pushes the counts off the edge.
            Flexible(
              child: Text(
                store.topic.isEmpty ? 'No batch' : store.topic,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            const SizedBox(width: Ui.gapM),

            if (!narrow) ...[
              _Stat('${store.approvedCount}/${store.videos.length}', 'approved'),
              _Stat('${store.undecidedCount}', 'to watch'),
              _Stat('${store.uploadedToday}', 'today'),
            ] else
              _Stat('${store.approvedCount}/${store.videos.length}', 'ok'),

            const Spacer(),
            IconButton(
              tooltip: 'Refresh',
              onPressed: store.refresh,
              icon: const Icon(Icons.refresh, size: 20),
            ),
            IconButton(
              tooltip: showLog ? 'Hide log' : 'Show log',
              onPressed: onToggleLog,
              icon: Icon(
                Icons.terminal,
                size: 20,
                color: showLog ? Theme.of(context).colorScheme.primary : null,
              ),
            ),
            const SizedBox(width: Ui.gapS),
            FilledButton.icon(
              onPressed: onTogglePublish,
              icon: Icon(showPublish ? Icons.visibility : Icons.upload, size: 18),
              label: Text(showPublish ? 'Review' : 'Publish ($pending)'),
            ),
          ],
        ),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat(this.value, this.label);

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: Ui.gapL),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(value, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(width: Ui.gapXs),
            Text(label, style: Theme.of(context).textTheme.labelSmall),
          ],
        ),
      );
}

class _EmptyBatch extends StatelessWidget {
  const _EmptyBatch();

  @override
  Widget build(BuildContext context) {
    // Scrollable rather than centred outright: on a short window the log
    // panel and the bars leave less height than this text needs, and a column
    // that cannot fit paints a striped bar instead of scrolling.
    return SingleChildScrollView(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Padding(
            padding: const EdgeInsets.all(Ui.gapXl),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.movie_outlined,
                  size: 40,
                  color: Theme.of(context).colorScheme.outline,
                ),
                const SizedBox(height: Ui.gapM),
                Text('Nothing rendered yet',
                    style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: Ui.gapS),
                Text(
                  'Type a topic above and press Make a batch. Each stage can '
                  'also be run on its own, which is what you want when one of '
                  'them needs repeating.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LogPanel extends StatelessWidget {
  const _LogPanel({
    required this.sink,
    required this.height,
    required this.onResize,
  });

  final LogSink sink;
  final double height;
  final void Function(double delta) onResize;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        MouseRegion(
          cursor: SystemMouseCursors.resizeRow,
          child: GestureDetector(
            onVerticalDragUpdate: (details) => onResize(details.delta.dy),
            child: Container(
              height: 10,
              color: scheme.surfaceContainerHigh,
              alignment: Alignment.center,
              child: Container(
                width: 36,
                height: 2,
                decoration: BoxDecoration(
                  color: scheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
        ),
        SizedBox(
          height: height,
          child: Material(
            color: scheme.surfaceContainerLowest,
            child: AnimatedBuilder(
              animation: sink,
              builder: (context, _) => ListView.builder(
                reverse: true,
                padding: const EdgeInsets.symmetric(
                  horizontal: Ui.gapL,
                  vertical: Ui.gapM,
                ),
                itemCount: sink.lines.length,
                itemBuilder: (context, i) => SelectableText(
                  sink.lines[sink.lines.length - 1 - i],
                  style: Ui.mono.copyWith(height: 1.5),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
