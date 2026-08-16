/// A narrated short-form script, already segmented into visual scenes.
///
/// Scene boundaries are expressed as fragments of [narration], never as
/// timestamps: the model cannot know how fast the eventual voice will read
/// the text. Seconds are derived locally and are estimates only — stage 5
/// replaces them with durations measured from the real audio.
class Script {
  Script({
    required this.id,
    required this.ideaId,
    required this.title,
    required this.narration,
    required this.scenes,
    this.estimatedSeconds = 0,
    this.concerns = const [],
  });

  final int id;
  final int ideaId;
  final String title;
  final String narration;
  final List<Scene> scenes;
  final double estimatedSeconds;

  /// Claims the fact checker would not confirm, carried through to review.
  ///
  /// A contradicted claim gets one rewrite; whatever survives that lands here,
  /// so the person approving the video is told what to listen for rather than
  /// having to catch it cold.
  final List<String> concerns;

  /// The first sentence of the narration — the part that has to earn the
  /// viewer's attention.
  String get hook => hookFrom(narration);

  static String hookFrom(String narration) {
    final trimmed = narration.trim();
    if (trimmed.isEmpty) return '';

    final match = RegExp(r'[.!?]').firstMatch(trimmed);
    if (match == null) return trimmed;
    return trimmed.substring(0, match.end).trim();
  }

  static int wordCount(String text) =>
      text.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;

  /// Recomputes every scene's start/end and the total, from word counts.
  Script withDerivedTimings(double wordsPerSecond) {
    var cursor = 0.0;
    final timed = <Scene>[];

    for (final scene in scenes) {
      final duration = wordCount(scene.text) / wordsPerSecond;
      timed.add(scene.copyWith(
        estimatedStart: cursor,
        estimatedEnd: cursor + duration,
      ));
      cursor += duration;
    }

    return Script(
      id: id,
      ideaId: ideaId,
      title: title,
      narration: narration,
      scenes: timed,
      estimatedSeconds: cursor,
      concerns: concerns,
    );
  }

  Script copyWith({int? id, List<String>? concerns}) => Script(
        id: id ?? this.id,
        ideaId: ideaId,
        title: title,
        narration: narration,
        scenes: scenes,
        estimatedSeconds: estimatedSeconds,
        concerns: concerns ?? this.concerns,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'idea_id': ideaId,
        'title': title,
        'hook': hook,
        'narration': narration,
        'estimated_seconds': double.parse(estimatedSeconds.toStringAsFixed(2)),
        'scenes': scenes.map((scene) => scene.toJson()).toList(),
        if (concerns.isNotEmpty) 'concerns': concerns,
      };

  static Script fromJson(Map<String, dynamic> json) {
    final rawScenes = json['scenes'];
    return Script(
      id: (json['id'] as num?)?.toInt() ?? 0,
      ideaId: (json['idea_id'] as num?)?.toInt() ?? 0,
      title: json['title']?.toString() ?? '',
      narration: json['narration']?.toString() ?? '',
      estimatedSeconds: (json['estimated_seconds'] as num?)?.toDouble() ?? 0,
      concerns: (json['concerns'] as List?)
              ?.map((c) => c.toString())
              .where((c) => c.isNotEmpty)
              .toList() ??
          const [],
      scenes: rawScenes is List
          ? rawScenes
              .whereType<Map<String, dynamic>>()
              .map(Scene.fromJson)
              .toList()
          : const [],
    );
  }
}

/// One visual beat of a script: the words spoken over it, what to show, and
/// how to search stock libraries for it.
class Scene {
  Scene({
    required this.index,
    required this.text,
    required this.description,
    required this.footageType,
    required this.searchQueries,
    this.estimatedStart = 0,
    this.estimatedEnd = 0,
  });

  final int index;

  /// An exact fragment of the parent script's narration.
  final String text;

  final String description;
  final String footageType;
  final List<String> searchQueries;

  /// Derived from word counts; overwritten once real audio exists.
  final double estimatedStart;
  final double estimatedEnd;

  /// Kept in sync with the enum in the response schema.
  static const footageTypes = [
    'wildlife',
    'landscape',
    'macro',
    'abstract',
    'people',
    'other',
  ];

  static Scene? tryParse(Object? node, {required int index}) {
    if (node is! Map) return null;

    final text = node['text']?.toString().trim() ?? '';
    if (text.isEmpty) return null;

    final rawQueries = node['search_queries'];
    final queries = rawQueries is List
        ? rawQueries
            .map((query) => query.toString().trim())
            .where((query) => query.isNotEmpty)
            .toList()
        : <String>[];

    final rawType = node['footage_type']?.toString().trim().toLowerCase() ?? '';

    return Scene(
      index: index,
      text: text,
      description: node['description']?.toString().trim() ?? '',
      footageType: footageTypes.contains(rawType) ? rawType : 'other',
      searchQueries: queries,
    );
  }

  Scene copyWith({
    double? estimatedStart,
    double? estimatedEnd,
    List<String>? searchQueries,
  }) =>
      Scene(
        index: index,
        text: text,
        description: description,
        footageType: footageType,
        searchQueries: searchQueries ?? this.searchQueries,
        estimatedStart: estimatedStart ?? this.estimatedStart,
        estimatedEnd: estimatedEnd ?? this.estimatedEnd,
      );

  Map<String, dynamic> toJson() => {
        'index': index,
        'text': text,
        'description': description,
        'footage_type': footageType,
        'search_queries': searchQueries,
        'estimated_start': double.parse(estimatedStart.toStringAsFixed(2)),
        'estimated_end': double.parse(estimatedEnd.toStringAsFixed(2)),
      };

  static Scene fromJson(Map<String, dynamic> json) => Scene(
        index: (json['index'] as num?)?.toInt() ?? 0,
        text: json['text']?.toString() ?? '',
        description: json['description']?.toString() ?? '',
        footageType: json['footage_type']?.toString() ?? 'other',
        searchQueries: (json['search_queries'] as List?)
                ?.map((query) => query.toString())
                .toList() ??
            const [],
        estimatedStart: (json['estimated_start'] as num?)?.toDouble() ?? 0,
        estimatedEnd: (json['estimated_end'] as num?)?.toDouble() ?? 0,
      );
}
