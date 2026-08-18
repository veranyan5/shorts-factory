import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shorts_factory/shorts_factory.dart';
import 'package:shorts_factory_app/batch_store.dart';
import 'package:shorts_factory_app/home_screen.dart';
import 'package:shorts_factory_app/log_sink.dart';
import 'package:shorts_factory_app/pipeline_runner.dart';
import 'package:shorts_factory_app/scheduler_service.dart';
import 'package:shorts_factory_app/theme.dart';

/// Sizes worth surviving: a half-screen window, a laptop, a wide display.
const _sizes = [
  Size(680, 700),
  Size(900, 800),
  Size(1280, 900),
  Size(1800, 1100),
];

void main() {
  late Directory dir;
  late ProjectPaths paths;
  late BatchStore store;
  late LogSink logSink;
  late PipelineRunner runner;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('sf_layout');
    paths = ProjectPaths(dir.path);
    paths.ensureDirectories();

    File(paths.youtubeMetadataFile).writeAsStringSync(jsonEncode({
      'topic': 'The hidden utility behind common urban and office '
          'infrastructure objects like mailboxes and sidewalk grates',
      'videos': [
        for (var id = 1; id <= 6; id++)
          {
            'script_id': id,
            'title': 'Why that crosswalk button does nothing at all 🚦',
            'description': 'A description long enough to wrap over lines.',
            'hashtags': ['infrastructure', 'shorts', 'engineering'],
          },
      ],
    }));

    File(paths.scriptsFile).writeAsStringSync(jsonEncode({
      'scripts': [
        for (var id = 1; id <= 6; id++)
          {
            'id': id,
            'idea_id': id,
            'title': 'Script $id',
            'narration': 'A line of narration that runs on for a while.',
            'scenes': <Map<String, dynamic>>[],
            'concerns': ['doubtful: something unverified about this claim'],
          },
      ],
    }));

    for (var id = 1; id <= 6; id++) {
      File(paths.videoFileForScript(id,
          title: 'Why that crosswalk button does nothing at all 🚦'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('mp4');
    }

    logSink = LogSink()..write('[12:00:00] INFO  a log line');
    store = BatchStore(
      projectRoot: dir.path,
      log: Logger(minLevel: LogLevel.error, sink: logSink.write),
    )..refresh();
    runner = PipelineRunner(projectRoot: dir.path, logSink: logSink);
  });

  tearDown(() {
    store.dispose();
    runner.dispose();
    logSink.dispose();
    dir.deleteSync(recursive: true);
  });

  /// Stands in for the real player, whose native libraries a widget test
  /// does not have. The layout does not care what fills the surface.
  Widget stubVideo(BuildContext context) => const ColoredBox(
        color: Color(0xFF222222),
        child: SizedBox.expand(),
      );

  /// Stands in for the real one, which shells out to launchctl the moment it
  /// is built. A widget test has no way to answer that.
  Widget app({SchedulerService? scheduler}) => MaterialApp(
        theme: Ui.dark(),
        home: HomeScreen(
          store: store,
          logSink: logSink,
          runner: runner,
          videoBuilder: stubVideo,
          scheduler: scheduler ?? _QuietScheduler(dir.path),
        ),
      );

  for (final size in _sizes) {
    testWidgets('lays out without overflow at ${size.width.toInt()}px',
        (tester) async {
      // An overflow is an exception in a test, so this asserts the striped
      // bars are gone rather than trusting a screenshot.
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(app());
      await tester.pump();

      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a narrow window shows one column, not two', (tester) async {
    // Two columns at 680px leaves a player the size of a stamp beside text
    // three words wide.
    tester.view
      ..physicalSize = const Size(680, 700)
      ..devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(app());
    await tester.pump();

    expect(find.byType(VerticalDivider), findsNothing);
  });

  testWidgets('a wide window shows the list beside the work', (tester) async {
    tester.view
      ..physicalSize = const Size(1400, 900)
      ..devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(app());
    await tester.pump();

    expect(find.byType(VerticalDivider), findsOneWidget);
  });

  testWidgets('the empty state fits the smallest window', (tester) async {
    final empty = Directory.systemTemp.createTempSync('sf_empty');
    addTearDown(() => empty.deleteSync(recursive: true));
    ProjectPaths(empty.path).ensureDirectories();

    final emptyStore = BatchStore(
      projectRoot: empty.path,
      log: Logger(minLevel: LogLevel.error, sink: (_) {}),
    )..refresh();
    addTearDown(emptyStore.dispose);

    tester.view
      ..physicalSize = const Size(600, 600)
      ..devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      theme: Ui.dark(),
      home: HomeScreen(
        store: emptyStore,
        logSink: logSink,
        runner: runner,
        videoBuilder: stubVideo,
      ),
    ));
    await tester.pump();

    expect(tester.takeException(), isNull);
  });

  for (final size in _sizes) {
    testWidgets('the publish panel fits at ${size.width.toInt()}px',
        (tester) async {
      // The panel carries the channel window, the pacing controls and the
      // background job's card, which is a lot of rows for a 680px window.
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(app());
      await tester.pump();

      await tester.tap(find.textContaining('Publish ('));
      await tester.pump();

      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the publish panel offers to keep uploading unattended',
      (tester) async {
    // The point of the card: a queue that survives the window being closed.
    tester.view
      ..physicalSize = const Size(1280, 900)
      ..devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(app());
    await tester.pump();
    await tester.tap(find.textContaining('Publish ('));
    await tester.pump();

    expect(find.text('Keep uploading without me'), findsOneWidget);
    expect(find.text('Turn on'), findsOneWidget);
  });
}

/// A scheduler that reports nothing and starts nothing.
class _QuietScheduler extends SchedulerService {
  _QuietScheduler(String root) : super(projectRoot: root);

  @override
  Future<void> refresh() async {}
}
