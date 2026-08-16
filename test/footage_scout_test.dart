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
