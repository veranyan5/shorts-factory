import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

Scene _scene(int index, String text) => Scene(
      index: index,
      text: text,
      description: 'description $index',
      footageType: 'wildlife',
      searchQueries: ['query a', 'query b'],
    );

void main() {
  group('Script.hookFrom', () {
    test('takes the first sentence', () {
      expect(
        Script.hookFrom('Tigers cannot purr. They roar instead.'),
        'Tigers cannot purr.',
      );
    });

    test('handles question and exclamation marks', () {
      expect(Script.hookFrom('Why not? Because of the bone.'), 'Why not?');
      expect(Script.hookFrom('Look at this! Now closer.'), 'Look at this!');
    });

    test('returns the whole text when there is no terminator', () {
      expect(Script.hookFrom('One single clause'), 'One single clause');
    });

    test('returns an empty string for blank narration', () {
      expect(Script.hookFrom('   '), '');
    });
  });

  group('Script.wordCount', () {
    test('counts whitespace-separated words', () {
      expect(Script.wordCount('one two three'), 3);
    });

    test('ignores repeated and surrounding whitespace', () {
      expect(Script.wordCount('  one   two \n three  '), 3);
    });

    test('is zero for blank text', () {
      expect(Script.wordCount('   '), 0);
    });
  });

  group('withDerivedTimings', () {
    test('produces contiguous scene timings summing to the total', () {
      final script = Script(
        id: 1,
        ideaId: 7,
        title: 'T',
        narration: 'aa bb cc dd. ee ff gg hh.',
        scenes: [_scene(0, 'aa bb cc dd.'), _scene(1, 'ee ff gg hh.')],
      ).withDerivedTimings(2.0);

      // 4 words at 2 words/second = 2 seconds per scene.
      expect(script.scenes[0].estimatedStart, closeTo(0.0, 0.001));
      expect(script.scenes[0].estimatedEnd, closeTo(2.0, 0.001));
      expect(script.scenes[1].estimatedStart, closeTo(2.0, 0.001));
      expect(script.scenes[1].estimatedEnd, closeTo(4.0, 0.001));
      expect(script.estimatedSeconds, closeTo(4.0, 0.001));
    });
  });

  group('Scene.tryParse', () {
    test('parses a well-formed scene', () {
      final scene = Scene.tryParse({
        'text': 'Tigers cannot purr.',
        'description': 'close-up of a tiger',
        'footage_type': 'wildlife',
        'search_queries': ['tiger close up', 'tiger jungle'],
      }, index: 0);

      expect(scene, isNotNull);
      expect(scene!.searchQueries.length, 2);
      expect(scene.footageType, 'wildlife');
    });

    test('returns null when text is missing', () {
      expect(Scene.tryParse({'description': 'x'}, index: 0), isNull);
      expect(Scene.tryParse('not an object', index: 0), isNull);
    });

    test('drops blank queries and trims the rest', () {
      final scene = Scene.tryParse({
        'text': 'a',
        'description': 'b',
        'footage_type': 'other',
        'search_queries': ['  tiger  ', '', '   '],
      }, index: 0);

      expect(scene!.searchQueries, ['tiger']);
    });

    test('falls back to "other" for an unknown footage type', () {
      final scene = Scene.tryParse({
        'text': 'a',
        'description': 'b',
        'footage_type': 'cinematic-drone-shot',
        'search_queries': ['x'],
      }, index: 0);

      expect(scene!.footageType, 'other');
    });
  });

  test('Script survives a JSON round trip', () {
    final original = Script(
      id: 3,
      ideaId: 9,
      title: 'Tigers',
      narration: 'aa bb. cc dd.',
      scenes: [_scene(0, 'aa bb.'), _scene(1, 'cc dd.')],
    ).withDerivedTimings(2.6);

    final restored = Script.fromJson(original.toJson());

    expect(restored.id, original.id);
    expect(restored.ideaId, original.ideaId);
    expect(restored.narration, original.narration);
    expect(restored.hook, original.hook);
    expect(restored.estimatedSeconds, closeTo(original.estimatedSeconds, 0.01));
    expect(restored.scenes.length, 2);
    expect(restored.scenes[1].searchQueries, original.scenes[1].searchQueries);
    expect(restored.scenes[1].estimatedEnd,
        closeTo(original.scenes[1].estimatedEnd, 0.01));
  });
}
