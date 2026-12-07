import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<int> _fingerprint({
  required String family,
  required String text,
  required FontWeight weight,
  FontStyle style = FontStyle.normal,
  List<ui.FontVariation>? variations,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontFamily: family,
        fontSize: 32,
        height: 1.2,
        fontWeight: weight,
        fontStyle: style,
        fontVariations: variations,
        color: Colors.black,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: 600);
  painter.paint(canvas, const Offset(4, 4));
  final image = await recorder.endRecording().toImage(600, 64);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();

  var hash = 0x811c9dc5;
  for (final byte in data!.buffer.asUint8List()) {
    hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
  }
  return hash;
}

void _expectFiveWeights(String family, Map<int, int> fingerprints) {
  // Keep the actual weight-to-pixel mapping in logs so failures are diagnosable.
  // ignore: avoid_print
  print('$family weight fingerprints: $fingerprints');
  expect(fingerprints.values.toSet(), hasLength(5));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const weights = <FontWeight>[
    FontWeight.w400,
    FontWeight.w500,
    FontWeight.w600,
    FontWeight.w700,
    FontWeight.w800,
  ];

  test('Inter variable font maps FontWeight to five distinct wght values', () async {
    final rendered = <int, int>{};
    for (final weight in weights) {
      rendered[weight.value] = await _fingerprint(
        family: 'Inter',
        text: 'Slowlight 0123456789',
        weight: weight,
      );
    }
    _expectFiveWeights('Inter/FontWeight', rendered);
  });

  test('Noto Sans SC variable font maps FontWeight to five distinct wght values', () async {
    final rendered = <int, int>{};
    for (final weight in weights) {
      rendered[weight.value] = await _fingerprint(
        family: 'Noto Sans SC',
        text: '所行映我 字体测试 中文显示',
        weight: weight,
      );
    }
    _expectFiveWeights('Noto Sans SC/FontWeight', rendered);
  });

  test('Inter and Noto Sans SC respond to explicit wght variation axes', () async {
    for (final family in ['Inter', 'Noto Sans SC']) {
      final rendered = <int, int>{};
      for (final weight in weights) {
        rendered[weight.value] = await _fingerprint(
          family: family,
          text: family == 'Inter' ? 'Slowlight 0123456789' : '所行映我 字体测试 中文显示',
          weight: FontWeight.w400,
          variations: [ui.FontVariation('wght', weight.value.toDouble())],
        );
      }
      _expectFiveWeights('$family/explicit wght', rendered);
    }
  });

  test('Inter italic variable font is selected independently', () async {
    final normal = await _fingerprint(
      family: 'Inter',
      text: 'Slowlight variable font',
      weight: FontWeight.w400,
    );
    final italic = await _fingerprint(
      family: 'Inter',
      text: 'Slowlight variable font',
      weight: FontWeight.w400,
      style: FontStyle.italic,
    );
    expect(italic, isNot(normal));
  });
}
