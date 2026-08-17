import '../core/logger.dart';
import '../core/retry.dart';
import '../llm/llm_provider.dart';
import 'topic_history.dart';

/// Picks a subject for the next batch.
///
/// Asked for when no topic is given, so that "no topic" means "choose one"
/// rather than "repeat whatever is written in the config file". Repeating a
/// topic does not produce repeated titles — the de-duplication catches those —
/// it produces the same subjects worded differently, which is worse, because
/// nothing reports it.
class TopicSuggester {
  TopicSuggester({
    required this.llm,
    required this.log,
    this.maxTokens = 1000,
  });

  final LlmProvider llm;
  final Logger log;
  final int maxTokens;

  /// Returns a topic the history has not covered.
  ///
  /// Falls back to null on any failure: the caller then asks for a topic
  /// rather than inventing one, since a batch made on a guessed subject costs
  /// real money to discover.
  Future<String?> suggest({
    required TopicHistory history,
    required String audience,
  }) async {
    final LlmResult result;
    try {
      result = await withRetry(
        () => llm.generateJson(LlmRequest(
          system: systemPrompt,
          prompt: promptFor(history: history, audience: audience),
          jsonSchema: schema(),
          maxTokens: maxTokens,
        )),
        maxAttempts: 2,
        log: log,
        label: 'topic suggestion',
      );
    } on PermanentFailure catch (e) {
      log.warn('Could not think of a topic: ${e.message}');
      return null;
    }

    final topic = result.json['topic']?.toString().trim();
    if (topic == null || topic.isEmpty) return null;

    if (history.covers(topic)) {
      log.warn('The suggested topic repeats an earlier one — asking for a '
          'topic instead.');
      return null;
    }

    final reason = result.json['reason']?.toString() ?? '';
    log.info('Topic chosen: "$topic"${reason.isEmpty ? "" : " — $reason"}');
    return topic;
  }

  static const systemPrompt = '''
You choose the subject of the next batch of short vertical videos.

A good subject here has one property above all: stock footage libraries can
show it. They hold ordinary life — objects, tools, hands, streets, workshops,
food, weather, machines at rest. They hold almost nothing of historical
events, abstract ideas, specific named people, or the moment something breaks.
A subject nobody can film is a subject that produces videos with nothing on
screen.

It also has to hold ten separate videos about ten different objects. This is
where a subject usually fails, and it fails in a way that looks fine when
written down.

Do not list examples. A subject that says "shop fixtures, such as trolleys,
scanners, freezer doors and turnstiles" reads as helpful and is not: ten
videos across six named things means two videos about trolleys and two about
scanners, and the batch comes out saying "in a grocery store" every other
line. Naming the objects is what causes the repetition, because the writer
takes the list as the assignment.

Do not confine it to one room, one shop or one trade either. "Retail fixtures"
is a shelf; "objects designed to survive being handled by strangers" spans a
trolley, a cash machine, a park bench and a library book, and no two videos
need share an object.

Give a subject, not a title and not a list. One phrase naming what the videos
have in common, wide enough that ten of them can each be about something
else.''';

  static String promptFor({
    required TopicHistory history,
    required String audience,
  }) {
    final buffer = StringBuffer()
      ..writeln('Choose a subject for a batch of ten short videos, for '
          '$audience.');

    if (history.topics.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln('These have already been covered. Do not repeat them, and '
            'do not pick a rewording of one — the point is new ground, not a '
            'new sentence:');
      // Reversed so the most recent, and most likely to be echoed, are read
      // first and weigh most.
      for (final topic in history.topics.reversed.take(12)) {
        buffer.writeln('- $topic');
      }
    }

    if (history.recentTitles().isNotEmpty) {
      buffer
        ..writeln()
        ..writeln('Videos already published, as a sense of what has been '
            'said:');
      for (final title in history.recentTitles(limit: 15)) {
        buffer.writeln('- $title');
      }
    }

    return buffer.toString();
  }

  /// Response schema, inside the API's supported subset.
  static Map<String, dynamic> schema() => {
        'type': 'object',
        'additionalProperties': false,
        'required': ['topic', 'reason'],
        'properties': {
          'topic': {
            'type': 'string',
            'description': 'The subject, as a direction to write within.',
          },
          'reason': {
            'type': 'string',
            'description': 'Why stock footage can show this, in one line.',
          },
        },
      };
}
