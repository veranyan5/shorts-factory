import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/retry.dart';

/// One downloadable stock clip.
class StockClip {
  StockClip({
    required this.id,
    required this.url,
    required this.pageUrl,
    required this.width,
    required this.height,
    required this.durationSeconds,
    this.keywords = '',
    this.source = 'pexels',
    this.isStill = false,
  });

  final int id;

  /// Direct link to the video file.
  final String url;

  /// Link to the clip's page. Its last path segment is a human-readable
  /// description of the footage — the only content signal the API returns,
  /// and what relevance scoring is built on.
  final String pageUrl;
  final int width;
  final int height;
  final int durationSeconds;

  /// Keywords describing the footage, when the provider supplies them.
  ///
  /// Pexels does not, which is why [slug] falls back to digging them out of
  /// the page URL. Pixabay returns real tags, and those describe the footage
  /// far better than a URL ever does.
  final String keywords;

  /// Which library the clip came from. Ids restart per provider, so this has
  /// to travel with the clip or two different videos collide on one number.
  final String source;

  /// A photograph rather than a moving clip.
  ///
  /// Worth having: stock libraries hold far more photographs than video, and
  /// for a subject the video shelves do not cover — a specific object, a
  /// particular machine — a still of the right thing beats a moving clip of
  /// the wrong one. The renderer pans across it so it does not read as a
  /// frozen frame.
  final bool isStill;

  /// Vertical clips need no cropping; horizontal ones lose most of the frame.
  bool get isPortrait => height > width;

  /// Identifies a clip across providers.
  ///
  /// The medium is part of it: a library numbers its photographs and its
  /// videos separately, so the same id can mean two different things.
  String get key => '$source:${isStill ? "photo" : "video"}:$id';

  /// The text that relevance is scored against.
  ///
  /// e.g. "person-walking-on-suspended-bridge-outdoors-35883343".
  String get slug {
    if (keywords.isNotEmpty) return keywords;

    final segments = pageUrl.split('/').where((s) => s.isNotEmpty);
    if (segments.isEmpty) return '';
    // Trailing numeric id carries no meaning.
    return segments.last.replaceAll(RegExp(r'-?\d+$'), '');
  }
}

/// Pexels video search. Free tier: 200 requests/hour, attribution required.
class PexelsClient {
  PexelsClient({
    required this.apiKey,
    http.Client? httpClient,
    this.landscape = false,
  }) : _http = httpClient ?? http.Client();

  final String apiKey;

  /// Which way round the finished video is.
  ///
  /// A portrait clip in a horizontal frame is either cropped to a strip of
  /// itself or set in black bars, so the shape is asked for at the library
  /// rather than fixed at the render.
  final bool landscape;

  String get _orientation => landscape ? 'landscape' : 'portrait';
  final http.Client _http;

  static const _endpoint = 'https://api.pexels.com/videos/search';

  /// Returns candidates for [query], best first.
  ///
  /// Asks for portrait orientation, but Pexels honours it loosely, so the
  /// caller still has to check [StockClip.isPortrait].
  Future<List<StockClip>> search(String query, {int perPage = 10}) async {
    final uri = Uri.parse(_endpoint).replace(queryParameters: {
      'query': query,
      'orientation': _orientation,
      'per_page': '$perPage',
    });

    final http.Response response;
    try {
      response = await _http.get(uri, headers: {'Authorization': apiKey});
    } on SocketException catch (e) {
      throw TransientFailure('Pexels search failed: ${e.message}');
    }

    if (response.statusCode == 429) {
      throw TransientFailure('Pexels rate limit reached (429).');
    }
    if (response.statusCode == 401) {
      throw PermanentFailure(
        'Pexels rejected the API key. Check PEXELS_API_KEY in .env.',
      );
    }
    if (response.statusCode >= 500) {
      throw TransientFailure('Pexels returned ${response.statusCode}.');
    }
    if (response.statusCode != 200) {
      throw PermanentFailure(
        'Pexels returned ${response.statusCode}: ${response.body}',
      );
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) return const [];

    final videos = decoded['videos'];
    if (videos is! List) return const [];

    final clips = <StockClip>[];
    for (final video in videos.whereType<Map<String, dynamic>>()) {
      final file = _bestFile(video['video_files']);
      if (file == null) continue;

      clips.add(StockClip(
        id: (video['id'] as num?)?.toInt() ?? 0,
        url: file['link'].toString(),
        pageUrl: video['url']?.toString() ?? '',
        width: (file['width'] as num?)?.toInt() ?? 0,
        height: (file['height'] as num?)?.toInt() ?? 0,
        durationSeconds: (video['duration'] as num?)?.toInt() ?? 0,
      ));
    }
    return clips;
  }

