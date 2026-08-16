import 'dart:convert';
import 'dart:io';

import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

PublishedVideo _video(int id, {DateTime? at, String privacy = 'private'}) =>
    PublishedVideo(
      scriptId: id,
      videoId: 'vid$id',
      title: 'Title $id',
      privacyStatus: privacy,
      uploadedAt: at ?? DateTime.now(),
    );

void main() {
  test('builds the watch url from the video id', () {
    expect(_video(1).url, 'https://youtube.com/watch?v=vid1');
  });

  test('the daily ceiling is what the quota actually allows', () {
    // 10,000 units a day, 1,600 per upload.
    expect(YoutubeUploader.dailyUploadLimit, 6);
  });

  group('daily count', () {
    // Google resets at midnight Pacific. In August that is 07:00 UTC.
    final afternoon = DateTime.utc(2026, 8, 14, 20);

    test('counts uploads made since the reset', () {
      final published = [
        _video(1, at: DateTime.utc(2026, 8, 14, 8)),
        _video(2, at: DateTime.utc(2026, 8, 14, 19)),
      ];
      expect(YoutubeUploader.uploadedToday(published, now: afternoon), 2);
    });

    test('ignores uploads from before the reset', () {
      // Yesterday 19:00 UTC is before this morning's Pacific midnight, so the
      // allowance is already back — a rolling 24-hour window would wrongly
      // still be counting these.
      final published = [
        _video(1, at: DateTime.utc(2026, 8, 13, 19)),
        _video(2, at: DateTime.utc(2026, 8, 11, 3)),
      ];
      expect(YoutubeUploader.uploadedToday(published, now: afternoon), 0);
    });

    test('the reset falls at 07:00 UTC in summer', () {
      expect(YoutubeUploader.quotaResetBefore(afternoon),
          DateTime.utc(2026, 8, 14, 7));
    });

    test('and at 08:00 UTC in winter', () {
      expect(YoutubeUploader.quotaResetBefore(DateTime.utc(2026, 1, 20, 20)),
          DateTime.utc(2026, 1, 20, 8));
    });

    test('just after the reset, nothing counts from before it', () {
      final justAfter = DateTime.utc(2026, 8, 14, 7, 5);
      final published = [_video(1, at: DateTime.utc(2026, 8, 14, 6, 55))];
      expect(YoutubeUploader.uploadedToday(published, now: justAfter), 0);
    });

    test('is zero when nothing was ever uploaded', () {
      expect(YoutubeUploader.uploadedToday([]), 0);
    });

    test('ignores videos uploaded by hand', () {
      // A manual upload spends no API quota, so counting it would shrink the
      // automated allowance for nothing.
      final published = [
        _video(1, at: DateTime.now().subtract(const Duration(hours: 1))),
        PublishedVideo(
          scriptId: 2,
          videoId: '',
          title: 'Put up by hand',
          privacyStatus: 'unknown',
          uploadedAt: DateTime.now(),
          manual: true,
        ),
      ];
      expect(YoutubeUploader.uploadedToday(published), 1);
    });
  });

  group('videos put up by hand', () {
    // Without a record of these, the next --publish run uploads them a second
    // time and the channel ends up with duplicates.
    final byHand = PublishedVideo(
      scriptId: 7,
      videoId: '',
      title: 'Uploaded through the website',
      privacyStatus: 'unknown',
      uploadedAt: DateTime.now(),
      manual: true,
    );

    test('are recorded as published, so no rerun duplicates them', () {
      expect(byHand.manual, isTrue);
      expect(byHand.scriptId, 7);
    });

    test('say so instead of showing a broken watch link', () {
      expect(byHand.url, isNot(contains('watch?v=')));
      expect(byHand.url, contains('hand'));
    });

    test('survive a round trip through the log', () {
      final restored = PublishedVideo.fromJson(byHand.toJson());
      expect(restored.manual, isTrue);
      expect(restored.title, 'Uploaded through the website');
    });

    test('an ordinary upload is not marked manual', () {
      expect(PublishedVideo.fromJson(_video(1).toJson()).manual, isFalse);
    });
  });

  group('scheduling a publish time', () {
    test('is sent as RFC 3339 in UTC', () {
      // A local time without an offset would land hours from where it was
      // meant to, and nothing would report an error.
      final at = DateTime.utc(2026, 8, 17, 9, 5, 3);

      expect(YoutubeUploader.formatPublishAt(at), '2026-08-17T09:05:03Z');
    });

    test('a local time is converted, not relabelled', () {
      final local = DateTime(2026, 8, 17, 14, 30);
      final formatted = YoutubeUploader.formatPublishAt(local);

      final expected = local.toUtc();
      expect(formatted, endsWith('Z'));
      expect(
        formatted,
        '${expected.year}-08-17T'
            '${expected.hour.toString().padLeft(2, "0")}:30:00Z',
      );
    });
  });

  group('explaining a refusal', () {
    test('names the channel limit, which no project setting changes', () {
      // The obvious reading — "quota" — sends people to Cloud Console, where
      // the number they find is fine and tells them nothing.
      const body = '{"error":{"code":400,"errors":['
          '{"reason":"uploadLimitExceeded"}]}}';

      final message = YoutubeUploader.explainRefusal(400, body);
      expect(message, contains('channel'));
      expect(message, contains('not the API quota'));
    });

    test('passes anything else through unchanged', () {
      final message = YoutubeUploader.explainRefusal(400, 'odd body');
      expect(message, contains('odd body'));
    });
  });

  group('explaining a 401', () {
    // The generic reading of this sends people round the sign-in loop
    // forever, when the account simply has no channel.
    const noChannel = '{"error":{"code":401,"errors":['
        '{"reason":"youtubeSignupRequired"}]}}';

    test('names a missing channel instead of blaming the token', () {
      final message = YoutubeUploader.explain401(noChannel);

      expect(message, contains('no YouTube channel'));
      expect(message, isNot(contains('Sign in again')));
    });

    test('does tell you to sign in again for a real credential problem', () {
      const badCreds = '{"error":{"code":401,"errors":['
          '{"reason":"authError"}]}}';

      expect(YoutubeUploader.explain401(badCreds), contains('Sign in again'));
    });

    test('falls back to the raw body for an unknown reason', () {
      const odd = '{"error":{"code":401,"errors":[{"reason":"somethingNew"}]}}';

      expect(YoutubeUploader.explain401(odd), contains('somethingNew'));
    });

    test('survives a body that is not JSON', () {
      expect(YoutubeUploader.explain401('<html>gateway</html>'),
          contains('gateway'));
    });
  });

  group('published log', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('sf_published'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('reads back what was written, keyed by script', () {
      final path = '${dir.path}/published.json';
      File(path).writeAsStringSync(jsonEncode({
        'videos': [_video(3).toJson()],
      }));

      final loaded = YoutubeUploader.load(path);
      expect(loaded[3]!.videoId, 'vid3');
      expect(loaded[3]!.url, contains('vid3'));
    });

    test('treats a missing file as nothing published', () {
      expect(YoutubeUploader.load('${dir.path}/nope.json'), isEmpty);
    });

    test('treats a corrupt file as nothing published', () {
      final path = '${dir.path}/broken.json';
      File(path).writeAsStringSync('not json at all');
      expect(YoutubeUploader.load(path), isEmpty);
    });

    test('history survives a new batch, because the quota does too', () {
      // published.json is archived when a batch starts; Google's daily tally
      // is not. A counter that resets with the batch would walk straight into
      // a 403 halfway through the next upload run.
      final path = '${dir.path}/upload_history.json';

      YoutubeUploader.appendHistory(path, _video(1));
      YoutubeUploader.appendHistory(path, _video(2));

      expect(YoutubeUploader.loadHistory(path), hasLength(2));
      expect(YoutubeUploader.uploadedToday(YoutubeUploader.loadHistory(path)),
          2);
    });

    test('history keeps both batches when script ids repeat', () {
      // Ids restart at 1 every batch, so keying history by id would silently
      // drop yesterday's uploads and hand back a full allowance.
      final path = '${dir.path}/history_ids.json';

      YoutubeUploader.appendHistory(path, _video(1));
      YoutubeUploader.appendHistory(path, _video(1));

      expect(YoutubeUploader.loadHistory(path), hasLength(2));
    });

    test('a missing history file means nothing was uploaded yet', () {
      expect(YoutubeUploader.loadHistory('${dir.path}/none.json'), isEmpty);
    });

    test('survives a round trip', () {
      final restored = PublishedVideo.fromJson(_video(5).toJson());
      expect(restored.scriptId, 5);
      expect(restored.videoId, 'vid5');
      expect(restored.privacyStatus, 'private');
    });
  });
}
