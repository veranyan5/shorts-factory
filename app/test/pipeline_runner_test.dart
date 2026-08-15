import 'package:flutter_test/flutter_test.dart';
import 'package:shorts_factory_app/log_sink.dart';
import 'package:shorts_factory_app/pipeline_runner.dart';

void main() {
  test('the stages are offered in the order they have to run', () {
    // Scripts written from ideas that do not exist, or a render of scripts
    // that failed validation, produce confusing rubbish rather than an error.
    expect(
      pipelineStages.map((s) => s.id),
      ['ideas', 'scripts', 'metadata', 'footage', 'render'],
    );
  });

  test('every stage names a real CLI flag', () {
    for (final stage in pipelineStages) {
      expect(stage.flag, startsWith('--'), reason: stage.id);
      expect(stage.description, isNotEmpty, reason: stage.id);
    }
  });

  test('colour codes are stripped, since the panel shows plain text', () {
    const coloured = '\x1B[36m[13:52:13] INFO \x1B[0m Script 1/10';
    expect(PipelineRunner.stripAnsiForTest(coloured),
        '[13:52:13] INFO  Script 1/10');
  });

  test('a runner starts idle', () {
    final runner = PipelineRunner(projectRoot: '/tmp', logSink: LogSink());

    expect(runner.isRunning, isFalse);
    expect(runner.runningStage, isNull);
    expect(runner.queued, isEmpty);
  });

  test('cancelling when nothing runs is harmless', () {
    final runner = PipelineRunner(projectRoot: '/tmp', logSink: LogSink());

    expect(runner.cancel(), completes);
  });

  test('the log keeps only recent lines', () {
    // The panel is for reading what just happened; the run log on disk is
    // the archive.
    final sink = LogSink();
    for (var i = 0; i < 600; i++) {
      sink.write('line $i');
    }

    expect(sink.lines.length, lessThanOrEqualTo(500));
    expect(sink.lines.last, 'line 599');
  });
}
