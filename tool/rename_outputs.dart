import 'dart:convert';
import 'dart:io';

import 'package:shorts_factory/shorts_factory.dart';

/// Renames already-rendered videos to the title they will be published under.
///
/// Rendering names the file from the title now, so this is only needed for
/// batches produced before that — no re-encode, just a rename.
void main() {
  final paths = ProjectPaths.fromCurrentDirectory();
  final data = jsonDecode(File(paths.youtubeMetadataFile).readAsStringSync());
  var renamed = 0;

  for (final node in (data['videos'] as List).cast<Map<String, dynamic>>()) {
    final entry = YoutubeMetadata.fromJson(node);
    final from = File('${paths.finalDir}/short_${entry.scriptId}.mp4');
    if (!from.existsSync()) continue;

    final to = paths.videoFileForScript(entry.scriptId, title: entry.title);
    if (from.path == to) continue;
    from.renameSync(to);
    renamed++;
  }
  stdout.writeln('renamed $renamed file(s)');
}
