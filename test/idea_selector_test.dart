import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

IdeasConfig _config({int keep = 3, double threshold = 0.6}) => IdeasConfig(
      numberOfIdeas: 100,
      batchSize: 20,
      numberOfSelectedIdeas: keep,
      duplicateThreshold: threshold,
      weights: ScoreWeights(
        viral: 0.30,
        curiosity: 0.30,
        shareability: 0.20,
        visual: 0.20,
      ),
    );

Idea _idea({
  required int id,
  required String title,
  String hook = 'placeholder hook text',
  int viral = 50,
  int curiosity = 50,
  int shareability = 50,
  int visual = 50,
}) =>
    Idea(
      id: id,
      title: title,
      hook: hook,
      concept: 'concept',
      viralScore: viral,
      curiosityScore: curiosity,
      shareabilityScore: shareability,
      visualPotential: visual,
    );

void main() {
  group('two videos about one thing', () {
    // Measured on a real batch: three ideas about the same crosswalk button
    // all survived, because their hooks were worded differently and the
    // shared subject was a quarter of one large bag of words.
    Idea button(int id, String title, String hook) => Idea(
          id: id,
          title: title,
          hook: hook,
          concept: 'A short about a button.',
          viralScore: 90 - id,
          curiosityScore: 90,
          shareabilityScore: 90,
          visualPotential: 90,
        );

    test('are caught when the titles name the same subject', () {
      final selection = IdeaSelector(_config()).select([
        button(1, 'The Traffic Button Sensor',
            'Most crosswalk buttons are a lie, but this one works.'),
        button(2, 'The Traffic Button Pedestrian Sensor',
            'Pushing that button does nothing most of the time.'),
      ]);

      expect(selection.selected, hasLength(1));
      expect(selection.duplicatesRemoved, 1);
    });

    test('are caught when a retitled idea keeps the same words', () {
      final selection = IdeaSelector(_config()).select([
        button(1, 'Crosswalk Button Deception',
            'Pushing that crosswalk button does absolutely nothing.'),
        button(2, 'Pushing Crosswalk Button Deception',
            'That crosswalk button does absolutely nothing at all.'),
      ]);

      expect(selection.selected, hasLength(1));
    });

    test('word overlap cannot catch a subject worded differently', () {
      // Documented rather than asserted away: these two are the same video,
      // and no amount of comparing words says so. Catching this needs a model
      // reading the ideas, not a set intersection.
      final selection = IdeaSelector(_config()).select([
        button(1, 'The Traffic Button Sensor',
            'Most crosswalk buttons are a lie, but this one works.'),
        button(2, 'Crosswalk Button Deception',
            'Pushing that walk signal does absolutely nothing.'),
      ]);

      expect(selection.selected, hasLength(2),
          reason: 'a known limit, not a passing case');
    });

    test('different subjects both survive', () {
      final selection = IdeaSelector(_config()).select([
        button(1, 'The Traffic Button Sensor', 'Buttons are often a lie.'),
        button(2, 'Manhole Shape', 'Manhole covers cannot fall in.'),
      ]);

      expect(selection.selected, hasLength(2));
      expect(selection.duplicatesRemoved, 0);
    });
  });

  group('IdeaSelector', () {
    test('ranks by the weighted composite score', () {
      final result = IdeaSelector(_config()).select([
        _idea(id: 1, title: 'tigers hunt alone at night', viral: 10),
        _idea(id: 2, title: 'whales sleep standing upright', viral: 100),
      ]);

      expect(result.selected.first.title, 'whales sleep standing upright');
      // 100*0.30 + 50*0.30 + 50*0.20 + 50*0.20 = 65
      expect(result.selected.first.finalScore, closeTo(65.0, 0.001));
    });

    test('drops near-duplicates and keeps the higher-scoring one', () {
      final result = IdeaSelector(_config()).select([
        _idea(id: 1, title: 'tigers cannot actually purr loudly', viral: 40),
        _idea(id: 2, title: 'tigers cannot actually purr loudly', viral: 90),
        _idea(id: 3, title: 'penguins propose with smooth pebbles'),
      ]);

      expect(result.duplicatesRemoved, 1);
      expect(result.selected.length, 2);
      expect(result.selected.first.viralScore, 90);
    });

    test('keeps distinct ideas that merely share a common word', () {
      final result = IdeaSelector(_config()).select([
        _idea(id: 1, title: 'tigers swim across wide rivers'),
        _idea(id: 2, title: 'tigers have striped skin underneath'),
      ]);

      expect(result.duplicatesRemoved, 0);
      expect(result.selected.length, 2);
    });

    test('caps the result at number_of_selected_ideas', () {
      const subjects = [
        'volcanoes',
        'glaciers',
        'antibiotics',
        'submarines',
        'earthquakes',
        'satellites',
        'jellyfish',
        'permafrost',
      ];
      final ideas = [
        for (var i = 0; i < subjects.length; i++)
          _idea(id: i, title: subjects[i], hook: 'hook about ${subjects[i]}'),
      ];

      expect(IdeaSelector(_config(keep: 5)).select(ideas).selected.length, 5);
    });

    test('renumbers selected ideas contiguously from 1', () {
      final result = IdeaSelector(_config()).select([
        _idea(id: 77, title: 'alpha subject about volcanoes', viral: 90),
        _idea(id: 91, title: 'beta subject about glaciers', viral: 80),
      ]);

      expect(result.selected.map((idea) => idea.id), [1, 2]);
    });
  });
}
