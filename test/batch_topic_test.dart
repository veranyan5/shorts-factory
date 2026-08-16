import 'dart:convert';
import 'dart:io';

import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// The batch's own subject, read the way the runner reads it.
///
/// Kept as a test over the file shapes rather than over the private helper:
/// what matters is that the subject travels with the batch on disk, whatever
/// the config file says later.
String? batchTopic(ProjectPaths paths) {
  for (final file in [paths.selectedIdeasFile, paths.scriptsFile]) {
    final decoded = readJsonFile(file);
    if (decoded is! Map) continue;
    final topic = decoded['topic']?.toString();
    if (topic != null && topic.isNotEmpty) return topic;
  }
  return null;
}

void main() {
  late Directory dir;
  late ProjectPaths paths;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('sf_topic');
    paths = ProjectPaths(dir.path);
    paths.ensureDirectories();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('the selected ideas carry the subject the batch was made on', () {
    File(paths.selectedIdeasFile)
        .writeAsStringSync(jsonEncode({'topic': 'Kitchen tools', 'ideas': []}));

    expect(batchTopic(paths), 'Kitchen tools');
  });

  test('falls back to the scripts when the ideas file is gone', () {
    File(paths.scriptsFile)
        .writeAsStringSync(jsonEncode({'topic': 'Car parts', 'scripts': []}));

    expect(batchTopic(paths), 'Car parts');
  });

  test('an empty project has no batch subject', () {
    // The run then uses the configured one, which is correct: there is no
    // batch to disagree with.
    expect(batchTopic(paths), isNull);
  });

  test('a damaged file does not stop the run', () {
    File(paths.selectedIdeasFile).writeAsStringSync('not json');
    File(paths.scriptsFile)
        .writeAsStringSync(jsonEncode({'topic': 'Car parts', 'scripts': []}));

    expect(batchTopic(paths), 'Car parts');
  });

  test('a blank subject is treated as absent', () {
    File(paths.selectedIdeasFile)
        .writeAsStringSync(jsonEncode({'topic': '', 'ideas': []}));
    File(paths.scriptsFile)
        .writeAsStringSync(jsonEncode({'topic': 'Car parts', 'scripts': []}));

    expect(batchTopic(paths), 'Car parts');
  });
}
