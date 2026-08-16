import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

ScriptsConfig _scriptsConfig({
  int minScenes = 2,
  int maxScenes = 4,
  int minQueries = 2,
  int maxQueries = 5,
  double wordsPerSecond = 2.0,
  double tolerance = 1.2,
}) =>
    ScriptsConfig(
      minScenes: minScenes,
      maxScenes: maxScenes,
      minQueriesPerScene: minQueries,
      maxQueriesPerScene: maxQueries,
      wordsPerSecond: wordsPerSecond,
      durationTolerance: tolerance,
      callToAction: false,
      bannedOpeners: const ['hello everyone', 'did you know'],
    );

VideoConfig _videoConfig({int seconds = 25}) =>
    VideoConfig(durationSeconds: seconds, resolution: '1080x1920', fps: 30);

Scene _scene(
  int index,
  String text, {
  List<String>? queries,
  String description = 'a visual description',
}) =>
    Scene(
      index: index,
      text: text,
      description: description,
      footageType: 'wildlife',
      searchQueries: queries ?? const ['tiger jungle', 'tiger close up'],
    );

/// Two scenes, four words each: 8 words at 2 words/sec = 4 seconds.
Script _validScript() => Script(
      id: 1,
      ideaId: 1,
      title: 'Tigers',
      narration: 'Tigers cannot purr properly. They roar at rivals.',
      scenes: [
        _scene(0, 'Tigers cannot purr properly.'),
        _scene(1, 'They roar at rivals.'),
      ],
    ).withDerivedTimings(2.0);

ScriptValidator _validator({ScriptsConfig? scripts, VideoConfig? video}) =>
    ScriptValidator(
      scripts: scripts ?? _scriptsConfig(),
      video: video ?? _videoConfig(),
    );

