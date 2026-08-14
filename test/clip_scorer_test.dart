import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

StockClip _clip(
  String slug, {
  int width = 1080,
  int height = 1920,
  int duration = 20,
}) =>
    StockClip(
      id: slug.hashCode,
      url: 'https://example.com/$slug.mp4',
      pageUrl: 'https://www.pexels.com/video/$slug-12345/',
      width: width,
      height: height,
      durationSeconds: duration,
    );

void main() {
  test('reads the description out of the page url', () {
    expect(
      _clip('person-walking-on-suspended-bridge').slug,
      'person-walking-on-suspended-bridge',
    );
  });

  test('rejects the clip that caused the bug: one word, wrong meaning', () {
    // Pexels' top hit for "hands weaving vines" was someone sewing fabric
    // indoors. "weaving" matched; nothing else did.
    final sewing = _clip('person-sewing-a-label-tag-on-a-woven-fabric');
    final score = ClipScorer.score(sewing, 'hands weaving vines');

    expect(score, lessThan(ClipScorer.minimumRelevance));
  });

  test('accepts a clip that matches most of the query', () {
    final bridge = _clip('person-walking-on-suspended-bridge-outdoors');
    final score = ClipScorer.score(bridge, 'person crossing suspended bridge');

    expect(score, greaterThan(ClipScorer.minimumRelevance));
  });

  test('ranks the better match above the weaker one', () {
    const query = 'tree roots bridge river';
    final strong = ClipScorer.score(_clip('tree-roots-bridge-over-river'), query);
    final weak = ClipScorer.score(_clip('a-river-in-the-city'), query);

    expect(strong, greaterThan(weak));
  });

  test('scores an unrelated clip at zero', () {
    expect(ClipScorer.score(_clip('city-traffic-at-night'), 'fig tree roots'),
        0);
  });

  group('word handling', () {
    test('ignores words that carry no visual meaning', () {
      expect(
        ClipScorer.contentWords('aerial view of the close up shot'),
        isEmpty,
      );
    });

    test('matches singular against plural', () {
      final score = ClipScorer.score(_clip('close-up-of-tree-root'), 'roots');
      expect(score, greaterThan(0));
    });
  });

  group('bonuses', () {
    test('prefers portrait over landscape for the same match', () {
      const query = 'rusted metal texture';
      final portrait = ClipScorer.score(_clip('rusted-metal-texture'), query);
      final landscape = ClipScorer.score(
        _clip('rusted-metal-texture', width: 1920, height: 1080),
        query,
      );

      expect(portrait, greaterThan(landscape));
    });

    test('prefers a clip long enough to cover the scene', () {
      const query = 'jungle river';
      final long = ClipScorer.score(_clip('jungle-river', duration: 30),
          query, neededSeconds: 10);
      final short = ClipScorer.score(_clip('jungle-river', duration: 4),
          query, neededSeconds: 10);

      expect(long, greaterThan(short));
    });

    test('a bonus never rescues an unrelated clip', () {
      expect(
        ClipScorer.score(_clip('city-traffic', duration: 60), 'fig tree roots',
            neededSeconds: 5),
        0,
      );
    });
  });
}
