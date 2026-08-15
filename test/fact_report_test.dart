import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

ClaimVerdict _verdict(String claim, ClaimStatus status, [String? reason]) =>
    ClaimVerdict(
      claim: claim,
      status: status,
      reason: reason ?? 'because',
    );

void main() {
  group('reading a verdict off the wire', () {
    test('recognises the three statuses', () {
      expect(ClaimStatus.parse('supported'), ClaimStatus.supported);
      expect(ClaimStatus.parse('doubtful'), ClaimStatus.doubtful);
      expect(ClaimStatus.parse('contradicted'), ClaimStatus.contradicted);
    });

    test('an unknown status is treated as doubtful, never as supported', () {
      // A checker that answers something unexpected must not be able to wave
      // a claim through — the safe reading of "I do not understand" is doubt.
      expect(ClaimStatus.parse('probably fine'), ClaimStatus.doubtful);
      expect(ClaimStatus.parse(''), ClaimStatus.doubtful);
    });

    test('is not case-sensitive', () {
      expect(ClaimStatus.parse('CONTRADICTED'), ClaimStatus.contradicted);
    });
  });

  group('what a report says about a script', () {
    test('a clean script has nothing to answer for', () {
      final report = FactReport(scriptId: 1, verdicts: [
        _verdict('Coins have ridges.', ClaimStatus.supported),
      ]);

      expect(report.isClean, isTrue);
      expect(report.concerns, isEmpty);
      expect(report.problems, isEmpty);
    });

    test('a contradicted claim is worth a rewrite', () {
      final report = FactReport(scriptId: 1, verdicts: [
        _verdict('Toasters pop to the left.', ClaimStatus.contradicted,
            'Toasters eject upward; there is no left-hand ejection.'),
        _verdict('Coins have ridges.', ClaimStatus.supported),
      ]);

      expect(report.isClean, isFalse);
      expect(report.needsRewrite, isTrue);
      expect(report.concerns, hasLength(1));
    });

    test('a merely doubtful claim is shown, not rewritten', () {
      // Rewriting on doubt alone would churn every script: plenty of true
      // statements cannot be confirmed from the model's own knowledge.
      final report = FactReport(scriptId: 1, verdicts: [
        _verdict('The ridges stopped a specific crime.', ClaimStatus.doubtful),
      ]);

      expect(report.isClean, isFalse);
      expect(report.needsRewrite, isFalse);
      expect(report.concerns, hasLength(1));
    });

    test('problems carry the reason, so a rewrite knows what to fix', () {
      final report = FactReport(scriptId: 1, verdicts: [
        _verdict('Toasters pop to the left.', ClaimStatus.contradicted,
            'Toasters eject upward.'),
      ]);

      expect(report.problems.single, contains('Toasters pop to the left.'));
      expect(report.problems.single, contains('Toasters eject upward.'));
    });

    test('only contradicted claims become rewrite instructions', () {
      final report = FactReport(scriptId: 1, verdicts: [
        _verdict('Doubtful thing.', ClaimStatus.doubtful),
        _verdict('Wrong thing.', ClaimStatus.contradicted),
      ]);

      expect(report.problems, hasLength(1));
      expect(report.problems.single, contains('Wrong thing.'));
    });

    test('a report with no verdicts is not a pass', () {
      // An empty answer means the check did not happen. Treating that as
      // "clean" would silently disable fact checking whenever the checker
      // returned nothing.
      final report = FactReport(scriptId: 1, verdicts: const []);

      expect(report.isClean, isFalse);
      expect(report.checked, isFalse);
    });
  });

  test('a report survives a round trip through JSON', () {
    final report = FactReport(scriptId: 3, verdicts: [
      _verdict('A claim.', ClaimStatus.contradicted, 'A reason.'),
    ]);

    final restored = FactReport.fromJson(report.toJson());
    expect(restored.scriptId, 3);
    expect(restored.verdicts.single.status, ClaimStatus.contradicted);
    expect(restored.verdicts.single.reason, 'A reason.');
  });
}
