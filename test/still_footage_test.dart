import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

class _Fake extends http.BaseClient {
  _Fake(this.body);

  final String body;
  Uri? seen;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    seen = request.url;
    return http.StreamedResponse(Stream.value(utf8.encode(body)), 200);
  }
}

StockClip _clip({
  required String slug,
  bool isStill = false,
  int duration = 12,
  int width = 1080,
  int height = 1920,
}) =>
    StockClip(
      id: slug.hashCode,
      url: 'https://example.com/x',
      pageUrl: 'https://www.pexels.com/video/$slug-1/',
      width: width,
      height: height,
      durationSeconds: duration,
      isStill: isStill,
    );

void main() {
  group('identifying a clip', () {
    test('a photo and a video with the same id are different things', () {
      // Libraries number their photographs and their videos separately, so
      // without the medium one would be skipped as "already used".
      final photo = _clip(slug: 'car engine', isStill: true);
      final video = _clip(slug: 'car engine');

      expect(photo.key, isNot(video.key));
      expect(photo.key, contains('photo'));
      expect(video.key, contains('video'));
    });
  });

  group('scoring a still against a clip', () {
    const query = 'car engine bay';

    test('a video wins when both show the subject', () {
      final video = ClipScorer.score(_clip(slug: 'car-engine-bay'), query,
          neededSeconds: 5);
      final photo = ClipScorer.score(
          _clip(slug: 'car-engine-bay', isStill: true), query,
          neededSeconds: 5);

      expect(video, greaterThan(photo));
    });

    test('a relevant still beats an irrelevant video by a wide margin', () {
      // This is the case that motivated stills at all: a line about brake
      // fluid was illustrated with boiling water, because that is what the
      // video shelves had.
      final rightPhoto = ClipScorer.score(
          _clip(slug: 'car-engine-bay-mechanic', isStill: true), query,
          neededSeconds: 5);
      final wrongVideo = ClipScorer.score(
          _clip(slug: 'boiling-water-kettle'), query,
          neededSeconds: 5);

      expect(rightPhoto, greaterThan(wrongVideo));
    });

    test('the penalty only breaks ties, it does not rule stills out', () {
      final photo = ClipScorer.score(
          _clip(slug: 'car-engine-bay', isStill: true), query,
          neededSeconds: 5);

      expect(photo, greaterThan(0.5),
          reason: 'a fully matching still must remain a serious candidate');
    });
  });

  group('reading photographs off the wire', () {
    test('Pexels alt text becomes what relevance is scored against', () async {
      // A sentence written by a person beats the slug left in a video URL.
      final fake = _Fake(jsonEncode({
        'photos': [
          {
            'id': 42,
            'url': 'https://www.pexels.com/photo/42/',
            'width': 4000,
            'height': 6000,
            'alt': 'Detailed view of a Honda engine bay',
            'src': {'large2x': 'https://images.pexels.com/42.jpg'},
          },
        ],
      }));

      final clips = await PexelsClient(apiKey: 'k', httpClient: fake)
          .searchPhotos('car engine bay');

      expect(clips.single.isStill, isTrue);
      expect(clips.single.slug, contains('engine bay'));
      expect(clips.single.durationSeconds, 0);
    });

    test('a photo with no usable file is skipped', () async {
      final fake = _Fake(jsonEncode({
        'photos': [
          {'id': 1, 'alt': 'x', 'src': <String, dynamic>{}},
        ],
      }));

      expect(
        await PexelsClient(apiKey: 'k', httpClient: fake).searchPhotos('x'),
        isEmpty,
      );
    });

    test('Pixabay images ask for vertical ones', () async {
      // The video endpoint has no orientation filter; the image one does, so
      // the candidates arrive already shaped for the frame.
      final fake = _Fake(jsonEncode({'hits': <dynamic>[]}));
      await PixabayClient(apiKey: 'k', httpClient: fake).searchImages('cars');

      expect(fake.seen!.queryParameters['orientation'], 'vertical');
      expect(fake.seen!.queryParameters['image_type'], 'photo');
    });

    test('a Pixabay image carries its tags and its source', () async {
      final fake = _Fake(jsonEncode({
        'hits': [
          {
            'id': 7,
            'pageURL': 'https://pixabay.com/photos/id-7/',
            'imageWidth': 4000,
            'imageHeight': 6000,
            'tags': 'car, engine, mechanic',
            'largeImageURL': 'https://cdn.pixabay.com/7.jpg',
          },
        ],
      }));

      final clip = (await PixabayClient(apiKey: 'k', httpClient: fake)
              .searchImages('cars'))
          .single;

      expect(clip.isStill, isTrue);
      expect(clip.source, 'pixabay');
      expect(clip.slug, contains('mechanic'));
    });
  });
}
