import 'dart:io';

import '../core/json_io.dart';
import '../core/paths.dart';
import '../models/script.dart';
import '../models/youtube_metadata.dart';
import '../publish/review.dart';
import '../publish/youtube_uploader.dart';

/// One finished video, with everything a person needs to judge it.
class BatchVideo {
  BatchVideo({
    required this.scriptId,
    required this.title,
    required this.description,
    required this.tags,
    required this.narration,
    required this.concerns,
    required this.videoPath,
    required this.approval,
    required this.published,
  });

  final int scriptId;
  final String title;
  final String description;
  final List<String> tags;

  /// What the voice says, so the text can be read instead of re-watched.
  final String narration;

  /// Claims the fact checker would not confirm.
  final List<String> concerns;

  /// Null when the file was never rendered, or has been moved away.
  final String? videoPath;

  /// The review decision, or null when nobody has judged it yet.
  final Approval? approval;

  /// Set once the video is on the channel.
  final PublishedVideo? published;

  bool get isRendered => videoPath != null;
  bool get isApproved => approval?.approved ?? false;
  bool get isRejected => approval != null && !approval!.approved;
  bool get isPublished => published != null;

  /// Waiting to be uploaded: judged good, rendered, and not yet up.
  bool get isPendingUpload => isApproved && isRendered && !isPublished;
}

/// Assembles the current batch from the files on disk.
///
/// The one place that knows how a batch is spread across metadata, scripts,
/// approvals, the publish log and the rendered files. Both front ends read
/// through here: a second copy of this assembly would drift from the first at
/// the next format change, and nothing would catch it.
class BatchReader {
  BatchReader({required this.paths, this.videoDir});

  final ProjectPaths paths;

  /// Where the rendered files live, if they were moved out of `output/final`.
  final String? videoDir;

  /// The batch topic, as recorded when the metadata was written.
  String get topic {
    final decoded = readJsonFile(paths.youtubeMetadataFile);
    if (decoded is! Map) return '';
    return decoded['topic']?.toString() ?? '';
  }

  /// Every video of the current batch, ordered by script id.
  List<BatchVideo> read() {
    final metadata = _metadata();
    if (metadata.isEmpty) return const [];

    final scripts = _scripts();
    final approvals = ReviewSession.load(paths.approvalsFile);
    final published = YoutubeUploader.load(paths.publishedFile);

    final videos = <BatchVideo>[];
    for (final entry in metadata.values) {
      final script = scripts[entry.scriptId];
      videos.add(BatchVideo(
        scriptId: entry.scriptId,
        title: entry.title,
        description: entry.descriptionForUpload,
        tags: entry.hashtags,
        narration: script?.narration ?? '',
        concerns: script?.concerns ?? const [],
        videoPath: findVideo(entry.scriptId, entry.title),
        approval: approvals[entry.scriptId],
        published: published[entry.scriptId],
      ));
    }

    videos.sort((a, b) => a.scriptId.compareTo(b.scriptId));
    return videos;
  }

  /// Locates a rendered file.
  ///
  /// Files are named after the publish title, but older batches used
  /// `short_<id>`, and a batch may have been moved elsewhere by hand — so
  /// every shape is tried before giving up.
  String? findVideo(int scriptId, String title) {
    final dir = videoDir;
    final candidates = <String>[
      if (dir != null) ...[
        '$dir/${ProjectPaths.safeFileName(title)}.mp4',
        '$dir/short_$scriptId.mp4',
      ],
      paths.videoFileForScript(scriptId, title: title),
      paths.videoFileForScript(scriptId),
    ];

    for (final path in candidates) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  /// The publish metadata, keyed by script id.
  Map<int, YoutubeMetadata> metadata() => _metadata();

  Map<int, YoutubeMetadata> _metadata() {
    final decoded = readJsonFile(paths.youtubeMetadataFile);
    if (decoded is! Map) return {};
    final list = decoded['videos'];
    if (list is! List) return {};

    return {
      for (final node in list.whereType<Map<String, dynamic>>())
        YoutubeMetadata.fromJson(node).scriptId:
            YoutubeMetadata.fromJson(node),
    };
  }

  Map<int, Script> _scripts() {
    final decoded = readJsonFile(paths.scriptsFile);
    if (decoded is! Map) return {};
    final list = decoded['scripts'];
    if (list is! List) return {};

    return {
      for (final node in list.whereType<Map<String, dynamic>>())
        Script.fromJson(node).id: Script.fromJson(node),
    };
  }
}
