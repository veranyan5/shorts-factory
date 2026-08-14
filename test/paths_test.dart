import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

void main() {
  final paths = ProjectPaths('/tmp/project');

  test('script checkpoints live under output/state', () {
    expect(paths.rawScriptsFile, '/tmp/project/output/state/scripts.json');
  });

  test('final scripts live under output/metadata', () {
    expect(paths.scriptsFile, '/tmp/project/output/metadata/scripts.json');
  });
}
