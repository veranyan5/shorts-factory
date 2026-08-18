import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/logger.dart';
import '../core/retry.dart';
import '../models/youtube_metadata.dart';
import 'youtube_auth.dart';

/// One video that made it onto the channel.
class PublishedVideo {
  PublishedVideo({
    required this.scriptId,
    required this.videoId,
    required this.title,
    required this.privacyStatus,
    required this.uploadedAt,
    this.manual = false,
  });

  final int scriptId;
  final String videoId;
  final String title;
  final String privacyStatus;
  final DateTime uploadedAt;

  /// Uploaded by hand through the website rather than the API. Recorded so a
  /// later run does not publish it a second time — and excluded from the
  /// daily count, because a manual upload spends no API quota.
  final bool manual;

  String get url => videoId.isEmpty
      ? 'uploaded by hand'
      : 'https://youtube.com/watch?v=$videoId';
  String get studioUrl => 'https://studio.youtube.com/video/$videoId/edit';

  Map<String, dynamic> toJson() => {
        'script_id': scriptId,
        'video_id': videoId,
        'title': title,
        'privacy_status': privacyStatus,
        'uploaded_at': uploadedAt.toIso8601String(),
        'manual': manual,
        'url': url,
      };

  static PublishedVideo fromJson(Map<String, dynamic> json) => PublishedVideo(
        scriptId: (json['script_id'] as num?)?.toInt() ?? 0,
        videoId: json['video_id']?.toString() ?? '',
        title: json['title']?.toString() ?? '',
        privacyStatus: json['privacy_status']?.toString() ?? 'private',
        uploadedAt:
            DateTime.tryParse(json['uploaded_at']?.toString() ?? '') ??
                DateTime.now(),
        manual: json['manual'] == true,
      );
}

/// Uploads finished videos to YouTube.
///
/// The API charges 1600 quota units per upload against a default daily
/// allowance of 10,000, so six videos a day is the ceiling until Google
/// grants more. That limit is enforced here rather than discovered halfway
/// through a batch, when half the videos would already be up.
class YoutubeUploader {
  YoutubeUploader({
    required this.auth,
    required this.log,
    this.privacyStatus = 'private',
    this.categoryId = '27',
    http.Client? httpClient,
  }) : _http = httpClient ?? http.Client();

  final YoutubeAuth auth;
  final Logger log;

  /// `private`, `unlisted` or `public`. An API project that has not passed
  /// Google's audit has every upload forced to private regardless.
  final String privacyStatus;

  /// YouTube category. 27 is Education, 24 Entertainment, 22 People & Blogs.
  final String categoryId;

  final http.Client _http;

  /// One upload costs 1600 of the 10,000 daily units.
  static const dailyUploadLimit = 6;

  static const _uploadEndpoint =
      'https://www.googleapis.com/upload/youtube/v3/videos';