  static const _photoEndpoint = 'https://api.pexels.com/v1/search';

  /// Returns photographs for [query].
  ///
  /// Pexels describes a photograph with an `alt` sentence written by a person,
  /// which is a far better thing to score relevance against than the slug a
  /// video URL leaves behind.
  Future<List<StockClip>> searchPhotos(String query, {int perPage = 10}) async {
    final uri = Uri.parse(_photoEndpoint).replace(queryParameters: {
      'query': query,
      'orientation': _orientation,
      'per_page': '$perPage',
    });

    final http.Response response;
    try {
      response = await _http.get(uri, headers: {'Authorization': apiKey});
    } on SocketException catch (e) {
      throw TransientFailure('Pexels photo search failed: ${e.message}');
    }

    if (response.statusCode == 429) {
      throw TransientFailure('Pexels rate limit reached (429).');
    }
    if (response.statusCode == 401) {
      throw PermanentFailure(
        'Pexels rejected the API key. Check PEXELS_API_KEY in .env.',
      );
    }
    if (response.statusCode >= 500) {
      throw TransientFailure('Pexels returned ${response.statusCode}.');
    }
    if (response.statusCode != 200) {
      throw PermanentFailure(
        'Pexels returned ${response.statusCode}: ${response.body}',
      );
    }

    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) return const [];

    final photos = decoded['photos'];
    if (photos is! List) return const [];

    final clips = <StockClip>[];
    for (final photo in photos.whereType<Map<String, dynamic>>()) {
      final src = photo['src'];
      if (src is! Map) continue;

      // large2x is about 1.9k on the long edge: enough to pan across a
      // 1080x1920 frame without paying for the full-resolution original.
      final url = (src['large2x'] ?? src['large'] ?? src['original'])
          ?.toString();
      if (url == null || url.isEmpty) continue;

      clips.add(StockClip(
        id: (photo['id'] as num?)?.toInt() ?? 0,
        url: url,
        pageUrl: photo['url']?.toString() ?? '',
        width: (photo['width'] as num?)?.toInt() ?? 0,
        height: (photo['height'] as num?)?.toInt() ?? 0,
        // A still has no length of its own; it lasts as long as it is needed.
        durationSeconds: 0,
        keywords: photo['alt']?.toString() ?? '',
        isStill: true,
      ));
    }
    return clips;
  }

  /// Picks the smallest file at least 1080px on its short side — big enough
  /// for a 1080x1920 frame, small enough not to waste bandwidth.
  Map<String, dynamic>? _bestFile(Object? rawFiles) {
    if (rawFiles is! List) return null;

    final files = rawFiles
        .whereType<Map<String, dynamic>>()
        .where((file) => file['file_type'] == 'video/mp4')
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

  /// Downloads [clip] to [targetPath]. Skips the request if the file exists,
  /// which makes reruns free and keeps us inside the rate limit.
  Future<void> download(StockClip clip, String targetPath) async {
    final target = File(targetPath);
    if (target.existsSync() && target.lengthSync() > 0) return;

    target.parent.createSync(recursive: true);

    final http.Response response;
    try {
      response = await _http.get(Uri.parse(clip.url));
    } on SocketException catch (e) {
      throw TransientFailure('Clip download failed: ${e.message}');
    }

    if (response.statusCode != 200) {
      throw TransientFailure(
        'Clip download returned ${response.statusCode}.',
      );
    }

    final temp = File('$targetPath.part');
    temp.writeAsBytesSync(response.bodyBytes);
    temp.renameSync(targetPath);
  }

  void close() => _http.close();
}
