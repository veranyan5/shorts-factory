import '../core/logger.dart';
import '../core/retry.dart';
import '../models/script.dart';
import 'clip_scorer.dart';
import 'clip_selector.dart';
import 'pexels_client.dart';
import 'pixabay_client.dart';

/// Finds the clip that should illustrate a scene.
///
/// Separate from rendering on purpose: a batch can be checked for footage
/// before a minute of encoding is spent on it, and the check and the render
/// then agree on the same clip instead of each searching for itself.
/// What the search settled on for one scene.
class FootageFind {
  const FootageFind({required this.clip, required this.modelRejected});

  const FootageFind.none()
      : clip = null,
        modelRejected = false;

  /// The clip to show, or null when nothing at all was found.
  final ScoredClip? clip;

  /// The model looked at every candidate and said none illustrates the line.
  ///
  /// Something is still shown — a black screen is worse — but this is the
  /// honest signal that a scene cannot be illustrated, and it is what makes a
  /// script worth dropping before it is rendered.
  final bool modelRejected;
}

class FootageScout {
  FootageScout({
    required this.pexels,
    required this.log,
    this.pixabay,
    this.selector,
    this.includeStills = true,
    this.stillsThreshold = 4,
    this.landscape = false,
  });

  final PexelsClient pexels;
  final Logger log;

  /// A second library, searched alongside Pexels.
  final PixabayClient? pixabay;

  /// When set, the model re-ranks the shortlist instead of trusting word
  /// overlap alone.
  final LlmClipSelector? selector;

  /// Whether photographs may join the video in the candidate pool.
  final bool includeStills;

  /// Which way round the finished video is, so a clip already in that shape
  /// is preferred over one that has to be cropped to fit.
  final bool landscape;

  /// How many clearly matching video candidates make a photo search
  /// unnecessary.
  ///
  /// Photographs doubled the number of requests per scene, and Pexels allows
  /// 200 an hour: a batch of ten scripts spent the whole allowance in its
  /// first minutes and then ran without its best library. Searching for
  /// photographs only when the video shelves come up short puts most scenes
  /// back on two requests and keeps the stills for the scenes that need them.
  final int stillsThreshold;

  /// Sources that have hit their rate limit during this run.
  ///
  /// A rate limit is measured in hours; retrying it seconds later cannot
  /// succeed, and asking again for every remaining query turns a spent
  /// allowance into minutes of waiting for nothing. Once a source says no,
  /// it is left alone until the next run.
  final Set<String> _exhausted = {};

  /// Searches, scores and picks the clip for [scene] without downloading it.
  ///
  /// Separated from fetching so the batch can be checked for footage before a
  /// minute of rendering is spent on it — and so that check and render agree
  /// on the same clip instead of searching twice.
  /// Whether a failure says the allowance is spent rather than the request
  /// was wrong.
  static bool _looksRateLimited(String message) {
    final lower = message.toLowerCase();
    return lower.contains('rate limit') || lower.contains('429');
  }

  /// Runs [search], turning a rate limit into a failure worth no retries.
  ///
  /// The clients report a 429 as transient, which is right for a queue and
  /// wrong for an allowance: waiting two seconds and asking again cannot
  /// restore something measured in hours, and the scene pays six seconds to
  /// learn what the first answer already said.
  static Future<List<StockClip>> _giveUpOnRateLimit(
    Future<List<StockClip>> Function() search,
  ) async {
    try {
      return await search();
    } on TransientFailure catch (e) {
      if (_looksRateLimited(e.message)) throw PermanentFailure(e.message);
      rethrow;
    }
  }

  /// How many distinct candidates so far clearly match the line they must
  /// illustrate.
  ///
  /// Distinct, because three queries about the same subject routinely return
  /// the same clip three times, and one clip counted three times would report
  /// a full shelf to a scene that has a single option.
  static int _relevant(List<ScoredClip> candidates) => candidates
      .where((c) => c.isRelevant)
      .map((c) => c.clip.key)
      .toSet()
      .length;

