import 'dart:convert';
import 'dart:io';

import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

final _now = DateTime.utc(2026, 8, 18, 20);

PublishedVideo _upload({
  required int id,
  required Duration ago,
  bool manual = false,
}) =>
    PublishedVideo(
      scriptId: id,
      videoId: 'v$id',
      title: 'Video $id',
      uploadedAt: _now.subtract(ago),
      privacyStatus: 'private',
      manual: manual,
    );

String _historyFile(List<PublishedVideo> uploads, {Map<String, dynamic>? extra}) {
  final dir = Directory.systemTemp.createTempSync('history');
  final path = '${dir.path}/upload_history.json';
  File(path).writeAsStringSync(jsonEncode({
    'uploads': uploads.map((v) => v.toJson()).toList(),
    ...?extra,
  }));
  return path;
}

void main() {
  group('the window the channel counts over', () {
    test('rolls continuously rather than resetting at a fixed hour', () {
      final history = [
        _upload(id: 1, ago: const Duration(hours: 25)),
        _upload(id: 2, ago: const Duration(hours: 23)),
        _upload(id: 3, ago: const Duration(hours: 1)),
      ];

      final inside = YoutubeUploader.uploadsInLastDay(history, now: _now);

      expect(inside.map((v) => v.scriptId), [2, 3],
          reason: 'the 25-hour-old one has aged out');
    });

    test('counts videos uploaded by hand', () {
      // They cost no API quota, which is why the quota tally skips them — but
      // the channel limit is about what reached the channel, and a video
      // dragged onto youtube.com reached it.
      final history = [
        _upload(id: 1, ago: const Duration(hours: 2), manual: true),
        _upload(id: 2, ago: const Duration(hours: 3)),
      ];

      expect(YoutubeUploader.uploadsInLastDay(history, now: _now), hasLength(2));
      expect(YoutubeUploader.uploadedToday(history, now: _now), 1,
          reason: 'the quota tally still ignores them');
    });
  });

  group('when the next place opens', () {
    test('is when the oldest upload inside the window ages out', () {
      final history = [
        _upload(id: 1, ago: const Duration(hours: 20)),
        _upload(id: 2, ago: const Duration(hours: 5)),
      ];

      final free =
          YoutubeUploader.nextFreeSlot(history, limit: 2, now: _now);

      expect(free, _now.add(const Duration(hours: 4)),
          reason: 'the 20-hour-old upload leaves the window in four hours');
    });

    test('is null while there is still room', () {
      final history = [_upload(id: 1, ago: const Duration(hours: 5))];

      expect(YoutubeUploader.nextFreeSlot(history, limit: 6, now: _now),
          isNull);
    });

    test('waits for enough of them when the window is over-full', () {
      // The ceiling can drop — it tightens on bursts — leaving more inside
      // the window than it now allows. Waiting for the oldest alone would
      // come back to another refusal.
      final history = [
        _upload(id: 1, ago: const Duration(hours: 22)),
        _upload(id: 2, ago: const Duration(hours: 21)),
        _upload(id: 3, ago: const Duration(hours: 20)),
        _upload(id: 4, ago: const Duration(hours: 1)),
      ];

      final free =
          YoutubeUploader.nextFreeSlot(history, limit: 2, now: _now);

      expect(free, _now.add(const Duration(hours: 4)),
          reason: 'three have to leave to get under a ceiling of two, and the '
              'third of them was 20 hours ago, so it leaves in four');
    });
  });

  group('learning the ceiling from a refusal', () {
    test('records what the channel actually allowed', () {
      final path = _historyFile([
        _upload(id: 1, ago: const Duration(hours: 4)),
        _upload(id: 2, ago: const Duration(hours: 3)),
        _upload(id: 3, ago: const Duration(hours: 2)),
      ]);

      YoutubeUploader.recordLimitRefusal(path, now: _now);

      expect(YoutubeUploader.observedChannelLimit(path, now: _now), 3);
    });

    test('keeps the uploads it was written beside', () {
      final path = _historyFile([_upload(id: 1, ago: const Duration(hours: 1))]);

      YoutubeUploader.recordLimitRefusal(path, now: _now);

      expect(YoutubeUploader.loadHistory(path), hasLength(1),
          reason: 'the tally must survive being written to');
    });

    test('forgets a ceiling learned a fortnight ago', () {
      // The limit rises as a channel establishes itself, and a number learned
      // when it was new would hold it there forever.
      final path = _historyFile([
        _upload(id: 1, ago: const Duration(hours: 1)),
      ], extra: {
        'channel_limit': {
          'observed': 2,
          'at': _now.subtract(const Duration(days: 20)).toIso8601String(),
        },
      });

      expect(YoutubeUploader.observedChannelLimit(path, now: _now),
          YoutubeUploader.dailyUploadLimit);
    });

    test('falls back to the default when nothing has been observed', () {
      final path = _historyFile([]);

      expect(YoutubeUploader.observedChannelLimit(path, now: _now),
          YoutubeUploader.dailyUploadLimit);
    });
  });

  test('a channel refusal is told apart from a quota one', () {
    // The channel-limit message contains the word "quota" only to say that
    // the quota is not what went wrong, so matching on the word was wrong.
    final channel = YoutubeUploader.explainRefusal(
      403,
      jsonEncode({
        'error': {
          'errors': [
            {'reason': 'uploadLimitExceeded'}
          ]
        }
      }),
    );

    expect(YoutubeUploader.isChannelLimit(channel), isTrue);
    expect(channel, contains('quota'),
        reason: 'the case that made matching on the word wrong');
    expect(
      YoutubeUploader.isChannelLimit('YouTube refused the upload (500): oops'),
      isFalse,
    );
  });

  group('the default ceiling', () {
    test('is a starting guess, not the real limit', () {
      // The channel has since allowed seventeen in a day. The number only
      // decides what to assume before a refusal has been seen.
      expect(YoutubeUploader.dailyUploadLimit, greaterThan(0));
    });

    test('a learned ceiling above the default is honoured', () {
      final path = _historyFile([
        _upload(id: 1, ago: const Duration(hours: 2)),
      ], extra: {
        'channel_limit': {
          'observed': 17,
          'at': _now.subtract(const Duration(hours: 6)).toIso8601String(),
        },
      });

      expect(YoutubeUploader.observedChannelLimit(path, now: _now), 17);
      expect(
        YoutubeUploader.nextFreeSlot(
          [_upload(id: 1, ago: const Duration(hours: 2))],
          limit: 17,
          now: _now,
        ),
        isNull,
        reason: 'one upload against a ceiling of seventeen is not full',
      );
    });
  });
}
