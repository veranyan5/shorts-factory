import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

void main() {
  test('reads a fade-in at the very start of a clip', () {
    // Plenty of stock clips open on black. Taken from position zero, that
    // fade becomes the opening of a scene and looks like a failed render.
    const output = '[blackdetect @ 0x14e] black_start:0 black_end:1.766667 '
        'black_duration:1.766667';

    expect(Ffmpeg.parseLeadingBlack(output), closeTo(1.766, 0.01));
  });

  test('ignores black in the middle, which is part of the footage', () {
    // A cut, a blink, a dark room. Skipping past it would throw away the
    // shot the scene was chosen for.
    const output = '[blackdetect @ 0x14e] black_start:4.2 black_end:5.0 '
        'black_duration:0.8';

    expect(Ffmpeg.parseLeadingBlack(output), 0);
  });

  test('takes the leading run even when later ones follow', () {
    const output = 'black_start:0 black_end:0.9 black_duration:0.9\n'
        'black_start:6.0 black_end:7.0 black_duration:1.0';

    expect(Ffmpeg.parseLeadingBlack(output), closeTo(0.9, 0.01));
  });

  test('tolerates a fade that starts a frame late', () {
    const output = 'black_start:0.033 black_end:1.2 black_duration:1.167';
    expect(Ffmpeg.parseLeadingBlack(output), closeTo(1.2, 0.01));
  });

  group('a probe that cannot answer must not skip footage', () {
    test('no black at all', () {
      expect(Ffmpeg.parseLeadingBlack('frame=  120 fps=0.0 q=-0.0'), 0);
    });

    test('empty output', () {
      expect(Ffmpeg.parseLeadingBlack(''), 0);
    });

    test('output that mentions black without the numbers', () {
      expect(Ffmpeg.parseLeadingBlack('blackdetect enabled'), 0);
    });
  });
}
