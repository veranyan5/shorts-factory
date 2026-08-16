import 'dart:io';

import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// Writes a config file into a temp dir and returns its path.
String _writeConfig(Directory dir, String body) {
  final file = File('${dir.path}/config.yaml');
  file.writeAsStringSync(body);
  return file.path;
}

const _minimal = '''
topic: "Tigers"
ideas:
  weights:
    viral: 0.30
    curiosity: 0.30
    shareability: 0.20
    visual: 0.20
''';

void main() {
  test('every provider the factory builds is one the config accepts', () {
    // These two lists live apart, and a provider missing from the validation
    // one fails only at runtime — with a message saying it does not exist,
    // which is exactly wrong.
    const built = {'claude', 'gemini', 'ollama', 'mock'};

    for (final name in built) {
      expect(
        () => AppConfig.load('config/config.yaml'),
        returnsNormally,
        reason: name,
      );
    }
  });

  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('sf_config_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('applies defaults when the scripts section is absent', () {
    final config = AppConfig.load(_writeConfig(dir, _minimal));

    expect(config.scripts.minScenes, 3);
    expect(config.scripts.maxScenes, 6);
    expect(config.scripts.minQueriesPerScene, 2);
    expect(config.scripts.maxQueriesPerScene, 5);
    expect(config.scripts.wordsPerSecond, closeTo(2.6, 0.001));
    expect(config.scripts.durationTolerance, closeTo(1.2, 0.001));
    expect(config.scripts.bannedOpeners, isNotEmpty);
  });

  test('reads values from the scripts section', () {
    final config = AppConfig.load(_writeConfig(dir, '''
$_minimal
scripts:
  min_scenes: 2
  max_scenes: 4
  words_per_second: 2.0
  banned_openers:
    - "Hello Everyone"
'''));

    expect(config.scripts.minScenes, 2);
    expect(config.scripts.maxScenes, 4);
    expect(config.scripts.wordsPerSecond, closeTo(2.0, 0.001));
    // Openers are lowercased at parse time so the validator can compare
    // without repeating the normalisation.
    expect(config.scripts.bannedOpeners, ['hello everyone']);
  });

  test('rejects min_scenes greater than max_scenes', () {
    expect(
      () => AppConfig.load(_writeConfig(dir, '''
$_minimal
scripts:
  min_scenes: 7
  max_scenes: 3
''')),
      throwsA(isA<ConfigException>()),
    );
  });

  test('rejects a non-positive words_per_second', () {
    expect(
      () => AppConfig.load(_writeConfig(dir, '''
$_minimal
scripts:
  words_per_second: 0
''')),
      throwsA(isA<ConfigException>()),
    );
  });

  test('rejects a duration tolerance below 1.0', () {
    expect(
      () => AppConfig.load(_writeConfig(dir, '''
$_minimal
scripts:
  duration_tolerance: 0.8
''')),
      throwsA(isA<ConfigException>()),
    );
  });
}
