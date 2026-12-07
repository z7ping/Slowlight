import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _loadVariableFontAssets() async {
  final manifest =
      jsonDecode(await rootBundle.loadString('FontManifest.json')) as List<dynamic>;
  final loadedFamilies = <String>{};

  for (final entry in manifest.cast<Map<String, dynamic>>()) {
    final family = entry['family'] as String;
    if (family != 'Inter' && family != 'Noto Sans SC') {
      continue;
    }

    final loader = FontLoader(family);
    for (final font in (entry['fonts'] as List<dynamic>).cast<Map<String, dynamic>>()) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
    loadedFamilies.add(family);
  }

  if (!loadedFamilies.containsAll({'Inter', 'Noto Sans SC'})) {
    throw StateError('FontManifest.json does not register both variable font families.');
  }
}

Future<int> _fingerprintWidget(
  WidgetTester tester, {
  required String family,
  required String text,
  required FontWeight weight,
  FontStyle style = FontStyle.normal,
  List<ui.FontVariation>? variations,
}) async {
  final key = GlobalKey();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: RepaintBoundary(
          key: key,
          child: SizedBox(
            width: 600,
            height: 64,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                text,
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
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final boundary = tester.renderObject(find.byKey(key)) as RenderRepaintBoundary;
  // Rasterization and pixel readback complete on engine threads, outside
  // the widget test's fake clock.
  final hash = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) throw StateError('Font rasterization returned no pixels.');
      var hash = 0x811c9dc5;
      for (final byte in data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes)) {
        hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
      }
      return hash;
    } finally {
      image.dispose();
    }
  });
  expect(hash, isNotNull, reason: 'Font rasterization must complete');
  return hash!;
}

void _expectFiveWeights(String family, Map<int, int> fingerprints) {
  // Keep the actual weight-to-pixel mapping in logs so failures are diagnosable.
  // ignore: avoid_print
  print('$family weight fingerprints: $fingerprints');
  expect(fingerprints.values.toSet(), hasLength(5));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadVariableFontAssets);

  const weights = <FontWeight>[
    FontWeight.w400,
    FontWeight.w500,
    FontWeight.w600,
    FontWeight.w700,
    FontWeight.w800,
  ];

  testWidgets('Inter variable font maps FontWeight to five distinct wght values', (tester) async {
    final rendered = <int, int>{};
    for (final weight in weights) {
      rendered[weight.value] = await _fingerprintWidget(
        tester,
        family: 'Inter',
        text: 'Slowlight 0123456789',
        weight: weight,
      );
    }
    _expectFiveWeights('Inter/FontWeight', rendered);
  });

  testWidgets('Noto Sans SC variable font maps FontWeight to five distinct wght values', (tester) async {
    final rendered = <int, int>{};
    for (final weight in weights) {
      rendered[weight.value] = await _fingerprintWidget(
        tester,
        family: 'Noto Sans SC',
        text: '所行映我 字体测试 中文显示',
        weight: weight,
      );
    }
    _expectFiveWeights('Noto Sans SC/FontWeight', rendered);
  });

  testWidgets('Inter and Noto Sans SC respond to explicit wght variation axes', (tester) async {
    for (final family in ['Inter', 'Noto Sans SC']) {
      final rendered = <int, int>{};
      for (final weight in weights) {
        rendered[weight.value] = await _fingerprintWidget(
          tester,
          family: family,
          text: family == 'Inter' ? 'Slowlight 0123456789' : '所行映我 字体测试 中文显示',
          weight: FontWeight.w400,
          variations: [ui.FontVariation('wght', weight.value.toDouble())],
        );
      }
      _expectFiveWeights('$family/explicit wght', rendered);
    }
  });

  testWidgets('Inter italic variable font is selected independently', (tester) async {
    final normal = await _fingerprintWidget(
      tester,
      family: 'Inter',
      text: 'Slowlight variable font',
      weight: FontWeight.w400,
    );
    final italic = await _fingerprintWidget(
      tester,
      family: 'Inter',
      text: 'Slowlight variable font',
      weight: FontWeight.w400,
      style: FontStyle.italic,
    );
    expect(italic, isNot(normal));
  });
}
