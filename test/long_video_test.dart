import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

LongScript _long({
  required List<int> sceneCounts,
  List<String>? titles,
}) {
  final names = titles ??
      [for (var i = 0; i < sceneCounts.length; i++) 'Part ${i + 1}'];

  return LongScript(
    script: Script(
      id: 1,
      ideaId: 1,
      title: 'The anchor',
      narration: 'A narration.',
      scenes: const [],
    ),
    outline: LongOutline(
      subject: 'the anchor',
      promise: 'It does not hold by weight.',
      sections: [
        for (final name in names) OutlineSection(title: name, covers: '...'),
      ],
    ),
    sectionSceneCounts: sceneCounts,
    usage: const LlmUsage(),
  );
}

void main() {
  group('chapters', () {
    test('start where the parts actually start', () {
      // Two scenes of 10s, then three of 20s.
      final long = _long(sceneCounts: [2, 3], titles: ['Opening', 'The turn']);
      final chapters = long.chaptersFrom([10, 10, 20, 20, 20]);

      expect(chapters.map((c) => c.title), ['Opening', 'The turn']);
      expect(chapters.map((c) => c.startSeconds), [0, 20]);
    });

    test('the first one sits at zero whatever the timings say', () {
      // YouTube ignores the whole list unless the first mark is 0:00.
      final chapters = _long(sceneCounts: [1, 1]).chaptersFrom([7.5, 9]);

      expect(chapters.first.timestamp, '0:00');
    });

    test('are built from measured lengths, not estimates', () {
      // The estimate and the synthesized voice disagree, and a chapter list
      // drifting by seconds per part is worse than none.
      final long = _long(sceneCounts: [1, 1, 1]);
      final measured = long.chaptersFrom([31.4, 62.9, 10]);

      expect(measured[1].timestamp, '0:31');
      expect(measured[2].timestamp, '1:34');
    });

    test('a part that could not be written takes its title with it', () {
      // Otherwise every chapter after the gap carries the name of the part
      // before it, which is worse than having no chapters.
      final long = _long(
        sceneCounts: [2, 0, 2],
        titles: ['Opening', 'The part that failed', 'The turn'],
      );
      final chapters = long.chaptersFrom([10, 10, 15, 15]);

      expect(chapters.map((c) => c.title), ['Opening', 'The turn']);
      expect(chapters.map((c) => c.startSeconds), [0, 20]);
    });

    test('a missing opening still leaves a mark at zero', () {
      final long = _long(
        sceneCounts: [0, 1, 1],
        titles: ['Never written', 'Second', 'Third'],
      );
      final chapters = long.chaptersFrom([30, 30]);

      expect(chapters.first.title, 'Second');
      expect(chapters.first.timestamp, '0:00');
    });

    test('run past an hour without losing the minutes', () {
      final chapters = _long(sceneCounts: [1, 1]).chaptersFrom([3725, 5]);

      expect(chapters.last.timestamp, '1:02:05');
    });
  });

  group('the outline', () {
    test('needs at least two parts to be a plan', () {
      final one = LongOutline.tryParse({
        'subject': 'the anchor',
        'promise': 'It digs in.',
        'sections': [
          {'title': 'All of it', 'covers': 'everything'},
        ],
      });

      expect(one, isNull, reason: 'one part is a script, not a plan');
    });

    test('drops a part that names nothing', () {
      final outline = LongOutline.tryParse({
        'subject': 'the anchor',
        'promise': 'It digs in.',
        'sections': [
          {'title': 'Opening', 'covers': 'what an anchor is for'},
          {'title': '', 'covers': 'nothing'},
          {'title': 'The turn', 'covers': 'why weight is not the point'},
        ],
      });

      expect(outline!.sections.map((s) => s.title), ['Opening', 'The turn']);
    });

    test('a reply with no subject is not a plan', () {
      expect(
        LongOutline.tryParse({
          'promise': 'It digs in.',
          'sections': [
            {'title': 'A', 'covers': 'a'},
            {'title': 'B', 'covers': 'b'},
          ],
        }),
        isNull,
      );
    });
  });

  group('the frame', () {
    VideoConfig video(String resolution) => VideoConfig(
          durationSeconds: 25,
          resolution: resolution,
          fps: 30,
        );

    test('is read off the configured resolution', () {
      expect(video('1920x1080').width, 1920);
      expect(video('1920x1080').height, 1080);
      expect(video('1920x1080').isLandscape, isTrue);
      expect(video('1080x1920').isLandscape, isFalse);
    });

    test('falls back to vertical when the setting is unreadable', () {
      // A typo must not silently decide the orientation, and with it which
      // way round every stock clip is asked for.
      expect(video('not a size').frame, (1080, 1920));
      expect(video('').isLandscape, isFalse);
    });
  });

  group('the shape bonus', () {
    StockClip clip({required int width, required int height}) => StockClip(
          id: 1,
          url: 'https://example.com/1.mp4',
          pageUrl: 'https://www.pexels.com/video/anchor-chain-harbour-1/',
          width: width,
          height: height,
          durationSeconds: 12,
        );

    final tall = clip(width: 1080, height: 1920);
    final wide = clip(width: 1920, height: 1080);

    test('follows the video, not a fixed preference for portrait', () {
      const query = 'anchor chain harbour';

      expect(
        ClipScorer.score(wide, query, landscape: true),
        greaterThan(ClipScorer.score(tall, query, landscape: true)),
        reason: 'a horizontal video wants a horizontal clip',
      );
      expect(
        ClipScorer.score(tall, query),
        greaterThan(ClipScorer.score(wide, query)),
        reason: 'and a vertical one still wants a vertical clip',
      );
    });
  });
}
