import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

Script _script(int id) => Script(
      id: id,
      ideaId: id,
      title: 'Script $id',
      narration: 'A line.',
      scenes: const [],
    );

ScenePlan _covered(int index) => ScenePlan(
      sceneIndex: index,
      clipKey: 'pexels:video:$index',
      clipUrl: 'https://example.com/$index.mp4',
      slug: 'a clip',
      score: 0.8,
    );

ScriptPlan _plan(int id, {int weak = 0, int scenes = 4}) => ScriptPlan(
      scriptId: id,
      scenes: [
        for (var i = 0; i < scenes; i++)
          i < weak ? ScenePlan.missing(i) : _covered(i),
      ],
    );

List<RenderDecision> queue(
  List<Script> scripts, {
  FootagePlan plan = const FootagePlan([]),
  Set<int> rendered = const {},
  int maxWeakScenes = 1,
  bool force = false,
}) =>
    BatchDecisions.renderQueue(
      scripts: scripts,
      plan: plan,
      maxWeakScenes: maxWeakScenes,
      force: force,
      existingVideo: (s) => rendered.contains(s.id) ? '/tmp/${s.id}.mp4' : null,
    );

void main() {
  group('what to render', () {
    test('a script with no plan and no file is rendered', () {
      // No plan means the footage check was never run, which is not a reason
      // to refuse: the render searches for itself.
      final decisions = queue([_script(1)]);

      expect(decisions.single.render, isTrue);
    });

    test('a finished video is never rendered over', () {
      // The destructive case. Footage is chosen afresh, so what comes back is
      // a different video, and anything already approved for upload is gone.
      final decisions = queue([_script(1)], rendered: {1});

      expect(decisions.single.render, isFalse);
      expect(decisions.single.reason, contains('already rendered'));
    });

    test('--force renders over it deliberately', () {
      final decisions = queue([_script(1)], rendered: {1}, force: true);

      expect(decisions.single.render, isTrue);
    });

    test('a script that cannot be illustrated is skipped, with the scenes '
        'named', () {
      final decisions = queue(
        [_script(1)],
        plan: FootagePlan([_plan(1, weak: 3)]),
      );

      expect(decisions.single.render, isFalse);
      expect(decisions.single.reason, contains('no matching footage'));
      expect(decisions.single.reason, contains('0, 1, 2'));
    });

    test('a script within the weak-scene tolerance is rendered', () {
      final decisions = queue(
        [_script(1)],
        plan: FootagePlan([_plan(1, weak: 1)]),
      );

      expect(decisions.single.render, isTrue);
    });

    test('an existing file wins over a weak plan', () {
      // Both say no, and the reason shown should be the one that matters:
      // the video exists, so nothing is being lost by not rendering.
      final decisions = queue(
        [_script(1)],
        plan: FootagePlan([_plan(1, weak: 3)]),
        rendered: {1},
      );

      expect(decisions.single.reason, 'already rendered');
    });

    test('each script is judged on its own', () {
      final decisions = queue(
        [_script(1), _script(2), _script(3)],
        plan: FootagePlan([_plan(2, weak: 3)]),
        rendered: {3},
      );

      expect(decisions.map((d) => d.render), [true, false, false]);
    });
  });

  group('what belongs to a batch', () {
    test('the footage plan moves with it', () {
      // Left behind, an old plan decides whether a new script can be shown —
      // script ids restart at 1 in every batch.
      expect(BatchDecisions.batchStateFiles, contains('footage_plan.json'));
    });

    test('so do the approvals and the publish log', () {
      // The two that actually bit: metadata resumed as already written, and a
      // brand-new video was marked as already uploaded and skipped.
      expect(BatchDecisions.batchMetadataFiles, contains('approvals.json'));
      expect(BatchDecisions.batchMetadataFiles, contains('published.json'));
    });
  });

  group('merging a retry into a plan', () {
    test('a retried script replaces its old entry', () {
      final merged = BatchDecisions.mergePlans(
        previous: FootagePlan([_plan(1, weak: 3)]),
        fresh: [_plan(1)],
      );

      expect(merged.scripts, hasLength(1));
      expect(merged.forScript(1)!.weakScenes, isEmpty);
    });

    test('scripts left alone survive untouched', () {
      final merged = BatchDecisions.mergePlans(
        previous: FootagePlan([_plan(1), _plan(2, weak: 3), _plan(3)]),
        fresh: [_plan(2)],
      );

      expect(merged.scripts.map((p) => p.scriptId), [1, 2, 3]);
      expect(merged.scripts.every((p) => p.weakScenes.isEmpty), isTrue);
    });

    test('a first run with nothing before it keeps only the fresh plans', () {
      final merged = BatchDecisions.mergePlans(
        previous: const FootagePlan([]),
        fresh: [_plan(1), _plan(2)],
      );

      expect(merged.scripts, hasLength(2));
    });

    test('the result stays in script order', () {
      final merged = BatchDecisions.mergePlans(
        previous: FootagePlan([_plan(3), _plan(1)]),
        fresh: [_plan(2)],
      );

      expect(merged.scripts.map((p) => p.scriptId), [1, 2, 3]);
    });
  });
}
