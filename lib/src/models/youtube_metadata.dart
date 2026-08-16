/// Everything needed to publish one short, apart from the file itself.
class YoutubeMetadata {
  YoutubeMetadata({
    required this.scriptId,
    required this.title,
    required this.description,
    required this.hashtags,
  });

  final int scriptId;

  /// YouTube truncates hard in feeds, so this is kept far under the 100
  /// character limit the API enforces.
  final String title;

  /// Only the first line or two are visible before "more", so the hook
  /// belongs at the very top.
  final String description;

  /// Without the leading '#'.
  final List<String> hashtags;

  /// YouTube's own limits, checked locally because the response schema
  /// cannot express lengths.
  static const maxTitleChars = 100;
  static const maxDescriptionChars = 5000;
  static const maxHashtags = 15;

  /// Titles this long already get cut off in the Shorts feed.
  static const comfortableTitleChars = 70;

  /// How many emoji a title may carry.
  static const maxEmoji = 2;

  /// How many emoji [text] contains.
  ///
  /// Counts by codepoint range rather than by grapheme: a flag or a family is
  /// several codepoints and would otherwise read as several emoji, which is
  /// the opposite of what the rule is for.
  static int countEmoji(String text) {
    var count = 0;

    // Set only by a joiner, and cleared by anything else. Emoji sitting side
    // by side are separate symbols; only a joiner makes the next one part of
    // the same one.
    var joinedToPrevious = false;

    for (final rune in text.runes) {
      // Tested first: a skin-tone modifier also falls inside the pictograph
      // block, and reading it as an emoji in its own right would count one
      // figure as two.
      final isJoiner = rune == 0x200D ||
          rune == 0xFE0F ||
          (rune >= 0x1F3FB && rune <= 0x1F3FF);

      if (isJoiner) {
        joinedToPrevious = true;
        continue;
      }

      final isEmoji = (rune >= 0x1F300 && rune <= 0x1FAFF) ||
          (rune >= 0x2600 && rune <= 0x27BF) ||
          rune == 0x2B50 ||
          rune == 0x2B55;

      if (isEmoji && !joinedToPrevious) count++;
      joinedToPrevious = false;
    }
    return count;
  }

  /// Returns human-readable problems; empty means publishable.
  List<String> validate() {
    final problems = <String>[];

    if (title.trim().isEmpty) problems.add('title is empty');
    if (title.length > maxTitleChars) {
      problems.add('title is ${title.length} characters, over the '
          '$maxTitleChars YouTube allows');
    }
    final emoji = countEmoji(title);
    if (emoji > maxEmoji) {
      // A couple can earn their place. A row of them is the visual signature
      // of a channel with nothing to say, and it is the failure mode a model
      // falls into when told emoji are allowed at all.
      problems.add('the title carries $emoji emoji — keep at most $maxEmoji');
    }

    if (description.trim().isEmpty) problems.add('description is empty');
    if (description.length > maxDescriptionChars) {
      problems.add('description is ${description.length} characters, over '
          'the $maxDescriptionChars YouTube allows');
    }
    if (hashtags.length > maxHashtags) {
      problems.add('${hashtags.length} hashtags, over the $maxHashtags '
          'YouTube counts');
    }
    for (final tag in hashtags) {
      if (tag.contains(' ')) {
        problems.add('hashtag "$tag" contains a space');
      }
    }

    // A tab or newline inside a single-line field means the model garbled the
    // text — seen in the wild as "trees \t wo it it ever it touched timber"
    // where "Before it ever touched" was intended. Pasting that into YouTube
    // publishes visible nonsense, so it must fail loudly.
    if (_hasControlCharacters(title)) {
      problems.add('title contains a control character');
    }
    if (_hasControlCharacters(description, allowNewlines: true)) {
      problems.add('description contains a control character');
    }
    final repeated = _repeatedWord(description) ?? _repeatedWord(title);
    if (repeated != null) {
      problems.add('"$repeated" is repeated back to back — likely garbled');
    }
    return problems;
  }

  static bool _hasControlCharacters(String text, {bool allowNewlines = false}) {
    for (final unit in text.codeUnits) {
      if (unit == 0x0A && allowNewlines) continue;
      if (unit < 0x20 || unit == 0x7F) return true;
    }
    return false;
  }

  /// Catches "it it" and "the the", which is how truncated generations show up.
  static String? _repeatedWord(String text) {
    final match = RegExp(r'\b(\w+)\s+\1\b', caseSensitive: false)
        .firstMatch(text);
    return match?.group(1);
  }

  /// The description as it should be pasted, with hashtags on their own line
  /// and the stock-footage credit Pexels asks for.
  String get descriptionForUpload {
    final buffer = StringBuffer(description.trim());
    if (hashtags.isNotEmpty) {
      buffer
        ..writeln()
        ..writeln()
        ..writeln(hashtags.map((t) => '#$t').join(' '));
    }
    buffer
      ..writeln()
      ..write('Stock footage: Pexels.');
    return buffer.toString();
  }

  Map<String, dynamic> toJson() => {
        'script_id': scriptId,
        'title': title,
        'description': description,
        'hashtags': hashtags,
        'description_for_upload': descriptionForUpload,
      };

  static YoutubeMetadata fromJson(Map<String, dynamic> json) => YoutubeMetadata(
        scriptId: (json['script_id'] as num?)?.toInt() ?? 0,
        title: json['title']?.toString() ?? '',
        description: json['description']?.toString() ?? '',
        hashtags: (json['hashtags'] as List?)
                ?.map((t) => t.toString())
                .toList() ??
            const [],
      );
}