  /// Uploads [videoPath] and returns the created video.
  /// Uploads [videoPath].
  ///
  /// [publishAt] schedules the moment the video becomes visible. YouTube only
  /// honours it on a private upload — a public video has nothing left to
  /// schedule — so privacy is forced for those, whatever was configured.
  Future<PublishedVideo> upload({
    required YoutubeMetadata metadata,
    required String videoPath,
    DateTime? publishAt,
  }) async {
    final file = File(videoPath);
    if (!file.existsSync()) {
      throw PermanentFailure('Missing video file: $videoPath');
    }

    final token = await auth.accessToken();
    final bytes = file.lengthSync();

    // Step one: describe the video and get a URL to send the bytes to.
    final start = await _http.post(
      Uri.parse('$_uploadEndpoint?uploadType=resumable&part=snippet,status'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json; charset=UTF-8',
        'X-Upload-Content-Length': '$bytes',
        'X-Upload-Content-Type': 'video/mp4',
      },
      body: jsonEncode({
        'snippet': {
          'title': metadata.title,
          'description': metadata.descriptionForUpload,
          'tags': metadata.hashtags,
          'categoryId': categoryId,
        },
        'status': {
          'privacyStatus': publishAt == null ? privacyStatus : 'private',
          // Required by law in several markets; the API rejects an upload
          // that does not state it either way.
          'selfDeclaredMadeForKids': false,
          if (publishAt != null) 'publishAt': formatPublishAt(publishAt),
        },
      }),
    );

    if (start.statusCode == 403 && start.body.contains('quotaExceeded')) {
      throw PermanentFailure(
        'YouTube daily quota is spent. The default allowance covers '
        '$dailyUploadLimit uploads a day; the rest have to wait for the '
        'reset (midnight Pacific time).',
      );
    }
    if (start.statusCode == 401) {
      throw PermanentFailure(explain401(start.body));
    }
    if (start.statusCode >= 500) {
      throw TransientFailure('YouTube returned ${start.statusCode}.');
    }
    if (start.statusCode != 200) {
      throw PermanentFailure(explainRefusal(start.statusCode, start.body));
    }

    final location = start.headers['location'];
    if (location == null) {
      throw PermanentFailure('YouTube did not return an upload URL.');
    }

    // Step two: send the file itself.
    final put = await _http.put(
      Uri.parse(location),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'video/mp4',
        'Content-Length': '$bytes',
      },
      body: file.readAsBytesSync(),
    );

    if (put.statusCode >= 500) {
      throw TransientFailure('Upload interrupted (${put.statusCode}).');
    }
    if (put.statusCode != 200 && put.statusCode != 201) {
      throw PermanentFailure(
        'Upload failed (${put.statusCode}): ${put.body}',
      );
    }

    final created = jsonDecode(put.body) as Map<String, dynamic>;
    final status = created['status'] as Map<String, dynamic>?;

