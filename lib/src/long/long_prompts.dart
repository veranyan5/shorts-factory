import '../config/app_config.dart';
import '../models/script.dart';
import 'long_outline.dart';

/// Prompts and schemas for a long horizontal video about one thing.
///
/// Kept apart from the short-form prompts rather than parameterised by
/// length. The two forms disagree about almost everything that matters: a
/// short states its answer in the first third because the viewer leaves
/// otherwise, and a long video that gives everything away in the first thirty
/// seconds has nothing left to hold anyone for five more minutes.
class LongPrompts {
  const LongPrompts._();

  static String outlineSystem({
    required String language,
    required String audience,
  }) =>
      '''
You plan documentary-style videos about a single ordinary object, assembled
from stock footage and narrated over it. No presenter, no interviews, no
archive: whatever is on screen has to be something a camera could be pointed
at today, in an ordinary place.

You are given a thing. Plan a video about it.

What makes one of these worth watching for six minutes is that the object
turns out to be the visible end of something much larger — a trade, a
disaster that changed a rule, a piece of physics, a habit nobody chose. The
object is the way in, not the subject. A video that is only a list of facts
about the object runs out after ninety seconds and the viewer feels it.

Plan it as parts, each one a question the part before it opened:

- The first part earns the six minutes. It states what the object turns out
  to be about, plainly enough that a viewer knows what they are staying for.
  It does not answer it.
- Each middle part answers the question standing at that point and leaves a
  new one. A part that could be moved to any other position in the video is a
  part that is not carrying anything.
- The last part lands the thing the first part promised, and says what it
  leaves the viewer looking at differently.

Rules:
- The object must be ordinary enough that stock libraries hold it, and the
  places it appears — a workshop, a street, a kitchen, a harbour — must be
  filmable too. There is no archive footage, no diagrams, no cutaways.
- No invented statistics, dates, records or studies. A later stage checks
  them, and a claim that fails is cut.
- Give between 5 and 8 parts. Fewer and each part is too long to hold a shape;
  more and they are too short to say anything.
- Part titles are chapter headings a viewer reads in the description before
  deciding to watch. Say what the part is about — not "Part 3", not "The
  history", not a teaser with the answer removed.
- Write in $language, for $audience.''';

  static String outlineFor({required String subject}) => '''
The thing: $subject

Plan the video. Give the subject as the video will refer to it, the one line
of what the viewer knows by the end, and the parts.''';

  static Map<String, dynamic> outlineSchema() => {
        'type': 'object',
        'additionalProperties': false,
        'required': ['subject', 'promise', 'sections'],
        'properties': {
          'subject': {
            'type': 'string',
            'description': 'The object, as the narration refers to it.',
          },
          'promise': {
            'type': 'string',
            'description': 'What the viewer knows by the end, in one line.',
          },
          'sections': {
            'type': 'array',
            'items': {
              'type': 'object',
              'additionalProperties': false,
              'required': ['title', 'covers'],
              'properties': {
                'title': {
                  'type': 'string',
                  'description': 'The chapter heading.',
                },
                'covers': {
                  'type': 'string',
                  'description': 'What this part establishes, and the '
                      'question it leaves open.',
                },
              },
            },
          },
        },
      };

