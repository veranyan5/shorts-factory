import '../footage/footage_plan.dart';
import '../models/script.dart';

/// One script's fate at render time, and why.
class RenderDecision {
  const RenderDecision({
    required this.script,
    required this.render,
    required this.reason,
  });

  final Script script;
  final bool render;

  /// Empty when it is being rendered. Otherwise says what stopped it, in
  /// words that belong on screen.
  final String reason;
}

/// What a run decides before it does anything.
///
/// These are the decisions, separated from the machinery that carries them
/// out. Every one of them was once a few lines inside a 1600-line command
/// handler, and that is where the batch's worst failures came from: a plan
/// left over from a previous batch deciding whether a new script could be
/// shown, a finished video re-rendered into a different one, metadata written
/// against numbers that had moved. None of those were hard problems. They
/// were untested ones.
abstract final class BatchDecisions {
  /// Which scripts a render should actually produce.
  ///
  /// [existingVideo] answers whether a script already has a rendered file.
  static List<RenderDecision> renderQueue({
    required List<Script> scripts,
    required FootagePlan plan,
    required int maxWeakScenes,
    required String? Function(Script script) existingVideo,
    bool force = false,
  }) {
    return [
      for (final script in scripts)
        _decideOne(
          script: script,
          plan: plan.forScript(script.id),
          maxWeakScenes: maxWeakScenes,
          existing: existingVideo(script),
          force: force,
        ),
    ];
  }

  static RenderDecision _decideOne({
    required Script script,
    required ScriptPlan? plan,
    required int maxWeakScenes,
    required String? existing,
    required bool force,
  }) {
    // Checked before anything else, because rendering over a finished file is
    // the only decision here that destroys work: footage is chosen afresh, so
    // what comes back is a different video, and anything already approved for
    // upload is gone.
    if (existing != null && !force) {
      return RenderDecision(
        script: script,
        render: false,
        reason: 'already rendered',
      );
    }

    if (plan != null && !plan.isRenderable(maxWeakScenes: maxWeakScenes)) {
      final weak = plan.weakScenes;
      return RenderDecision(
        script: script,
        render: false,
        reason: '${weak.length} scene(s) have no matching footage '
            '(${weak.join(", ")})',
      );
    }

    return RenderDecision(script: script, render: true, reason: '');
  }

  /// Files that belong to a batch and must move with it when it is archived.
  ///
  /// Script ids restart at 1 in every batch, so anything left behind is read
  /// as belonging to the next one: metadata resumes as already written, a new
  /// video is marked as already uploaded, an old footage plan decides whether
  /// a new script can be shown.
  static const batchMetadataFiles = [
    'scripts.json',
    'youtube.json',
    'approvals.json',
    'published.json',
    'ideas_selected.json',
  ];

  static const batchStateFiles = [
    'ideas_raw.json',
    'scripts.json',
    'footage_plan.json',
  ];

  /// Merges freshly searched scripts into a plan, keeping the rest.
  ///
  /// A retry searches only for what failed; re-picking clips for scripts that
  /// already passed would spend requests to change videos that were fine.
  static FootagePlan mergePlans({
    required FootagePlan previous,
    required List<ScriptPlan> fresh,
  }) {
    final replaced = fresh.map((p) => p.scriptId).toSet();

    return FootagePlan([
      for (final plan in previous.scripts)
        if (!replaced.contains(plan.scriptId)) plan,
      ...fresh,
    ]..sort((a, b) => a.scriptId.compareTo(b.scriptId)));
  }
}
