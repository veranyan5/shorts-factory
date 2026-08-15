import 'dart:convert';
import 'dart:io';

import '../core/json_io.dart';
import '../core/logger.dart';

/// What was decided about one rendered video.
class Approval {
  Approval({
    required this.scriptId,
    required this.approved,
    required this.decidedAt,
    this.note,
  });

  final int scriptId;
  final bool approved;
  final DateTime decidedAt;

  /// Why it was rejected, so a rerun of the batch is not a guessing game.
  final String? note;

  Map<String, dynamic> toJson() => {
        'script_id': scriptId,
        'approved': approved,
        'decided_at': decidedAt.toIso8601String(),
        if (note != null) 'note': note,
      };

  static Approval fromJson(Map<String, dynamic> json) => Approval(
        scriptId: (json['script_id'] as num?)?.toInt() ?? 0,
        approved: json['approved'] == true,
        decidedAt:
            DateTime.tryParse(json['decided_at']?.toString() ?? '') ??
                DateTime.now(),
        note: json['note']?.toString(),
      );
}

/// One video waiting to be judged.
class ReviewItem {
  ReviewItem({
    required this.scriptId,
    required this.title,
    required this.description,
    required this.videoPath,
    required this.seconds,
    this.concerns = const [],
  });

  final int scriptId;
  final String title;
  final String description;
  final String videoPath;
  final double seconds;

  /// Claims the fact checker would not confirm. Shown before the decision so
  /// the reviewer knows what to listen for, rather than having to catch it
  /// cold on a twenty-second video.
  final List<String> concerns;
}

/// Walks the operator through the rendered batch, one video at a time.
///
/// Nothing reaches YouTube without passing through here. The pipeline can
/// produce a confidently wrong claim or a clip that misses the line, and
/// neither is detectable without a person watching — so the decision stays
/// manual even though everything around it is automated.
class ReviewSession {
  ReviewSession({
    required this.log,
    Stdin? input,
    IOSink? output,
    Future<void> Function(String path)? open,
  })  : _in = input ?? stdin,
        _out = output ?? stdout,
        _open = open ?? _openInPlayer;

  final Logger log;
  final Stdin _in;
  final IOSink _out;
  final Future<void> Function(String path) _open;

  static Future<void> _openInPlayer(String path) async {
    // `open` hands the file to whatever plays video on this Mac.
    await Process.run('open', [path]);
  }

  /// Asks about every item, returning one decision each.
  ///
  /// [existing] entries are left alone, so a session interrupted halfway can
  /// be resumed without re-watching what was already judged.
  Future<Map<int, Approval>> run(
    List<ReviewItem> items, {
    Map<int, Approval> existing = const {},
  }) async {
    final decisions = Map<int, Approval>.from(existing);
    final pending =
        items.where((item) => !decisions.containsKey(item.scriptId)).toList();

    if (pending.isEmpty) {
      _out.writeln('Every video in this batch has already been reviewed.');
      return decisions;
    }

    _out.writeln('');
    _out.writeln('Reviewing ${pending.length} video(s). '
        'The file opens in your player; the answer goes here.');
    _out.writeln('  [a] approve   [r] reject   [s] skip for now   [q] stop');
    _out.writeln('');

    for (var i = 0; i < pending.length; i++) {
      final item = pending[i];
      _out.writeln('─' * 64);
      _out.writeln('[${i + 1}/${pending.length}]  #${item.scriptId}  '
          '${item.seconds.toStringAsFixed(1)}s');
      _out.writeln(item.title);
      _out.writeln('');
      _out.writeln(item.description.trim());
      _out.writeln('');
      if (item.concerns.isNotEmpty) {
        _out.writeln('Unverified claims — listen for these:');
        for (final concern in item.concerns) {
          _out.writeln('  ! $concern');
        }
        _out.writeln('');
      }
      _out.writeln(item.videoPath);

      await _open(item.videoPath);

      final decision = _ask();
      if (decision == 'q') {
        _out.writeln('Stopped. ${decisions.length} decision(s) kept.');
        break;
      }
      if (decision == 's') continue;

      String? note;
      if (decision == 'r') {
        _out.write('why? (optional) > ');
        note = _in.readLineSync()?.trim();
        if (note != null && note.isEmpty) note = null;
      }

      decisions[item.scriptId] = Approval(
        scriptId: item.scriptId,
        approved: decision == 'a',
        decidedAt: DateTime.now(),
        note: note,
      );
    }

    return decisions;
  }

  String _ask() {
    while (true) {
      _out.write('[a]pprove / [r]eject / [s]kip / [q]uit > ');
      final answer = (_in.readLineSync() ?? 'q').trim().toLowerCase();
      if (answer.isEmpty) continue;
      final key = answer[0];
      if (const ['a', 'r', 's', 'q'].contains(key)) return key;
      _out.writeln('Answer a, r, s or q.');
    }
  }

  /// Approvals are stored next to the rest of the batch metadata.
  /// Writes the decisions so far.
  ///
  /// Shared by the terminal and the app: two writers of the same file must
  /// agree on its shape, and the only way to guarantee that is one function.
  static void save(String path, Map<int, Approval> decisions) {
    final ordered = decisions.values.toList()
      ..sort((a, b) => a.scriptId.compareTo(b.scriptId));
    final approved = ordered.where((d) => d.approved).length;

    writeJsonFile(path, {
      'reviewed_at': DateTime.now().toIso8601String(),
      'approved': approved,
      'rejected': ordered.length - approved,
      'decisions': ordered.map((d) => d.toJson()).toList(),
    });
  }

  static Map<int, Approval> load(String path) {
    final file = File(path);
    if (!file.existsSync()) return {};

    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return {};
      final list = decoded['decisions'];
      if (list is! List) return {};

      return {
        for (final node in list.whereType<Map<String, dynamic>>())
          Approval.fromJson(node).scriptId: Approval.fromJson(node),
      };
    } on FormatException {
      return {};
    }
  }
}