  static String sectionSystem({
    required String language,
    required String audience,
  }) =>
      '''
You write one part of a longer narrated video, and you plan the visuals for
each line as you write it.

The part has to work as a piece of a whole. It picks up where the previous
one stopped without recapping it, and it stops on the question the next one
answers. Do not introduce the video, do not summarise it, and do not welcome
anyone: the viewer has been watching for minutes already.

Write for the ear. Short sentences. No subordinate clauses stacked on each
other, no words a narrator stumbles over, no phrase that only works written
down.

Every claim has to be true. No invented statistics, dates, records or
studies. A later stage checks them and cuts what fails.

Split the part into visual scenes:
- Each scene's "text" is an exact, verbatim fragment of the narration. Copy
  the words. Concatenating every scene's text in order must reproduce the
  narration exactly, with nothing reworded, dropped or repeated.
- A scene runs six to ten seconds of speech. Much shorter and the picture
  cuts before the eye settles; much longer and it stalls.
- For each scene give search queries a stock library would actually match: a
  thing a camera could be pointed at, in an ordinary setting, that somebody
  would plausibly have filmed. "welder sparks close up" works; "the feeling
  of progress" does not.

  Nothing in a stock library was made to explain your video. There are no
  diagrams, cross-sections, cutaways, animations, thermal or X-ray views,
  before-and-after comparisons or captioned illustrations, and almost nothing
  of danger as it happens, because nobody stages that for stock.

  When the exact subject is too specific to exist, name the wider thing it
  belongs to: "mechanic inspecting tyre" rather than "steel belts tyre
  diagram". A real shot of the surrounding subject illustrates the line; an
  imagined shot of the exact one leaves the scene with nothing.

- The video is horizontal, so rooms, streets, workshops and landscapes suit
  it. Ask for the wider shot where there is a choice.

Write in $language, for $audience. Use their spelling, idiom and units.''';

  static String sectionFor({
    required LongOutline outline,
    required int index,
    required int words,
    required ScriptsConfig scripts,
    String previousEnding = '',
  }) {
    final section = outline.sections[index];
    final buffer = StringBuffer()
      ..writeln('Subject: ${outline.subject}')
      ..writeln('What the whole video delivers: ${outline.promise}')
      ..writeln()
      ..writeln('The parts, in order:');

    for (var i = 0; i < outline.sections.length; i++) {
      final marker = i == index ? '>' : ' ';
      buffer.writeln('$marker ${i + 1}. ${outline.sections[i].title}');
    }

    buffer
      ..writeln()
      ..writeln('Write part ${index + 1}: ${section.title}')
      ..writeln('It covers: ${section.covers}');

    if (previousEnding.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln('The previous part ended on this line. Continue from it '
            'without repeating it:')
        ..writeln('  "$previousEnding"');
    }

    if (index == 0) {
      buffer
        ..writeln()
        ..writeln('This is the opening. The first sentence has to make a '
            'viewer who has never thought about this object want the answer. '
            'Do not announce the subject — open it.');
    }

    if (index == outline.sections.length - 1) {
      buffer
        ..writeln()
        ..writeln('This is the ending. Land what the opening promised, and '
            'close on what the viewer now sees differently. Do not ask for '
            'likes or subscriptions.');
    }

    buffer
      ..writeln()
      ..writeln('Write about $words words, split into visual scenes.')
      ..writeln()
      ..writeln('Each scene needs:')
      ..writeln('- text: the exact fragment of this part\'s narration')
      ..writeln('- description: what is on screen')
      ..writeln('- footage_type: one of ${Scene.footageTypes.join(", ")}')
      ..writeln('- search_queries: between ${scripts.minQueriesPerScene} and '
          '${scripts.maxQueriesPerScene} stock search phrases, at most 8 '
          'words each');

    return buffer.toString();
  }

  /// The same shape as a short script: one narration, and the scenes that
  /// split it. Reused so the validator, the renderer and the fact checker all
  /// read a long video with the code they already have.
  static Map<String, dynamic> sectionSchema() => {
        'type': 'object',
        'additionalProperties': false,
        'required': ['narration', 'scenes'],
        'properties': {
          'narration': {'type': 'string'},
          'scenes': {
            'type': 'array',
            'items': {
              'type': 'object',
              'additionalProperties': false,
              'required': [
                'text',
                'description',
                'footage_type',
                'search_queries',
              ],
              'properties': {
                'text': {'type': 'string'},
                'description': {'type': 'string'},
                'footage_type': {
                  'type': 'string',
                  'enum': Scene.footageTypes,
                },
                'search_queries': {
                  'type': 'array',
                  'items': {'type': 'string'},
                },
              },
            },
          },
        },
      };
}
