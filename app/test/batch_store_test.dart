import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shorts_factory/shorts_factory.dart';
import 'package:shorts_factory_app/batch_store.dart';

void main() {
  late Directory dir;
  late ProjectPaths paths;
  late BatchStore store;

  void writeBatch(List<int> ids) {
    File(paths.youtubeMetadataFile).writeAsStringSync(jsonEncode({
      'topic': 'Everyday objects',
      'videos': [
        for (final id in ids)
          {
            'script_id': id,
            'title': 'Video $id',
            'description': 'Description $id',
            'hashtags': ['tag'],
          },
      ],
    }));

    for (final id in ids) {
      File(paths.videoFileForScript(id, title: 'Video $id'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('mp4');
    }
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('sf_store');
    paths = ProjectPaths(dir.path);
    paths.ensureDirectories();
    store = BatchStore(
      projectRoot: dir.path,
      log: Logger(minLevel: LogLevel.error, sink: (_) {}),
    );
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('opens on the first video still waiting for a decision', () {
    writeBatch([1, 2, 3]);
    ReviewSession.save(paths.approvalsFile, {
      1: Approval(scriptId: 1, approved: true, decidedAt: DateTime.now()),
    });

    store.refresh();

    // #1 is already judged, so the work starts at #2.
    expect(store.selectedId, 2);
  });

  test('a decision is written where the CLI will read it', () {
    writeBatch([1]);
    store.refresh();

    store.decide(1, approved: true);

    final saved = ReviewSession.load(paths.approvalsFile);
    expect(saved[1]!.approved, isTrue);
  });

  test('deciding moves on to the next undecided video', () {
    writeBatch([1, 2]);
    store.refresh();

    store.decide(1, approved: true);
    expect(store.selectedId, 2);
  });

  test('a rejected video never enters the upload queue', () {
    writeBatch([1, 2]);
    store.refresh();

    store.decide(1, approved: false);
    store.decide(2, approved: true);

    expect(store.pendingUpload.map((v) => v.scriptId), [2]);
  });

  test('an approved video with no file cannot be queued', () {
    // Publishing it would fail at the upload; better it never appears.
    File(paths.youtubeMetadataFile).writeAsStringSync(jsonEncode({
      'topic': 'T',
      'videos': [
        {'script_id': 5, 'title': 'Missing', 'description': 'd', 'hashtags': []}
      ],
    }));
    ReviewSession.save(paths.approvalsFile, {
      5: Approval(scriptId: 5, approved: true, decidedAt: DateTime.now()),
    });

    store.refresh();
    expect(store.pendingUpload, isEmpty);
  });

  test('counts what the status strip reports', () {
    writeBatch([1, 2, 3]);
    store.refresh();
    store.decide(1, approved: true);

    expect(store.approvedCount, 1);
    expect(store.undecidedCount, 2);
  });

  test('an empty project selects nothing rather than crashing', () {
    store.refresh();

    expect(store.videos, isEmpty);
    expect(store.selectedId, isNull);
    expect(store.selected, isNull);
  });

  test('skipping leaves the decision unmade', () {
    writeBatch([1, 2]);
    store.refresh();

    store.skip();

    expect(store.selectedId, 2);
    expect(ReviewSession.load(paths.approvalsFile), isEmpty);
  });
}
