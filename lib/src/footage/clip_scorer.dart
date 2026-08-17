import 'pexels_client.dart';

/// Scores how well a stock clip matches the query that found it.
///
/// Stock search engines answer *every* query with something — Pexels reports
/// thousands of results for nonsense — so "the API returned a clip" says
/// nothing about relevance. The only description of the footage in the
/// response is the slug inside its page URL
/// (`person-sewing-a-label-tag-on-a-woven-fabric`), and comparing that
/// against the query words is what separates a real match from a clip that
/// merely shares one word.
class ClipScorer {
  const ClipScorer._();

  /// Words that carry no visual meaning and would inflate every score.
  static const _stopWords = {
    'a', 'an', 'the', 'of', 'in', 'on', 'at', 'to', 'and', 'with', 'for',
    'from', 'by', 'over', 'under', 'into', 'up', 'down', 'close', 'shot',
    'view', 'video', 'footage', 'scene', 'background', 'aerial',
  };

  /// Below this share of matched words the clip is treated as unrelated.
  static const minimumRelevance = 0.34;

  /// Applied as multipliers, never as additions: a vertical clip that means
  /// the wrong thing must not outrank a horizontal one that means the right
  /// thing. Content match decides; framing and length only break ties.
  static const _longEnoughBonus = 0.10;

  /// A photograph is worth less than a clip that shows the same thing moving,
  /// but only a little: it is panned across, not held still, and a relevant
  /// still beats an irrelevant video by a wide margin. Kept small on purpose
  /// — the penalty is meant to break ties, not to rule stills out.
  static const _stillPenalty = 0.15;

  /// A clip already in the shape of the finished video needs no cropping, so
  /// it keeps everything the camera framed. The bonus follows the video's
  /// orientation rather than always favouring portrait: in a horizontal
  /// frame a vertical clip is the one that has to lose its sides.
  static const _rightShapeBonus = 0.15;

  /// Returns 0.0 (unrelated) to ~1.25 (every word matched, in the right
  /// shape, long enough).
  static double score(
    StockClip clip,
    String query, {
    double neededSeconds = 0,
    bool landscape = false,
  }) {
    final queryWords = contentWords(query);
    if (queryWords.isEmpty) return 0;

    final slugWords = clip.slug.split('-').where((w) => w.length > 2).toSet();

    var matched = 0;
    for (final word in queryWords) {
      if (slugWords.any((slugWord) => _sameConcept(slugWord, word))) matched++;
    }

    final relevance = matched / queryWords.length;
    if (relevance == 0) return 0;

    var multiplier = 1.0;
    if (clip.isPortrait != landscape) multiplier += _rightShapeBonus;

    if (clip.isStill) {
      // A still has no length to be too short, so the duration bonus would be
      // meaningless; this takes its place.
      multiplier -= _stillPenalty;
    } else if (clip.durationSeconds >= neededSeconds) {
      multiplier += _longEnoughBonus;
    }

    return relevance * multiplier;
  }

  /// Splits a query into words worth matching on.
  static List<String> contentWords(String query) => query
      .toLowerCase()
      .split(RegExp(r'[^a-z0-9]+'))
      .where((word) => word.length > 2 && !_stopWords.contains(word))
      .toList();

  /// Crude stemming: "root" matches "roots", "weaving" matches "weave",
  /// without dragging in a morphology library.
  static bool _sameConcept(String a, String b) {
    if (a == b) return true;
    final shorter = a.length <= b.length ? a : b;
    final longer = a.length <= b.length ? b : a;
    if (shorter.length < 4) return false;
    return longer.startsWith(shorter.substring(0, shorter.length - 1));
  }
}

/// A candidate clip together with why it was chosen.
class ScoredClip {
  ScoredClip({required this.clip, required this.query, required this.score});

  final StockClip clip;
  final String query;
  final double score;

  bool get isRelevant => score >= ClipScorer.minimumRelevance;
}
