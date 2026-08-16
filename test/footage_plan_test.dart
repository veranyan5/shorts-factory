import 'dart:io';

import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

ScenePlan _scene(int index, {double score = 0.8, String? url}) => ScenePlan(
      sceneIndex: index,
      clipKey: 'pexels:$index',
      clipUrl: url ?? 'https://example.com/$index.mp4',
      slug: 'a-clip-about-$index',
      score: score,
    );

ScenePlan _missing(int index) => ScenePlan.missing(index);

void main() {
  group('judging whether a script can be shown', () {
    test('every scene covered is a script worth rendering', () {
      final plan = ScriptPlan(scriptId: 1, scenes: [_scene(0), _scene(1)]);

      expect(plan.weakScenes, isEmpty);
      expect(plan.isRenderable(maxWeakScenes: 0), isTrue);
    });

    test('a scene with no clip at all is weak', () {
      final plan = ScriptPlan(scriptId: 1, scenes: [_scene(0), _missing(1)]);

      expect(plan.weakScenes, [1]);
      expect(plan.isRenderable(maxWeakScenes: 0), isFalse);
    });

    test('a clip that matched no word of the query is weak too', () {
      // A zero score means nothing in the footage description overlapped the
      // query. Something will be shown, but it illustrates nothing.
      final plan = ScriptPlan(scriptId: 1, scenes: [_scene(0, score: 0)]);

      expect(plan.weakScenes, [0]);
    });

    test('a tolerance lets a mostly-covered script through', () {
      final plan = ScriptPlan(
        scriptId: 1,
        scenes: [_scene(0), _missing(1), _scene(2), _scene(3)],
      );

      expect(plan.isRenderable(maxWeakScenes: 1), isTrue);
      expect(plan.isRenderable(maxWeakScenes: 0), isFalse);
    });

    test('a plan with no scenes is not renderable', () {
      // Nothing was checked, so nothing is known. Treating that as a pass
      // would let an unchecked script through as if it had been cleared.
      final plan = ScriptPlan(scriptId: 1, scenes: const []);

      expect(plan.isRenderable(maxWeakScenes: 5), isFalse);
    });

    test('says which scenes are the problem, not just how many', () {
      final plan = ScriptPlan(
        scriptId: 1,
        scenes: [_scene(0), _missing(1), _scene(2, score: 0)],
      );

      expect(plan.weakScenes, [1, 2]);
    });
  });

  group('retrying only what failed', () {
    // A failed search is not always a statement about the footage: a library
    // that has spent its hourly allowance returns nothing for everything, and
    // every scene it was asked about looks unillustratable.
    ScriptPlan good(int id) => ScriptPlan(scriptId: id, scenes: [_scene(0)]);
    ScriptPlan bad(int id) =>
        ScriptPlan(scriptId: id, scenes: [_missing(0), _missing(1)]);

    test('a fresh result replaces the old one for that script', () {
      const previous = FootagePlan([]);
      final merged = <ScriptPlan>[
        for (final plan in previous.scripts)
          if (![good(2)].any((f) => f.scriptId == plan.scriptId)) plan,
        good(2),
      ];

      expect(merged.single.scriptId, 2);
      expect(merged.single.isRenderable(maxWeakScenes: 0), isTrue);
    });

    test('scripts left alone survive the merge', () {
      // Re-picking clips for scripts that already passed would spend requests
      // to change videos that were fine.
      final previous = FootagePlan([good(1), bad(2), good(3)]);
      final fresh = [good(2)];

      final merged = <ScriptPlan>[
        for (final plan in previous.scripts)
          if (!fresh.any((f) => f.scriptId == plan.scriptId)) plan,
        ...fresh,
      ]..sort((a, b) => a.scriptId.compareTo(b.scriptId));

      expect(merged.map((p) => p.scriptId), [1, 2, 3]);
      expect(
        merged.every((p) => p.isRenderable(maxWeakScenes: 0)),
        isTrue,
        reason: 'the retried script improved and the others were untouched',
      );
    });
  });

  group('the plan on disk', () {
    late Directory dir;
    late String path;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('sf_plan');
      path = '${dir.path}/footage_plan.json';
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('survives a round trip', () {
      FootagePlan([
        ScriptPlan(scriptId: 2, scenes: [_scene(0), _missing(1)]),
      ]).save(path);

      final loaded = FootagePlan.load(path);
      expect(loaded.forScript(2)!.scenes, hasLength(2));
      expect(loaded.forScript(2)!.scenes[1].clipUrl, isEmpty);
      expect(loaded.forScript(2)!.weakScenes, [1]);
    });

    test('keeps the chosen clip, so rendering need not search again', () {
      // The whole point of checking ahead is that the work is not repeated:
      // searching twice would double the API calls and could even pick a
      // different clip the second time.
      FootagePlan([
        ScriptPlan(scriptId: 1, scenes: [_scene(0, url: 'https://a/b.mp4')]),
      ]).save(path);

      final scene = FootagePlan.load(path).forScript(1)!.scenes.single;
      expect(scene.clipUrl, 'https://a/b.mp4');
      expect(scene.clipKey, 'pexels:0');
    });

    test('a missing file means nothing has been checked', () {
      expect(FootagePlan.load('${dir.path}/none.json').scripts, isEmpty);
      expect(FootagePlan.load('${dir.path}/none.json').forScript(1), isNull);
    });

    test('a corrupt file does not take the run down', () {
      File(path).writeAsStringSync('not json');
      expect(FootagePlan.load(path).scripts, isEmpty);
    });
  });
}
