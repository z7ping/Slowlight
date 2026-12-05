import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

import 'record_name_unicode15.dart';

/// Internal input contract for local record operations. Names use the shared
/// Unicode 15 stream-safe repertoire; transport remains a separate release gate.
enum RecordKind { output, summary }

enum RecordFailure { invalid, notFound, conflict, deleted, sourceOwned, sourceDisabled }

class RecordException implements Exception {
  const RecordException(this.code);
  final RecordFailure code;
  @override
  String toString() => 'RecordException(' + code.name + ')';
}

Never invalidRecord() => throw const RecordException(RecordFailure.invalid);

// Match Go strings.TrimSpace: Unicode White_Space, not BOM (U+FEFF).
// Dart String.trim may treat BOM as whitespace, changing request fingerprints.
final _recordEdgeWhitespace = RegExp(
    r'^[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+|[\u0009-\u000D\u0020\u0085\u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]+$');
String trimRecordWhitespace(String value) => value.replaceAll(_recordEdgeWhitespace, '');

// Reject malformed UTF-16, but allow literal U+FFFD.
bool validRecordText(String value, int maxBytes) {
  if (value.contains('\u0000')) {
    return false;
  }
  final units = value.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final u = units[i];
    if (u >= 0xD800 && u <= 0xDBFF) {
      if (++i >= units.length || units[i] < 0xDC00 || units[i] > 0xDFFF) {
        return false;
      }
    } else if (u >= 0xDC00 && u <= 0xDFFF) {
      return false;
    }
  }
  return utf8.encode(value).length <= maxBytes;
}

String recordDay(DateTime date) =>
    date.year.toString().padLeft(4, '0') + '-' +
    date.month.toString().padLeft(2, '0') + '-' +
    date.day.toString().padLeft(2, '0');

bool validRecordDay(String value) {
  if (!RegExp(r'^[0-9]{4}-[0-9]{2}-[0-9]{2}$').hasMatch(value)) {
    return false;
  }
  final parsed = DateTime.tryParse(value + 'T00:00:00Z');
  return parsed != null && parsed.year >= 1 && recordDay(parsed) == value;
}

bool validRecordUrl(String value) {
  if (value.isEmpty) return true;
  if (!validRecordText(value, 2048) ||
      RegExp(r'[\x00-\x20\x7f\\]').hasMatch(value) ||
      RegExp(r'%(?![0-9a-fA-F]{2})').hasMatch(value)) {
    return false;
  }
  if (!(value.startsWith('https://') || value.startsWith('http://'))) {
    return false;
  }
  // Uri may normalize an empty user-info component away. Check the
  // original authority as well so even an explicit empty login is rejected.
  final authority = value.substring(value.indexOf('://') + 3)
      .split(RegExp(r'[/#?]')).first;
  if (authority.contains('@')) return false;
  final uri = Uri.tryParse(value);
  return uri != null && uri.host.isNotEmpty && uri.userInfo.isEmpty;
}

List<int> normalizeRecordTags(List<int> ids) {
  if (ids.length > 64 || ids.any((id) => id <= 0)) invalidRecord();
  return ids.toSet().toList()..sort();
}

String validateRecordName(String value) {
  final trimmed = trimRecordWhitespace(value);
  // Validate the original encoding before normalization can replace malformed
  // UTF-16. Apply the 50-code-point limit to the normalized result, as Go does.
  if (!validRecordText(trimmed, 0x7fffffff)) invalidRecord();
  if (!recordNameInCommonUnicode(trimmed)) invalidRecord();
  final name = unorm.nfc(trimmed);
  if (name.isEmpty || !validRecordText(name, 200) || name.runes.length > 50) {
    invalidRecord();
  }
  return name;
}

void validateRecordRequestId(String value) {
  if (value.isEmpty || trimRecordWhitespace(value) != value || !validRecordText(value, 100)) {
    invalidRecord();
  }
}

class RecordDraft {
  const RecordDraft({
    required this.typeId,
    required this.title,
    this.description = '',
    this.occurredAt,
    this.occurredDate = '',
    this.contentMarkdown = '',
    this.periodStart = '',
    this.periodEnd = '',
    this.sourceUrl = '',
    this.localNote = '',
    this.tagIds = const [],
  });
  final int typeId;
  final String title;
  final String description;
  final DateTime? occurredAt;
  final String occurredDate;
  final String contentMarkdown;
  final String periodStart;
  final String periodEnd;
  final String sourceUrl;
  final String localNote;
  final List<int> tagIds;

  Map<String, Object?> validatedValues(RecordKind kind, DateTime now,
      {bool checkOccurrenceTime = true}) {
    final normalizedTitle = trimRecordWhitespace(title);
    if (typeId <= 0 || normalizedTitle.isEmpty ||
        !validRecordText(normalizedTitle, 800) ||
        normalizedTitle.runes.length > 200 ||
        !validRecordUrl(sourceUrl) ||
        !validRecordText(localNote, 256 * 1024)) {
      invalidRecord();
    }
    normalizeRecordTags(tagIds);
    final values = <String, Object?>{
      'type_id': typeId,
      'title': normalizedTitle,
      'source_url': sourceUrl,
      'local_note': localNote,
    };
    switch (kind) {
      case RecordKind.output:
        final at = occurredAt;
        if (!validRecordDay(occurredDate) ||
            (checkOccurrenceTime &&
                occurredDate.compareTo(recordDay(now.toLocal())) > 0) ||
            !validRecordText(description, 256 * 1024) ||
            contentMarkdown.isNotEmpty || periodStart.isNotEmpty ||
            periodEnd.isNotEmpty ||
            (checkOccurrenceTime && at != null && (at.isAfter(now) ||
                recordDay(at.toLocal()) != occurredDate))) {
          invalidRecord();
        }
        values.addAll({
          'description': description,
          'occurred_at': at?.toUtc().toIso8601String(),
          'occurred_date': occurredDate,
        });
        break;
      case RecordKind.summary:
        if (!validRecordDay(periodStart) || !validRecordDay(periodEnd) ||
            periodEnd.compareTo(periodStart) < 0 ||
            trimRecordWhitespace(contentMarkdown).isEmpty ||
            !validRecordText(contentMarkdown, 256 * 1024) ||
            occurredAt != null || occurredDate.isNotEmpty ||
            description.isNotEmpty) {
          invalidRecord();
        }
        values.addAll({
          'content_markdown': contentMarkdown,
          'period_start': periodStart,
          'period_end': periodEnd,
        });
        break;
    }
    return values;
  }
}


/// v1 fingerprint: same fixed UTF-8 length-prefixed fields as the Go writer.
/// IDs belong to the local database; sync must map IDs before server submission.
String recordRequestFingerprint(RecordKind kind, Map<String, Object?> values,
    List<int> tags) {
  final instant = values['occurred_at'] as String?;
  final fields = <String>[
    'v1', kind.name, values['type_id'].toString(), values['title'] as String,
    values['description'] as String? ?? '',
    instant == null ? '' : DateTime.parse(instant).microsecondsSinceEpoch.toString(),
    values['occurred_date'] as String? ?? '',
    values['content_markdown'] as String? ?? '',
    values['period_start'] as String? ?? '', values['period_end'] as String? ?? '',
    values['source_url'] as String, values['local_note'] as String,
    tags.length.toString(), ...tags.map((id) => id.toString()),
  ];
  final buffer = StringBuffer();
  for (final field in fields) {
    buffer.write(utf8.encode(field).length);
    buffer.write(':');
    buffer.write(field);
  }
  return 'v1:' + sha256.convert(utf8.encode(buffer.toString())).toString();
}
