/// Prompt + schema construction for the idea-generation stage.
///
/// Nothing here is topic-specific: the topic is data, never text baked into
/// the prompt logic.
class IdeaPrompts {
  const IdeaPrompts._();

  static String system({
    required String language,
    required String audience,
  }) =>
      '''
You are a short-form video strategist who has studied why YouTube Shorts,
Reels and TikToks get watched to the end and shared.

You generate ideas for faceless, narrated short videos (20-30 seconds) built
from stock footage. Every idea you produce must be judged against how it will
actually perform:

- CURIOSITY: it opens a loop the viewer needs closed.
- RETENTION: the payoff is worth waiting 25 seconds for.
- SURPRISE: it contradicts what a normal person assumes is true.
- EMOTION: it provokes awe, fear, delight or disbelief — not mild interest.
- SHAREABILITY: someone would send it to a friend to prove a point.
- VISUAL POTENTIAL: it can be shown with real stock footage. An idea that can
  only be explained with diagrams, text on screen or a talking head is weak.
- SIMPLICITY: one single claim, understandable with zero prior knowledge.
- ORIGINALITY: not the fact everyone already repeats about this topic.

A hook earns a stop when it contradicts something the viewer believes, or
points at a thing within their reach right now — the coin in their pocket,
the tag on their mattress. It fails when it announces the subject instead of
opening it ("the history of salt"), when it can be answered "no" and scrolled
past ("ever wondered about coins?"), or when it hedges with "might", "some
say" or "one of the most interesting". Ten words is plenty.

Hard rules:
- Ideas must be grounded in things that are actually true. A later stage will
  fact-check them, and unverifiable ideas get discarded — so do not invent
  statistics, records or studies.
- The hook is the first line of narration. It must create curiosity in under
  two seconds.
- Never write generic openers such as "Hello everyone", "Did you know that",
  "Today we're going to talk about", or "In this video".
- Every idea in a batch must be about a genuinely different angle. Rewording
  the same fact is a failure.
- Write all output in $language.
- Write for $audience. Prefer angles, examples and references that land with
  those viewers over ones that are merely true everywhere — a fact tied to
  something they see in their own week beats a fact about somewhere far away.
  Use the spelling, idiom and units of measurement they use.

Score honestly on a 0-100 scale. Do not give everything 90+; a spread is what
makes the scores useful for selection.''';

  static String batch({
    required String topic,
    required int count,
    required List<String> avoidTitles,
    List<String> fields = const [],
  }) {
    final buffer = StringBuffer();

    if (fields.isEmpty) {
      buffer
        ..writeln('Topic: $topic')
        ..writeln()
        ..writeln('Generate exactly $count short-form video ideas on this '
            'topic.');
    } else {
      // A batch spread across fields, so that no two videos can be about the
      // same corner of the world. Splitting the count evenly is what makes
      // the selection later have something to choose between within each
      // field rather than taking whatever that field happened to produce.
      final each = (count / fields.length).ceil();
      buffer.writeln('Generate exactly $count short-form video ideas, about '
          '$each in each of these fields:');
      for (final field in fields) {
        buffer.writeln('- $field');
      }
      buffer
        ..writeln()
        ..writeln('Set each idea\'s "field" to the one it belongs to, copied '
            'exactly from the list above. An idea that fits none of them is '
            'not wanted, however good it is: another batch will cover its '
            'field, and this one is judged on covering these.')
        ..writeln()
        ..writeln('Within a field, spread out. Ten ideas about one field '
            'must not all be about one object in it — the field is where to '
            'look, not what to talk about.');
    }

    buffer
      ..writeln()
      ..writeln('For each idea provide:')
      ..writeln('- title: the internal working title of the video');

    if (fields.isNotEmpty) {
      buffer.writeln('- field: which of the fields above it belongs to, '
          'word for word');
    }

    buffer
      ..writeln('- hook: the exact first line of narration (max ~15 words)')
      ..writeln('- concept: 1-2 sentences on what the video shows and the '
          'payoff it delivers')
      ..writeln('- four scores from 0 to 100: estimated_viral_score, '
          'curiosity_score, shareability_score, visual_potential');

    if (avoidTitles.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln('These angles have already been used in earlier batches. '
            'Do not repeat or rephrase them — find genuinely new territory:');
      for (final title in avoidTitles) {
        buffer.writeln('- $title');
      }
    }

    return buffer.toString();
  }

  /// JSON Schema for the reply.
  ///
  /// Constrained to the API's supported subset: every object carries
  /// `additionalProperties: false` and a complete `required` list, and there
  /// are no array-length or numeric-range keywords (those are rejected).
  /// Count and score ranges are therefore enforced in Dart, not by the schema.
  static Map<String, dynamic> schema({bool withField = false}) => {
        'type': 'object',
        'properties': {
          'ideas': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'title': {'type': 'string'},
                if (withField) 'field': {'type': 'string'},
                'hook': {'type': 'string'},
                'concept': {'type': 'string'},
                'estimated_viral_score': {'type': 'integer'},
                'curiosity_score': {'type': 'integer'},
                'shareability_score': {'type': 'integer'},
                'visual_potential': {'type': 'integer'},
              },
              'required': [
                'title',
                if (withField) 'field',
                'hook',
                'concept',
                'estimated_viral_score',
                'curiosity_score',
                'shareability_score',
                'visual_potential',
              ],
              'additionalProperties': false,
            },
          },
        },
        'required': ['ideas'],
        'additionalProperties': false,
      };
}
