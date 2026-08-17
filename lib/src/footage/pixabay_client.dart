import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/retry.dart';
import 'pexels_client.dart';

/// Pixabay video search. Free, no attribution required, 100 requests/minute.
///
/// Runs alongside Pexels rather than instead of it: a scene only gets footage
/// that actually matches if a matching clip exists somewhere, and two
/// libraries are searched for the price of one extra request.
///
/// It also returns real keywords per clip, where Pexels leaves only a page
/// URL to guess from — so its candidates score on what the footage shows
/// rather than on whatever words survived in a slug.
class PixabayClient {
  PixabayClient({
    required this.apiKey,
    http.Client? httpClient,
    this.landscape = false,
  }) : _http = httpClient ?? http.Client();

  final String apiKey;

  /// Which way round the finished video is. See [PexelsClient.landscape].
  final bool landscape;
  final http.Client _http;

  static const _endpoint = 'https://pixabay.com/api/videos/';

  /// Returns candidates for [query], best first.
  ///
  /// The video endpoint has no orientation filter, so vertical clips are not
  /// requested — the caller filters on [StockClip.isPortrait] as it already
  /// does for Pexels, which honours the filter only loosely anyway.
  Future<List<StockClip>> search(String query, {int perPage = 10}) async {
    final uri = Uri.parse(_endpoint).replace(queryParameters: {
      'key': apiKey,
      'q': query,
      // Pixabay rejects anything under 3.
      'per_page': '${perPage < 3 ? 3 : perPage}',
      'safesearch': 'true',
    });

    final http.Response response;
    try {
      response = await _http.get(uri);
    } on SocketException catch (e) {
      throw TransientFailure('Pixabay search failed: ${e.message}');
    }

    if (response.statusCode == 429) {
      throw TransientFailure('Pixabay rate limit reached (429).');
    }
    if (response.statusCode >= 500) {
      throw TransientFailure('Pixabay returned ${response.statusCode}.');
    }
    if (response.statusCode != 200) {
      // Pixabay answers a rejected key with 400, not 401. Retrying it would
      // only burn through the rate limit.
      throw PermanentFailure(
        'Pixabay returned ${response.statusCode}. Check PIXABAY_API_KEY '
        'in .env. Body: ${response.body}',
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException catch (e) {
      throw TransientFailure('Pixabay returned unreadable JSON: ${e.message}');
    }
    if (decoded is! Map<String, dynamic>) return const [];

    final hits = decoded['hits'];
    if (hits is! List) return const [];

    final clips = <StockClip>[];
    for (final hit in hits.whereType<Map<String, dynamic>>()) {
      final file = _bestFile(hit['videos']);
      if (file == null) continue;

      clips.add(StockClip(
        id: (hit['id'] as num?)?.toInt() ?? 0,
        url: file['url'].toString(),
        pageUrl: hit['pageURL']?.toString() ?? '',
        width: (file['width'] as num?)?.toInt() ?? 0,
        height: (file['height'] as num?)?.toInt() ?? 0,
        durationSeconds: (hit['duration'] as num?)?.toInt() ?? 0,
        keywords: hit['tags']?.toString() ?? '',
        source: 'pixabay',
      ));
    }
    return clips;
  }

  static const _imageEndpoint = 'https://pixabay.com/api/';

  /// Returns photographs for [query].
  ///
  /// Unlike the video endpoint, this one filters by orientation, so the
  /// candidates come back already shaped for a vertical frame.
  Future<List<StockClip>> searchImages(String query, {int perPage = 10}) async {
    final uri = Uri.parse(_imageEndpoint).replace(queryParameters: {
      'key': apiKey,
      'q': query,
      'image_type': 'photo',
      'orientation': landscape ? 'horizontal' : 'vertical',
      'per_page': '${perPage < 3 ? 3 : perPage}',
      'safesearch': 'true',
    });

    final http.Response response;
    try {
      response = await _http.get(uri);
    } on SocketException catch (e) {
      throw TransientFailure('Pixabay image search failed: ${e.message}');
    }

    if (response.statusCode == 429) {
      throw TransientFailure('Pixabay rate limit reached (429).');
    }
    if (response.statusCode >= 500) {
      throw TransientFailure('Pixabay returned ${response.statusCode}.');
    }
    if (response.statusCode != 200) {
      throw PermanentFailure(
        'Pixabay returned ${response.statusCode}. Check PIXABAY_API_KEY '
        'in .env. Body: ${response.body}',
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException catch (e) {
      throw TransientFailure('Pixabay returned unreadable JSON: ${e.message}');
    }
    if (decoded is! Map<String, dynamic>) return const [];

    final hits = decoded['hits'];
    if (hits is! List) return const [];

    final clips = <StockClip>[];
    for (final hit in hits.whereType<Map<String, dynamic>>()) {
      final url = (hit['largeImageURL'] ?? hit['webformatURL'])?.toString();
      if (url == null || url.isEmpty) continue;

      clips.add(StockClip(
        id: (hit['id'] as num?)?.toInt() ?? 0,
        url: url,
        pageUrl: hit['pageURL']?.toString() ?? '',
        width: (hit['imageWidth'] as num?)?.toInt() ?? 0,
        height: (hit['imageHeight'] as num?)?.toInt() ?? 0,
        durationSeconds: 0,
        keywords: hit['tags']?.toString() ?? '',
        source: 'pixabay',
        isStill: true,
      ));
    }
    return clips;
  }

  /// Picks the smallest rendition at least 1080px on its short side — big
  /// enough for a 1080x1920 frame, small enough not to waste bandwidth.
  ///
  /// Pixabay returns a fixed set of named sizes rather than a list.
  Map<String, dynamic>? _bestFile(Object? rawVideos) {
    if (rawVideos is! Map<String, dynamic>) return null;

    final files = rawVideos.values
        .whereType<Map<String, dynamic>>()
        .where((file) => file['url']?.toString().isNotEmpty ?? false)
        .toList();
    if (files.isEmpty) return null;

    int shortSide(Map<String, dynamic> file) {
      final w = (file['width'] as num?)?.toInt() ?? 0;
      final h = (file['height'] as num?)?.toInt() ?? 0;
      return w < h ? w : h;
    }

    files.sort((a, b) => shortSide(a).compareTo(shortSide(b)));
    return files.firstWhere(
      (file) => shortSide(file) >= 1080,
      orElse: () => files.last,
    );
  }

  void close() => _http.close();
}
