import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

YoutubeMetadata _metadata({
  String title = 'Your treadmill was invented to punish prisoners',
  String description = 'It started in Victorian jails.',
  List<String> hashtags = const ['history', 'shorts'],
}) =>
    YoutubeMetadata(
      scriptId: 1,
      title: title,
      description: description,
      hashtags: hashtags,
    );

void main() {
  group('emoji in the title', () {
    test('none is fine, and is the common case', () {
      expect(YoutubeMetadata.countEmoji('Why quarters have ridges'), 0);
    });

    test('one is counted as one', () {
      expect(YoutubeMetadata.countEmoji('Why brake fluid boils 🚗'), 1);
    });

    test('a sequence a reader sees as one symbol counts as one', () {
      // A flag or a skin-toned figure is several codepoints. Counting those
      // separately would reject a single emoji as if it were a row.
      expect(YoutubeMetadata.countEmoji('Warning ⚠️'), 1);
      expect(YoutubeMetadata.countEmoji('Mechanic 👨🏽‍🔧'), 1);
    });

    test('a row is counted as a row', () {
      expect(YoutubeMetadata.countEmoji('Cars 🚗🔥💥'), 3);
    });
  });

  test('accepts publishable metadata', () {
    expect(_metadata().validate(), isEmpty);
  });

  group('limits YouTube enforces', () {
    test('rejects a title over 100 characters', () {
      expect(
        _metadata(title: 'a' * 101).validate(),
        contains(startsWith('title is 101 characters')),
      );
    });

    test('rejects an empty title', () {
      expect(_metadata(title: '   ').validate(), contains('title is empty'));
    });

    test('rejects an empty description', () {
      expect(
        _metadata(description: '  ').validate(),
        contains('description is empty'),
      );
    });

    test('rejects more than 15 hashtags', () {
      expect(
        _metadata(hashtags: List.generate(16, (i) => 'tag$i')).validate(),
        contains(startsWith('16 hashtags')),
      );
    });

    test('rejects a hashtag containing a space', () {
      expect(
        _metadata(hashtags: const ['gym history']).validate(),
        contains(startsWith('hashtag "gym history" contains a space')),
      );
    });
  });

  group('description for upload', () {
    test('puts hashtags on their own line with a leading hash', () {
      final text = _metadata(hashtags: const ['history', 'shorts'])
          .descriptionForUpload;

      expect(text, contains('\n#history #shorts'));
    });

    test('credits Pexels, which the free tier requires', () {
      expect(_metadata().descriptionForUpload, contains('Pexels'));
    });

    test('still credits Pexels when there are no hashtags', () {
      expect(
        _metadata(hashtags: const []).descriptionForUpload,
        contains('Pexels'),
      );
    });
  });

  group('garbled generations', () {
    test('rejects a tab inside the description', () {
      // Exactly what a real run produced: "trees \t wo it it ever it touched".
      final broken = _metadata(
        description: 'The chainsaw cut trees \twobefore it touched timber.',
      );
      expect(
        broken.validate(),
        contains('description contains a control character'),
      );
    });

    test('rejects a line break inside the title', () {
      expect(
        _metadata(title: 'The chainsaw\nfirst job').validate(),
        contains('title contains a control character'),
      );
    });

    test('rejects a word repeated back to back', () {
      expect(
        _metadata(description: 'Before it it ever touched timber.').validate(),
        contains(startsWith('"it" is repeated')),
      );
    });

    test('allows paragraph breaks in the description', () {
      expect(
        _metadata(description: 'First line.\n\nSecond line.').validate(),
        isEmpty,
      );
    });
  });

  test('survives a JSON round trip', () {
    final original = _metadata();
    final restored = YoutubeMetadata.fromJson(original.toJson());

    expect(restored.scriptId, original.scriptId);
    expect(restored.title, original.title);
    expect(restored.description, original.description);
    expect(restored.hashtags, original.hashtags);
  });

  test('schema is closed and asks for all three fields', () {
    final schema = MetadataGenerator.schema();

    expect(schema['additionalProperties'], isFalse);
    expect(schema['required'], containsAll(['title', 'description', 'hashtags']));
  });

  group('what makes a title publishable', () {
    YoutubeMetadata withTitle(String title) => YoutubeMetadata(
          scriptId: 1,
          title: title,
          description: 'A description that says something.',
          hashtags: const ['cars', 'shorts', 'engineering'],
        );

    test('one emoji passes', () {
      expect(withTitle('Why brake fluid boils 🚗').validate(), isEmpty);
    });

    test('two pass, when each carries something', () {
      expect(withTitle('Brake fluid boils 🚗🔥').validate(), isEmpty);
    });

    test('a row of them does not', () {
      final problems = withTitle('Brake fluid 🚗🔥💥').validate();
      expect(problems.any((p) => p.contains('emoji')), isTrue);
    });
  });
}
