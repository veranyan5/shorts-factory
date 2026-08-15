import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// Answers with a canned body and records the URL it was asked for.
class _Fake extends http.BaseClient {
  _Fake(this.body, {this.status = 200});

  final String body;
  final int status;
  Uri? seen;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    seen = request.url;
    return http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      status,
    );
  }
}

String _hits(List<Map<String, dynamic>> hits) => jsonEncode({
      'total': hits.length,
      'totalHits': hits.length,
      'hits': hits,
    });

Map<String, dynamic> _hit({
  int id = 1,
  String tags = 'ocean, waves, water',
  int duration = 12,
  int width = 1080,
  int height = 1920,
}) =>
    {
      'id': id,
      'pageURL': 'https://pixabay.com/videos/id-$id/',
      'duration': duration,
      'tags': tags,
      'videos': {
        'large': {
          'url': 'https://cdn.pixabay.com/video/$id/large.mp4',
          'width': width,
          'height': height,
        },
        'small': {
          'url': 'https://cdn.pixabay.com/video/$id/small.mp4',
          'width': width ~/ 2,
          'height': height ~/ 2,
        },
      },
    };

PixabayClient _client(_Fake fake) =>
    PixabayClient(apiKey: 'test-key', httpClient: fake);

void main() {
  test('reads clips out of the reply', () async {
    final fake = _Fake(_hits([_hit(id: 7, duration: 15)]));
    final clips = await _client(fake).search('ocean waves');

    expect(clips, hasLength(1));
    expect(clips.single.id, 7);
    expect(clips.single.durationSeconds, 15);
    expect(clips.single.url, contains('large.mp4'));
  });

  test('scores on the tags, which say more than a URL ever could', () async {
    // Pexels only exposes a slug in the page URL. Pixabay hands over real
    // keywords, and relevance scoring reads exactly this field.
    final fake = _Fake(_hits([_hit(tags: 'ocean, waves, storm')]));
    final clips = await _client(fake).search('storm');

    expect(clips.single.slug, contains('ocean'));
    expect(clips.single.slug, contains('storm'));
  });

  test('marks where the clip came from', () async {
    // Ids restart per provider, so the source has to travel with the clip or
    // two different videos can collide on the same number.
    final fake = _Fake(_hits([_hit(id: 1)]));
    final clips = await _client(fake).search('anything');

    expect(clips.single.source, 'pixabay');
    expect(clips.single.key, isNot('1'));
    expect(clips.single.key, contains('pixabay'));
  });

  test('sends the key as a query parameter, the way Pixabay wants', () async {
    final fake = _Fake(_hits([]));
    await _client(fake).search('rain');

    expect(fake.seen!.queryParameters['key'], 'test-key');
    expect(fake.seen!.queryParameters['q'], 'rain');
  });

  group('failures are typed the way the retry logic expects', () {
    test('a rate limit is worth retrying', () {
      final fake = _Fake('', status: 429);
      expect(_client(fake).search('x'), throwsA(isA<TransientFailure>()));
    });

    test('a server error is worth retrying', () {
      final fake = _Fake('', status: 502);
      expect(_client(fake).search('x'), throwsA(isA<TransientFailure>()));
    });

    test('a bad key is not', () {
      // Retrying a rejected key just burns the rate limit.
      final fake = _Fake('', status: 400);
      expect(_client(fake).search('x'), throwsA(isA<PermanentFailure>()));
    });
  });

  test('a reply with no hits is empty, not an error', () async {
    final fake = _Fake(_hits([]));
    expect(await _client(fake).search('nothing'), isEmpty);
  });

  test('a hit with no usable video file is skipped', () async {
    final fake = _Fake(jsonEncode({
      'hits': [
        {'id': 1, 'tags': 'x', 'duration': 5, 'videos': <String, dynamic>{}},
      ],
    }));

    expect(await _client(fake).search('x'), isEmpty);
  });

  test('garbage instead of JSON does not take the run down', () {
    final fake = _Fake('<html>gateway</html>');
    expect(_client(fake).search('x'), throwsA(isA<TransientFailure>()));
  });
}
