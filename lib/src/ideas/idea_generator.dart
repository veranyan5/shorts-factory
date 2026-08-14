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
  });

  final AppConfig config;
  final LlmProvider llm;
  final Logger log;

  /// Titles from earlier batches, so this run does not repeat them.
  final List<String> previousTitles;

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

      log.info('Batch $batch/$batchCount — requesting $wanted ideas '
          '(${collected.length}/$target so far)');

      try {
        final result = await withRetry(
          () => _requestBatch(wanted, collected),
          maxAttempts: config.network.retryCount,
          log: log,
          label: 'idea batch $batch',
        );

        usage = usage + result.usage;
        final parsed = _parseIdeas(result.json, startId: collected.length + 1);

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

  Future<LlmResult> _requestBatch(int count, List<Idea> alreadyHave) {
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
        ),
        jsonSchema: IdeaPrompts.schema(),
        maxTokens: config.llm.maxTokens,
      ),
    );
  }

  List<Idea> _parseIdeas(Map<String, dynamic> json, {required int startId}) {
    final rawList = json['ideas'];
    if (rawList is! List) {
      log.warn('Response had no "ideas" array.');
      return const [];
    }

    final ideas = <Idea>[];
    var nextId = startId;
    var skipped = 0;

    for (final node in rawList) {
      final idea = Idea.tryParse(node, id: nextId);
      if (idea == null) {
        skipped++;
        continue;
      }
      ideas.add(idea);
      nextId++;
    }

    if (skipped > 0) {
      log.warn('Skipped $skipped malformed idea(s) in this batch.');
    }
    return ideas;
  }

  static bool _isFatal(String message) {
    final lower = message.toLowerCase();
    return lower.contains('api key') ||
        lower.contains('not found') ||
        lower.contains('rejected the request');
  }
}
