import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shorts_factory_app/scheduler_service.dart';

void main() {
  late Directory dir;
  late SchedulerService scheduler;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('sf_sched');
    Directory('${dir.path}/logs').createSync(recursive: true);
    scheduler = SchedulerService(projectRoot: dir.path);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  void writeLog(String text) =>
      File('${dir.path}/logs/scheduled-publish.log').writeAsStringSync(text);

  test('names the file macOS has to be told about', () {
    // The grant is made to this project's own binary rather than to the Dart
    // SDK, so the path shown has to be that binary.
    expect(scheduler.binaryPath, '${dir.path}/bin/shorts-factory');
  });

  test('reads back what the last run said', () async {
    writeLog('[18:32:00] INFO  17 upload(s) in the last 24 hours.\n'
        '[18:32:00] WARN  The channel is full for now.\n');

    await scheduler.refresh();

    expect(scheduler.lastRun, hasLength(2));
    expect(scheduler.lastRun.last, contains('full for now'));
    expect(scheduler.blockedByPrivacy, isFalse);
  });

  test('strips the colour codes the log is written with', () async {
    writeLog('\x1B[36m[18:32:00] INFO \x1B[0m 17 upload(s).\n');

    await scheduler.refresh();

    expect(scheduler.lastRun.single, isNot(contains('\x1B')));
    expect(scheduler.lastRun.single, contains('17 upload(s)'));
  });

  test('recognises the permission failure that leaves an empty queue',
      () async {
    // The failure this exists to name: launchd is refused the project and
    // says so in a log nobody reads.
    writeLog('bash: /Users/x/Desktop/p/bin/shorts-factory: '
        'Operation not permitted\n');

    await scheduler.refresh();

    expect(scheduler.blockedByPrivacy, isTrue);
  });

  test('keeps only the tail, not the whole history', () async {
    writeLog(List.generate(40, (i) => 'line $i').join('\n'));

    await scheduler.refresh();

    expect(scheduler.lastRun, hasLength(6));
    expect(scheduler.lastRun.last, 'line 39');
  });

  test('an absent log is not a failure', () async {
    await scheduler.refresh();

    expect(scheduler.lastRun, isEmpty);
    expect(scheduler.blockedByPrivacy, isFalse);
  });
}
