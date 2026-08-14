import 'dart:io';

import '../core/logger.dart';

/// One video about to be put up through the website.
class HandoffItem {
  HandoffItem({
    required this.scriptId,
    required this.title,
    required this.description,
    required this.tags,
    required this.videoPath,
  });

  final int scriptId;
  final String title;
  final String description;
  final List<String> tags;
  final String videoPath;

  /// YouTube wants tags comma-separated in a single field.
  String get tagLine => tags.join(', ');
}

/// Feeds the upload form one field at a time through the clipboard.
///
/// YouTube has no way to accept metadata for an upload made in the browser,
/// so the fields have to be typed by a person. Reading them off a document and
/// retyping is where the mistakes happen — a description pasted onto the wrong
/// video, a tag line half-copied. Putting exactly one field on the clipboard at
/// each step makes the paste unambiguous.
///
/// The title needs no step: YouTube prefills it from the file name, and the
/// renderer already names every file after its title.
class HandoffSession {
  HandoffSession({
    required this.log,
    Stdin? input,
    IOSink? output,
    Future<void> Function(String text)? copy,
    Future<void> Function(String path)? reveal,
  })  : _in = input ?? stdin,
        _out = output ?? stdout,
        _copy = copy ?? copyToClipboard,
        _reveal = reveal ?? revealInFinder;

  final Logger log;
  final Stdin _in;
  final IOSink _out;
  final Future<void> Function(String text) _copy;
  final Future<void> Function(String path) _reveal;

  /// Walks through [items] and returns the ids that were uploaded.
  ///
  /// Only what the operator confirms is returned. A skipped video must not be
  /// recorded as published, or the API would never pick it up either and it
  /// would silently never go online.
  Future<List<int>> run(List<HandoffItem> items) async {
    final done = <int>[];
    if (items.isEmpty) {
      log.info('Nothing waiting to be uploaded by hand.');
      return done;
    }

    _out.writeln('');
    _out.writeln('${items.length} video(s) to upload at '
        'https://www.youtube.com/upload');
    _out.writeln('The title fills itself in from the file name.');

    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      _out.writeln('');
      _out.writeln('─' * 60);
      _out.writeln('[${i + 1}/${items.length}] #${item.scriptId}  '
          '${item.title}');
      _out.writeln('─' * 60);

      await _reveal(item.videoPath);
      _out.writeln('  1. The file is selected in Finder — drag it onto the '
          'upload page.');

      if (!await _step('  2. Description is on the clipboard — paste it.',
          item.description)) {
        continue;
      }
      if (!await _step('  3. Tags are on the clipboard — paste them into '
          'Tags.\n     ${item.tagLine}', item.tagLine)) {
        continue;
      }

      _out.write('  Uploaded? [y] yes  [s] skip  [q] stop  > ');
      final answer = _read();
      if (answer == 'q') break;
      if (answer == 'y') {
        done.add(item.scriptId);
        _out.writeln('  Recorded.');
      }
    }

    return done;
  }

  /// Copies one field and waits. Returns false if the operator skipped ahead.
  Future<bool> _step(String message, String text) async {
    await _copy(text);
    _out.writeln(message);
    _out.write('     [enter] next  [s] skip this video  > ');
    return _read() != 's';
  }

  String _read() {
    final line = _in.readLineSync()?.trim().toLowerCase() ?? '';
    return line.isEmpty ? '' : line[0];
  }

  /// Puts [text] on the macOS clipboard.
  static Future<void> copyToClipboard(String text) async {
    final process = await Process.start('pbcopy', []);
    process.stdin.write(text);
    await process.stdin.close();
    await process.exitCode;
  }

  /// Opens Finder with the file selected, ready to be dragged into the browser.
  static Future<void> revealInFinder(String path) =>
      Process.run('open', ['-R', path]);
}
