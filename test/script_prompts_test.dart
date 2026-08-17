import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

Idea _idea() => Idea(
      id: 4,
      title: 'Tigers have striped skin',
      hook: 'Shave a tiger and the stripes stay.',
      concept: 'The pattern is in the skin, not only the fur.',
      viralScore: 80,
      curiosityScore: 80,
      shareabilityScore: 70,
      visualPotential: 90,
    );

ScriptsConfig _scriptsConfig() => ScriptsConfig(
      minScenes: 3,
      maxScenes: 6,
      minQueriesPerScene: 2,
      maxQueriesPerScene: 5,
      wordsPerSecond: 2.6,
      durationTolerance: 1.2,
      callToAction: false,
      bannedOpeners: const ['hello everyone', 'did you know'],
    );

void main() {
  group('the footage query instructions', () {
    final prompt = ScriptPrompts.system(
      callToAction: true,
      language: 'English',
      durationSeconds: 25,
      audience: 'viewers in the United States',
    );

    test('rules out the shots stock libraries do not hold', () {
      // Measured on a real batch: three scripts of seven were unusable
      // because their scenes asked for diagrams, thermal views and staged
      // danger — none of which anyone films for stock.
      expect(prompt, contains('diagrams'));
      expect(prompt, contains('thermal'));
      expect(prompt, contains('nobody stages that for stock'));
    });

    test('says what to do instead of inventing a shot', () {
      expect(prompt, contains('name the wider thing it'));
      expect(prompt, contains('mechanic inspecting tyre'));
    });
  });

  group('the shape of a script', () {
    final prompt = ScriptPrompts.system(
      callToAction: true,
      language: 'English',
      durationSeconds: 25,
      audience: 'viewers in the United States',
    );

    test('puts the answer before the explanation', () {
      // Measured on the channel: 7.7 seconds watched of a 20 second video.
      // That is an audience that heard the question, sat through the setup
      // and left before the payoff.
      final answerAt = prompt.indexOf('ANSWER');
      final whyAt = prompt.indexOf('WHY');

      expect(answerAt, greaterThan(0));
      expect(answerAt, lessThan(whyAt));
    });

    test('says why, so the rule is not mistaken for a preference', () {
      expect(prompt, contains('7.7 seconds'));
      expect(prompt, contains('So do not build to the surprise'));
    });
  });

  group('the hook instructions', () {
    final prompt = ScriptPrompts.system(
      callToAction: true,
      language: 'English',
      durationSeconds: 25,
      audience: 'viewers in the United States',
    );

    test('says what a working hook does, not just that it must be good', () {
      // "Write a strong hook" is advice the model already believes it is
      // following. The rules have to be checkable by the thing reading them.
      expect(prompt, contains('believes is false'));
      expect(prompt, contains('their own life'));
    });

    test('names the failures worth naming', () {
      expect(prompt, contains('Announcing the subject'));
      expect(prompt, contains('Hedging'));
    });

    test('asks for a closing question where it fits', () {
      // A preference, not a rule: a script rejected for the want of a
      // question is a video that does not exist, which is a worse outcome
      // than one that simply ends.
      expect(prompt, contains('Where it fits'));
      expect(prompt, contains('leave it out'));
    });

    test('says nothing about a call to action when it is off', () {
      final without = ScriptPrompts.system(
        callToAction: false,
        language: 'English',
        durationSeconds: 25,
        audience: 'viewers in the United States',
      );

      expect(without, isNot(contains('inviting a reply')));
      expect(without, isNot(contains('CTA')));
    });
  });

  group('schema', () {
    test('is a closed object requiring narration and scenes', () {
      final schema = ScriptPrompts.schema();

      expect(schema['additionalProperties'], isFalse);
      expect(schema['required'], containsAll(['narration', 'scenes']));
    });

    test('constrains footage_type with an enum', () {
      final schema = ScriptPrompts.schema();
      final properties = schema['properties'] as Map<String, dynamic>;
      final scenes = properties['scenes'] as Map<String, dynamic>;
      final item = scenes['items'] as Map<String, dynamic>;
      final itemProps = item['properties'] as Map<String, dynamic>;
      final footage = itemProps['footage_type'] as Map<String, dynamic>;

      expect(footage['enum'], Scene.footageTypes);
      expect(item['additionalProperties'], isFalse);
    });

    test('uses no unsupported schema keywords', () {
      // The API rejects length and range constraints; those rules live in
      // ScriptValidator instead.
      final encoded = ScriptPrompts.schema().toString();
      expect(encoded, isNot(contains('minItems')));
      expect(encoded, isNot(contains('maxItems')));
      expect(encoded, isNot(contains('minLength')));
    });
  });

  group('forIdea', () {
    test('includes the idea, topic and scene range', () {
      final prompt = ScriptPrompts.forIdea(
        idea: _idea(),
        topic: 'Interesting facts about tigers',
        durationSeconds: 25,
        scripts: _scriptsConfig(),
      );

      expect(prompt, contains('Tigers have striped skin'));
      expect(prompt, contains('Interesting facts about tigers'));
      expect(prompt, contains('25'));
      expect(prompt, contains('3'));
      expect(prompt, contains('6'));
    });

    test('lists the banned openers', () {
      final prompt = ScriptPrompts.forIdea(
        idea: _idea(),
        topic: 'T',
        durationSeconds: 25,
        scripts: _scriptsConfig(),
      );

      expect(prompt.toLowerCase(), contains('did you know'));
    });
  });

  test('correction restates the original prompt and every problem', () {
    final correction = ScriptPrompts.correction(
      previousPrompt: 'ORIGINAL PROMPT BODY',
      problems: ['scene count is 1, expected between 3 and 6', 'blah blah'],
    );

    expect(correction, contains('ORIGINAL PROMPT BODY'));
    expect(correction, contains('scene count is 1'));
    expect(correction, contains('blah blah'));
  });

  test('system prompt mentions the required narrative shape', () {
    final system = ScriptPrompts.system(
      callToAction: true,
      language: 'English',
      durationSeconds: 25,
      audience: 'viewers in the United States',
    );

    expect(system, contains('HOOK'));
    expect(system, contains('ANSWER'));
    expect(system, contains('WHY'));
    expect(system, contains('English'));
  });

  test('system prompt names the audience it is writing for', () {
    // Ad rates follow the viewer's country, so this is the one lever on RPM
    // that the script itself controls.
    final system = ScriptPrompts.system(
      callToAction: true,
      language: 'English',
      durationSeconds: 25,
      audience: 'viewers in the United States',
    );

    expect(system, contains('viewers in the United States'));
  });
}
