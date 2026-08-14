import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

void main() {
  final paths = ProjectPaths('/tmp/project');

  test('names the file after the title it will be published under', () {
    expect(
      paths.videoFileForScript(1, title: 'Doritos Were Born From Trash'),
      '/tmp/project/output/final/Doritos Were Born From Trash.mp4',
    );
  });

  test('falls back to the script id when there is no title yet', () {
    expect(
      paths.videoFileForScript(7),
      '/tmp/project/output/final/short_7.mp4',
    );
  });

  test('falls back when the title sanitizes down to nothing', () {
    expect(
      paths.videoFileForScript(7, title: '///'),
      '/tmp/project/output/final/short_7.mp4',
    );
  });

  group('safeFileName', () {
    test('strips characters a path cannot hold', () {
      expect(
        ProjectPaths.safeFileName(r'Coke: 9/10 dentists? "yes" <br>'),
        'Coke 9 10 dentists yes br',
      );
    });

    test('removes control characters', () {
      expect(ProjectPaths.safeFileName('Corn\tflakes\nstory'),
          'Corn flakes story');
    });

    test('keeps apostrophes and commas, which are legal', () {
      expect(
        ProjectPaths.safeFileName("Cotton Candy's Inventor, a Dentist"),
        "Cotton Candy's Inventor, a Dentist",
      );
    });

    test('truncates on a word boundary', () {
      final name = ProjectPaths.safeFileName(
        'The chainsaw was invented for a room with no trees in it at all',
        maxLength: 30,
      );
      expect(name.length, lessThanOrEqualTo(30));
      expect(name, isNot(endsWith(' ')));
      expect(name, 'The chainsaw was invented for');
    });

    test('drops leading and trailing dots', () {
      expect(ProjectPaths.safeFileName('...hidden file...'), 'hidden file');
    });
  });
}
