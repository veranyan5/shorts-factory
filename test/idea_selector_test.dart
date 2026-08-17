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
  String field = '',
}) =>
    Idea(
      id: id,
      title: title,
      field: field,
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

  group('one video per field', () {
    // A batch written on one subject repeats itself however carefully the
    // ideas are worded: ten videos across six shop fixtures came out as three
    // about trolleys and two about scanners. Spreading the batch across
    // fields removes the arithmetic that causes it.

    // Deliberately unrelated wording, so nothing here is dropped as a
    // near-duplicate and the only rule under test is the one about fields.
    const distinct = [
      ('Sparrow bones', 'Sparrow bones hold air where marrow should be.'),
      ('Kettle scale', 'Limescale grows fastest exactly where heat gathers.'),
      ('Viaduct arches', 'Roman arches carry weight sideways, into the ground.'),
      ('Beetle shells', 'A beetle wing case is folded origami, not armour.'),
      ('Anchor flukes', 'An anchor does not hold by weight but by digging in.'),
      ('Compass needles', 'Magnetic north wanders far enough to redraw maps.'),
    ];

    Idea scored(int id, String field, int score) => _idea(
          id: id,
          title: distinct[id - 1].$1,
          hook: distinct[id - 1].$2,
          viral: score,
          curiosity: score,
          shareability: score,
          visual: score,
          field: field,
        );

    test('takes the best idea from each field', () {
      final selected = IdeaSelector(_config(keep: 3)).select([
        scored(1, 'birds', 60),
        scored(2, 'birds', 90),
        scored(3, 'cars and driving', 70),
        scored(4, 'cars and driving', 50),
        scored(5, 'bridges, tunnels and roads', 80),
      ]).selected;

      expect(selected.map((i) => i.field),
          ['birds', 'bridges, tunnels and roads', 'cars and driving']);
      expect(selected.map((i) => i.title), contains('Kettle scale'),
          reason: 'the stronger of the two bird ideas');
    });

    test('a stronger idea does not take a second slot from its field', () {
      // The whole point: the top three by score are all birds.
      final selected = IdeaSelector(_config(keep: 2)).select([
        scored(1, 'birds', 95),
        scored(2, 'birds', 94),
        scored(3, 'birds', 93),
        scored(4, 'insects', 40),
      ]).selected;

      expect(selected.map((i) => i.field), ['birds', 'insects']);
    });

    test('a thin field costs the batch nothing', () {
      // Only two fields are on offer and three videos are wanted. A batch of
      // two spread perfectly is worth less than three with a repeat.
      final selected = IdeaSelector(_config(keep: 3)).select([
        scored(1, 'birds', 90),
        scored(2, 'birds', 80),
        scored(3, 'insects', 70),
      ]).selected;

      expect(selected, hasLength(3));
      expect(selected.map((i) => i.field), ['birds', 'insects', 'birds']);
    });

    test('a batch on one subject is selected as it always was', () {
      // Ideas carry no field then, and every one of them would otherwise
      // count as the same field and the batch would come out as one video.
      final selected = IdeaSelector(_config(keep: 3)).select([
        _idea(id: 1, title: 'Alpha', hook: 'One distinct hook about alpha.'),
        _idea(id: 2, title: 'Beta', hook: 'Another hook, on beta instead.'),
        _idea(id: 3, title: 'Gamma', hook: 'A third, concerning gamma alone.'),
      ]).selected;

      expect(selected, hasLength(3));
    });

    test('a duplicate is reported once, not once per pass', () {
      final result = IdeaSelector(_config(keep: 3)).select([
        scored(1, 'birds', 90),
        _idea(
          id: 2,
          title: 'Sparrow bones',
          hook: 'Sparrow bones hold air where marrow should be.',
          field: 'birds',
        ),
        scored(3, 'insects', 70),
      ]);

      expect(result.duplicatesRemoved, 1);
    });
  });
}
