/// A single content idea, as produced by the LLM and scored locally.
///
/// `id` is assigned by us after all batches are merged — the model never sees
/// it, otherwise every batch would restart numbering at 1.
class Idea {
  Idea({
    required this.id,
    required this.title,
    required this.hook,
    required this.concept,
    required this.viralScore,
    required this.curiosityScore,
    required this.shareabilityScore,
    required this.visualPotential,
    this.field = '',
    this.finalScore = 0,
  });

  final int id;
  final String title;
  final String hook;
  final String concept;
  final int viralScore;
  final int curiosityScore;
  final int shareabilityScore;
  final int visualPotential;

  /// The wider field this idea belongs to — "animals", "bridges and tunnels".
  ///
  /// Empty when the batch was written on a single subject. When a batch is
  /// spread across fields it is what keeps two videos from being about the
  /// same corner of the world, and it becomes the subject line the script is
  /// written against.
  final String field;

  /// Weighted composite computed by IdeaSelector. 0 until scored.
  final double finalScore;

  /// Parses one item from a model response. Returns `null` for entries that
  /// are unusable, so one malformed idea can't fail a whole batch.
  static Idea? tryParse(Object? node, {required int id, String field = ''}) {
    if (node is! Map) return null;

    final title = _text(node['title']);
    final hook = _text(node['hook']);
    final concept = _text(node['concept']);
    if (title.isEmpty || hook.isEmpty) return null;

    return Idea(
      id: id,
      title: title,
      hook: hook,
      concept: concept,
      viralScore: _score(node['estimated_viral_score']),
      curiosityScore: _score(node['curiosity_score']),
      shareabilityScore: _score(node['shareability_score']),
      visualPotential: _score(node['visual_potential']),
      // The model's own answer when it was given a list to choose from,
      // falling back to the field the caller asked the batch to cover.
      field: _text(node['field']).isEmpty ? field : _text(node['field']),
    );
  }

  Idea copyWith({int? id, double? finalScore, String? field}) => Idea(
        id: id ?? this.id,
        title: title,
        hook: hook,
        concept: concept,
        viralScore: viralScore,
        curiosityScore: curiosityScore,
        shareabilityScore: shareabilityScore,
        visualPotential: visualPotential,
        field: field ?? this.field,
        finalScore: finalScore ?? this.finalScore,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'hook': hook,
        'concept': concept,
        'estimated_viral_score': viralScore,
        'curiosity_score': curiosityScore,
        'shareability_score': shareabilityScore,
        'visual_potential': visualPotential,
        if (field.isNotEmpty) 'field': field,
        'final_score': double.parse(finalScore.toStringAsFixed(2)),
      };

  static Idea fromJson(Map<String, dynamic> json) => Idea(
        id: _score(json['id']),
        title: _text(json['title']),
        hook: _text(json['hook']),
        concept: _text(json['concept']),
        viralScore: _score(json['estimated_viral_score']),
        curiosityScore: _score(json['curiosity_score']),
        shareabilityScore: _score(json['shareability_score']),
        visualPotential: _score(json['visual_potential']),
        field: _text(json['field']),
        finalScore: (json['final_score'] as num?)?.toDouble() ?? 0,
      );

  static String _text(Object? value) => value?.toString().trim() ?? '';

  /// Clamps to 0-100 — models occasionally return 9.5 or 150.
  static int _score(Object? value) {
    final number = value is num
        ? value
        : num.tryParse(value?.toString() ?? '') ?? 0;
    return number.round().clamp(0, 100);
  }
}
