import '../core/logger.dart';
import '../core/retry.dart';
import '../llm/llm_provider.dart';
import '../models/idea.dart';

/// Removes ideas that are the same video said differently.
///
/// Word overlap catches a retitled idea and nothing more. Three ideas about
/// the same crosswalk button once survived a batch of ten — "The Traffic
/// Button Sensor", "The Traffic Button Pedestrian Sensor" and "Crosswalk
/// Button Deception" — because two of them shared almost no vocabulary with
/// the third. Thirty per cent of a batch was the same video three times, and
/// no arrangement of set intersections would have said so.
///
/// This is the one job in the pipeline where reading is the whole task, and
/// it costs a single small call.
class IdeaDeduplicator {
  IdeaDeduplicator({
    required this.llm,
    required this.log,
    this.maxTokens = 2000,
  });

  final LlmProvider llm;
  final Logger log;
  final int maxTokens;

  /// Returns [ideas] with the duplicates removed.
  ///
  /// On any failure the ideas come back untouched: a batch with a repeat in
  /// it is worth more than no batch, and this runs after the ideas are paid
  /// for.
  Future<List<Idea>> deduplicate(List<Idea> ideas) async {
    if (ideas.length < 2) return ideas;

    final LlmResult result;
    try {
      result = await withRetry(
        () => llm.generateJson(LlmRequest(
          system: systemPrompt,
          prompt: promptFor(ideas),
          jsonSchema: schema(),
          maxTokens: maxTokens,
        )),
        maxAttempts: 2,
        log: log,
        label: 'idea de-duplication',
      );
    } on PermanentFailure catch (e) {
      log.warn('Could not check the ideas for repeats: ${e.message}');
      return ideas;
    }

    final drop = _dropList(result.json, ideas);
    if (drop.isEmpty) {
      log.info('Nothing repeated, contradicted or crowded among '
          '${ideas.length} ideas.');
      return ideas;
    }

    // Refused rather than obeyed: a model that decides everything is a repeat
    // would empty the batch, and losing the batch is worse than a repeat in
    // it.
    if (drop.length > ideas.length ~/ 2) {
      log.warn('The de-duplication wanted to drop ${drop.length} of '
          '${ideas.length} ideas, which is too many to trust. Keeping them '
          'all.');
      return ideas;
    }

    final reasons = _reasons(result.json);
    for (final id in drop) {
      final idea = ideas.firstWhere((i) => i.id == id);
      log.info('Dropping #${idea.id} "${idea.title}" — '
          '${reasons[id] ?? "same subject as another idea"}');
    }

    return ideas.where((idea) => !drop.contains(idea.id)).toList();
  }

  /// Why each idea was dropped, so the log says which of the three rules
  /// fired rather than leaving it to be guessed.
  Map<int, String> _reasons(Map<String, dynamic> json) {
    final raw = json['duplicates'];
    if (raw is! List) return const {};

    return {
      for (final node in raw.whereType<Map<String, dynamic>>())
        if ((node['drop_id'] as num?)?.toInt() case final id?)
          id: node['reason']?.toString() ?? '',
    };
  }

  /// The ids the model asked to drop, filtered to ones that exist.
  Set<int> _dropList(Map<String, dynamic> json, List<Idea> ideas) {
    final known = ideas.map((i) => i.id).toSet();
    final raw = json['duplicates'];
    if (raw is! List) return const {};

    return {
      for (final node in raw.whereType<Map<String, dynamic>>())
        if ((node['drop_id'] as num?)?.toInt() case final id?)
          if (known.contains(id)) id,
    };
  }

  static const systemPrompt = '''
You are given a list of ideas for short videos, each with a title and the
first line of its narration. They will be published as one batch, so they are
judged together, not one at a time.

Name an idea to drop when any of these is true.

It repeats another. A viewer who watched one would learn nothing new from the
other — the same object, the same mechanism, the same surprise. Different
words do not make them different videos.

It contradicts another. One says a door sags because the pins wear out;
another says the door is not sagging at all and the hinges have adjustment
screws. Published together they make the channel look like it does not know.
Drop the weaker claim, not both.

It is the third about one thing. Two ideas about hinges are a subject the
channel covers; three out of nine is a channel about hinges. Keep the two
that state their surprise most sharply and drop the rest.

Note that a shared subject alone is not enough. Two ideas about crosswalk
buttons are fine if they make different points — one about why the button is
often disconnected, one about how the sensor detects a waiting pedestrian.

Report nothing when nothing qualifies. That is the ordinary case, and
inventing reasons costs the batch videos it could have had.''';

  static String promptFor(List<Idea> ideas) {
    final buffer = StringBuffer()
      ..writeln('Which of these should not go out together?')
      ..writeln();

    for (final idea in ideas) {
      buffer
        ..writeln('${idea.id}. ${idea.title}')
        ..writeln('   "${idea.hook}"');
    }

    return buffer.toString();
  }

  /// Response schema, inside the API's supported subset.
  static Map<String, dynamic> schema() => {
        'type': 'object',
        'additionalProperties': false,
        'required': ['duplicates'],
        'properties': {
          'duplicates': {
            'type': 'array',
            'items': {
              'type': 'object',
              'additionalProperties': false,
              'required': ['drop_id', 'repeats_id', 'reason'],
              'properties': {
                'drop_id': {
                  'type': 'integer',
                  'description': 'The idea to remove.',
                },
                'repeats_id': {
                  'type': 'integer',
                  'description': 'The idea it repeats, contradicts or crowds.',
                },
                'reason': {
                  'type': 'string',
                  'description': 'Repeats it, contradicts it, or is the '
                      'third about the same thing — and which.',
                },
              },
            },
          },
        },
      };
}
