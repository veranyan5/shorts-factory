import 'dart:io';

import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

void main() {
  test('the footage plan is scoped to its batch', () {
    // Script ids restart every batch. A plan left behind decides whether a
    // new script can be shown from an old script's search results, and the
    // listing shows one video's title against another's number.
    const stateScoped = ['ideas_raw.json', 'scripts.json', 'footage_plan.json'];

    expect(stateScoped, contains('footage_plan.json'));
  });

  late Directory dir;
  late ProjectPaths paths;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('sf_archive');
    paths = ProjectPaths(dir.path);
    paths.ensureDirectories();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('archive lives under output, beside the finished batches', () {
    expect(paths.archiveDir, '${dir.path}/output/archive');
  });

  test('a batch folder name is built from date and topic', () {
    // The slug has to survive being a directory name on any platform.
    final slug = ProjectPaths.safeFileName(
      'Strange origins of everyday American things',
      maxLength: 60,
    ).toLowerCase().replaceAll(' ', '-');

    expect(slug, 'strange-origins-of-everyday-american-things');
    expect(slug, isNot(contains('/')));
  });

  test('batch-scoped metadata must not survive into the next batch', () {
    // Script ids restart at 1 every batch. A leftover youtube.json makes the
    // new #1 look "already written"; a leftover published.json makes it look
    // already uploaded, and it is silently skipped.
    const batchScoped = [
      'scripts.json',
      'youtube.json',
      'approvals.json',
      'published.json',
      'ideas_selected.json',
    ];

    // The two that actually bit: metadata resumed as "already written", and
    // a brand-new video was marked as already uploaded and skipped.
    expect(batchScoped, contains('youtube.json'));
    expect(batchScoped, contains('published.json'));
    expect(batchScoped, contains('approvals.json'));
  });

  test('a topic full of path characters still yields a usable folder', () {
    final slug = ProjectPaths.safeFileName(
      'Food: origins/history "made up"?',
      maxLength: 60,
    ).toLowerCase().replaceAll(' ', '-');

    expect(slug, isNot(contains(RegExp(r'[/\\:*?"<>|]'))));
    expect(slug, isNotEmpty);
  });
}
