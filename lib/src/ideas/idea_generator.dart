import '../config/app_config.dart';
import '../core/logger.dart';
import '../core/retry.dart';
import '../llm/llm_provider.dart';
import '../models/idea.dart';
import 'idea_prompts.dart';

class IdeaBatchResult {
  IdeaBatchResult({required this.ideas, required this.usage, required this.failedBatches});

  final List<Idea> ideas;
  final LlmUsage usage;
  final int failedBatches;
}

/// Generates ideas in batches instead of one giant request.
///
/// Batching matters for three reasons: a failed batch costs one batch instead
/// of the whole run, each response stays well under max_tokens, and later
/// batches can be told which angles are already taken.
class IdeaGenerator {
  IdeaGenerator({
    required this.config,
    required this.llm,
    required this.log,
    this.previousTitles = const [],
    this.fields = const [],
  });

  final AppConfig config;
  final LlmProvider llm;
  final Logger log;

  /// Titles from earlier batches, so this run does not repeat them.
  final List<String> previousTitles;

  /// The fields this run spreads its videos across, one video each.
  ///
  /// Empty for a batch written on a single subject. Each request is given a
  /// slice of them rather than all of them: a model asked for twenty ideas
  /// across ten fields writes two of each and has nothing to be chosen
  /// between, while the same twenty across two fields gives the selection ten
  /// candidates per field and only the best survives.
  final List<String> fields;

  /// How many earlier titles to show the model. Enough to prevent repeats,
  /// small enough not to bloat the prompt on a 100-idea run.
  static const _maxAvoidTitles = 40;

  Future<IdeaBatchResult> generate() async {
    final target = config.ideas.numberOfIdeas;
    final batchSize = config.ideas.batchSize;
    final batchCount = (target / batchSize).ceil();

    final collected = <Idea>[];
    var usage = const LlmUsage();
    var failedBatches = 0;

    for (var batch = 1; batch <= batchCount; batch++) {
      final remaining = target - collected.length;
      if (remaining <= 0) break;
      final wanted = remaining < batchSize ? remaining : batchSize;

      final slice = _fieldsFor(batch - 1, batchCount);
      log.info('Batch $batch/$batchCount — requesting $wanted ideas '
          '(${collected.length}/$target so far)'
          '${slice.isEmpty ? "" : " on ${slice.join(", ")}"}');

      try {
        final result = await withRetry(
          () => _requestBatch(wanted, collected, slice),
          maxAttempts: config.network.retryCount,
          log: log,
          label: 'idea batch $batch',
        );

        usage = usage + result.usage;
        final parsed = _parseIdeas(
          result.json,
          startId: collected.length + 1,
          allowed: slice,
        );

        if (parsed.isEmpty) {
          failedBatches++;
          log.warn('Batch $batch returned no usable ideas — continuing.');
        } else {
          collected.addAll(parsed);
          log.debug('Batch $batch added ${parsed.length} ideas '
              '(usage: ${result.usage})');
        }
      } on PermanentFailure catch (e) {
        // One dead batch must not take the run down — that is the whole point
        // of batching. But an auth/model error will repeat for every batch,
        // so give up rather than burn through all of them.
        failedBatches++;
        log.error('Batch $batch failed permanently: ${e.message}');
        if (_isFatal(e.message)) {
          log.error('This error will repeat for every batch — stopping early.');
          break;
        }
      }
    }

    return IdeaBatchResult(
      ideas: collected,
      usage: usage,
      failedBatches: failedBatches,
    );
  }

  /// The fields request [index] of [batchCount] should cover.
  ///
  /// Split so that every field is asked for by exactly one request. A field
  /// spread over two requests would be told twice that the other's ideas are
  /// already taken, which is the one thing the avoid-list cannot express.
  List<String> _fieldsFor(int index, int batchCount) {
    if (fields.isEmpty) return const [];

    final perBatch = (fields.length / batchCount).ceil();
    final start = index * perBatch;
    if (start >= fields.length) {
      // More requests than fields: the tail requests re-cover the last ones
      // rather than asking for nothing, since a batch has to fill its count.
      return [fields[index % fields.length]];
    }
    final end = start + perBatch;
    return fields.sublist(start, end > fields.length ? fields.length : end);
  }

  Future<LlmResult> _requestBatch(
    int count,
    List<Idea> alreadyHave,
    List<String> slice,
  ) {
    // Keep the most recent titles; older ones matter less for de-duplication.
    final from = alreadyHave.length > _maxAvoidTitles
        ? alreadyHave.length - _maxAvoidTitles
        : 0;
    final avoid = [
      // What earlier runs already published. Without this the model has no way
      // to know a topic was covered last week and will cheerfully suggest it
      // again.
      ...previousTitles,
      ...alreadyHave.sublist(from).map((idea) => idea.title),
    ];

    return llm.generateJson(
      LlmRequest(
        system: IdeaPrompts.system(
                language: config.language,
                audience: config.audience,
              ),
        prompt: IdeaPrompts.batch(
          topic: config.topic,
          count: count,
          avoidTitles: avoid,
          fields: slice,
        ),
        jsonSchema: IdeaPrompts.schema(withField: slice.isNotEmpty),
        maxTokens: config.llm.maxTokens,
      ),
    );
  }

  List<Idea> _parseIdeas(
    Map<String, dynamic> json, {
    required int startId,
    List<String> allowed = const [],
  }) {
    final rawList = json['ideas'];
    if (rawList is! List) {
      log.warn('Response had no "ideas" array.');
      return const [];
    }

    final ideas = <Idea>[];
    var nextId = startId;
    var skipped = 0;

    for (final node in rawList) {
      final idea = Idea.tryParse(
        node,
        id: nextId,
        // The field of record when the model answers with a wording of its
        // own: without it the selection has nothing to spread the batch by.
        field: allowed.isEmpty ? '' : allowed.first,
      );
      if (idea == null) {
        skipped++;
        continue;
      }
      ideas.add(_settleField(idea, allowed));
      nextId++;
    }

    if (skipped > 0) {
      log.warn('Skipped $skipped malformed idea(s) in this batch.');
    }
    return ideas;
  }

  /// Puts an idea's field back on the list it was asked to choose from.
  ///
  /// Models paraphrase — "birds" comes back as "Birds", "wild birds", "birds
  /// and flight". A field that does not match the list exactly is a field the
  /// selection cannot group by, and the batch quietly stops being spread.
  Idea _settleField(Idea idea, List<String> allowed) {
    if (allowed.isEmpty || allowed.contains(idea.field)) return idea;

    final answered = idea.field.toLowerCase();
    for (final field in allowed) {
      final known = field.toLowerCase();
      if (answered == known ||
          answered.contains(known) ||
          known.contains(answered)) {
        return idea.copyWith(field: field);
      }
    }

    // Nothing recognisable: the idea is kept and filed under the field this
    // request was for, since dropping it would cost the batch a video over a
    // word.
    log.debug('Idea "${idea.title}" answered with field "${idea.field}", '
        'which is not one of the ones asked for — filing it under '
        '"${allowed.first}".');
    return idea.copyWith(field: allowed.first);
  }

  static bool _isFatal(String message) {
    final lower = message.toLowerCase();
    return lower.contains('api key') ||
        lower.contains('not found') ||
        lower.contains('rejected the request');
  }
}
