/// Helpers for normalizing, parsing, and formatting album release dates.
library;

const _monthNames = <int, String>{
  1: 'Jan',
  2: 'Feb',
  3: 'Mar',
  4: 'Apr',
  5: 'May',
  6: 'Jun',
  7: 'Jul',
  8: 'Aug',
  9: 'Sep',
  10: 'Oct',
  11: 'Nov',
  12: 'Dec',
};

/// Normalizes common audio tag and API release date strings into a concise form
/// (`YYYY-MM-DD`, `YYYY-MM`, `YYYY`, or trimmed raw text).
String? normalizeReleaseDate(String? raw) {
  if (raw == null) return null;
  var trimmed = raw.trim();
  if (trimmed.isEmpty) return null;

  // Strip ISO timestamps such as "2024-05-17T00:00:00Z"
  final isoDateMatch = RegExp(
    r'^(\d{4}-\d{2}-\d{2})(?:[T\s].*)?$',
  ).firstMatch(trimmed);
  if (isoDateMatch != null) {
    return isoDateMatch.group(1);
  }

  final slashDateMatch = RegExp(
    r'^(\d{4})/(\d{1,2})/(\d{1,2})$',
  ).firstMatch(trimmed);
  if (slashDateMatch != null) {
    final y = slashDateMatch.group(1)!;
    final m = slashDateMatch.group(2)!.padLeft(2, '0');
    final d = slashDateMatch.group(3)!.padLeft(2, '0');
    return '$y-$m-$d';
  }

  final yearMonthMatch = RegExp(r'^(\d{4})[-/](\d{1,2})$').firstMatch(trimmed);
  if (yearMonthMatch != null) {
    final y = yearMonthMatch.group(1)!;
    final m = yearMonthMatch.group(2)!.padLeft(2, '0');
    return '$y-$m';
  }

  final yearOnlyMatch = RegExp(r'^(\d{4})$').firstMatch(trimmed);
  if (yearOnlyMatch != null) {
    return yearOnlyMatch.group(1);
  }

  return trimmed;
}

/// Extracts a 4-digit release year from [raw] if present within a valid range.
int? extractYearFromReleaseDate(String? raw) {
  if (raw == null) return null;
  final match = RegExp(r'\b(1[89]\d{2}|20\d{2}|2100)\b').firstMatch(raw);
  if (match == null) return null;
  return int.tryParse(match.group(1)!);
}

/// Returns true if [candidate] carries more calendar precision than [existing].
bool hasMoreDatePrecision(String? candidate, String? existing) {
  final normNew = normalizeReleaseDate(candidate);
  if (normNew == null || normNew.isEmpty) return false;
  final normOld = normalizeReleaseDate(existing);
  if (normOld == null || normOld.isEmpty) return true;
  return normNew.length > normOld.length;
}

/// Formats an album's release date for UI display, preferring [releaseDate] and
/// falling back to [year].
String? formatReleaseDateDisplay(String? releaseDate, int? year) {
  final norm = normalizeReleaseDate(releaseDate);
  if (norm != null) {
    final ymd = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(norm);
    if (ymd != null) {
      final y = int.tryParse(ymd.group(1)!);
      final m = int.tryParse(ymd.group(2)!);
      final d = int.tryParse(ymd.group(3)!);
      final monthLabel = m != null ? _monthNames[m] : null;
      if (y != null &&
          monthLabel != null &&
          d != null &&
          d >= 1 &&
          d <= 31) {
        return '$monthLabel $d, $y';
      }
    }

    final ym = RegExp(r'^(\d{4})-(\d{2})$').firstMatch(norm);
    if (ym != null) {
      final y = int.tryParse(ym.group(1)!);
      final m = int.tryParse(ym.group(2)!);
      final monthLabel = m != null ? _monthNames[m] : null;
      if (y != null && monthLabel != null) {
        return '$monthLabel $y';
      }
    }

    return norm;
  }

  if (year != null && year > 0) {
    return '$year';
  }
  return null;
}
