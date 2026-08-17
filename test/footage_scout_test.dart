import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shorts_factory/shorts_factory.dart';
import 'package:test/test.dart';

/// Answers every request with a fixed status, counting the calls.
class _Canned extends http.BaseClient {
  _Canned({required this.status, this.body = '{}'});

  final int status;
  final String body;
  int calls = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    calls++;
    return http.StreamedResponse(Stream.value(utf8.encode(body)), status);
  }
}

String get _pixabayVideos => jsonEncode({
      'hits': [
        {
          'id': 5,
          'pageURL': 'https://pixabay.com/videos/id-5/',
          'duration': 12,
          'tags': 'hospital, corridor, building',
          'videos': {
            'large': {
              'url': 'https://cdn.pixabay.com/5.mp4',
              'width': 1080,
              'height': 1920,
            },
          },
        },
      ],
    });

/// Several distinct Pixabay videos, all matching the query.
String _pixabayShelf(int count) => jsonEncode({
      'hits': [
        for (var id = 1; id <= count; id++)
          {
            'id': id,
            'pageURL': 'https://pixabay.com/videos/id-$id/',
            'duration': 12,
            'tags': 'hospital, corridor, building',
            'videos': {
              'large': {
                'url': 'https://cdn.pixabay.com/$id.mp4',
                'width': 1080,
                'height': 1920,
              },
            },
          },
      ],
    });

/// Several distinct Pixabay photographs, all matching the query.
String _pixabayStills(int count) => jsonEncode({
      'hits': [
        for (var id = 1; id <= count; id++)
          {
            'id': id,
            'pageURL': 'https://pixabay.com/photos/id-$id/',
            'tags': 'hospital, corridor, building',
            'largeImageURL': 'https://cdn.pixabay.com/$id.jpg',
            'imageWidth': 2000,
            'imageHeight': 3000,
          },
      ],
    });

/// Answers by URL path, so video and photo requests can be told apart.
class _Routed extends http.BaseClient {
  _Routed(this.bodies);

  /// Path -> response body, matched exactly: Pixabay's images live at `/api/`
  /// and its videos at `/api/videos/`, so anything looser reports one as the
  /// other. A path with no entry answers 200 with an empty result, which is
  /// how a real library reports "nothing here".
  final Map<String, String> bodies;
  final Map<String, int> calls = {};

  int callsTo(String path) => calls[path] ?? 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final path = request.url.path;
    calls[path] = (calls[path] ?? 0) + 1;

    return http.StreamedResponse(
      Stream.value(utf8.encode(bodies[path] ?? '{}')),
      200,
    );
  }
}

Scene _scene() => Scene(
      index: 0,
      text: 'A line about a hospital.',
      description: 'A hospital corridor.',
      footageType: 'stock',
      searchQueries: const [
        'hospital corridor',
        'old hospital building',
        'hospital entrance',
      ],
    );

