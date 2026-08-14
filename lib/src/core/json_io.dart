import 'dart:convert';
import 'dart:io';

const _encoder = JsonEncoder.withIndent('  ');

/// Writes JSON atomically: a crash mid-write leaves the previous file intact
/// instead of a truncated one that would break the next resume.
void writeJsonFile(String filePath, Object value) {
  final target = File(filePath);
  target.parent.createSync(recursive: true);

  final temp = File('$filePath.tmp');
  temp.writeAsStringSync(_encoder.convert(value));
  temp.renameSync(filePath);
}

/// Returns `null` when the file is absent or unreadable, so callers can treat
/// a corrupt checkpoint as "not done yet" rather than crashing.
Object? readJsonFile(String filePath) {
  final file = File(filePath);
  if (!file.existsSync()) return null;
  try {
    return jsonDecode(file.readAsStringSync());
  } on FormatException {
    return null;
  }
}

/// Pulls the first `{...}` block out of a model reply that wrapped its JSON in
/// prose or a ```json fence. Used only by providers without schema enforcement.
String? extractJsonObject(String text) {
  final start = text.indexOf('{');
  if (start < 0) return null;

  var depth = 0;
  var inString = false;
  var escaped = false;

  for (var i = start; i < text.length; i++) {
    final char = text[i];

    if (escaped) {
      escaped = false;
      continue;
    }
    if (char == r'\') {
      escaped = true;
      continue;
    }
    if (char == '"') {
      inString = !inString;
      continue;
    }
    if (inString) continue;

    if (char == '{') depth++;
    if (char == '}') {
      depth--;
      if (depth == 0) return text.substring(start, i + 1);
    }
  }
  return null;
}
