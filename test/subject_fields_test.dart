import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

TopicHistory _history(List<String> topics) => TopicHistory([
      for (final topic in topics)
        TopicRun(topic: topic, at: DateTime(2026), titles: const []),
    ]);

void main() {
  test('a fresh history takes the first fields in the pool', () {
    final picked = SubjectFields.pick(count: 3, history: const TopicHistory([]));

    expect(picked, SubjectFields.pool.take(3));
  });

  test('the fields are all different', () {
    final picked = SubjectFields.pick(count: 10, history: const TopicHistory([]));

    expect(picked.toSet(), hasLength(10));
  });

  test('asking for more fields than exist returns what there is', () {
    final picked = SubjectFields.pick(
      count: SubjectFields.pool.length + 5,
      history: const TopicHistory([]),
    );

    expect(picked, hasLength(SubjectFields.pool.length));
  });

  group('rotation', () {
    test('yesterday\'s fields are not today\'s', () {
      final yesterday =
          SubjectFields.pick(count: 10, history: const TopicHistory([]));
      final today = SubjectFields.pick(
        count: 10,
        history: _history([SubjectFields.label(yesterday)]),
      );

      expect(today.toSet().intersection(yesterday.toSet()), isEmpty);
    });

    test('the pool is walked through before anything comes back', () {
      // Otherwise "rotation" would mean the same eager fields every run and
      // the rest of the pool would never be reached.
      final seen = <String>{};
      var history = const TopicHistory([]);

      final runs = (SubjectFields.pool.length / 10).floor();
      for (var run = 0; run < runs; run++) {
        final picked = SubjectFields.pick(count: 10, history: history);
        expect(picked.toSet().intersection(seen), isEmpty,
            reason: 'run $run repeated a field the pool had not exhausted');
        seen.addAll(picked);
        history = history.withRun(TopicRun(
          topic: SubjectFields.label(picked),
          at: DateTime(2026),
          titles: const [],
        ));
      }

      expect(seen, hasLength(runs * 10));
    });

    test('the field used longest ago comes back first', () {
      final first = SubjectFields.pick(count: 5, history: const TopicHistory([]));
      final second = SubjectFields.pick(
        count: 5,
        history: _history([SubjectFields.label(first)]),
      );

      // Everything else has never been used, so the two spent sets sit at the
      // back — and the older of them sits behind the newer.
      final exhausted = _history([
        for (final field in SubjectFields.pool) SubjectFields.label([field]),
      ]);
      final afterAll = SubjectFields.pick(count: 2, history: exhausted);

      expect(second.toSet().intersection(first.toSet()), isEmpty);
      expect(afterAll.first, SubjectFields.pool.first,
          reason: 'the field used longest ago is the first to come back');
    });
  });

  group('the topic line', () {
    test('reads back as the fields it was written from', () {
      final fields = SubjectFields.pick(count: 4, history: const TopicHistory([]));

      expect(SubjectFields.parse(SubjectFields.label(fields)).toSet(),
          fields.toSet());
    });

    test('survives fields that contain commas of their own', () {
      // Several entries are written as lists — "locks, keys and safes" — so a
      // label joined and split on commas would come back as fragments.
      final commas = SubjectFields.pool.where((f) => f.contains(',')).toList();
      expect(commas, isNotEmpty, reason: 'the case this guards against');

      expect(SubjectFields.parse(SubjectFields.label(commas)).toSet(),
          commas.toSet());
    });

    test('an ordinary subject parses to no fields at all', () {
      // A batch written on one subject must not be mistaken for a spread one.
      expect(SubjectFields.parse('Why English words mean what they do'),
          isEmpty);
    });
  });

  test('no field is a substring of another', () {
    // The topic line is read back by looking for each field inside it, so one
    // field hiding in another would be reported for a batch that never
    // covered it.
    for (final field in SubjectFields.pool) {
      final hiding = SubjectFields.pool
          .where((other) => other != field && other.contains(field))
          .toList();
      expect(hiding, isEmpty, reason: '"$field" hides inside $hiding');
    }
  });
}
