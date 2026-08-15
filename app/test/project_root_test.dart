import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shorts_factory_app/project_root.dart';

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('sf_root'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('a folder with the config is a project', () {
    File('${dir.path}/config/config.yaml')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('topic: x');

    expect(ProjectRoot.looksLikeProject(dir.path), isTrue);
  });

  test('any other folder is not', () {
    // Picking the wrong folder must fail loudly rather than open an app with
    // no batch and no explanation.
    expect(ProjectRoot.looksLikeProject(dir.path), isFalse);
  });

  test('the remembered folder is stored outside the project', () {
    // A packaged .app starts at the filesystem root, so where to look cannot
    // itself live in the project it is looking for.
    final path = ProjectRoot.settingsFile();

    expect(path, contains('Application Support'));
    expect(path, endsWith('settings.json'));
  });

  test('remembering writes something readable back', () {
    final settings = File(ProjectRoot.settingsFile());
    final hadSettings = settings.existsSync();
    final previous = hadSettings ? settings.readAsStringSync() : null;

    addTearDown(() {
      if (previous != null) {
        settings.writeAsStringSync(previous);
      } else if (settings.existsSync()) {
        settings.deleteSync();
      }
    });

    ProjectRoot.remember('/tmp/somewhere');

    final decoded = jsonDecode(settings.readAsStringSync()) as Map;
    expect(decoded['project_root'], '/tmp/somewhere');
  });
}
