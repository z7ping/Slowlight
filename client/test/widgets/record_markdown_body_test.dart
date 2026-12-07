import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/ui/fx.dart';
import 'package:slowlight/ui/theme_manager.dart';
import 'package:slowlight/widgets/record_markdown_body.dart';

import '../support/fx_test_host.dart';

void main() {
  test('Markdown links reuse the existing safe record URL contract', () {
    for (final url in ['https://example.org/page', 'http://example.org']) {
      expect(RecordMarkdownBody.canOpenLink(url), isTrue);
    }
    for (final url in <String?>[
      null, '', '/relative', 'file:///etc/passwd', 'javascript:alert(1)',
      'data:text/html,test', 'https://user@example.org', 'https://@example.org',
      'https://example.org/%xx', 'https://example.org/a b',
    ]) {
      expect(RecordMarkdownBody.canOpenLink(url), isFalse, reason: url);
    }
  });

  testWidgets('Markdown uses theme tokens and never loads embedded resources', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const markdown = '''
# 总结标题

**重点** 与普通正文

- 一项记录

> 引用

| 分类 | 内容 |
| --- | --- |
| 成果 | 很长的单元格文本很长的单元格文本很长的单元格文本 |

```text
long_code_line_abcdefghijklmnopqrstuvwxyz_abcdefghijklmnopqrstuvwxyz
```

![网络图](https://example.org/track.png)
![本地图](file:///private/image.png)
![内置图](resource:assets/example.png)
''';
    for (final theme in [ThemeManager.lightTheme, ThemeManager.darkTheme]) {
      await tester.pumpWidget(buildFxTestHost(
        theme: theme.copyWith(platform: TargetPlatform.android),
        home: const Scaffold(body: SingleChildScrollView(
          padding: EdgeInsets.all(SlowlightSpacing.xxxl),
          child: RecordMarkdownBody(data: markdown),
        )),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
          child: child!,
        ),
      ));
      await tester.pumpAndSettle();
      final renderer = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
      expect(renderer.data, markdown);
      expect(renderer.selectable, isTrue);
      expect(renderer.styleSheet!.p!.fontSize, isNotNull);
      expect(renderer.styleSheet!.textScaler!.scale(10), closeTo(13, .01));
      expect(find.text('图片（未加载）：网络图'), findsOneWidget);
      expect(find.text('图片（未加载）：本地图'), findsOneWidget);
      expect(find.text('图片（未加载）：内置图'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(find.byType(Table), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    await disposeFxTestHost(tester);
  });
}
