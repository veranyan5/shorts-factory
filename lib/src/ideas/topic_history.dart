import 'dart:convert';
import 'dart:io';

/// One finished batch: what it was about and what it covered.
class TopicRun {
  TopicRun({
    required this.topic,
    required this.at,
    required this.titles,
  });

  final String topic;
  final DateTime at;
  final List<String> titles;

  Map<String, dynamic> toJson() => {
        'topic': topic,
        'at': at.toIso8601String(),
        'titles': titles,
      };

  static TopicRun fromJson(Map<String, dynamic> json) => TopicRun(
        topic: json['topic']?.toString() ?? '',
        at: DateTime.tryParse(json['at']?.toString() ?? '') ?? DateTime.now(),
        titles: (json['titles'] as List?)
                ?.map((t) => t.toString())
                .where((t) => t.isNotEmpty)
                .toList() ??
            const [],
      );
}

/// Everything published so far, so a new batch can avoid repeating it.
///
/// Kept outside the metadata folder on purpose: that folder is archived when a
/// new batch starts, and a memory that is archived along with the batch is no
/// memory at all — the next run would happily regenerate the same ideas.
class TopicHistory {
  const TopicHistory(this.runs);

  final List<TopicRun> runs;

  bool get isEmpty => runs.isEmpty;

  /// Topics already covered, most recent last.
  List<String> get topics => runs.map((r) => r.topic).toList();

  /// True if this exact topic has been used before.
  ///
  /// Compared loosely — case and surrounding whitespace are not what makes two
  /// topics the same.
  bool covers(String topic) {
    final wanted = topic.trim().toLowerCase();
    return runs.any((r) => r.topic.trim().toLowerCase() == wanted);
  }

  /// The most recent titles, newest first, capped at [limit].
  ///
  /// Capped because this list goes into every idea request: the whole back
  /// catalogue would crowd out the actual instructions and cost tokens on
  /// every batch.
  List<String> recentTitles({int limit = 40}) {
    final titles = <String>[];
    for (final run in runs.reversed) {
      for (final title in run.titles.reversed) {
        if (titles.length >= limit) return titles;
        if (title.isNotEmpty) titles.add(title);
      }
    }
    return titles;
  }

  TopicHistory withRun(TopicRun run) => TopicHistory([...runs, run]);

  static TopicHistory load(String path) {
    final file = File(path);
    if (!file.existsSync()) return const TopicHistory([]);
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return const TopicHistory([]);
      final list = decoded['runs'];
      if (list is! List) return const TopicHistory([]);
      return TopicHistory(
        list.whereType<Map<String, dynamic>>().map(TopicRun.fromJson).toList(),
      );
    } on FormatException {
      return const TopicHistory([]);
    }
  }

  void save(String path) {
    final file = File(path);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
      'updated_at': DateTime.now().toIso8601String(),
      'count': runs.length,
      'runs': runs.map((r) => r.toJson()).toList(),
    }));
  }
}