void main() {
  group('the closing call to action', () {
    Script scriptEnding(String narration) => Script(
          id: 1,
          ideaId: 1,
          title: 'T',
          narration: narration,
          scenes: [
            Scene(
              index: 0,
              text: narration,
              description: 'a thing',
              footageType: 'stock',
              searchQueries: const ['a thing', 'another thing'],
            ),
          ],
        );

    ScriptValidator validatorWithCta({required bool enabled}) =>
        ScriptValidator(
          scripts: ScriptsConfig(
            minScenes: 1,
            maxScenes: 6,
            minQueriesPerScene: 2,
            maxQueriesPerScene: 5,
            wordsPerSecond: 2.0,
            durationTolerance: 1.2,
            bannedOpeners: const [],
            callToAction: enabled,
          ),
          video: VideoConfig(
            durationSeconds: 25,
            resolution: '1080x1920',
            fps: 30,
          ),
        );

    test('a narration ending in a question passes', () {
      final problems = validatorWithCta(enabled: true)
          .validate(scriptEnding('Coins have ridges. Which surprised you?'));

      expect(problems.where((p) => p.contains('asking')), isEmpty);
    });

    test('one that just stops is rejected', () {
      // This is the line the model drops first when it runs out of room, and
      // its absence is invisible until the video is watched.
      final problems = validatorWithCta(enabled: true)
          .validate(scriptEnding('Coins have ridges. That is all.'));

      expect(problems.any((p) => p.contains('asking')), isTrue);
    });

    test('nothing is required when the option is off', () {
      final problems = validatorWithCta(enabled: false)
          .validate(scriptEnding('Coins have ridges. That is all.'));

      expect(problems.where((p) => p.contains('asking')), isEmpty);
    });
  });

  test('accepts a well-formed script', () {
    expect(_validator().validate(_validScript()), isEmpty);
  });

  group('coverage', () {
    test('accepts scenes that differ only in whitespace', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'Tigers cannot purr properly.  They roar at rivals.',
        scenes: [
          _scene(0, 'Tigers cannot   purr properly.'),
          _scene(1, '  They roar at rivals.  '),
        ],
      ).withDerivedTimings(2.0);

      expect(_validator().validate(script), isEmpty);
    });

    test('rejects a paraphrased scene', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'Tigers cannot purr properly. They roar at rivals.',
        scenes: [
          _scene(0, 'Tigers are unable to purr.'),
          _scene(1, 'They roar at rivals.'),
        ],
      ).withDerivedTimings(2.0);

      expect(
        _validator().validate(script),
        contains(startsWith('scene text does not reconstruct the narration')),
      );
    });

    test('rejects a dropped sentence', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'Tigers cannot purr properly. They roar at rivals.',
        scenes: [
          _scene(0, 'Tigers cannot purr properly.'),
          _scene(1, 'Tigers cannot purr properly.'),
        ],
      ).withDerivedTimings(2.0);

      expect(_validator().validate(script), isNotEmpty);
    });
  });

  group('scene count', () {
    test('rejects too few scenes', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'Tigers cannot purr properly.',
        scenes: [_scene(0, 'Tigers cannot purr properly.')],
      ).withDerivedTimings(2.0);

      expect(
        _validator(scripts: _scriptsConfig(minScenes: 2)).validate(script),
        contains(startsWith('scene count')),
      );
    });

    test('rejects too many scenes', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'One. Two. Three.',
        scenes: [_scene(0, 'One.'), _scene(1, 'Two.'), _scene(2, 'Three.')],
      ).withDerivedTimings(2.0);

      expect(
        _validator(scripts: _scriptsConfig(minScenes: 1, maxScenes: 2))
            .validate(script),
        contains(startsWith('scene count')),
      );
    });
  });

  group('search queries', () {
    test('rejects a scene with too few queries', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'Tigers cannot purr properly. They roar at rivals.',
        scenes: [
          _scene(0, 'Tigers cannot purr properly.', queries: ['only one']),
          _scene(1, 'They roar at rivals.'),
        ],
      ).withDerivedTimings(2.0);

      expect(
        _validator().validate(script),
        contains(startsWith('scene 0 has 1 search quer')),
      );
    });

    test('rejects a query longer than eight words', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'Tigers cannot purr properly. They roar at rivals.',
        scenes: [
          _scene(0, 'Tigers cannot purr properly.', queries: [
            'one two three four five six seven eight nine',
            'tiger jungle',
          ]),
          _scene(1, 'They roar at rivals.'),
        ],
      ).withDerivedTimings(2.0);

      expect(
        _validator().validate(script),
        contains(startsWith('scene 0 has a search query longer than')),
      );
    });
  });

  group('duration', () {
    test('accepts a script exactly at the tolerance', () {
      // 8 words at 2 w/s = 4s; target 3s with tolerance 1.34 => limit 4.02s.
      final validator = _validator(
        scripts: _scriptsConfig(tolerance: 1.34),
        video: _videoConfig(seconds: 3),
      );
      expect(validator.validate(_validScript()), isEmpty);
    });

    test('rejects a script over the tolerance', () {
      // 4s estimate against a 3s target with tolerance 1.2 => limit 3.6s.
      final validator = _validator(video: _videoConfig(seconds: 3));
      expect(
        validator.validate(_validScript()),
        contains(startsWith('estimated duration')),
      );
    });
  });

  group('banned openers', () {
    test('rejects a banned opener regardless of case', () {
      final script = Script(
        id: 1,
        ideaId: 1,
        title: 'T',
        narration: 'Did you know tigers roar. They also swim.',
        scenes: [
          _scene(0, 'Did you know tigers roar.'),
          _scene(1, 'They also swim.'),
        ],
      ).withDerivedTimings(2.0);

      expect(
        _validator().validate(script),
        contains(startsWith('narration opens with the banned phrase')),
      );
    });
  });

  test('rejects a blank scene description', () {
    final script = Script(
      id: 1,
      ideaId: 1,
      title: 'T',
      narration: 'Tigers cannot purr properly. They roar at rivals.',
      scenes: [
        _scene(0, 'Tigers cannot purr properly.', description: '   '),
        _scene(1, 'They roar at rivals.'),
      ],
    ).withDerivedTimings(2.0);

    expect(
      _validator().validate(script),
      contains(startsWith('scene 0 has an empty description')),
    );
  });

  test('reports every problem at once, not just the first', () {
    final script = Script(
      id: 1,
      ideaId: 1,
      title: 'T',
      narration: 'Did you know tigers roar.',
      scenes: [_scene(0, 'Did you know tigers roar.', queries: ['x'])],
    ).withDerivedTimings(2.0);

    // banned opener + scene count + query count
    expect(_validator().validate(script).length, greaterThanOrEqualTo(3));
  });
}
