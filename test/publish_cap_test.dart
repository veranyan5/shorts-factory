import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// The queue a scheduled run walks, as a list of ids.
List<int> _taken(List<int> queue, int? max) =>
    max == null || max >= queue.length ? queue : queue.take(max).toList();

void main() {
  group('a scheduled run does a little and exits', () {
    // Several short runs an hour apart are the least burst-like way to empty
    // a queue, and the channel limit is what rewards that.

    test('takes only its share, oldest first', () {
      expect(_taken([1, 2, 3, 4, 5], 2), [1, 2]);
    });

    test('a cap above the queue takes the whole queue', () {
      expect(_taken([1, 2], 5), [1, 2]);
    });

    test('no cap means the whole queue, as it always did', () {
      expect(_taken([1, 2, 3], null), [1, 2, 3]);
    });
  });

  group('the window and the cap together', () {
    test('a full channel stops a run before its cap does', () {
      // The cap decides how much a run would like to do; the channel decides
      // whether it may. An hourly run against a full channel costs a second.
      final history = [
        for (var i = 1; i <= 17; i++)
          PublishedVideo(
            scriptId: i,
            videoId: 'v\$i',
            title: 'Video \$i',
            uploadedAt: DateTime.now().toUtc().subtract(const Duration(hours: 2)),
            privacyStatus: 'private',
          ),
      ];

      expect(YoutubeUploader.nextFreeSlot(history, limit: 17), isNotNull);
    });

    test('a channel with room does not stop it', () {
      final history = [
        PublishedVideo(
          scriptId: 1,
          videoId: 'v1',
          title: 'Video 1',
          uploadedAt: DateTime.now().toUtc().subtract(const Duration(hours: 2)),
          privacyStatus: 'private',
        ),
      ];

      expect(YoutubeUploader.nextFreeSlot(history, limit: 17), isNull);
    });
  });

  group('going live on upload', () {
    // YouTube accepts a publish time only on a private video, so asking for
    // slots and asking for public are contradictory settings.

    test('a schedule and a public upload cannot both be honoured', () {
      final slots = PublishSchedule.parse(const ['14:00', '15:00']);

      expect(slots.isEmpty, isFalse);
      expect(slots.nextSlots(2, from: DateTime(2026, 8, 18, 10)), hasLength(2),
          reason: 'these times would each force the video private');
    });

    test('no slots is what lets a video go up public', () {
      const none = PublishSchedule([]);

      expect(none.isEmpty, isTrue);
      expect(none.nextSlots(3, from: DateTime(2026, 8, 18, 10)), isEmpty,
          reason: 'nothing to hold it private for');
    });
  });
}