  Future<FootageFind> find(
    Scene scene, {
    required double neededSeconds,
    required Set<String> usedClipIds,
  }) async {
    final candidates = <ScoredClip>[];

    // Each search is caught on its own: one library or one medium failing
    // must not cost the scene everything the others found.
    Future<void> collect(
      String label,
      String query,
      Future<List<StockClip>> Function() search,
    ) async {
      if (_exhausted.contains(label)) return;

      try {
        final found = await withRetry(
          () => _giveUpOnRateLimit(search),
          maxAttempts: 3,
          log: log,
          label: '$label "$query"',
        );

        for (final clip in found) {
          if (usedClipIds.contains(clip.key)) continue;
          candidates.add(ScoredClip(
            clip: clip,
            query: query,
            score: ClipScorer.score(
              clip,
              query,
              neededSeconds: neededSeconds,
              landscape: landscape,
            ),
          ));
        }
      } on Object catch (e) {
        // Anything at all, not just a typed failure: an unexpected error
        // from one source must not cost the scene what the others found.
        final message = e is PermanentFailure ? e.message : '$e';

        if (_looksRateLimited(message)) {
          _exhausted.add(label);
          log.warn('$label has hit its rate limit — skipping it for the '
              'rest of this run. The other sources carry on.');
        } else {
          log.warn('$label search failed for "$query": $message');
        }
      }
    }

    final second = pixabay;

    for (final query in scene.searchQueries) {
      await collect('pexels', query, () => pexels.search(query, perPage: 15));
      if (second != null) {
        await collect(
            'pixabay', query, () => second.search(query, perPage: 15));
      }
    }

    // Photographs, and only once the video has been given its chance. The
    // video shelves are thin for anything specific — a named part, a
    // particular machine — and a still of the right subject illustrates a
    // line that a moving clip of the wrong one does not. But a scene already
    // holding several matching clips gains nothing from more candidates, and
    // asking anyway is what spends an hourly allowance in a few minutes.
    if (includeStills && _relevant(candidates) < stillsThreshold) {
      for (final query in scene.searchQueries) {
        // Pixabay first: it allows a hundred requests a minute against
        // Pexels' two hundred an hour, so the scarce allowance is spent last
        // and only when the generous one has not already answered.
        if (second != null) {
          await collect('pixabay photos', query,
              () => second.searchImages(query, perPage: 10));
        }
        if (_relevant(candidates) >= stillsThreshold) break;
        await collect('pexels photos', query,
            () => pexels.searchPhotos(query, perPage: 10));
      }
    }

    if (candidates.isEmpty) return const FootageFind.none();
    candidates.sort((a, b) => b.score.compareTo(a.score));

    final chooser = selector;
    final chosen = chooser == null
        ? candidates.first
        : await chooser.choose(scene: scene, candidates: candidates);

    if (chosen == null) {
      log.warn('Scene ${scene.index}: nothing suitable found among '
          '${candidates.length} candidates.');
      return const FootageFind.none();
    }

    // The selector hands back the top-scored clip when it rejects them all,
    // so a rejection is recognised by that identity rather than by a null.
    final rejected = chooser != null && identical(chosen, candidates.first) &&
        chooser.lastRejectedAll;

    final best = chosen;
    if (chooser == null && !best.isRelevant) {
      // Better a loosely related shot than a black frame, but say so — this
      // is the scene a human would want to replace by hand.
      log.warn('Scene ${scene.index}: no clearly matching footage '
          '(best "${best.clip.slug}" scored '
          '${best.score.toStringAsFixed(2)}).');
    }

    log.debug('Scene ${scene.index}: "${best.query}" -> ${best.clip.slug} '
        '(score ${best.score.toStringAsFixed(2)}, '
        '${best.clip.durationSeconds}s)');
    return FootageFind(clip: best, modelRejected: rejected);
  }
}
