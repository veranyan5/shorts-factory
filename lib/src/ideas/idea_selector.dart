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
    final keptTokens = <_IdeaTokens>[];
    final takenFields = <String>{};
    final counted = <Idea>{};
    var duplicates = 0;

    bool consider(Idea idea, {required bool oneEach}) {
      if (kept.length >= config.numberOfSelectedIdeas) return false;

      final tokens = _IdeaTokens.of(idea);
      final isDuplicate = keptTokens.any(
        (other) => tokens.resembles(other, config.duplicateThreshold),
      );

      // Judged before the field rule, so a repeat is reported as a repeat
      // rather than disappearing because its field happened to be taken.
      // Counted at most once: an idea rejected on the first pass is offered
      // again on the second, and counting it twice would report more repeats
      // than the batch contained.
      if (isDuplicate) {
        if (counted.add(idea)) duplicates++;
        return false;
      }

      if (oneEach &&
          idea.field.isNotEmpty &&
          takenFields.contains(idea.field)) {
        return false;
      }

      kept.add(idea);
      keptTokens.add(tokens);
      takenFields.add(idea.field);
      return true;
    }

    // First pass: the best idea from each field, so the batch covers as many
    // fields as it has videos. Ideas carry no field when the batch was
    // written on a single subject, and then this pass is the only one that
    // does anything.
    for (final idea in scored) {
      consider(idea, oneEach: true);
    }

    // Second pass: fill what is left. A field whose ideas were all weak, or
    // all duplicates of something better, would otherwise cost the batch a
    // video — and a batch of nine spread perfectly is worth less than ten
    // with two from one field.
    if (kept.length < config.numberOfSelectedIdeas) {
      final already = kept.toSet();
      for (final idea in scored) {
        if (already.contains(idea)) continue;
        consider(idea, oneEach: false);
      }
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

/// An idea's words, kept apart by the part they came from.
///
/// Comparing title and hook as one bag hid real duplicates: three ideas about
/// the same crosswalk button survived a batch because their hooks were worded
/// differently, and the shared subject was a quarter of a large union. The
/// title names the subject; the hook is only phrasing, and two videos about
/// one thing are duplicates however differently they open.
class _IdeaTokens {
  const _IdeaTokens(this.title, this.hook);

  factory _IdeaTokens.of(Idea idea) => _IdeaTokens(
        IdeaSelector._tokenize(idea.title),
        IdeaSelector._tokenize(idea.hook),
      );

  final Set<String> title;
  final Set<String> hook;

  bool resembles(_IdeaTokens other, double threshold) {
    // The title alone, because it names the subject and nothing else. Judged
    // together with the hook, a shared subject is a few words inside a large
    // bag and never reaches the threshold.
    if (IdeaSelector._similarity(title, other.title) >= threshold) return true;

    // The two together, for a retitled idea whose subject words moved into
    // the hook. The hook is not compared on its own: it is one sentence, and
    // two openings can share their wording without sharing a subject.
    final combined = title.union(hook);
    final otherCombined = other.title.union(other.hook);
    return IdeaSelector._similarity(combined, otherCombined) >= threshold;
  }
}
