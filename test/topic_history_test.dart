import 'dart:io';

import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

TopicRun _run(String topic, List<String> titles, {DateTime? at}) => TopicRun(
      topic: topic,
      at: at ?? DateTime.now(),
      titles: titles,
    );

void main() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('sf_topics');
    path = '${dir.path}/topic_history.json';
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('a first run has nothing to avoid', () {
    expect(TopicHistory.load(path).isEmpty, isTrue);
    expect(TopicHistory.load(path).recentTitles(), isEmpty);
  });

  test('remembers what earlier batches covered', () {
    const TopicHistory([])
        .withRun(_run('Food origins', ['Baby carrots', 'Banana candy']))
        .withRun(_run('Everyday objects', ['Plane windows']))
        .save(path);

    final loaded = TopicHistory.load(path);
    expect(loaded.runs, hasLength(2));
    expect(loaded.recentTitles(), contains('Plane windows'));
    expect(loaded.recentTitles(), contains('Baby carrots'));
  });

  test('newest titles come first, because those are the freshest repeats', () {
    const TopicHistory([])
        .withRun(_run('Old', ['oldest']))
        .withRun(_run('New', ['newest']))
        .save(path);

    expect(TopicHistory.load(path).recentTitles().first, 'newest');
  });

  test('the avoid list is capped so it cannot crowd out the instructions', () {
    final many = List.generate(200, (i) => 'title $i');
    const TopicHistory([]).withRun(_run('Big', many)).save(path);

    expect(TopicHistory.load(path).recentTitles(limit: 40), hasLength(40));
  });

  group('recognising a repeated topic', () {
    final history =
        const TopicHistory([]).withRun(_run('Food origins', ['a']));

    test('spots the same topic', () {
      expect(history.covers('Food origins'), isTrue);
    });

    test('is not fooled by case or stray whitespace', () {
      expect(history.covers('  food ORIGINS '), isTrue);
    });

    test('does not flag a genuinely different topic', () {
      expect(history.covers('Everyday objects'), isFalse);
    });
  });

  group('a damaged history must not stop a run', () {
    test('missing file', () {
      expect(TopicHistory.load('${dir.path}/nope.json').isEmpty, isTrue);
    });

    test('corrupt file', () {
      File(path).writeAsStringSync('not json');
      expect(TopicHistory.load(path).isEmpty, isTrue);
    });

    test('a run with no titles', () {
      const TopicHistory([]).withRun(_run('Empty', [])).save(path);
      expect(TopicHistory.load(path).recentTitles(), isEmpty);
      expect(TopicHistory.load(path).covers('Empty'), isTrue);
    });
  });
}
