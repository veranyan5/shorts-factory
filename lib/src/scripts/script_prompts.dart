import '../config/app_config.dart';
import '../models/idea.dart';
import '../models/script.dart';

/// Prompt and schema construction for the script stage. Nothing here is
/// topic-specific: the topic and the idea arrive as data.
class ScriptPrompts {
  const ScriptPrompts._();

  static String system({
    required String language,
    required int durationSeconds,
    required String audience,
    required bool callToAction,
  }) =>
      '''
You write narration for faceless short-form videos assembled from stock
footage, and you plan the visuals for each line as you write it.

Structure every script as:
  HOOK    — one sentence that makes stopping the only sensible choice
  ANSWER  — the surprise itself, said plainly, within the first third
  WHY     — the mechanism, as the reason the answer is true${callToAction ? '''
  CTA     — one short closing line that asks for a reply''' : ''}

The answer comes before the explanation, not after it. Measured on a real
channel: viewers watched 7.7 seconds of a 20 second video, which is the shape
of an audience that heard the question, waited through the setup, and left
before the payoff arrived. A viewer who already has the answer stays to find
out why it is true; a viewer still waiting for it leaves.

So do not build to the surprise. State it, then earn it.

The first two seconds decide whether the video is watched at all. The hook
must work on someone who has no idea what the video is about and no reason to
care yet.

What makes a hook work:
- It states something the viewer believes is false, or reveals that something
  ordinary is not what they assume. "Your paycheck is named after salt."
- It points at a thing they can see in their own life right now — the coin in
  their pocket, the tag on their mattress, the pocket on their jeans.
- It promises a specific answer, and the video delivers exactly that one.
- It is short enough to finish before a thumb moves. Ten words is plenty.

What kills a hook:
- Announcing the subject instead of opening it. "Today, the history of salt."
- A question the viewer can answer with "no" and scroll on. "Ever wondered
  about coins?"
- Hedging: "might", "some say", "one of the most interesting".
- Front-loading context. The surprising claim comes first; the setup, if it
  is needed at all, comes after.

Rules:
- Target roughly $durationSeconds seconds when read aloud at a natural pace.
- Write for the ear, not the page: short sentences, no subordinate clauses
  stacked on top of each other, no words a narrator would stumble over.
- Do not invent statistics, records, dates or studies.
- Split the narration into visual scenes. Each scene's "text" field must be
  an exact, verbatim fragment of the narration — copy the words, do not
  reword them. Concatenating every scene's text in order must reproduce the
  narration exactly.
- For each scene, describe what should be on screen and give search queries
  that a stock library would actually match. A query names a thing a camera
  could be pointed at, in an ordinary setting, that someone would plausibly
  have filmed or photographed: "welder sparks close up" works; "the feeling
  of progress" does not.

  Nothing in a stock library was made to explain your video, so do not ask
  for explanations. There are no diagrams, cross-sections, cutaways,
  animations, thermal or X-ray views, before-and-after comparisons, or
  captioned illustrations. There is also almost nothing of danger as it
  happens — a blowout mid-drive, a child behind a reversing car — because
  nobody stages that for stock.

  When the exact subject is too specific to exist, name the wider thing it
  belongs to rather than inventing a shot: "mechanic inspecting tyre" instead
  of "steel belts tyre diagram", "brake disc close up" instead of "infrared
  brake temperature", "car reversing in car park" instead of "camera blind
  spot comparison". A real shot of the surrounding subject illustrates the
  line; an imagined shot of the exact one leaves the scene with nothing.
- Write the narration in $language, for $audience. Use their spelling, idiom
  and units of measurement, and reach for comparisons they can picture from
  their own surroundings rather than generic ones.${callToAction ? '''
- Where it fits, end on one short line inviting a reply, tied to what this
  particular video said — a question the viewer now has an opinion about
  because they watched it. "Which one surprised you?" beats "comment below".
  Under eight words, and never ask for a like or a subscription. When the
  payoff lands better as a full stop, leave it out: a question bolted on for
  its own sake is worse than none.''' : ''}''';

  static String forIdea({
    required Idea idea,
    required String topic,
    required int durationSeconds,
    required ScriptsConfig scripts,
  }) {
    final buffer = StringBuffer()
      ..writeln('Topic: $topic')
      ..writeln()
      ..writeln('Idea to turn into a script:')
      ..writeln('  title:   ${idea.title}')
      ..writeln('  hook:    ${idea.hook}')
      ..writeln('  concept: ${idea.concept}')
      ..writeln()
      ..writeln('Write the narration for a $durationSeconds second video, '
          'then split it into between ${scripts.minScenes} and '
          '${scripts.maxScenes} visual scenes.')
      ..writeln()
      ..writeln('Each scene needs:')
      ..writeln('- text: the exact fragment of the narration it covers')
      ..writeln('- description: what is on screen')
      ..writeln('- footage_type: one of ${Scene.footageTypes.join(", ")}')
      ..writeln('- search_queries: between ${scripts.minQueriesPerScene} and '
          '${scripts.maxQueriesPerScene} stock search phrases, '
          'at most 8 words each')
      ..writeln()
      ..writeln('The narration must not begin with any of these phrases:');

    for (final banned in scripts.bannedOpeners) {
      buffer.writeln('- "$banned"');
    }

    return buffer.toString();
  }

  /// Rebuilds the request with the validator's complaints attached, so the
  /// retry fixes the specific defects instead of rolling the dice again.
  static String correction({
    required String previousPrompt,
    required List<String> problems,
  }) {
    final buffer = StringBuffer(previousPrompt)
      ..writeln()
      ..writeln('Your previous attempt was rejected for these reasons:');

    for (final problem in problems) {
      buffer.writeln('- $problem');
    }

    buffer
      ..writeln()
      ..writeln('Write the script again, fixing every point above. '
          'Pay particular attention to copying narration fragments into '
          'scene text verbatim.');

    return buffer.toString();
  }

  /// Response schema. Restricted to the keywords the API accepts: no
  /// `minItems`/`maxItems`/length constraints — those rules are enforced by
  /// ScriptValidator.
  static Map<String, dynamic> schema() => {
        'type': 'object',
        'properties': {
          'narration': {'type': 'string'},
          'scenes': {
            'type': 'array',
            'items': {
              'type': 'object',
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
              'required': [
                'text',
                'description',
                'footage_type',
                'search_queries',
              ],
              'additionalProperties': false,
            },
          },
        },
        'required': ['narration', 'scenes'],
        'additionalProperties': false,
      };
}
