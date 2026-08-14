import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

VoiceClip _clip(String text, double seconds, {List<WordTiming>? words}) =>
    VoiceClip(
      index: 0,
      path: '/tmp/voice.wav',
      seconds: seconds,
      text: text,
      words: words,
    );

void main() {
  group('estimated timings', () {
    test('splits the scene across its words', () {
      final timings = _clip('one two three', 3.0).wordTimings;

      expect(timings.map((w) => w.text), ['one', 'two', 'three']);
      expect(timings.first.start, 0);
    });

    test('covers the whole scene with no gap or overrun', () {
      final timings = _clip('alpha beta gamma delta', 4.0).wordTimings;

      expect(timings.last.end, closeTo(4.0, 0.001));
      for (var i = 1; i < timings.length; i++) {
        expect(timings[i].start, closeTo(timings[i - 1].end, 0.001));
      }
    });

    test('gives a longer word more time than a short one', () {
      final timings = _clip('a extraordinarily', 2.0).wordTimings;

      expect(timings[1].seconds, greaterThan(timings[0].seconds));
    });

    test('handles a single word', () {
      final timings = _clip('word', 1.5).wordTimings;

      expect(timings.single.start, 0);
      expect(timings.single.end, closeTo(1.5, 0.001));
    });

    test('is empty for blank narration', () {
      expect(_clip('   ', 1.0).wordTimings, isEmpty);
    });

    test('ignores repeated whitespace', () {
      expect(_clip('one   two', 2.0).wordTimings.length, 2);
    });
  });

  group('reported timings', () {
    test('are used as-is when the backend provides them', () {
      // A backend that reports real alignment must win over the estimate.
      final reported = [
        WordTiming(text: 'one', start: 0, end: 0.4),
        WordTiming(text: 'two', start: 0.4, end: 2.0),
      ];
      final timings = _clip('one two', 2.0, words: reported).wordTimings;

      expect(timings.first.end, 0.4);
      expect(timings.last.seconds, closeTo(1.6, 0.001));
    });

    test('an empty report falls back to the estimate', () {
      final timings = _clip('one two', 2.0, words: const []).wordTimings;

      expect(timings.length, 2);
    });
  });
}
