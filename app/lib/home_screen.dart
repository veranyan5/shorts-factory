import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'batch_store.dart';
import 'log_sink.dart';
import 'pipeline_bar.dart';
import 'pipeline_runner.dart';
import 'publish_panel.dart';
import 'review_panel.dart';
import 'video_list.dart';

/// One window: the batch on the left, the work on the right.
///
/// Paging through a uniform task is faster than steering between screens, so
/// there is no navigation to speak of.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.store,
    required this.logSink,
    required this.runner,
  });

  final BatchStore store;
  final LogSink logSink;
  final PipelineRunner runner;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  bool _showPublish = false;
  bool _showLog = true;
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
            child: Column(
              children: [
                AnimatedBuilder(
                  animation: widget.runner,
                  builder: (context, _) => PipelineBar(
                    runner: widget.runner,
                    onFinished: widget.store.refresh,
                  ),
                ),
                _StatusStrip(
                  store: store,
                  showPublish: _showPublish,
                  showLog: _showLog,
                  onTogglePublish: () =>
                      setState(() => _showPublish = !_showPublish),
                  onToggleLog: () => setState(() => _showLog = !_showLog),
                ),
                Expanded(
                  child: store.videos.isEmpty
                      ? const _EmptyBatch()
                      : Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(
                              width: 320,
                              child: VideoList(store: store),
                            ),
                            const VerticalDivider(width: 1),
                            Expanded(
                              child: _showPublish
                                  ? PublishPanel(store: store)
                                  : ReviewPanel(store: store),
                            ),
                          ],
                        ),
                ),
                if (_showLog)
                  _LogPanel(
                    sink: widget.logSink,
                    height: _logHeight,
                    // Dragged rather than fixed: a failing stage needs room
                    // to read, a quiet one is better out of the way.
                    onResize: (delta) => setState(() {
                      _logHeight = (_logHeight - delta).clamp(80.0, 460.0);
                    }),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _StatusStrip extends StatelessWidget {
  const _StatusStrip({
    required this.store,
    required this.showPublish,
    required this.showLog,
    required this.onTogglePublish,
    required this.onToggleLog,
  });

  final BatchStore store;
  final bool showPublish;
  final bool showLog;
  final VoidCallback onTogglePublish;
  final VoidCallback onToggleLog;

  @override
  Widget build(BuildContext context) {
    final pending = store.pendingUpload.length;

    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Text(
                store.topic.isEmpty ? 'No batch' : store.topic,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            _Stat('${store.approvedCount}/${store.videos.length}', 'approved'),
            _Stat('${store.undecidedCount}', 'to watch'),
            _Stat('${store.uploadedToday}', 'uploaded today'),
            const SizedBox(width: 12),
            IconButton(
              tooltip: 'Refresh',
              onPressed: store.refresh,
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              tooltip: showLog ? 'Hide log' : 'Show log',
              onPressed: onToggleLog,
              icon: const Icon(Icons.subject),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: onTogglePublish,
              icon: Icon(showPublish ? Icons.visibility : Icons.upload),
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
        padding: const EdgeInsets.only(left: 22),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text(value, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(width: 5),
            Text(
              label,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.outline,
                  ),
            ),
          ],
        ),
      );
}

class _EmptyBatch extends StatelessWidget {
  const _EmptyBatch();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Nothing rendered yet',
                style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 12),
            const Text(
              'Type a topic above and press "Make a batch". Each stage can '
              'also be run on its own, which is what you want when one of '
              'them needs repeating.',
            ),
          ],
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
              height: 8,
              color: scheme.surfaceContainerHighest,
              alignment: Alignment.center,
              child: Container(
                width: 40,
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
            color: scheme.surfaceContainerLow,
            child: AnimatedBuilder(
              animation: sink,
              builder: (context, _) => ListView.builder(
                reverse: true,
                padding: const EdgeInsets.all(12),
                itemCount: sink.lines.length,
                itemBuilder: (context, i) => SelectableText(
                  sink.lines[sink.lines.length - 1 - i],
                  style: const TextStyle(
                    fontFamily: 'Menlo',
                    fontSize: 11,
                    height: 1.45,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
