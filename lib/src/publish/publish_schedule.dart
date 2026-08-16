/// Turns a list of daily times into the moments a batch should go public.
///
/// Uploading a batch takes seconds; publishing it should not. Videos released
/// together compete with each other in the same feed, and a channel that
/// posts ten things at once looks automated to viewers as well as to YouTube.
/// These are the slots the day is divided into, and each approved video takes
/// the next one still ahead.
class PublishSchedule {
  const PublishSchedule(this.slots);

  /// Times of day, as minutes from midnight, in the operator's own timezone.
  final List<int> slots;

  /// Reads slots written as `HH:MM`.
  ///
  /// Anything unparseable is dropped rather than guessed at: a mistyped time
  /// that silently became midnight would publish a video at the worst
  /// possible hour and look like the schedule working.
  factory PublishSchedule.parse(List<String> times) {
    final minutes = <int>[];

    for (final raw in times) {
      final match = RegExp(r'^\s*(\d{1,2}):(\d{2})\s*$').firstMatch(raw);
      if (match == null) continue;

      final hour = int.parse(match.group(1)!);
      final minute = int.parse(match.group(2)!);
      if (hour > 23 || minute > 59) continue;

      minutes.add(hour * 60 + minute);
    }

    minutes.sort();
    return PublishSchedule(minutes);
  }

  bool get isEmpty => slots.isEmpty;

  /// The next [count] slots at or after [from], rolling into later days.
  ///
  /// A slot that has already passed today is skipped rather than scheduled in
  /// the past — YouTube rejects a publish time that has been and gone, and it
  /// would take the whole batch down with it.
  List<DateTime> nextSlots(int count, {required DateTime from}) {
    if (slots.isEmpty || count <= 0) return const [];

    final times = <DateTime>[];
    var day = DateTime(from.year, from.month, from.day);

    while (times.length < count) {
      for (final slot in slots) {
        if (times.length >= count) break;

        final at = day.add(Duration(minutes: slot));
        // A slot must be comfortably ahead: YouTube refuses a time in the
        // past, and an upload takes long enough that "now" becomes "just
        // then" while the batch is still going up.
        if (at.isAfter(from.add(const Duration(minutes: 15)))) {
          times.add(at);
        }
      }
      day = day.add(const Duration(days: 1));
    }

    return times;
  }
}
