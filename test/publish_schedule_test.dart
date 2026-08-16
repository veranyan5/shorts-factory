import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

void main() {
  group('reading the times', () {
    test('accepts the shape a person would write', () {
      final schedule = PublishSchedule.parse(['14:30', '9:05', '23:00']);

      // Sorted, so the day runs forwards whatever order they were listed in.
      expect(schedule.slots, [9 * 60 + 5, 14 * 60 + 30, 23 * 60]);
    });

    test('drops a time it cannot read rather than guessing', () {
      // A mistyped time silently becoming midnight would publish a video at
      // the worst hour of the day and look like the schedule working.
      final schedule = PublishSchedule.parse(['14:30', 'lunchtime', '25:00']);

      expect(schedule.slots, [14 * 60 + 30]);
    });

    test('rejects impossible clock values', () {
      expect(PublishSchedule.parse(['12:70']).isEmpty, isTrue);
      expect(PublishSchedule.parse(['24:00']).isEmpty, isTrue);
    });

    test('an empty list is empty, not an error', () {
      expect(PublishSchedule.parse(const []).isEmpty, isTrue);
    });
  });

  group('handing out slots', () {
    final schedule = PublishSchedule.parse(['09:00', '13:00', '18:00']);

    test('takes the slots still ahead today', () {
      final from = DateTime(2026, 8, 16, 7);
      final times = schedule.nextSlots(3, from: from);

      expect(times, [
        DateTime(2026, 8, 16, 9),
        DateTime(2026, 8, 16, 13),
        DateTime(2026, 8, 16, 18),
      ]);
    });

    test('skips the ones already gone', () {
      final times = schedule.nextSlots(2, from: DateTime(2026, 8, 16, 14));

      expect(times.first, DateTime(2026, 8, 16, 18));
      expect(times.last, DateTime(2026, 8, 17, 9));
    });

    test('rolls into the following days when there are more videos', () {
      final times = schedule.nextSlots(5, from: DateTime(2026, 8, 16, 7));

      expect(times.length, 5);
      expect(times[3], DateTime(2026, 8, 17, 9));
      expect(times[4], DateTime(2026, 8, 17, 13));
    });

    test('leaves room for the upload itself', () {
      // The batch is still going up while these times are being assigned, and
      // YouTube refuses a publish time that has already passed.
      final from = DateTime(2026, 8, 16, 8, 55);
      final times = schedule.nextSlots(1, from: from);

      expect(times.single, DateTime(2026, 8, 16, 13),
          reason: 'the 09:00 slot is too close to now to be safe');
    });

    test('every slot is in the future', () {
      final from = DateTime(2026, 8, 16, 17, 30);

      for (final at in schedule.nextSlots(6, from: from)) {
        expect(at.isAfter(from), isTrue, reason: '$at');
      }
    });

    test('no schedule hands out nothing at all', () {
      // The caller then uploads without a publish time, which is the old
      // behaviour, rather than inventing one.
      expect(
        const PublishSchedule([]).nextSlots(3, from: DateTime(2026, 8, 16)),
        isEmpty,
      );
    });

    test('asking for none returns none', () {
      expect(schedule.nextSlots(0, from: DateTime(2026, 8, 16)), isEmpty);
    });
  });
}
