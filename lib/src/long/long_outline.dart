/// One part of a long video: what it covers, and where it starts.
class OutlineSection {
  const OutlineSection({
    required this.title,
    required this.covers,
  });

  /// The chapter heading, as it will appear in the description.
  final String title;

  /// What this part has to establish, in a line or two.
  final String covers;

  static OutlineSection? tryParse(Object? node) {
    if (node is! Map) return null;
    final title = node['title']?.toString().trim() ?? '';
    final covers = node['covers']?.toString().trim() ?? '';
    if (title.isEmpty || covers.isEmpty) return null;
    return OutlineSection(title: title, covers: covers);
  }
}

/// The plan for a long video, made before a word of it is written.
///
/// A six minute narration written in one request comes back as one long
/// paragraph with no shape, and its scene split fails the coverage rule far
/// more often than a short one does — there are fifty chances to drop a word
/// instead of five. Planning first and writing a part at a time gives each
/// request a job small enough to get right, and gives the description its
/// chapters for free.
class LongOutline {
  const LongOutline({
    required this.subject,
    required this.promise,
    required this.sections,
  });

  /// The thing itself, as the video will refer to it.
  final String subject;

  /// What the viewer knows by the end that they did not know at the start.
  final String promise;

  final List<OutlineSection> sections;

  static LongOutline? tryParse(Map<String, dynamic> json) {
    final subject = json['subject']?.toString().trim() ?? '';
    final promise = json['promise']?.toString().trim() ?? '';
    final raw = json['sections'];
    if (subject.isEmpty || raw is! List) return null;

    final sections =
        raw.map(OutlineSection.tryParse).whereType<OutlineSection>().toList();
    if (sections.length < 2) return null;

    return LongOutline(
      subject: subject,
      promise: promise,
      sections: sections,
    );
  }
}

/// Where a chapter starts in the finished video.
class Chapter {
  const Chapter({required this.title, required this.startSeconds});

  final String title;
  final double startSeconds;

  /// `m:ss`, or `h:mm:ss` past the hour — the form YouTube reads as a chapter
  /// mark. The first one has to be 0:00 or none of them are recognised.
  String get timestamp {
    final total = startSeconds.floor();
    final hours = total ~/ 3600;
    final minutes = (total % 3600) ~/ 60;
    final seconds = total % 60;
    final ss = seconds.toString().padLeft(2, '0');

    if (hours == 0) return '$minutes:$ss';
    return '$hours:${minutes.toString().padLeft(2, '0')}:$ss';
  }
}
