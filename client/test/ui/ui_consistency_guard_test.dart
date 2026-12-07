import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('已收口功能区域不得重新混入 Material 功能图标', () async {
    const files = [
      'lib/screens/settings_screen.dart',
      'lib/screens/focus_home_screen.dart',
      'lib/screens/login_screen.dart',
      'lib/screens/about_screen.dart',
      'lib/screens/task_tool_screen.dart',
      'lib/screens/habit_tool_screen.dart',
      'lib/screens/today_review_screen.dart',
      'lib/screens/search_screen.dart',
      'lib/screens/pomodoro_screen.dart',
      'lib/ui/widgets/fx_menu.dart',
      'lib/ui/widgets/fx_date_time_picker.dart',
      'lib/ui/widgets/fx_expansion_tile.dart',
      'lib/screens/migration_preview_dialog.dart',
      'lib/widgets/app_error_view.dart',
      'lib/widgets/habit_checkin_widget.dart',
      'lib/widgets/habit_editor_dialog.dart',
      'lib/widgets/reminder_review_body.dart',
      'lib/widgets/sync_status_badge.dart',
      'lib/widgets/dashboard/dashboard_body.dart',
      'lib/widgets/dashboard/dimension_summary_card.dart',
      'lib/widgets/dashboard/insight_card.dart',
      'lib/widgets/dashboard/onboarding_guide.dart',
      'lib/widgets/dashboard/rest_reminder_card.dart',
      'lib/widgets/dashboard/today_focus_summary.dart',
      'lib/widgets/dashboard/today_task_summary.dart',
      'lib/widgets/review/ai_review_card.dart',
      'lib/widgets/review/reflection_history_card.dart',
      'lib/widgets/review/task_analysis_tab.dart',
      'lib/widgets/review/task_today_tab.dart',
      'lib/screens/feishu_screen_sections.dart',
      'lib/screens/caldav_screen.dart',
      'lib/screens/webhook_screen.dart',
      'lib/widgets/task_tile.dart',
      'lib/widgets/task_filter_sort_sheet.dart',
    ];
    final mixed = <String>[];
    final materialIcon = RegExp(r'(?<![A-Za-z0-9_])Icons\.');
    for (final path in files) {
      final source = await File(path).readAsString();
      if (materialIcon.hasMatch(source)) mixed.add(path);
    }
    expect(
      mixed,
      isEmpty,
      reason: '功能图标必须沿用现有 Lucide 语义体系，避免同模块并行：${mixed.join(', ')}',
    );
  });

  test('正式导航和登录图标与唯一高保真原型保持一致', () async {
    final home = await File('lib/screens/focus_home_screen.dart').readAsString();
    final login = await File('lib/screens/login_screen.dart').readAsString();
    final tasks = await File('lib/screens/task_tool_screen.dart').readAsString();
    final menu = await File('lib/ui/widgets/fx_menu.dart').readAsString();
    final pubspec = await File('pubspec.yaml').readAsString();

    // 底栏与工具抽屉使用同一个 Lucide Repeat，不画两套习惯图标。
    expect(RegExp(r'LucideIcons\.repeat\b').allMatches(home).length, 2);
    expect(home.contains('LucideIcons.repeat2'), isFalse);
    // GitHub 是品牌资产，不能拿 gitFork 伪装成 GitHub 猫头。
    expect(login.contains("key: const ValueKey('login.github_brand_hero')"), isTrue);
    expect(login.contains('assets/github_mark.png'), isTrue);
    expect(pubspec.contains('- assets/github_mark.png'), isTrue);
    expect(login.contains('LucideIcons.gitFork'), isFalse);
    expect(tasks.contains('LucideIcons.check,'), isTrue);
    expect(menu.contains('Icon(LucideIcons.ellipsis'), isTrue);
  });

  test('正式界面不得用 Emoji 冒充周期、数据状态和弹窗功能图标', () async {
    final habit = await File('lib/screens/habit_tool_screen.dart').readAsString();
    final review = await File('lib/screens/today_review_screen.dart').readAsString();
    final search = await File('lib/screens/search_screen.dart').readAsString();
    final focus = await File('lib/screens/pomodoro_screen.dart').readAsString();
    for (final source in [habit, review]) {
      expect(source.contains("'morning' => '早晨'"), isTrue);
      expect(source.contains("'night' => '晚间'"), isTrue);
      expect(source.contains("'morning' => '☀️"), isFalse);
      expect(source.contains("'night' => '🌙"), isFalse);
    }
    // 自定义习惯/清单 Emoji 是数据，不在此处禁用。
    expect(search.contains('🔥 \${habit.streakCount}'), isFalse);
    expect(focus.contains("title: '🍅 专注设置'"), isFalse);
  });

  test('现役 Dashboard、同步与回顾保留统一语义图标', () async {
    final sync = await File('lib/widgets/sync_status_badge.dart').readAsString();
    final dashboard = await File('lib/widgets/dashboard/dashboard_body.dart')
        .readAsString();
    final review = await File('lib/widgets/review/task_today_tab.dart')
        .readAsString();
    final picker = await File('lib/ui/widgets/fx_date_time_picker.dart')
        .readAsString();
    expect(sync.contains('LucideIcons.cloudOff'), isTrue);
    expect(sync.contains('LucideIcons.refreshCw'), isTrue);
    expect(sync.contains('LucideIcons.triangleAlert'), isTrue);
    expect(dashboard.contains('LucideIcons.check'), isTrue);
    expect(review.contains('LucideIcons.pencil'), isTrue);
    expect(picker.contains('LucideIcons.chevronLeft'), isTrue);
    expect(picker.contains('LucideIcons.chevronRight'), isTrue);
  });

  test('创建、编辑、删除入口沿用统一 Lucide 操作语义', () async {
    final dashboard = await File('lib/widgets/dashboard/dashboard_body.dart').readAsString();
    final tokens = await File('lib/screens/access_token_settings.dart').readAsString();
    final webhook = await File('lib/screens/webhook_screen.dart').readAsString();
    final ai = await File('lib/screens/ai_settings_screen.dart').readAsString();
    final habit = await File('lib/screens/habit_tool_screen.dart').readAsString();
    final records = await File('lib/widgets/record_dialogs.dart').readAsString();
    final daily = await File('lib/screens/daily_todo_screen_sections.dart').readAsString();
    expect(dashboard.contains('icon: LucideIcons.plus'), isTrue);
    expect(tokens.contains('icon: LucideIcons.plus'), isTrue);
    expect(webhook.contains('icon: LucideIcons.plus'), isTrue);
    expect(webhook.contains('Icon(LucideIcons.trash2'), isTrue);
    expect(ai.contains('icon: LucideIcons.trash2'), isTrue);
    expect(habit.contains('Icon(LucideIcons.trash2'), isTrue);
    expect(records.contains('icon:LucideIcons.trash2'), isTrue);
    expect(records.contains('icon:LucideIcons.pencil'), isTrue);
    expect(daily.contains('icon: LucideIcons.pencil'), isTrue);
  });

  test('UI-24 操作图标在公共组件、菜单和双端入口保持一致', () async {
    final menu = await File('lib/ui/widgets/fx_menu.dart').readAsString();
    final dialog = await File('lib/ui/widgets/fx_dialog.dart').readAsString();
    final lists = await File('lib/screens/list_manage_screen.dart').readAsString();
    final tags = await File('lib/screens/system_tag_screen.dart').readAsString();
    final addTask = await File('lib/screens/add_task_screen.dart').readAsString();
    final reflection = await File('lib/widgets/reflection_composer.dart').readAsString();
    final login = await File('lib/screens/login_screen.dart').readAsString();
    final taskCreate = await File('lib/screens/task_create_sheet.dart').readAsString();
    final tokens = await File('lib/screens/access_token_settings.dart').readAsString();
    final review = await File('lib/screens/today_review_screen.dart').readAsString();
    final knowledge = await File('lib/widgets/dashboard/daily_knowledge_section.dart').readAsString();
    final detail = await File('lib/widgets/task_detail_sheet.dart').readAsString();
    final homeDetail = await File('lib/screens/home_task_detail_panel.dart').readAsString();
    final webhook = await File('lib/screens/webhook_screen.dart').readAsString();
    final habit = await File('lib/screens/habit_tool_screen.dart').readAsString();
    final tile = await File('lib/widgets/task_tile.dart').readAsString();
    final ai = await File('lib/screens/ai_settings_screen.dart').readAsString();
    final dailyTodo = await File('lib/screens/daily_todo_screen_sections.dart').readAsString();
    final records = await File('lib/widgets/record_dialogs.dart').readAsString();
    final config = await File('lib/widgets/record_configuration_dialog.dart').readAsString();
    final history = await File('lib/screens/migration_history_dialog.dart').readAsString();
    final calendar = await File('lib/screens/calendar_screen.dart').readAsString();
    final importDialog = await File('lib/widgets/local_record_import_dialog.dart').readAsString();
    final migration = await File('lib/screens/migration_preview_dialog.dart').readAsString();
    final checkin = await File('lib/widgets/habit_checkin_dialog.dart').readAsString();
    final habitEditor = await File('lib/widgets/habit_editor_dialog.dart').readAsString();
    final feishu = await File('lib/screens/feishu_screen_sections.dart').readAsString();

    expect(menu.contains('final IconData? icon;'), isTrue);
    expect(menu.contains('Icon(icon, size: SlowlightIconSize.sm'), isTrue);
    expect(menu.contains('SizedBox(width: SlowlightSpacing.md)'), isTrue);
    expect(dialog.contains('IconData? confirmIcon'), isTrue);
    expect(dialog.contains('icon: confirmIcon'), isTrue);

    for (final source in [lists, tags]) {
      expect(source.contains('icon: LucideIcons.pencil'), isTrue);
      expect(source.contains('icon: LucideIcons.trash2'), isTrue);
    }
    expect(lists.contains('icon: LucideIcons.x'), isTrue);
    expect(addTask.contains('icon: LucideIcons.trash2'), isTrue);
    expect(reflection.contains("label: '新建标签'"), isTrue);
    expect(reflection.contains("label: '＋ 新建标签'"), isFalse);
    expect(reflection.contains('icon: LucideIcons.plus'), isTrue);

    expect(login.contains('LucideIcons.chevronLeft'), isTrue);
    expect(login.contains('LucideIcons.arrowLeft'), isFalse);
    expect(login.contains('icon: _githubCredentialsSaved ? LucideIcons.chevronLeft : null'), isTrue);
    expect(taskCreate.contains('LucideIcons.chevronLeft'), isTrue);
    expect(taskCreate.contains('LucideIcons.arrowLeft'), isFalse);
    expect(tokens.contains('LucideIcons.chevronLeft'), isTrue);
    expect(tokens.contains('LucideIcons.x'), isTrue);
    expect(review.contains('icon:LucideIcons.chevronLeft'), isTrue);
    expect(knowledge.contains('LucideIcons.chevronLeft'), isTrue);
    expect(knowledge.contains('LucideIcons.x'), isTrue);

    expect(detail.contains('confirmIcon: LucideIcons.trash2'), isTrue);
    expect(detail.contains('icon: LucideIcons.plus'), isTrue);
    expect(detail.contains('LucideIcons.chevronLeft'), isTrue);
    expect(homeDetail.contains('LucideIcons.x'), isTrue);
    expect(homeDetail.contains('Icons.close'), isFalse);
    expect(homeDetail.contains('confirmIcon: LucideIcons.trash2'), isTrue);
    expect(homeDetail.contains('icon: LucideIcons.trash2'), isTrue);
    expect(webhook.contains('confirmIcon: LucideIcons.trash2'), isTrue);
    expect(webhook.contains('icon: LucideIcons.x'), isTrue);
    expect(habit.contains('confirmIcon: LucideIcons.trash2'), isTrue);
    expect(habit.contains('icon: LucideIcons.trash2'), isTrue);
    expect(RegExp('confirmIcon: LucideIcons.trash2').allMatches(tile).length, 3);
    expect(ai.contains('confirmIcon: LucideIcons.trash2'), isTrue);
    expect(dailyTodo.contains('icon: LucideIcons.pencil'), isTrue);
    expect(records.contains('confirmIcon:LucideIcons.trash2'), isTrue);
    expect(records.contains('icon:LucideIcons.x'), isTrue);
    expect(records.contains('LucideIcons.chevronLeft'), isTrue);
    expect(records.contains('icon:_unknown?LucideIcons.chevronLeft:null'), isTrue);
    expect(config.contains('icon:LucideIcons.plus'), isTrue);
    expect(config.contains('icon:LucideIcons.x'), isTrue);
    expect(config.contains('icon:_unknown||_refreshRequired?LucideIcons.chevronLeft:null'), isTrue);
    expect(config.contains('LucideIcons.chevronLeft'), isTrue);
    expect(history.contains('icon: LucideIcons.x'), isTrue);
    expect(calendar.contains('icon: LucideIcons.x'), isTrue);
    expect(importDialog.contains('icon: _attempted ? LucideIcons.x : null'), isTrue);
    expect(migration.contains('icon: icon'), isTrue);
    expect(migration.contains('LucideIcons.chevronLeft'), isTrue);
    expect(migration.contains('LucideIcons.x'), isTrue);
    expect(checkin.contains('confirmIcon: unknown ? LucideIcons.chevronLeft : null'), isTrue);
    expect(habitEditor.contains('confirmIcon: _resultUnknown ? LucideIcons.chevronLeft : null'), isTrue);
    expect(feishu.contains("label: _isCreatingTemplate ? '创建中…' : '创建数据模板'"), isTrue);
    expect(feishu.contains('icon: LucideIcons.plus'), isTrue);
  });

  test('生产操作入口不使用字符箭头或 Material 操作图标替代 Lucide', () async {
    final offenders = <String>[];
    final roots = ['lib/screens', 'lib/widgets', 'lib/ui/widgets'];
    final forbiddenLabelGlyph = RegExp(
      r"""(?:label|tooltip)\s*:\s*['"][^'"]*[＋×✕←‹→›]""",
    );
    final materialOperationIcon = RegExp(
      r'Icons\.(?:close|delete_outline|delete|edit|add|arrow_back)\b',
    );
    final legacyBackIcon = RegExp(r'LucideIcons\.arrowLeft\b');

    for (final root in roots) {
      await for (final entity in Directory(root).list(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = await entity.readAsString();
        if (forbiddenLabelGlyph.hasMatch(source) ||
            materialOperationIcon.hasMatch(source) ||
            legacyBackIcon.hasMatch(source)) {
          offenders.add(entity.path);
        }
      }
    }

    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });

  test('所有标签入口由 TagChoiceField 唯一承载 FxChoiceChip 选择视觉', () async {
    final shared = await File('lib/widgets/tag_choice_field.dart').readAsString();
    expect(shared.contains('FxChoiceChip('), isTrue);
    for (final path in [
      'lib/widgets/tag_picker.dart',
      'lib/widgets/system_tag_picker.dart',
    ]) {
      final source = await File(path).readAsString();
      expect(source.contains('TagChoiceField('), isTrue, reason: path);
      expect(source.contains('FxChoiceChip('), isFalse,
          reason: '$path 不应重新自绘第二套标签 Chip');
    }
  });

  test('业务层不得重新引用待退役的特殊间距别名', () async {
    final oldSpacing = RegExp(
      r'\bSlowlightSpacing\.(?:xxs|sm|lg|xxl|section|spacious)\b',
    );
    final offenders = <String>[];
    for (final directory in ['lib/screens', 'lib/widgets']) {
      await for (final entity in Directory(directory).list(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final source = await entity.readAsString();
        if (oldSpacing.hasMatch(source)) offenders.add(entity.path);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: '旧尺度只允许 Fx 兼容层保留，不得继续扩散至业务页面',
    );
  });
}
