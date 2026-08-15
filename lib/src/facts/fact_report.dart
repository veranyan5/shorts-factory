/// What the checker concluded about one factual claim.
enum ClaimStatus {
  /// The checker recognises this as true.
  supported,

  /// The checker cannot confirm it either way.
  doubtful,

  /// The checker believes this is wrong.
  contradicted;

  /// Reads a status off the wire.
  ///
  /// Anything unrecognised becomes [doubtful] rather than [supported]: a
  /// checker that answers something unexpected must not be able to wave a
  /// claim through, and "I do not understand" is much closer to doubt than to
  /// confirmation.
  static ClaimStatus parse(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'supported':
        return ClaimStatus.supported;
      case 'contradicted':
        return ClaimStatus.contradicted;
      default:
        return ClaimStatus.doubtful;
    }
  }
}

/// One claim taken from the narration, and what the checker made of it.
class ClaimVerdict {
  ClaimVerdict({
    required this.claim,
    required this.status,
    required this.reason,
  });

  /// The claim as the checker restated it.
  final String claim;

  final ClaimStatus status;

  /// Why the checker decided this. Fed into a rewrite, so it has to say
  /// something useful rather than just "incorrect".
  final String reason;

  Map<String, dynamic> toJson() => {
        'claim': claim,
        'status': status.name,
        'reason': reason,
      };

  static ClaimVerdict fromJson(Map<String, dynamic> json) => ClaimVerdict(
        claim: json['claim']?.toString() ?? '',
        status: ClaimStatus.parse(json['status']?.toString()),
        reason: json['reason']?.toString() ?? '',
      );
}

/// The verdict on one script's narration.
class FactReport {
  FactReport({
    required this.scriptId,
    required this.verdicts,
  });

  final int scriptId;
  final List<ClaimVerdict> verdicts;

  /// Whether the check actually produced anything.
  ///
  /// An empty answer means the check did not happen — treating that as clean
  /// would silently switch fact checking off whenever the checker failed.
  bool get checked => verdicts.isNotEmpty;

  bool get isClean =>
      checked && verdicts.every((v) => v.status == ClaimStatus.supported);

  /// Everything not confirmed, in the order the claims appeared.
  List<ClaimVerdict> get concerns =>
      verdicts.where((v) => v.status != ClaimStatus.supported).toList();

  /// Only a contradiction earns a rewrite.
  ///
  /// Rewriting on doubt alone would churn nearly every script: plenty of true
  /// statements simply cannot be confirmed from the checker's own knowledge,
  /// and a rewrite would not make them more confirmable.
  bool get needsRewrite =>
      verdicts.any((v) => v.status == ClaimStatus.contradicted);

  /// Rewrite instructions, one per contradicted claim.
  List<String> get problems => verdicts
      .where((v) => v.status == ClaimStatus.contradicted)
      .map((v) => 'this claim is wrong — "${v.claim}": ${v.reason}')
      .toList();

  Map<String, dynamic> toJson() => {
        'script_id': scriptId,
        'verdicts': verdicts.map((v) => v.toJson()).toList(),
      };

  static FactReport fromJson(Map<String, dynamic> json) => FactReport(
        scriptId: (json['script_id'] as num?)?.toInt() ?? 0,
        verdicts: (json['verdicts'] as List?)
                ?.whereType<Map<String, dynamic>>()
                .map(ClaimVerdict.fromJson)
                .toList() ??
            const [],
      );
}
