import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'log_sink.dart';

/// One step of the pipeline, as the window offers it.
class PipelineStage {
  const PipelineStage({
    required this.id,
    required this.label,
    required this.flag,
    required this.description,
  });

  final String id;
  final String label;
  final String flag;
  final String description;
}

/// The stages, in the order they have to run.
const pipelineStages = <PipelineStage>[
  PipelineStage(
    id: 'ideas',
    label: 'Ideas',
    flag: '--generate-ideas',
    description: 'Invent and score candidate videos for the topic',
  ),
  PipelineStage(
    id: 'scripts',
    label: 'Scripts',
    flag: '--generate-scripts',
    description: 'Write and fact-check the narration for the best ideas',
  ),
  PipelineStage(
    id: 'metadata',
    label: 'Metadata',
    flag: '--generate-metadata',
    description: 'Write the title, description and tags for YouTube',
  ),
  PipelineStage(
    id: 'footage',
    label: 'Check footage',
    flag: '--check-footage',
    description: 'Find footage for every scene, and drop what cannot be shown',
  ),
  PipelineStage(
    id: 'render',
    label: 'Render',
    flag: '--make-video',
    description: 'Synthesize the voice and cut the finished videos',
  ),
];

/// Runs pipeline stages and streams their output into the window.
///
/// The stages are run as the CLI rather than called in-process. Every rule
/// they carry — resuming, archiving the previous batch, the failure taxonomy —
/// already lives in one tested place, and reaching into it from a second
/// caller would mean either exposing that machinery or duplicating it. The
/// cost is a subprocess and a Dart toolchain on the path, which this project
/// has by definition.
class PipelineRunner extends ChangeNotifier {
  PipelineRunner({required this.projectRoot, required this.logSink});

  final String projectRoot;
  final LogSink logSink;

  Process? _process;

  /// The stage now running, or null when idle.
  String? runningStage;

  /// Stages queued behind the running one, when a whole batch was asked for.
  final List<PipelineStage> queued = [];

  bool get isRunning => runningStage != null;

  /// Runs one stage. Extra flags are appended, e.g. `--topic`.
  Future<bool> run(PipelineStage stage, {List<String> extraArgs = const []}) {
    return _spawn(stage, extraArgs);
  }

  /// Runs every stage in order, stopping at the first failure.
  ///
  /// Stopping matters: scripts written from ideas that were never generated,
  /// or a render of scripts that failed validation, produce confusing rubbish
  /// rather than an error anyone can act on.
  Future<void> runAll({List<String> extraArgs = const []}) async {
    if (isRunning) return;

    queued
      ..clear()
      ..addAll(pipelineStages);
    notifyListeners();

    while (queued.isNotEmpty) {
      final stage = queued.removeAt(0);
      notifyListeners();

      final ok = await _spawn(
        stage,
        stage.id == 'ideas' ? extraArgs : const [],
      );
      if (!ok) {
        logSink.write('Stopped at "${stage.label}".');
        queued.clear();
        notifyListeners();
        return;
      }
    }
  }

  /// Ends the run. The child is asked to stop, then killed if it will not.
  Future<void> cancel() async {
    final process = _process;
    if (process == null) return;

    queued.clear();
    logSink.write('Cancelling…');
    process.kill(ProcessSignal.sigint);

    // A stage that ignores the interrupt still has to end, or the window is
    // stuck with a run it cannot escape.
    unawaited(Future<void>.delayed(const Duration(seconds: 5)).then((_) {
      if (_process == process) process.kill(ProcessSignal.sigkill);
    }));
  }

  Future<bool> _spawn(PipelineStage stage, List<String> extraArgs) async {
    if (isRunning) return false;

    runningStage = stage.id;
    notifyListeners();

    final args = <String>[
      'run',
      ':shorts_factory',
      stage.flag,
      if (stage.id == 'render') '--all',
      ...extraArgs,
    ];

    logSink.write('> dart ${args.join(" ")}');

    try {
      final process = await Process.start(
        'dart',
        args,
        workingDirectory: projectRoot,
        runInShell: true,
      );
      _process = process;

      // Both streams go to the same panel, in the order they arrive: a
      // failure printed to stderr belongs beside the step it interrupted.
      final output = StreamGroup.merge([
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()),
        process.stderr.transform(utf8.decoder).transform(const LineSplitter()),
      ]);
      await for (final line in output) {
        logSink.write(_stripAnsi(line));
      }

      final code = await process.exitCode;
      _process = null;
      runningStage = null;
      notifyListeners();

      if (code != 0) {
        logSink.write('"${stage.label}" failed (exit $code).');
        return false;
      }
      return true;
    } on ProcessException catch (e) {
      _process = null;
      runningStage = null;
      logSink.write('Could not start dart: ${e.message}');
      notifyListeners();
      return false;
    }
  }

  /// The log panel renders plain text, so terminal colour codes would show up
  /// as gibberish rather than as colour.
  @visibleForTesting
  static String stripAnsiForTest(String line) => _stripAnsi(line);

  static String _stripAnsi(String line) =>
      line.replaceAll(RegExp(r'\x1B\[[0-9;]*m'), '');
}

/// Merges two streams without pulling in a package for it.
class StreamGroup {
  static Stream<T> merge<T>(List<Stream<T>> streams) {
    final controller = StreamController<T>();
    var open = streams.length;

    for (final stream in streams) {
      stream.listen(
        controller.add,
        onError: controller.addError,
        onDone: () {
          if (--open == 0) controller.close();
        },
      );
    }
    return controller.stream;
  }
}