    return PublishedVideo(
      scriptId: metadata.scriptId,
      videoId: created['id'].toString(),
      title: metadata.title,
      // What YouTube actually applied, which may not be what was asked for.
      privacyStatus: status?['privacyStatus']?.toString() ?? privacyStatus,
      uploadedAt: DateTime.now(),
    );
  }

  /// Formats a publish time the way the API expects it.
  ///
  /// RFC 3339 in UTC. Sending a local time without an offset would schedule
  /// the video hours away from where it was meant to land, and nothing would
  /// report an error — it would simply appear at the wrong time.
  static String formatPublishAt(DateTime at) {
    final utc = at.toUtc();
    String two(int n) => n.toString().padLeft(2, '0');

    return '${utc.year}-${two(utc.month)}-${two(utc.day)}'
        'T${two(utc.hour)}:${two(utc.minute)}:${two(utc.second)}Z';
  }

  /// Turns Google's 401 into something that names the actual problem.
  ///
  /// The generic "rejected the token" reading sends people round the
  /// sign-in loop forever, when the usual cause is an account that simply
  /// has no channel to upload to.
  static String explain401(String body) {
    final reason = _errorReason(body);

    switch (reason) {
      case 'youtubeSignupRequired':
        return 'That Google account has no YouTube channel, so there is '
            'nowhere to upload to. Open youtube.com signed in as that '
            'account, create a channel, then run --youtube-login again. '
            'If your channel is a Brand Account, pick it on the channel '
            'screen during sign-in.';
      case 'authError':
      case 'invalidCredentials':
        return 'YouTube rejected the credentials. Sign in again: '
            'dart run :shorts_factory --youtube-login';
      default:
        return 'YouTube returned 401'
            '${reason == null ? '' : ' ($reason)'}: $body';
    }
  }

  /// Explains a refusal in terms of what actually has to change.
  static String explainRefusal(int status, String body) {
    if (_errorReason(body) == 'uploadLimitExceeded') {
      return 'The channel has hit its own daily upload limit — this is a '
          'YouTube limit on the channel, not the API quota in Cloud Console, '
          'and no project setting affects it. It counts a rolling 24 hours, '
          'and it is tighter on young channels and on bursts of uploads. '
          'Wait for it to roll off, or put the rest up by hand.';
    }
    return 'YouTube refused the upload ($status): $body';
  }

  static String? _errorReason(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      final errors = (decoded['error'] as Map?)?['errors'];
      if (errors is List && errors.isNotEmpty) {
        return (errors.first as Map)['reason']?.toString();
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  /// Videos already on the channel, so a rerun never publishes a duplicate.
  static Map<int, PublishedVideo> load(String path) {
    final file = File(path);
    if (!file.existsSync()) return {};
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return {};
      final list = decoded['videos'];
      if (list is! List) return {};
      return {
        for (final node in list.whereType<Map<String, dynamic>>())
          PublishedVideo.fromJson(node).scriptId:
              PublishedVideo.fromJson(node),
      };
    } on FormatException {
      return {};
    }
  }

  /// Writes the batch's publish log.
  ///
  /// Shared by the terminal and the app for the same reason as the approvals
  /// file: two writers must agree on its shape, and one function is the only
  /// way to be sure of that.
  static void save(String path, Map<int, PublishedVideo> videos) {
    final ordered = videos.values.toList()
      ..sort((a, b) => a.scriptId.compareTo(b.scriptId));

    final file = File(path);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
      'updated_at': DateTime.now().toIso8601String(),
      'count': ordered.length,
      'videos': ordered.map((v) => v.toJson()).toList(),
    }));
  }

  /// Every upload ever made, oldest first.
  ///
  /// A list, not a map: script ids restart at 1 in every batch, so keying by
  /// id would make each new batch overwrite the last one's history.
  static List<PublishedVideo> loadHistory(String path) {
    final file = File(path);
    if (!file.existsSync()) return [];
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return [];
      final list = decoded['uploads'];
      if (list is! List) return [];
      return list
          .whereType<Map<String, dynamic>>()
          .map(PublishedVideo.fromJson)
          .toList();
    } on FormatException {
      return [];
    }
  }

  /// Records an upload permanently, so a new batch cannot reset the tally.
  static void appendHistory(String path, PublishedVideo video) {
    final all = loadHistory(path)..add(video);
    final file = File(path);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
      'updated_at': DateTime.now().toIso8601String(),
      'count': all.length,
      'uploads': all.map((v) => v.toJson()).toList(),
    }));
  }

  /// How many API uploads were made since the quota last reset.
  ///
  /// Google resets at midnight Pacific, not on a rolling 24-hour window. A
  /// rolling window is stricter than the real rule: uploads finished at 19:00
  /// would block the next run until 19:00 the following day, when in fact the
  /// allowance came back hours earlier.
  ///
  /// Videos put up by hand are excluded: they cost no quota, so counting them
  /// would shrink the automated allowance for no reason.
  static int uploadedToday(
    Iterable<PublishedVideo> published, {
    DateTime? now,
  }) {
    final cutoff = quotaResetBefore(now ?? DateTime.now());
    return published
        .where((v) => !v.manual && v.uploadedAt.toUtc().isAfter(cutoff))
        .length;
  }

  /// Uploads inside the trailing 24 hours, counting every one of them.
  ///
  /// A different window from [uploadedToday], and deliberately so. That one
  /// models the API quota, which resets at midnight Pacific and is not spent
  /// by uploads made through the website. This one models the channel's own
  /// upload limit, which rolls continuously and counts everything that
  /// reached the channel — a video dragged onto youtube.com fills the same
  /// bucket as one this pipeline sent.
  static List<PublishedVideo> uploadsInLastDay(
    Iterable<PublishedVideo> history, {
    DateTime? now,
  }) {
    final cutoff = (now ?? DateTime.now()).toUtc().subtract(rollingWindow);
    return history
        .where((v) => v.uploadedAt.toUtc().isAfter(cutoff))
        .toList()
      ..sort((a, b) => a.uploadedAt.compareTo(b.uploadedAt));
  }

  /// The window the channel limit counts over.
  static const rollingWindow = Duration(hours: 24);

  /// When the next upload becomes possible, given a ceiling of [limit].
  ///
  /// The oldest upload still inside the window is the one whose leaving frees
  /// a place, so the answer is that upload's time plus the window. Null when
  /// there is room already.
  static DateTime? nextFreeSlot(
    Iterable<PublishedVideo> history, {
    required int limit,
    DateTime? now,
  }) {
    final recent = uploadsInLastDay(history, now: now);
    if (recent.length < limit) return null;

    // With more inside the window than the ceiling allows, waiting for the
    // oldest alone is not enough: enough of them have to age out to get back
    // under the ceiling.
    final mustLeave = recent.length - limit + 1;
    return recent[mustLeave - 1].uploadedAt.toUtc().add(rollingWindow);
  }

  /// What the channel actually allowed, learned from a refusal.
  ///
  /// The published limit is not a number Google states, it moves with the age
  /// of the channel and it tightens on bursts. Guessing it produces either a
  /// block on uploads that would have worked or a run that fails at the same
  /// place every time. Being told no is the one moment the real ceiling is
  /// visible, so it is written down.
  static void recordLimitRefusal(String path, {DateTime? now}) {
    final at = (now ?? DateTime.now()).toUtc();
    final observed = uploadsInLastDay(loadHistory(path), now: at).length;
    if (observed == 0) return;

    final file = File(path);
    final decoded = file.existsSync() ? jsonDecode(file.readAsStringSync()) : {};
    final root = decoded is Map
        ? Map<String, dynamic>.from(decoded)
        : <String, dynamic>{};

    root['channel_limit'] = {
      'observed': observed,
      'at': at.toIso8601String(),
    };
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(root));
  }

  /// The ceiling last observed, or [dailyUploadLimit] if none has been.
  ///
  /// Forgotten after a fortnight: the limit rises as a channel establishes
  /// itself, and a ceiling learned when the channel was two weeks old would
  /// hold it there forever.
  static int observedChannelLimit(String path, {DateTime? now}) {
    final file = File(path);
    if (!file.existsSync()) return dailyUploadLimit;
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return dailyUploadLimit;
      final node = decoded['channel_limit'];
      if (node is! Map) return dailyUploadLimit;

      final at = DateTime.tryParse(node['at']?.toString() ?? '');
      final observed = (node['observed'] as num?)?.toInt();
      if (at == null || observed == null || observed < 1) {
        return dailyUploadLimit;
      }
      final age = (now ?? DateTime.now()).toUtc().difference(at.toUtc());
      if (age > const Duration(days: 14)) return dailyUploadLimit;
      return observed;
    } on FormatException {
      return dailyUploadLimit;
    }
  }

  /// True when YouTube refused because the channel is full for now.
  static bool isChannelLimit(String message) =>
      message.contains('daily upload limit');

  /// The most recent midnight in Pacific time, as UTC.
  static DateTime quotaResetBefore(DateTime moment) {
    final utc = moment.toUtc();
    final offset = Duration(hours: _pacificIsSummer(utc) ? -7 : -8);
    final pacific = utc.add(offset);
    final midnight = DateTime.utc(pacific.year, pacific.month, pacific.day);
    return midnight.subtract(offset);
  }

  /// US daylight saving: second Sunday of March to first Sunday of November.
  ///
  /// Worth getting right rather than pinning one offset — being an hour out
  /// around the reset either blocks an upload that was allowed or lets one
  /// through that Google rejects.
  static bool _pacificIsSummer(DateTime utc) {
    final year = utc.year;
    final start = _nthSunday(year, 3, 2).add(const Duration(hours: 10));
    final end = _nthSunday(year, 11, 1).add(const Duration(hours: 9));
    return utc.isAfter(start) && utc.isBefore(end);
  }

  static DateTime _nthSunday(int year, int month, int n) {
    var day = DateTime.utc(year, month, 1);
    while (day.weekday != DateTime.sunday) {
      day = day.add(const Duration(days: 1));
    }
    return day.add(Duration(days: 7 * (n - 1)));
  }

  void close() => _http.close();
}
