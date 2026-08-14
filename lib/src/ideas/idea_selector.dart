import '../config/app_config.dart';
import '../models/idea.dart';

class SelectionResult {
  SelectionResult({
    required this.selected,
    required this.duplicatesRemoved,
  });

  final List<Idea> selected;
  final int duplicatesRemoved;
}

/// Scores, de-duplicates and picks the best ideas.
///
/// Deliberately deterministic and offline: the model already gave us its
/// opinion, and re-asking it to rank costs money and adds variance.
class IdeaSelector {
  IdeaSelector(this.config);

  final IdeasConfig config;

  SelectionResult select(List<Idea> ideas) {
    final scored = ideas.map((idea) => idea.copyWith(finalScore: _score(idea)))
        .toList()
      ..sort((a, b) => b.finalScore.compareTo(a.finalScore));

    // Walking best-first means that when two ideas collide, the weaker one is
    // the one dropped.
    final kept = <Idea>[];
    final keptTokens = <Set<String>>[];
    var duplicates = 0;

    for (final idea in scored) {
      final tokens = _tokenize('${idea.title} ${idea.hook}');
      final isDuplicate = keptTokens.any(
        (other) => _similarity(tokens, other) >= config.duplicateThreshold,
      );

      if (isDuplicate) {
        duplicates++;
        continue;
      }
      kept.add(idea);
      keptTokens.add(tokens);

      if (kept.length >= config.numberOfSelectedIdeas) break;
    }

    // Renumber 1..N so downstream stages get stable, contiguous ids.
    final selected = <Idea>[];
    for (var i = 0; i < kept.length; i++) {
      selected.add(kept[i].copyWith(id: i + 1));
    }

    return SelectionResult(
      selected: selected,
      duplicatesRemoved: duplicates,
    );
  }

  double _score(Idea idea) {
    final w = config.weights;
    return idea.viralScore * w.viral +
        idea.curiosityScore * w.curiosity +
        idea.shareabilityScore * w.shareability +
        idea.visualPotential * w.visual;
  }

  /// Words of 4+ characters, lowercased. Short words ("the", "of", "a") carry
  /// no topical signal and would make everything look similar.
  static Set<String> _tokenize(String text) {
    return text
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9Ѐ-ӿ]+'))
        .where((word) => word.length >= 4)
        .toSet();
  }

  /// Jaccard similarity: shared words divided by total distinct words.
  static double _similarity(Set<String> a, Set<String> b) {
    if (a.isEmpty || b.isEmpty) return 0;
    final intersection = a.intersection(b).length;
    final union = a.union(b).length;
    return intersection / union;
  }
}
