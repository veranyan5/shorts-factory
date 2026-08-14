import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

void main() {
  group('Idea.tryParse', () {
    test('parses a well-formed idea', () {
      final idea = Idea.tryParse({
        'title': 'Tigers have striped skin',
        'hook': 'Shave a tiger and the stripes stay.',
        'concept': 'The pattern is in the skin, not just the fur.',
        'estimated_viral_score': 87,
        'curiosity_score': 92,
        'shareability_score': 81,
        'visual_potential': 95,
      }, id: 1);

      expect(idea, isNotNull);
      expect(idea!.title, 'Tigers have striped skin');
      expect(idea.curiosityScore, 92);
    });

    test('returns null when title or hook is missing', () {
      expect(Idea.tryParse({'hook': 'no title here'}, id: 1), isNull);
      expect(Idea.tryParse({'title': 'no hook here'}, id: 1), isNull);
      expect(Idea.tryParse('not an object', id: 1), isNull);
    });

    test('clamps out-of-range scores instead of failing', () {
      final idea = Idea.tryParse({
        'title': 'a',
        'hook': 'b',
        'estimated_viral_score': 150,
        'curiosity_score': -20,
        'shareability_score': 9.6,
        'visual_potential': 'not a number',
      }, id: 1);

      expect(idea!.viralScore, 100);
      expect(idea.curiosityScore, 0);
      expect(idea.shareabilityScore, 10);
      expect(idea.visualPotential, 0);
    });

    test('survives a JSON round trip', () {
      final original = Idea.tryParse({
        'title': 'Tigers swim',
        'hook': 'Most big cats hate water. Not this one.',
        'concept': 'Tigers cool off in rivers.',
        'estimated_viral_score': 70,
        'curiosity_score': 60,
        'shareability_score': 50,
        'visual_potential': 90,
      }, id: 3)!;

      final restored = Idea.fromJson(original.toJson());

      expect(restored.id, original.id);
      expect(restored.title, original.title);
      expect(restored.visualPotential, original.visualPotential);
    });
  });
}