void main() {
  test('a rate-limited source does not cost the scene the other one',
      () async {
    // The failure that prompted this: Pexels spent its hourly allowance, and
    // every remaining query still queued three attempts against it.
    final pexels = _Canned(status: 429);
    final pixabay = _Canned(status: 200, body: _pixabayVideos);

    final scout = FootageScout(
      pexels: PexelsClient(apiKey: 'k', httpClient: pexels),
      pixabay: PixabayClient(apiKey: 'k', httpClient: pixabay),
      log: Logger(minLevel: LogLevel.error, useColor: false),
      includeStills: false,
    );

    final found = await scout.find(
      _scene(),
      neededSeconds: 5,
      usedClipIds: <String>{},
    );

    expect(found.clip, isNotNull,
        reason: 'Pixabay had a clip; a spent Pexels must not hide it');
    expect(found.clip!.clip.source, 'pixabay');
  });

  test('a source that says no is not asked again this run', () async {
    // A rate limit is measured in hours. Asking again for every remaining
    // query turns a spent allowance into minutes of waiting for nothing.
    final pexels = _Canned(status: 429);
    final pixabay = _Canned(status: 200, body: _pixabayVideos);

    final scout = FootageScout(
      pexels: PexelsClient(apiKey: 'k', httpClient: pexels),
      pixabay: PixabayClient(apiKey: 'k', httpClient: pixabay),
      log: Logger(minLevel: LogLevel.error, useColor: false),
      includeStills: false,
    );

    await scout.find(_scene(), neededSeconds: 5, usedClipIds: <String>{});
    final afterFirstScene = pexels.calls;

    await scout.find(_scene(), neededSeconds: 5, usedClipIds: <String>{});

    expect(pexels.calls, afterFirstScene,
        reason: 'the second scene must not retry a source already spent');
    expect(pixabay.calls, greaterThan(3),
        reason: 'the working source keeps being asked');
  });

  group('spending the request allowance', () {
    // Photographs doubled the requests per scene, and Pexels allows 200 an
    // hour. A batch of ten scripts spent the whole allowance in its first
    // minutes and ran the rest of the way without its best library.

    test('a scene with enough video never asks for photographs', () async {
      final pixabay = _Routed({'/api/videos/': _pixabayShelf(5)});
      final pexels = _Routed(const {});

      final scout = FootageScout(
        pexels: PexelsClient(apiKey: 'k', httpClient: pexels),
        pixabay: PixabayClient(apiKey: 'k', httpClient: pixabay),
        log: Logger(minLevel: LogLevel.error, useColor: false),
      );

      await scout.find(_scene(), neededSeconds: 5, usedClipIds: <String>{});

      expect(pexels.callsTo('/v1/search'), 0);
      expect(pixabay.callsTo('/api/'), 0);
    });

    test('a scene the video shelves cannot fill still gets photographs',
        () async {
      // The reason stills were added: the video libraries hold nothing of a
      // named part or a particular machine.
      final pixabay = _Routed({'/api/': _pixabayStills(3)});
      final pexels = _Routed(const {});

      final scout = FootageScout(
        pexels: PexelsClient(apiKey: 'k', httpClient: pexels),
        pixabay: PixabayClient(apiKey: 'k', httpClient: pixabay),
        log: Logger(minLevel: LogLevel.error, useColor: false),
      );

      final found =
          await scout.find(_scene(), neededSeconds: 5, usedClipIds: <String>{});

      expect(found.clip, isNotNull);
      expect(found.clip!.clip.isStill, isTrue);
    });

    test('the scarce library is asked last', () async {
      // Pixabay allows a hundred requests a minute; Pexels two hundred an
      // hour. When the generous one answers, the scarce one is left alone.
      final pixabay = _Routed({'/api/': _pixabayStills(5)});
      final pexels = _Routed(const {});

      final scout = FootageScout(
        pexels: PexelsClient(apiKey: 'k', httpClient: pexels),
        pixabay: PixabayClient(apiKey: 'k', httpClient: pixabay),
        log: Logger(minLevel: LogLevel.error, useColor: false),
      );

      await scout.find(_scene(), neededSeconds: 5, usedClipIds: <String>{});

      expect(pixabay.callsTo('/api/'), 1,
          reason: 'one query filled the shelf; the rest are not needed');
      expect(pexels.callsTo('/v1/search'), 0);
    });

    test('one clip found three times is not mistaken for three', () async {
      // Three queries about one subject routinely return the same clip, and
      // counting it three times would report a full shelf to a scene holding
      // a single option.
      final pixabay = _Routed({
        '/api/videos/': _pixabayVideos,
        '/api/': _pixabayStills(2),
      });
      final pexels = _Routed(const {});

      final scout = FootageScout(
        pexels: PexelsClient(apiKey: 'k', httpClient: pexels),
        pixabay: PixabayClient(apiKey: 'k', httpClient: pixabay),
        log: Logger(minLevel: LogLevel.error, useColor: false),
      );

      await scout.find(_scene(), neededSeconds: 5, usedClipIds: <String>{});

      expect(pixabay.callsTo('/api/'), greaterThan(0),
          reason: 'one video repeated across queries is still one video');
    });

    test('a rate limit is not retried', () async {
      // An allowance measured in hours cannot come back in two seconds, and
      // the scene paid six of them to be told again.
      final pexels = _Canned(status: 429);

      final scout = FootageScout(
        pexels: PexelsClient(apiKey: 'k', httpClient: pexels),
        log: Logger(minLevel: LogLevel.error, useColor: false),
        includeStills: false,
      );

      await scout.find(_scene(), neededSeconds: 5, usedClipIds: <String>{});

      expect(pexels.calls, 1);
    });
  });

  test('both sources failing leaves the scene empty rather than throwing',
      () async {
    // A scene with nothing found is handled upstream; an exception here would
    // take down the whole batch.
    final scout = FootageScout(
      pexels: PexelsClient(
        apiKey: 'k',
        httpClient: _Canned(status: 429),
      ),
      pixabay: PixabayClient(
        apiKey: 'k',
        httpClient: _Canned(status: 500),
      ),
      log: Logger(minLevel: LogLevel.error, useColor: false),
      includeStills: false,
    );

    final found =
        await scout.find(_scene(), neededSeconds: 5, usedClipIds: <String>{});

    expect(found.clip, isNull);
    expect(found.modelRejected, isFalse);
  });
}
