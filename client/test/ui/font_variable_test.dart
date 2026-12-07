import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<String> _fingerprint({
  required String family,
  required String text,
  required FontWeight weight,
  FontStyle style = FontStyle.normal,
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
        color: Colors.black,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: 600);
  painter.paint(canvas, const Offset(4, 4));
  final image = await recorder.endRecording().toImage(600, 64);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return base64Encode(data!.buffer.asUint8List());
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

  test('Inter variable font renders all five approved weights', () async {
    final rendered = <String>{};
    for (final weight in weights) {
      rendered.add(await _fingerprint(
        family: 'Inter',
        text: 'Slowlight 0123456789',
        weight: weight,
      ));
    }
    expect(rendered, hasLength(weights.length));
  });

  test('Noto Sans SC variable font renders all five approved weights', () async {
    final rendered = <String>{};
    for (final weight in weights) {
      rendered.add(await _fingerprint(
        family: 'Noto Sans SC',
        text: '所行映我 字体测试 中文显示',
        weight: weight,
      ));
    }
    expect(rendered, hasLength(weights.length));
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
