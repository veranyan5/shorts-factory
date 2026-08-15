import 'dart:convert';
import 'dart:io';

/// What was found for one scene, decided before anything is rendered.
class ScenePlan {
  ScenePlan({
    required this.sceneIndex,
    required this.clipKey,
    required this.clipUrl,
    required this.slug,
    required this.score,
  });

  /// Nothing usable was found for this scene.
  ScenePlan.missing(this.sceneIndex)
      : clipKey = '',
        clipUrl = '',
        slug = '',
        score = 0;

  final int sceneIndex;

  /// Provider and id together, e.g. `pexels:12345`.
  final String clipKey;

  /// Direct link to the file, so rendering downloads what was chosen here
  /// rather than searching again and possibly landing on something else.
  final String clipUrl;

  /// What the footage shows, as the provider describes it.
  final String slug;

  /// Relevance of the clip to the scene's query. Zero means nothing in the
  /// description overlapped the query at all.
  final double score;

  bool get hasClip => clipUrl.isNotEmpty;

  /// A scene that will show either nothing or something unrelated.
  ///
  /// Both cases are worth knowing before spending minutes on a render: the
  /// first is a black screen, the second is footage that illustrates nothing.
  bool get isWeak => !hasClip || score <= 0;

  Map<String, dynamic> toJson() => {
        'scene_index': sceneIndex,
        'clip_key': clipKey,
        'clip_url': clipUrl,
        'slug': slug,
        'score': double.parse(score.toStringAsFixed(3)),
      };

  static ScenePlan fromJson(Map<String, dynamic> json) => ScenePlan(
        sceneIndex: (json['scene_index'] as num?)?.toInt() ?? 0,
        clipKey: json['clip_key']?.toString() ?? '',
        clipUrl: json['clip_url']?.toString() ?? '',
        slug: json['slug']?.toString() ?? '',
        score: (json['score'] as num?)?.toDouble() ?? 0,
      );
}

/// Every scene of one script, and whether it can be shown.
class ScriptPlan {
  ScriptPlan({required this.scriptId, required this.scenes});

  final int scriptId;
  final List<ScenePlan> scenes;

  /// Scenes that would show nothing, or something unrelated.
  List<int> get weakScenes =>
      scenes.where((s) => s.isWeak).map((s) => s.sceneIndex).toList();

  /// Whether this script is worth the minutes a render costs.
  ///
  /// An empty plan is never renderable: nothing was checked, so nothing is
  /// known, and treating that as a pass would let an unchecked script through
  /// as though it had been cleared.
  bool isRenderable({required int maxWeakScenes}) =>
      scenes.isNotEmpty && weakScenes.length <= maxWeakScenes;

  Map<String, dynamic> toJson() => {
        'script_id': scriptId,
        'weak_scenes': weakScenes,
        'scenes': scenes.map((s) => s.toJson()).toList(),
      };

  static ScriptPlan fromJson(Map<String, dynamic> json) => ScriptPlan(
        scriptId: (json['script_id'] as num?)?.toInt() ?? 0,
        scenes: (json['scenes'] as List?)
                ?.whereType<Map<String, dynamic>>()
                .map(ScenePlan.fromJson)
                .toList() ??
            const [],
      );
}

/// The footage decided for a whole batch, before any of it is rendered.
///
/// Searching is done once, here, and the result is handed to the renderer.
/// Doing it twice would double the API calls and could pick a different clip
/// the second time, so what was judged would not be what gets shown.
class FootagePlan {
  const FootagePlan(this.scripts);

  final List<ScriptPlan> scripts;

  ScriptPlan? forScript(int scriptId) {
    for (final plan in scripts) {
      if (plan.scriptId == scriptId) return plan;
    }
    return null;
  }

  static FootagePlan load(String path) {
    final file = File(path);
    if (!file.existsSync()) return const FootagePlan([]);
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return const FootagePlan([]);
      final list = decoded['scripts'];
      if (list is! List) return const FootagePlan([]);
      return FootagePlan(
        list
            .whereType<Map<String, dynamic>>()
            .map(ScriptPlan.fromJson)
            .toList(),
      );
    } on FormatException {
      return const FootagePlan([]);
    }
  }

  void save(String path) {
    final file = File(path);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
      'checked_at': DateTime.now().toIso8601String(),
      'count': scripts.length,
      'scripts': scripts.map((s) => s.toJson()).toList(),
    }));
  }
}
