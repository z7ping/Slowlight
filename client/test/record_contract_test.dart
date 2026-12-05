import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/classification_visuals.dart';
import 'package:slowlight/models/record_draft.dart';

void main() {
  test('shared record validation and existing classification presets', () {
    final fixture = jsonDecode(
        File('test/fixtures/record_contract.json').readAsStringSync()) as Map;
    expect(ClassificationVisuals.icons, fixture['icons']);
    expect(ClassificationVisuals.colors, fixture['colors']);
    for (final c in fixture['trim_cases'] as List) {
      expect(trimRecordWhitespace(c['raw'] as String), c['want'], reason: 'trim');
    }
    final nameCases = fixture['name_cases'] as List;
    expect(nameCases, isNotEmpty);
    for (final c in nameCases) {
      final raw = c['raw'] as String;
      if (c['valid'] == true) {
        expect(validateRecordName(raw), c['want'], reason: 'NFC name');
      } else {
        expect(() => validateRecordName(raw), throwsA(isA<RecordException>()
            .having((e) => e.code, 'code', RecordFailure.invalid)));
      }
    }
    expect(() => validateRecordName(String.fromCharCode(0xd800)),
        throwsA(isA<RecordException>()
            .having((e) => e.code, 'code', RecordFailure.invalid)));
    for (final c in fixture['url_cases'] as List) {
      expect(validRecordUrl(c['raw'] as String), c['valid'], reason: 'URL');
    }
    for (final c in fixture['date_cases'] as List) {
      expect(validRecordDay(c['raw'] as String), c['valid'], reason: 'date');
    }
    for (final c in fixture['visual_cases'] as List) {
      final icon = c['icon'] as String;
      final color = ClassificationVisuals.normalizeRecordColor(c['color'] as String);
      final valid = ClassificationVisuals.acceptsRecordIcon(icon) && color != null;
      expect(valid, c['valid'], reason: 'visual');
      if (valid) expect(color, c['want']);
    }
    for (final icon in ClassificationVisuals.icons) {
      expect(ClassificationVisuals.acceptsRecordIcon(icon), isTrue);
    }
    for (final color in ClassificationVisuals.colors) {
      expect(ClassificationVisuals.normalizeRecordColor(color.toLowerCase()), color);
    }
  });
}
