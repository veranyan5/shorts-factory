/// Prompts for judging the factual claims in a finished narration.
///
/// The checker is deliberately given the narration and nothing else — no
/// title, no idea, no hook. Those state the premise as established fact, and a
/// checker shown the premise tends to accept it and quibble with the wording
/// instead of asking whether the thing is true at all.
class FactCheckPrompts {
  const FactCheckPrompts._();

  static String system() => '''
You check short factual video narrations for claims that are not true.

Work claim by claim. For each distinct factual assertion in the text, restate
it in your own words and judge it:

- "supported": you know this to be true.
- "doubtful": you cannot confirm it from what you know. Use this freely — it
  is the honest answer for anything specific you are not sure of, and for
  anything you would have to look up.
- "contradicted": you know this to be false, or the text states as fact
  something that is a misconception, a myth, or an invented detail.

Rules that matter:

- Judge the claim, not the phrasing. Vivid wording is fine; an invented fact
  is not.
- Opinions, predictions and figures of speech are not factual claims. Skip
  them rather than marking them supported.
- Do not mark something "contradicted" merely because it is surprising. A
  surprising true fact is the entire point of this format.
- Never mark a claim "supported" to be agreeable. An unconfirmed claim marked
  supported is worse than useless — it is what this check exists to catch.

The reason must say what is actually wrong and, where you can, what the truth
is. "Incorrect" on its own is not a usable reason: it will be handed to a
writer who has to fix the line.''';

  static String forNarration(String narration) => '''
Check the factual claims in this narration.

---
$narration
---

List every distinct factual claim it makes, with your verdict on each.''';

  /// JSON Schema for the reply.
  ///
  /// Constrained to the API's supported subset: every object carries
  /// `additionalProperties: false` with a complete `required` list, and there
  /// are no array-length or string-length keywords, which the API rejects.
  static Map<String, dynamic> schema() => {
        'type': 'object',
        'additionalProperties': false,
        'required': ['claims'],
        'properties': {
          'claims': {
            'type': 'array',
            'items': {
              'type': 'object',
              'additionalProperties': false,
              'required': ['claim', 'status', 'reason'],
              'properties': {
                'claim': {
                  'type': 'string',
                  'description': 'The factual claim, restated plainly.',
                },
                'status': {
                  'type': 'string',
                  'enum': ['supported', 'doubtful', 'contradicted'],
                },
                'reason': {
                  'type': 'string',
                  'description': 'What is wrong and, where known, what the '
                      'truth is. Handed to a writer to fix the line.',
                },
              },
            },
          },
        },
      };
}
