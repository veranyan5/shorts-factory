import 'dart:convert';
import 'dart:io';

import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late ProjectPaths paths;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('sf_batch');
    paths = ProjectPaths(dir.path);
    paths.ensureDirectories();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  void writeMetadata(List<Map<String, dynamic>> videos, {String topic = 'T'}) {
    File(paths.youtubeMetadataFile).writeAsStringSync(jsonEncode({
      'topic': topic,
      'videos': videos,
    }));
  }

  Map<String, dynamic> metaEntry(int id, String title) => {
        'script_id': id,
        'title': title,
        'description': 'Description $id',
        'hashtags': ['alpha', 'beta'],
      };

  void writeScripts(List<Map<String, dynamic>> scripts) {
    File(paths.scriptsFile).writeAsStringSync(jsonEncode({
      'scripts': scripts,
    }));
  }

  Map<String, dynamic> scriptEntry(
    int id, {
    String narration = 'Spoken words.',
    List<String> concerns = const [],
  }) =>
      {
        'id': id,
        'idea_id': id,
        'title': 'Script $id',
        'narration': narration,
        'scenes': <Map<String, dynamic>>[],
        if (concerns.isNotEmpty) 'concerns': concerns,
      };

  String renderVideo(int id, String title) {
    final path = paths.videoFileForScript(id, title: title);
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('not really an mp4');
    return path;
  }

  BatchReader reader() => BatchReader(paths: paths);

  test('an unrendered batch reads as empty', () {
    expect(reader().read(), isEmpty);
  });

  test('brings the pieces of one video together', () {
    writeMetadata([metaEntry(1, 'Why coins have ridges')]);
    writeScripts([
      scriptEntry(1,
          narration: 'Those grooves stopped a crime.',
          concerns: const ['doubtful: the crime claim'])
    ]);
    final path = renderVideo(1, 'Why coins have ridges');

    final video = reader().read().single;

    expect(video.scriptId, 1);
    expect(video.title, 'Why coins have ridges');
    expect(video.tags, ['alpha', 'beta']);
    expect(video.narration, 'Those grooves stopped a crime.');
    expect(video.concerns, hasLength(1));
    expect(video.videoPath, path);
  });

  test('a video with no rendered file is still listed', () {
    // It belongs to the batch and its absence is the fact worth showing;
    // dropping it would make a missing render look like a missing video.
    writeMetadata([metaEntry(1, 'Never rendered')]);

    final video = reader().read().single;
    expect(video.isRendered, isFalse);
    expect(video.videoPath, isNull);
  });

  test('finds a file named the older way', () {
    // Early batches were named short_<id>; those videos must not vanish.
    writeMetadata([metaEntry(2, 'Renamed since')]);
    final legacy = paths.videoFileForScript(2);
    File(legacy)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('x');

    expect(reader().read().single.videoPath, legacy);
  });

  test('reads the batch topic', () {
    writeMetadata([metaEntry(1, 'A')], topic: 'Everyday objects');
    expect(reader().topic, 'Everyday objects');
  });

  test('orders by script id, not by however the file was written', () {
    writeMetadata([metaEntry(3, 'C'), metaEntry(1, 'A'), metaEntry(2, 'B')]);

    expect(reader().read().map((v) => v.scriptId), [1, 2, 3]);
  });

  group('what state a video is in', () {
    setUp(() {
      writeMetadata([metaEntry(1, 'One'), metaEntry(2, 'Two')]);
      renderVideo(1, 'One');
      renderVideo(2, 'Two');
    });

    test('undecided until someone judges it', () {
      final video = reader().read().first;
      expect(video.approval, isNull);
      expect(video.isApproved, isFalse);
      expect(video.isRejected, isFalse);
      expect(video.isPendingUpload, isFalse);
    });

    test('approved and unpublished is what the upload queue is made of', () {
      ReviewSession.save(paths.approvalsFile, {
        1: Approval(scriptId: 1, approved: true, decidedAt: DateTime.now()),
        2: Approval(scriptId: 2, approved: false, decidedAt: DateTime.now()),
      });

      final videos = reader().read();
      expect(videos[0].isPendingUpload, isTrue);
      expect(videos[1].isRejected, isTrue);
      expect(videos[1].isPendingUpload, isFalse,
          reason: 'a rejected video must never reach the upload queue');
    });

    test('an approved video that was never rendered cannot be uploaded', () {
      writeMetadata([metaEntry(9, 'Missing file')]);
      ReviewSession.save(paths.approvalsFile, {
        9: Approval(scriptId: 9, approved: true, decidedAt: DateTime.now()),
      });

      expect(reader().read().single.isPendingUpload, isFalse);
    });

    test('already published drops out of the queue', () {
      ReviewSession.save(paths.approvalsFile, {
        1: Approval(scriptId: 1, approved: true, decidedAt: DateTime.now()),
      });
      File(paths.publishedFile).writeAsStringSync(jsonEncode({
        'videos': [
          PublishedVideo(
            scriptId: 1,
            videoId: 'abc',
            title: 'One',
            privacyStatus: 'private',
            uploadedAt: DateTime.now(),
          ).toJson(),
        ],
      }));

      final video = reader().read().first;
      expect(video.isPublished, isTrue);
      expect(video.isPendingUpload, isFalse);
    });
  });

  group('damaged files must not stop the app opening', () {
    test('corrupt metadata reads as an empty batch', () {
      File(paths.youtubeMetadataFile).writeAsStringSync('not json');
      expect(reader().read(), isEmpty);
    });

    test('corrupt scripts cost only the narration', () {
      writeMetadata([metaEntry(1, 'Still here')]);
      File(paths.scriptsFile).writeAsStringSync('not json');

      final video = reader().read().single;
      expect(video.title, 'Still here');
      expect(video.narration, isEmpty);
      expect(video.concerns, isEmpty);
    });
  });
}
