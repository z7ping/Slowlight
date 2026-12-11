import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/habit.dart';
import '../models/habit_schedule_rule.dart';
import '../models/habit_timezone_policy.dart';
import '../models/observation_tag.dart';
import '../models/tag.dart';
import '../repositories/tag_links_repository.dart';
import '../repositories/tag_repository.dart';
import '../repositories/observation_tag_repository.dart';
import '../ui/fx.dart';
import 'tag_choice_field.dart';
import 'tag_picker.dart';

class HabitEditorValue {
  final String name;
  final String icon;
  final String color;
  final String frequency;
  final Map<String, dynamic> scheduleRule;
  final String recordType;
  final String recordUnit;
  final String recordTimeLabel;
  final bool allowMultiplePerDay;
  final String goalPeriod;
  final String goalMetric;
  final int goalValue;
  final int targetDays;
  final int? systemTagId;
  final List<int>? tagIds;
  final List<Tag> selectedTags;
  final String preferredPeriod;
  final int durationMin;
  final bool generateTask;
  final bool showCheckinDialog;
  final String specificTime;
  final Map<String, dynamic> reminderAt;

  const HabitEditorValue({
    required this.name,
    required this.icon,
    required this.color,
    required this.frequency,
    this.scheduleRule = const {},
    this.recordType = 'legacy',
    this.recordUnit = '次',
    this.recordTimeLabel = '',
    this.allowMultiplePerDay = false,
    this.goalPeriod = 'none',
    this.goalMetric = 'events',
    this.goalValue = 0,
    required this.targetDays,
    required this.systemTagId,
    this.tagIds,
    this.selectedTags = const [],
    required this.preferredPeriod,
    required this.durationMin,
    required this.generateTask,
    required this.showCheckinDialog,
    required this.specificTime,
    required this.reminderAt,
  });
}

class HabitEditorDialog extends StatefulWidget {
  final Habit? habit;
  final Future<void> Function(HabitEditorValue)? onSubmit;
  final HabitEditorValue? initialValue;
  final ValueChanged<HabitEditorValue>? onUnconfirmed;
  final VoidCallback? onReceiptReviewed;
  final Future<String?> Function()? loadEarliestLogDate;
  final TagRepository? tagRepository;

  const HabitEditorDialog(
      {super.key,
      this.habit,
      this.onSubmit,
      this.initialValue,
      this.onUnconfirmed,
      this.onReceiptReviewed,
      this.loadEarliestLogDate,
      this.tagRepository});

  static Future<HabitEditorValue?> show(BuildContext context,
      {Habit? habit,
      Future<void> Function(HabitEditorValue)? onSubmit,
      HabitEditorValue? initialValue,
      ValueChanged<HabitEditorValue>? onUnconfirmed,
      VoidCallback? onReceiptReviewed,
      Future<String?> Function()? loadEarliestLogDate,
      TagRepository? tagRepository}) {
    final editorKey = GlobalKey<_HabitEditorDialogState>();
    Widget editor(BuildContext _) => HabitEditorDialog(
          key: editorKey,
          habit: habit,
          onSubmit: onSubmit,
          initialValue: initialValue,
          onUnconfirmed: onUnconfirmed,
          onReceiptReviewed: onReceiptReviewed,
          loadEarliestLogDate: loadEarliestLogDate,
          tagRepository: tagRepository,
        );
    final platform = Theme.of(context).platform;
    if (platform == TargetPlatform.android || platform == TargetPlatform.iOS) {
      // One sheet surface, preserving the existing explicit cancellation and
      // in-flight-save protection instead of adding a nested dialog.
      return FxSheet.show<HabitEditorValue>(
        context: context,
        isScrollControlled: true,
        isDismissible: false,
        draggable: false,
        showCloseButton: false,
        showDragHandle: true,
        onDismissRequested: () async {
          final editor = editorKey.currentState;
          if (editor != null) await editor._requestClose();
        },
        padding: EdgeInsets.zero,
        backgroundColor: fxSurface(context),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(SlowlightRadius.xl),
          ),
        ),
        builder: editor,
      );
    }
    return FxDialog.raw<HabitEditorValue>(
      context: context,
      barrierDismissible: false,
      builder: editor,
    );
  }

  @override
  State<HabitEditorDialog> createState() => _HabitEditorDialogState();
}

class _HabitEditorDialogState extends State<HabitEditorDialog> {
  late final TextEditingController _name;
  late final TextEditingController _targetDays;
  late final TextEditingController _duration;
  late final TextEditingController _recordUnit;
  late final TextEditingController _recordTimeLabel;
  late final TextEditingController _goalValue;
  late bool _allowMultiplePerDay;
  late String _goalPeriod;
  late String _goalMetric;
  List<ObservationTag> _tags = const [];
  bool _loadingTags = true;
  String? _validationError;
  bool _submitting = false;
  bool _resultUnknown = false;
  bool _canonicalTagsReady = false;
  bool _allowMobilePop = false;
  bool _closePending = false;
  late String _initialDraftFingerprint;
  String? _legacyScheduleFingerprint;
  String? _automaticLegacyAnchor, _earliestLogDate;
  bool _legacyAnchorTouched = false, _legacyUpgrade = false;
  bool _legacyHistoryLoading = false, _legacyHistoryReady = false;
  bool get _legacy => widget.habit?.scheduleRule.isEmpty == true;
  bool get _preservesLegacySchedule =>
      !_legacyUpgrade && _legacyScheduleFingerprint != null &&
      _legacyScheduleFingerprint == jsonEncode(_currentRule().toJson());
  bool get _legacyRecordTypeAvailable =>
      widget.habit?.recordType == 'legacy' ||
      widget.initialValue?.recordType == 'legacy';
  List<String> get _recordTypes => [
    if (_legacyRecordTypeAvailable) 'legacy', 'check', 'duration', 'count',
  ];
  List<Tag> _selectedTags = const [];
  late String _icon;
  late String _color;
  late String _frequency;
  final Map<String, String> _modeUnits = {'interval':'day','specific':'week','goal':'week'};
  final Map<String, String> _modeEvery = {'interval':'1','specific':'1','goal':'1'};
  // Switching to a mode that cannot schedule reminders must not erase the
  // previous mode's unsubmitted reminder choice.
  final Map<String, String> _modeReminderModes = {};
  final Map<String, String> _modeReminderTimes = {};
  late String _mode;
  late String _unit;
  late String _hourMode;
  late String _reminderMode;
  // Preserve old/imported V3 times even when the legacy time fields are empty.
  late String _anchorTimeFallback;
  late String _reminderTimeFallback;
  late bool _monthLast;
  late bool _sameDayMultiple;
  bool _previewExpanded = false;
  late List<int> _weekdays;
  late List<int> _monthDays;
  late TimeOfDay _windowStart;
  late TimeOfDay _windowEnd;
  late final TextEditingController _every;
  late final TextEditingController _targetCount;
  late final TextEditingController _anchorDate;
  late String _recordType;
  int? _systemTagId;
  late String _preferredPeriod;
  late bool _generateTask;
  late bool _showCheckinDialog;
  TimeOfDay? _specificTime;
  TimeOfDay? _reminder;

  static const _templates = <Map<String, String>>[
    {'name': '每2小时喝水', 'icon': '💧', 'color': '#13c2c2', 'mode': 'interval', 'unit': 'hour', 'every': '2'},
    {'name': '每周三次', 'icon': '🏃', 'color': '#52c41a', 'mode': 'goal', 'unit': 'week', 'every': '1', 'target': '3'},
    {'name': '周一三五', 'icon': '📚', 'color': '#1890ff', 'mode': 'specific', 'unit': 'week', 'every': '1'},
    {
      'name': '早起',
      'icon': '🌅',
      'color': '#fa8c16',
      'record_type': 'check',
      'record_time_label': '起床时间'
    },
    {
      'name': '喝水',
      'icon': '💧',
      'color': '#13c2c2',
      'mode': 'goal',
      'unit': 'day',
      'every': '1',
      'target': '1',
      'record_type': 'count',
      'record_unit': '杯',
      'allow_multiple_per_day': 'true',
      'goal_period': 'day',
      'goal_metric': 'count',
      'goal_value': '8'
    },
    {'name': '运动', 'icon': '💪', 'color': '#52c41a'},
    {'name': '阅读', 'icon': '📚', 'color': '#1890ff', 'record_type': 'duration'},
    {'name': '冥想', 'icon': '🧘', 'color': '#722ed1'},
    {'name': '早睡', 'icon': '💤', 'color': '#2f54eb'},
  ];

  static const _icons = [
    '✅',
    '💪',
    '📚',
    '🏃',
    '🧘',
    '💧',
    '🍎',
    '💤',
    '📝',
    '🎯',
    '✍️',
    '🌍',
    '🌅',
  ];
  static const _colors = [
    '#52c41a',
    '#1890ff',
    '#722ed1',
    '#eb2f96',
    '#fa8c16',
    '#13c2c2',
    '#f5222d',
    '#2f54eb',
  ];

  @override
  void initState() {
    super.initState();
    final habit = widget.habit;
    final draft = widget.initialValue;
    _name = TextEditingController(text: habit?.name ?? '');
    _targetDays = TextEditingController(
      text: (habit?.targetDays ?? 0).toString(),
    );
    _duration = TextEditingController(
      text: (habit?.durationMin ?? 0).toString(),
    );
    _icon = habit?.icon ?? '✅';
    _color = habit?.color ?? '#52c41a';
    _frequency = draft?.frequency ?? habit?.frequency ?? 'daily';
    _recordType = habit?.recordType ?? 'check';
    _recordUnit = TextEditingController(text: habit?.recordUnit ?? '次');
    _recordTimeLabel =
        TextEditingController(text: habit?.recordTimeLabel ?? '');
    _allowMultiplePerDay = habit?.allowMultiplePerDay ?? false;
    _goalPeriod = habit?.goalPeriod ?? 'none';
    _goalMetric = habit?.goalMetric ?? 'events';
    _goalValue =
        TextEditingController(text: (habit?.goalValue ?? 0).toString());
    // An unconfirmed V3 edit is the latest draft. Do not reconstruct the
    // schedule from the old persisted habit and silently lose its selections.
    final rule = HabitScheduleRule.fromJson(
      draft?.scheduleRule ?? habit?.scheduleRule ?? const {},
      legacyFrequency: _frequency,
    );
    _mode = rule.kind;
    _unit = rule.unit;
    _modeUnits[_mode] = _unit;
    _modeEvery[_mode] = rule.every.toString();
    _hourMode = rule.hourMode;
    _reminderMode = rule.reminderMode;
    _modeReminderModes[_mode] = _reminderMode;
    _anchorTimeFallback = rule.anchorTime;
    _reminderTimeFallback = rule.reminderTime;
    _monthLast = rule.lastDay;
    _sameDayMultiple = rule.sameDayMultiple;
    _weekdays = List.of(rule.weekdays);
    _monthDays = List.of(rule.monthDays);
    _every = TextEditingController(text: rule.every.toString());
    _targetCount = TextEditingController(text: rule.targetCount.toString());
    _anchorDate = TextEditingController(text: rule.anchorDate);
    _windowStart = _parseTime(rule.windowStart) ?? const TimeOfDay(hour: 8, minute: 0);
    _windowEnd = _parseTime(rule.windowEnd) ?? const TimeOfDay(hour: 22, minute: 0);
    _systemTagId = habit?.systemTagId;
    _preferredPeriod = habit?.preferredPeriod ?? '';
    _specificTime = _parseTime(habit?.specificTime ?? '');
    _generateTask = habit?.generateTask ?? false;
    _showCheckinDialog = habit?.showCheckinDialog ?? false;

    final reminderAt = draft?.reminderAt ?? habit?.reminderAt ?? const <String, dynamic>{};
    final hour = reminderAt['hour'];
    final minute = reminderAt['minute'];
    final enabled = reminderAt['enabled'];
    if (enabled != false &&
        hour is int &&
        minute is int &&
        hour >= 0 &&
        hour <= 23 &&
        minute >= 0 &&
        minute <= 59) {
      _reminder = TimeOfDay(hour: hour, minute: minute);
    }
    _loadTags();
    _loadCanonicalTags();
    if (draft != null) {
      _name.text = draft.name;
      _targetDays.text = '${draft.targetDays}';
      _duration.text = '${draft.durationMin}';
      _recordUnit.text = draft.recordUnit;
      _recordTimeLabel.text = draft.recordTimeLabel;
      _goalValue.text = '${draft.goalValue}';
      _icon = draft.icon;
      _color = draft.color;
      _frequency = draft.frequency;
      _recordType = draft.recordType;
      _allowMultiplePerDay = draft.allowMultiplePerDay;
      _goalPeriod = draft.goalPeriod;
      _goalMetric = draft.goalMetric;
      _systemTagId = draft.systemTagId;
      _preferredPeriod = draft.preferredPeriod;
      _specificTime = _parseTime(draft.specificTime);
      _generateTask = draft.generateTask;
      _showCheckinDialog = draft.showCheckinDialog;
       _resultUnknown = true;
      _validationError = '已恢复上次未确认的草稿。请核对列表；确认未保存后再允许重新保存。';
    }
    // A persisted V3 rule is authoritative, including when its legacy
    // reminder_at projection is stale. For empty legacy rules keep the
    // existing time as the starting point for an optional conversion.
    final hasRule = (draft?.scheduleRule ?? habit?.scheduleRule ?? const {}).isNotEmpty;
    if (hasRule) {
      _reminder = _parseTime(rule.reminderTime);
    } else {
      if (_specificTime != null) {
        _anchorTimeFallback = _formatTime(_specificTime!);
      }
      if (_reminder != null) {
        _reminderMode = 'daily';
        _reminderTimeFallback = _formatTime(_reminder!);
      }
    }
    _modeReminderModes[_mode] = _reminderMode;
    _modeReminderTimes[_mode] = _reminderTimeFallback;
    // An empty stored rule uses the legacy frequency. Defaults in the editor
    // are a starting point for a new rule, rather than a pending migration.
    if (habit?.scheduleRule.isEmpty == true &&
        (draft == null || draft.scheduleRule.isEmpty)) {
      _legacyScheduleFingerprint = jsonEncode(_currentRule().toJson());
      _automaticLegacyAnchor = _anchorDate.text;
    }
    _initialDraftFingerprint = _draftFingerprint();
    if (_legacy && widget.loadEarliestLogDate != null) {
      unawaited(_loadLegacyHistory());
    }
  }

  Future<void> _loadLegacyHistory() async {
    final load = widget.loadEarliestLogDate;
    if (load == null || _legacyHistoryLoading) return;
    setState(() { _legacyHistoryLoading = true; _legacyHistoryReady = false; });
    try {
      final earliest = await load();
      if (!mounted) return;
      if (earliest != null && HabitScheduleRule(anchorDate: earliest).anchor == null) {
        throw const FormatException('历史日期无效');
      }
      setState(() {
        _earliestLogDate = earliest;
        _legacyHistoryReady = true;
        // Hydrate only an untouched provisional date. Update the baseline too,
        // so an unrelated rename still preserves the stored empty schedule.
        if (earliest != null && !_legacyAnchorTouched &&
            _legacyScheduleFingerprint != null && _anchorDate.text == _automaticLegacyAnchor) {
          final baseline = jsonDecode(_legacyScheduleFingerprint!) as Map<String, dynamic>;
          baseline['anchor_date'] = earliest;
          _legacyScheduleFingerprint = jsonEncode(baseline);
          _automaticLegacyAnchor = earliest;
          _anchorDate.text = earliest;
        }
      });
    } catch (_) {
      if (mounted) setState(() { _earliestLogDate = null; _legacyHistoryReady = false; });
    } finally {
      if (mounted) setState(() => _legacyHistoryLoading = false);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _targetDays.dispose();
    _duration.dispose();
    _recordUnit.dispose();
    _recordTimeLabel.dispose();
    _goalValue.dispose();
    _every.dispose();
    _targetCount.dispose();
    _anchorDate.dispose();
    super.dispose();
  }

  Future<void> _loadTags() async {
    try {
      final tags = await ObservationTagRepository().getAll();
      if (!mounted) return;
      setState(() {
        _tags = tags;
        _loadingTags = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        // 标签读取失败不应清空已有的关联，避免保存其他字段时丢失数据。
        _loadingTags = false;
      });
    }
  }

  Future<void> _loadCanonicalTags() async {
    if (widget.initialValue case final draft?) {
      _selectedTags = List<Tag>.from(draft.selectedTags);
      _canonicalTagsReady = draft.tagIds != null;
      return;
    }
    final habit = widget.habit;
    if (habit == null) {
      if (mounted) setState(() => _canonicalTagsReady = true);
      return;
    }
    try {
      final tags =
          await TagLinksRepository().getFor(TagLinkedEntity.habit, habit.id);
      if (!mounted) return;
      final wasPristine = _draftFingerprint() == _initialDraftFingerprint;
      setState(() {
        _selectedTags = tags;
        _canonicalTagsReady = true;
        // Loading linked tags does not count as user editing.
        if (wasPristine) _initialDraftFingerprint = _draftFingerprint();
      });
    } catch (_) {
      // 编辑其他字段时不能把加载失败解释成“用户清空了标签”。
      // 当前模式下不提供多选编辑，提交时保持现有关联不动。
    }
  }

  String _draftFingerprint() => jsonEncode([
    _name.text,
    _targetDays.text,
    _duration.text,
    _recordUnit.text,
    _recordTimeLabel.text,
    _goalValue.text,
    _icon,
    _color,
    _frequency,
    _recordType,
    _allowMultiplePerDay,
    _goalPeriod,
    _goalMetric,
    _mode,
    _unit,
    _modeUnits,
    _modeEvery,
    _modeReminderModes,
    _modeReminderTimes,
    _hourMode,
    _reminderMode,
    _anchorTimeFallback,
    _reminderTimeFallback,
    _monthLast,
    _sameDayMultiple,
    _weekdays,
    _monthDays,
    _every.text,
    _targetCount.text,
    _anchorDate.text == _automaticLegacyAnchor ? null : _anchorDate.text,
    _legacyUpgrade,
    _windowStart.toString(),
    _windowEnd.toString(),
    _systemTagId,
    _preferredPeriod,
    _specificTime?.toString(),
    _generateTask,
    _showCheckinDialog,
    _reminder?.toString(),
    (_selectedTags.map((tag) => tag.id).toList()..sort()),
  ]);

  Future<void> _requestClose() async {
    if (_submitting || _closePending) return;
    final changed = _draftFingerprint() != _initialDraftFingerprint;
    if (changed || _resultUnknown) {
      _closePending = true;
      try {
        final discard = await FxDialog.confirm(
          context: context,
          title: _resultUnknown
              ? '习惯保存结果未确认'
              : '放弃未保存的习惯？',
          content: _resultUnknown
              ? '保存可能已成功。请先核对习惯列表，避免重复创建。'
              : '关闭后将丢失当前编辑的内容。',
          confirmText: _resultUnknown ? '返回核对' : '放弃修改',
          destructive: !_resultUnknown,
          draftDiscard: !_resultUnknown,
        );
        if (discard != true || !mounted) return;
      } finally {
        _closePending = false;
      }
    }
    if (!mounted) return;
    // Windows Escape, cancel and Android Back must follow one draft guard.
    setState(() => _allowMobilePop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !FxDialog.finish<HabitEditorValue>(context)) {
        setState(() => _allowMobilePop = false);
      }
    });
  }

  void _complete(HabitEditorValue value) {
    setState(() => _allowMobilePop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !FxDialog.finish<HabitEditorValue>(context, value)) {
        setState(() => _allowMobilePop = false);
      }
    });
  }

  void _rememberMode() {
    _modeUnits[_mode] = _unit;
    _modeEvery[_mode] = _every.text;
    _modeReminderModes[_mode] = _reminderMode;
    _modeReminderTimes[_mode] = _reminderTimeFallback;
  }

  void _restoreModeReminder() {
    _reminderMode = _modeReminderModes[_mode] ?? _reminderMode;
    if (_mode == 'goal' && _reminderMode == 'schedule') {
      _reminderMode = 'daily';
    }
    _reminderTimeFallback = _modeReminderTimes[_mode] ?? _reminderTimeFallback;
    _reminder = _parseTime(_reminderTimeFallback);
    _modeReminderModes[_mode] = _reminderMode;
    _modeReminderTimes[_mode] = _reminderTimeFallback;
  }

  void _markReceiptReviewed() {
    // The user has explicitly confirmed that replay is safe. An old saved
    // recovery draft must not reappear after a subsequent cancellation.
    widget.onReceiptReviewed?.call();
    setState(() {
      _resultUnknown = false;
      _validationError = null;
    });
  }

  void _applyTemplate(Map<String, String> template) {
    setState(() {
      _name.text = template['name'] ?? '';
      _icon = template['icon'] ?? '✅';
      _color = template['color'] ?? '#52c41a';
      _frequency = 'daily';
      _rememberMode();
      _mode = template['mode'] ?? 'interval';
      _unit = template['unit'] ?? 'day';
      _every.text = template['every'] ?? '1';
      _targetCount.text = template['target'] ?? '3';
      _modeUnits[_mode] = _unit;
      _modeEvery[_mode] = _every.text;
      _restoreModeReminder();
      if (_mode == 'specific') _weekdays = [1, 3, 5];
      _recordType = template['record_type'] ?? 'check';
      _recordTimeLabel.text = template['record_time_label'] ?? '';
      _allowMultiplePerDay = template['allow_multiple_per_day'] == 'true';
      _sameDayMultiple = _allowMultiplePerDay;
      _goalPeriod = template['goal_period'] ?? 'none';
      _goalMetric = template['goal_metric'] ?? 'events';
      _goalValue.text = template['goal_value'] ?? '0';
      _recordUnit.text = template['record_unit'] ?? '次';
    });
  }

  bool get _dailyGoal => _mode == 'goal' && _unit == 'day';
  bool get _explicitDailyGoal => _dailyGoal && _goalPeriod == 'day' &&
      (int.tryParse(_goalValue.text.trim()) ?? 0) > 0;

  String get _dailyGoalSummary {
    final value = int.tryParse(_goalValue.text.trim()) ?? 0;
    final unit = switch (_goalMetric) {
      'count' => _recordUnit.text.trim(),
      'duration' => '分钟',
      _ => '次',
    };
    return '每天${_goalMetric == 'events' ? '完成' : '累计'}$value$unit';
  }

  HabitScheduleRule _currentRule() => HabitScheduleRule(
    kind: _mode, unit: _unit,
    every: _dailyGoal ? 1 : int.tryParse(_every.text.trim()) ?? 0,
    anchorDate: _anchorDate.text.trim(),
    anchorTime: _anchorTimeFallback,
    hourMode: _hourMode,
    windowStart: _formatTime(_windowStart),
    windowEnd: _formatTime(_windowEnd),
    weekdays: _weekdays, monthDays: _monthDays,
    lastDay: _monthLast,
    targetCount: _explicitDailyGoal
        ? 1 : int.tryParse(_targetCount.text.trim()) ?? 0,
    sameDayMultiple: _sameDayMultiple,
    reminderMode: _reminderMode,
    reminderTime: _reminder == null ? _reminderTimeFallback : _formatTime(_reminder!),
  );

  Future<void> _submit() async {
    if (_submitting || _resultUnknown) return;
    final name = _name.text.trim();
    final rule = _currentRule();
    final schedule = rule.toJson();
    final preserveLegacySchedule = _preservesLegacySchedule;
    final targetText = _targetDays.text.trim();
    final durationText = _duration.text.trim();
    final target = targetText.isEmpty ? 0 : int.tryParse(targetText);
    final duration = durationText.isEmpty ? 0 : int.tryParse(durationText);
    final recordUnit = _recordUnit.text.trim();
    final recordTimeLabel = _recordTimeLabel.text.trim();
    final goalValue = int.tryParse(_goalValue.text.trim());
    String? error;
    if (name.isEmpty) {
      error = '请填写习惯名称';
    } else if (target == null || target < 0) {
      error = '目标天数必须是 0 或正整数';
    } else if (recordUnit.isEmpty || recordUnit.length > 20) {
      error = '计数单位应为 1～20 个字符';
    } else if (recordTimeLabel.length > 40) {
      error = '实际时间字段名称不能超过 40 字';
    } else if (duration == null || duration < 0) {
      error = '预期时长必须是 0 或正整数';
    } else if (goalValue == null || goalValue < 0 || goalValue > 100000) {
      error = '周期目标必须是 0～100000';
    } else if (goalValue > 0 && _goalPeriod == 'none') {
      error = '请为目标选择统计周期';
    } else if (goalValue > 0 &&
        ((_goalMetric == 'count' && _recordType != 'count') ||
            (_goalMetric == 'duration' &&
                _recordType != 'duration' &&
                _recordType != 'legacy'))) {
      error = '累计方式与记录类型不匹配';
    }
    if (error == null && !preserveLegacySchedule) {
      error = rule.validationError;
      if (error == null && _legacy) {
        if (!_legacyHistoryReady) {
          error = _legacyHistoryLoading ? '正在核对历史记录，请稍后保存排期' : '历史记录未确认，不能补全排期；请重新读取';
        } else if (_earliestLogDate != null && rule.anchorDate.compareTo(_earliestLogDate!) > 0) {
          error = '起算日不能晚于已有最早记录（$_earliestLogDate）';
        }
      }
    }
    if (error != null) {
      setState(() => _validationError = error);
      return;
    }
    setState(() => _validationError = null);
    final value = HabitEditorValue(
      name: name,
      icon: _icon,
      color: _color,
      frequency: preserveLegacySchedule
          ? _frequency
          : _mode == 'interval' && rule.every == 1
              ? const {'day': 'daily', 'week': 'weekly', 'month': 'monthly', 'year': 'yearly'}[_unit] ?? 'custom'
              : 'custom',
      scheduleRule: preserveLegacySchedule ? const {} : schedule,
      recordType: _recordType,
      recordUnit: recordUnit,
      recordTimeLabel: recordTimeLabel,
      // V3 goal same-day behavior is governed by the schedule rule. Keep
      // the legacy field aligned for list actions and older clients.
      allowMultiplePerDay: preserveLegacySchedule
          ? _allowMultiplePerDay
          : _mode == 'goal'
              ? _sameDayMultiple
              // Existing non-goal rows may carry a legacy flag needed for
              // historical interpretation. Do not rewrite it on rename.
              : widget.habit?.allowMultiplePerDay ?? false,
      goalPeriod: _goalPeriod,
      goalMetric: _goalMetric,
      goalValue: goalValue!,
      targetDays: target!,
      systemTagId: _systemTagId,
      tagIds: _canonicalTagsReady
          ? _selectedTags.map((tag) => tag.id).toList(growable: false)
          : null,
      selectedTags: List<Tag>.unmodifiable(_selectedTags),
      preferredPeriod: _preferredPeriod,
      durationMin: duration!,
      generateTask: _generateTask,
      showCheckinDialog: _showCheckinDialog,
      specificTime: _specificTime == null ? '' : _formatTime(_specificTime!),
      reminderAt: preserveLegacySchedule
          ? Map<String, dynamic>.of(widget.initialValue?.reminderAt ??
              widget.habit!.reminderAt)
          : _reminderMode != 'daily'
              ? const <String, dynamic>{'enabled': false}
              : {
                  'enabled': true,
                  'hour': HabitScheduleRule.minute(rule.reminderTime) ~/ 60,
                  'minute': HabitScheduleRule.minute(rule.reminderTime) % 60,
                },
    );
    if (widget.onSubmit == null) {
      _complete(value);
      return;
    }
    setState(() => _submitting = true);
    try {
      await widget.onSubmit!(value);
      if (!mounted) return;
      setState(() => _submitting = false);
      _complete(value);
    } on HabitKnownWriteBlock catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _resultUnknown = false;
        _validationError = error.message;
      });
    } catch (error) {
      FxNotice.recordError('习惯保存结果未确认', error);
      if (!mounted) return;
      widget.onUnconfirmed?.call(value);
      setState(() {
        _submitting = false;
        _resultUnknown = true;
        _validationError = '保存结果未确认，输入已保留。请核对习惯列表后再决定是否重新保存。';
      });
    }
  }

  Widget _canonicalTagMenu() {
    if (!_canonicalTagsReady) {
      return Text('多标签暂不可编辑，原有关联会保留',
        style: SlowlightTypography.secondary(context));
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: FxMenu<int>(
        key: const ValueKey('habit-editor-tags-menu'),
        enabled: !_submitting,
        constraints: const BoxConstraints(maxWidth: 276, maxHeight: 320),
        contentBuilder: (menuContext, done) => StatefulBuilder(
          builder: (menuContext, refresh) => Padding(
            padding: const EdgeInsets.all(SlowlightSpacing.xs),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(child: SingleChildScrollView(
                  primary: false,
                  child: TagPicker(
                    label: '标签（可多选）',
                    compactGrid: true,
                    repository: widget.tagRepository,
                    selectedTags: _selectedTags,
                    enabled: !_submitting,
                    onChanged: (tags) {
                      if (!mounted || _submitting) return;
                      setState(() => _selectedTags = tags);
                      if (menuContext.mounted) refresh(() {});
                    },
                  ),
                )),
                const SizedBox(height: SlowlightSpacing.xs),
                FxDialogActions(actions: [
                  FxButton(label: '完成', size: FxButtonSize.sm, onPressed: done),
                ]),
              ],
            ),
          ),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: SlowlightPlatformDensity.usesMobileTouchTargets
                ? SlowlightControlSize.minTouchTarget : SlowlightDialogCloseButton.size,
            maxWidth: 276,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(LucideIcons.tag, size: SlowlightIconSize.sm),
              const SizedBox(width: SlowlightSpacing.xs),
              Flexible(child: Text(
                _selectedTags.isEmpty ? '添加标签' :
                    _selectedTags.map((tag) => '#${tag.name}').join('、'),
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: SlowlightTypography.componentSecondary(context),
              )),
              const SizedBox(width: SlowlightSpacing.xs),
              const Icon(LucideIcons.chevronDown, size: SlowlightIconSize.sm),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mobile = theme.platform == TargetPlatform.android ||
        theme.platform == TargetPlatform.iOS;
    final mobileCancelAction = FxButton(
      label: '取消',
      expanded: true,
      variant: FxButtonVariant.outline,
      onPressed: _submitting ? null : () => unawaited(_requestClose()),
    );
    final mobileSubmitAction = FxButton(
      key: const ValueKey('habit-editor-primary-action'),
      label: _submitting
          ? '保存中…'
          : widget.habit == null ? '创建习惯' : '保存',
      expanded: true,
      onPressed: _submitting || _resultUnknown ? null : _submit,
    );
    final editor = ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: mobile ? MediaQuery.sizeOf(context).height * .88 : 720,
      ),
      child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: mobile
                    ? const EdgeInsets.fromLTRB(20, 14, 20, 10)
                    : const EdgeInsets.symmetric(
                        horizontal: SlowlightSpacing.xxxl,
                        vertical: SlowlightSpacing.md,
                      ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.habit == null ? '添加习惯' : '编辑习惯',
                        style: mobile
                            ? SlowlightTypography.cardTitle(context)
                                .copyWith(fontWeight: FontWeight.w700)
                            : SlowlightTypography.componentDialogTitle(context),
                      ),
                    ),
                    FxIconButton(
                      key: const ValueKey('habit-editor-record-help'),
                      icon: LucideIcons.info,
                      tooltip: '习惯记录说明',
                      onPressed: _submitting ? null : () async {
                        await FxDialog.show<void>(
                          context: context,
                          title: '习惯记录说明',
                          fixedBody: true,
                          child: const Text(
                            '允许一天多次记录：每次新增独立记录，支持逐条撤销。\n\n'
                            '打卡时记录详情：按记录类型填写详情；计数型始终填写实际次数。',
                          ),
                        );
                      },
                    ),
                    if (!mobile)
                      FxDialog.closeButton(context,
                        enabled: !_submitting,
                        onDismissRequested: _requestClose,
                      ),
                  ],
                ),
              ),
              FxSeparator.horizontal(
                  height: 1,
                  margin: EdgeInsets.zero,
                  color: fxDivider(context)),
              Flexible(
                  child: ExcludeFocus(
                excluding: _submitting,
                child: AbsorbPointer(
                  absorbing: _submitting,
                  child: SingleChildScrollView(
                    key: const ValueKey('habit-editor-body'),
                    padding: mobile
                        ? const EdgeInsets.fromLTRB(20, 16, 20, 18)
                        : const EdgeInsets.symmetric(horizontal: SlowlightSpacing.xxxl, vertical: SlowlightSpacing.md),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.habit == null) ...[
                          _settingsGroup('templates', '从模板创建', '可选', [
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: _templates.map((template) {
                              final name = template['name']!;
                              final icon = template['icon']!;
                              final selected =
                                  _name.text.trim() == name && _icon == icon;
                              return FxChoiceChip(
                                label: '$icon $name',
                                selected: selected,
                                onTap: () => _applyTemplate(template),
                              );
                            }).toList(growable: false),
                          ),
                          ]),
                        ],
                        FxFormField(
                          label: '习惯名称',
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              _appearanceMenu(theme),
                              const SizedBox(width: SlowlightSpacing.md),
                              Expanded(child: FxInput(
                                controller: _name,
                                autofocus: widget.habit == null && !mobile,
                                onChanged: (_) => setState(() {}),
                                placeholder: '例如：每天阅读 20 分钟',
                              )),
                            ],
                          ),
                        ),
                        const SizedBox(height: SlowlightSpacing.xs),
                        _canonicalTagMenu(),
                        const SizedBox(height: SlowlightSpacing.md),
                        _buildScheduleFields(),
                        const SizedBox(height: SlowlightSpacing.md),
                        _settingsGroup(
                            'record', '记录与目标', _recordSettingsSummary, [
                        FxFormField(
                          label: '记录类型',
                          child: FxSegmented(
                            labels: [
                              if (_legacyRecordTypeAvailable) '原有方式',
                              '打卡', '计时', '计数',
                            ],
                            selectedIndex: _recordTypes.indexOf(_recordType),
                            onChanged: (index) => setState(() {
                              _recordType = _recordTypes[index];
                            }),
                            backgroundColor: fxSubtleSurface(context),
                            selectedColor: fxSurface(context),
                            borderRadius: SlowlightRadius.md,
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (_recordType == 'count') ...[
                          FxInput(
                              controller: _recordUnit,
                              onChanged: (_) => setState(() {}),
                              label: '计数单位',
                              placeholder: '例如：次、杯、页'),
                          const SizedBox(height: 12),
                        ],
                        if (_recordType == 'legacy') ...[
                          Text('按时长与时段记录；更改方式不会删除已有记录。',
                              style: SlowlightTypography.secondary(context)),
                          const SizedBox(height: SlowlightSpacing.xl),
                        ],
                        const SizedBox(height: SlowlightSpacing.xl),
                          if (_mode == 'goal' && !_preservesLegacySchedule) ...[
                            FxSwitch(label: '允许同一天计入多次',
                              value: _sameDayMultiple,
                              onChanged: (v) => setState(() => _sameDayMultiple = v)),
                            const SizedBox(height: SlowlightSpacing.md),
                          ],
                          FxInput(
                            controller: _recordTimeLabel,
                            label: '记录实际时间（选填）',
                            placeholder: '如起床时间；留空则不询问具体时间',
                          ),
                          const SizedBox(height: 14),
                          if (_preservesLegacySchedule) ...[
                            FxSwitch(
                              label: '允许一天多次记录',
                              value: _allowMultiplePerDay,
                              onChanged: (value) =>
                                  setState(() => _allowMultiplePerDay = value),
                            ),
                            const SizedBox(height: 12),
                          ],
                          FxResponsiveFormGrid(
                            minColumnWidth: 180,
                            children: [
                              FxFormField(
                                label: '累计周期',
                                child: FxSelect<String>(
                                  value: _goalPeriod,
                                  options: const [
                                    FxSelectOption(
                                        value: 'none', label: '不设周期目标'),
                                    FxSelectOption(value: 'day', label: '每天累计'),
                                    FxSelectOption(
                                        value: 'week', label: '每周累计'),
                                    FxSelectOption(
                                        value: 'month', label: '每月累计'),
                                  ],
                                  onChanged: (value) => setState(
                                      () => _goalPeriod = value ?? 'none'),
                                ),
                              ),
                              FxFormField(
                                label: '累计方式',
                                child: FxSelect<String>(
                                  value: _goalMetric,
                                  options: const [
                                    FxSelectOption(
                                        value: 'events', label: '记录次数'),
                                    FxSelectOption(
                                        value: 'count', label: '累计数量'),
                                    FxSelectOption(
                                        value: 'duration', label: '累计分钟'),
                                  ],
                                  onChanged: (value) => setState(
                                      () => _goalMetric = value ?? 'events'),
                                ),
                              ),
                              FxInput(
                                  controller: _goalValue,
                                  onChanged: (_) => setState(() {}),
                                  keyboardType: TextInputType.number,
                                  label: '周期目标数值',
                                  placeholder: '0 表示不设目标'),
                            ],
                          ),
                          const SizedBox(height: 14),
                          FxResponsiveFormGrid(
                            minColumnWidth: 260,
                            children: [
                              FxInput(
                                controller: _targetDays,
                                keyboardType: TextInputType.number,
                                label: '目标天数',
                                placeholder: '0 表示不设目标',
                              ),
                              if (_recordType == 'legacy' ||
                                  _recordType == 'duration')
                                FxInput(
                                  controller: _duration,
                                  keyboardType: TextInputType.number,
                                  label: '预期时长（分钟）',
                                  placeholder: '例如 20',
                                ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          FxSwitch(
                            label: '打卡时记录详情',
                            value: _showCheckinDialog,
                            onChanged: (value) =>
                                setState(() => _showCheckinDialog = value),
                          ),
                        ]),
                        const SizedBox(height: SlowlightSpacing.xs),
                        _settingsGroup('more', '更多设置', _moreSettingsSummary, [
                          FxFormField(
                            label: '偏好时段',
                            child: SizedBox(
                              width: double.infinity,
                              child: FxSelect<String>(
                                value: _preferredPeriod,
                                options: const [
                                  FxSelectOption(value: '', label: '不限'),
                                  FxSelectOption(value: 'morning', label: '早晨'),
                                  FxSelectOption(
                                    value: 'afternoon',
                                    label: '下午',
                                  ),
                                  FxSelectOption(value: 'evening', label: '傍晚'),
                                  FxSelectOption(value: 'night', label: '晚间'),
                                ],
                                onChanged: (value) => setState(
                                  () => _preferredPeriod = value ?? '',
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          FxSwitch(
                            label: '自动生成任务',
                            value: _generateTask,
                            onChanged: (value) =>
                                setState(() => _generateTask = value),
                          ),
                          const SizedBox(height: SlowlightSpacing.md),
                          TagChoiceField(
                            label: '原有分类',
                            tags: _tags,
                            selectedTagId: _systemTagId,
                            enabled: !_loadingTags,
                            onChanged: (id) =>
                                setState(() => _systemTagId = id),
                          ),
                          const SizedBox(height: SlowlightSpacing.xs),
                          Text('早期记录的分类与上方多选标签分别保存。',
                              style: SlowlightTypography.caption(context)),
                        ]),
                      ],
                    ),
                  ),
                ),
              )),
              FxSeparator.horizontal(
                  height: 1,
                  margin: EdgeInsets.zero,
                  color: fxDivider(context)),
              if (_validationError != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _validationError!,
                      key: const ValueKey('habit-editor-validation-error'),
                      style: SlowlightTypography.secondary(context).copyWith(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  SlowlightSpacing.xxxl,
                  SlowlightSpacing.xl,
                  SlowlightSpacing.xxxl,
                  SlowlightSpacing.xxxl,
                ),
                child: mobile
                    ? Column(
                        key: const ValueKey('habit-editor-mobile-footer'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_resultUnknown) ...[
                            FxButton(
                              label: '已核对，允许重新保存',
                              expanded: true,
                              variant: FxButtonVariant.outline,
                              onPressed: _markReceiptReviewed,
                            ),
                            const SizedBox(height: SlowlightSpacing.md),
                          ],
                          Row(
                            children: [
                              // V3 Android: Cancel : Save = 5 : 7.
                              // Expanded FxButton lets text grow naturally.
                              Expanded(flex: 5, child: mobileCancelAction),
                              const SizedBox(width: SlowlightSpacing.md),
                              Expanded(flex: 7, child: mobileSubmitAction),
                            ],
                          ),
                        ],
                      )
                    : FxDialogActions(
                        key: const ValueKey('habit-editor-desktop-footer'),
                        actions: [
                          FxButton(
                            label: '取消',
                            variant: FxButtonVariant.outline,
                            onPressed: _submitting ? null : () => unawaited(_requestClose()),
                          ),
                          if (_resultUnknown)
                            FxButton(
                              label: '已核对，允许重新保存',
                              variant: FxButtonVariant.outline,
                              onPressed: _markReceiptReviewed,
                            ),
                          FxButton(
                            label: _submitting
                                ? '保存中…'
                                : widget.habit == null
                                    ? '创建习惯'
                                    : '保存',
                            onPressed:
                                _submitting || _resultUnknown ? null : _submit,
                          ),
                        ],
                      ),
              ),
            ],
          ),
    );
    return PopScope(
      canPop: _allowMobilePop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          FxDialog.requestDismiss(context,
            fromBack: true, onDismissRequested: _requestClose);
        }
      },
      child: mobile
          ? SafeArea(top: false, child: editor)
          : FxDialog.surface(
              context,
              bodyOwnsLayout: true,
              showCloseButton: false,
              child: editor,
            ),
    );
  }

  String get _recordSettingsSummary {
    final period = switch (_goalPeriod) {
      'day' => '每天累计',
      'week' => '每周累计',
      'month' => '每月累计',
      _ => '不设周期目标',
    };
    final metric = switch (_goalMetric) {
      'count' => _recordUnit.text,
      'duration' => '分钟',
      _ => '次',
    };
    final recordLimit = _preservesLegacySchedule
        ? (_allowMultiplePerDay ? '一天可记多次' : '每天一条')
        : _mode == 'goal'
            ? (_sameDayMultiple ? '一天可记多次' : '每天一条')
            : _mode == 'interval' && _unit == 'hour'
                ? '每计划时点一条' : '每天一条';
    final recordType = switch (_recordType) {
      'check' => '打卡', 'duration' => '计时', 'count' => '计数',
      _ => '原有方式',
    };
    return '$recordType · $recordLimit · '
        '$period${_goalPeriod == 'none' ? '' : ' ${_goalValue.text} $metric'}';
  }

  String get _moreSettingsSummary => [
    switch (_preferredPeriod) {
      'morning' => '早晨', 'afternoon' => '下午',
      'evening' => '傍晚', 'night' => '晚间', _ => '不限时段',
    },
    _generateTask ? '生成任务' : '不生成任务',
  ].join(' · ');

  Widget _appearanceMenu(ThemeData theme) => FxMenu<int>(
    key: const ValueKey('habit-editor-appearance-menu'),
    enabled: !_submitting,
    tooltip: '图标与颜色',
    constraints: const BoxConstraints(maxWidth: 276, maxHeight: 320),
    contentBuilder: (menuContext, done) => StatefulBuilder(
      builder: (menuContext, refresh) => Padding(
        padding: const EdgeInsets.all(SlowlightSpacing.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(child: SingleChildScrollView(
              primary: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _fieldLabel('图标'),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final icon in _icons)
                      FxChoiceChip(label: icon, selected: _icon == icon,
                        onTap: () {
                          if (!mounted || _submitting) return;
                          setState(() => _icon = icon);
                          if (menuContext.mounted) refresh(() {});
                        }),
                  ]),
                  const SizedBox(height: SlowlightSpacing.md),
                  _fieldLabel('颜色'),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final color in _colors)
                      _colorChoice(color, theme, onChanged: () {
                        if (menuContext.mounted) refresh(() {});
                      }),
                  ]),
                ],
              ),
            )),
            FxDialogActions(actions: [
              FxButton(label: '完成', size: FxButtonSize.sm, onPressed: done),
            ]),
          ],
        ),
      ),
    ),
    child: Container(
      width: SlowlightPlatformDensity.inputMinHeight,
      height: SlowlightPlatformDensity.inputMinHeight,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: _parseColor(_color).withValues(alpha: .14),
        borderRadius: BorderRadius.circular(SlowlightRadius.md),
        border: Border.all(color: fxBorder(context)),
      ),
      child: Text(_icon, style: SlowlightTypography.cardTitle(context)),
    ),
  );

  Widget _settingsGroup(
          String id, String title, String summary, List<Widget> children) =>
      FxExpansionTile(
        key: ValueKey('habit-editor-settings-$id'),
        title: OverflowBar(
          alignment: MainAxisAlignment.spaceBetween,
          overflowAlignment: OverflowBarAlignment.start,
          spacing: SlowlightSpacing.md,
          overflowSpacing: SlowlightSpacing.xs,
          children: [
            Text(title),
            Text(summary, style: SlowlightTypography.caption(context),
              textAlign: TextAlign.end),
          ],
        ),
        enabled: !_submitting,
        dense: true,
        tilePadding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.md),
        childrenPadding: const EdgeInsets.only(bottom: SlowlightSpacing.xl),
        children: children,
      );

  void _applySchedulePreset(String preset) {
    setState(() {
      _rememberMode();
      _mode = preset == 'daily' ? 'interval' : 'specific';
      _unit = preset == 'daily' ? 'day' : 'week';
      _every.text = '1';
      if (preset == 'workdays') _weekdays = [1, 2, 3, 4, 5];
      if (preset == 'weekly' && _weekdays.isEmpty) _weekdays = [1];
      _restoreModeReminder();
    });
  }

  String _scheduleSummary(HabitScheduleRule rule) {
    final weekdays = _weekdays.toSet();
    final summary = _mode == 'specific' && _unit == 'week' &&
        _every.text.trim() == '1' && weekdays.length == 5 &&
        weekdays.containsAll([1, 2, 3, 4, 5])
        ? '每周一至周五' : rule.summary;
    if (_mode == 'goal' || (_mode == 'interval' && _unit == 'hour' && _hourMode == 'window')) return summary;
    return '$summary ${rule.anchorTime}';
  }

  String _scheduleDate(DateTime date) {
    const names = ['一', '二', '三', '四', '五', '六', '日'];
    return '${HabitScheduleRule.dayKey(date)} 周${names[date.weekday - 1]} '
        '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  }

  Widget _buildScheduleFields() {
    final rule = _currentRule();
    final theme = Theme.of(context);
    final preview = rule.nextAfter(DateTime.now(), count: 5);
    final hourWindow = _mode == 'interval' && _unit == 'hour' && _hourMode == 'window';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_legacy) ...[
          if (_legacyScheduleFingerprint != null)
            FxSwitch(key: const ValueKey('legacy-schedule-upgrade'), label: '补全排期',
              value: _legacyUpgrade,
              onChanged: _submitting ? null : (value) => setState(() => _legacyUpgrade = value)),
          Text(_legacyHistoryLoading ? '正在核对历史记录…' : !_legacyHistoryReady
              ? '历史记录未确认，可保存普通字段；补全排期需重新读取。'
              : '${_earliestLogDate == null ? '暂无历史记录' : '最早记录：$_earliestLogDate'}。未修改排期时保留旧规则；可开启补全排期。',
            style: SlowlightTypography.secondary(context)),
          if (!_legacyHistoryReady && !_legacyHistoryLoading && widget.loadEarliestLogDate != null)
            Align(alignment: Alignment.centerLeft, child: FxButton(label: '重新读取历史',
              size: FxButtonSize.sm, variant: FxButtonVariant.ghost,
              onPressed: _submitting ? null : _loadLegacyHistory)),
          const SizedBox(height: SlowlightSpacing.md),
        ],
        FxFormField(
          label: '重复计划',
          child: FxSegmented(
            labels: const ['固定间隔', '指定日期', '周期目标'],
            selectedIndex: const ['interval', 'specific', 'goal'].indexOf(_mode),
            onChanged: (v) => setState(() {
              final next = const ['interval', 'specific', 'goal'][v];
              if (next == _mode) return;
              _rememberMode();
              _mode = next;
              _unit = _modeUnits[_mode] ?? 'week';
              _every.text = _modeEvery[_mode] ?? '1';
              _restoreModeReminder();
            }),
            backgroundColor: fxSubtleSurface(context),
            selectedColor: fxSurface(context),
            borderRadius: SlowlightRadius.md,
          ),
        ),
        const SizedBox(height: SlowlightSpacing.xs),
        Wrap(spacing: SlowlightSpacing.md, runSpacing: SlowlightSpacing.xs, children: [
          for (final entry in const [('每天', 'daily'), ('工作日', 'workdays'), ('每周', 'weekly')])
            FxButton(label: entry.$1, size: FxButtonSize.sm, variant: FxButtonVariant.ghost,
              onPressed: _submitting ? null : () => _applySchedulePreset(entry.$2)),
        ]),
        const SizedBox(height: SlowlightSpacing.md),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: SlowlightSpacing.md, runSpacing: SlowlightSpacing.md,
          children: [
            const Text('每'),
            if (!_dailyGoal)
              SizedBox(width: 76, child: Semantics(label: '重复间隔', child: FxInput(
                key: const ValueKey('habit-editor-interval'),
                controller: _every, keyboardType: TextInputType.number,
                onChanged: (_) => setState(() {}),
              ))),
            SizedBox(width: _mode == 'interval' ? 144 : 100,
              child: Semantics(label: '周期单位', child: FxSelect<String>(
                value: _unit,
                options: [
                  if (_mode == 'interval') const FxSelectOption(value: 'hour', label: '小时'),
                  if (_mode != 'specific') const FxSelectOption(value: 'day', label: '天'),
                  const FxSelectOption(value: 'week', label: '周'),
                  const FxSelectOption(value: 'month', label: '月'),
                  if (_mode == 'interval') const FxSelectOption(value: 'year', label: '年（兼容）'),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _unit = value);
                },
              )),
            ),
            if (_mode == 'interval') const Text('执行一次'),
            if (_mode == 'goal' && !_explicitDailyGoal) ...[
              const Text('完成'),
              SizedBox(width: 76, child: Semantics(label: '周期内完成次数', child: FxInput(
                controller: _targetCount, keyboardType: TextInputType.number,
                onChanged: (_) => setState(() {}),
              ))),
              const Text('次'),
            ],
          ],
        ),
                if (_mode == 'interval' && _unit == 'hour') ...[
                  const SizedBox(height: 12),
                  FxFormField(
                    label: '小时循环',
                    child: FxSegmented(
                      labels: const ['连续跨日', '每日时段'],
                      selectedIndex: _hourMode == 'rolling' ? 0 : 1,
                      onChanged: (i) => setState(() => _hourMode = i == 0 ? 'rolling' : 'window'),
                    ),
                  ),
                  if (_hourMode == 'window') ...[
                    const SizedBox(height: 8),
                    FxResponsiveFormGrid(minColumnWidth: 120, children: [
                      _timeField(title: '开始', value: _windowStart,
                        onChanged: (v) { if (v != null) setState(() => _windowStart = v); }),
                      _timeField(title: '结束（可次日）', value: _windowEnd,
                        onChanged: (v) { if (v != null) setState(() => _windowEnd = v); }),
                    ]),
                  ],
                ],
                if (_mode == 'specific') ...[
                  const SizedBox(height: SlowlightSpacing.md),
                  _fieldLabel(_unit == 'week' ? '星期（可多选）' : '每月日期（可多选）'),
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    for (var d = 1; d <= (_unit == 'week' ? 7 : 31); d++)
                      FxChoiceChip(
                        label: _unit == 'week' ? const ['一','二','三','四','五','六','日'][d-1] : '$d',
                        key: ValueKey('habit-editor-date-$_unit-$d'),
                        filledSelection: true,
                        selected: (_unit == 'week' ? _weekdays : _monthDays).contains(d),
                        onTap: () => setState(() {
                          final values = _unit == 'week' ? _weekdays : _monthDays;
                          if (values.contains(d)) {
                            values.remove(d);
                          } else {
                            values.add(d);
                          }
                        }),
                      ),
                  ]),
                  if (_unit == 'month')
                    FxSwitch(label: '每月最后一天', value: _monthLast,
                      onChanged: (v) => setState(() => _monthLast = v)),
                ],
        if (_explicitDailyGoal) ...[
          const SizedBox(height: SlowlightSpacing.md),
          Text('每日累计目标在「记录与目标」中设置。',
              style: SlowlightTypography.secondary(context)),
        ],
        const SizedBox(height: SlowlightSpacing.md),
        FxResponsiveFormGrid(minColumnWidth: 190, children: [
        FxFormField(
          label: '开始日期',
          child: Row(children: [
            Expanded(child: FxInput(controller: _anchorDate,
              placeholder: 'YYYY-MM-DD', keyboardType: TextInputType.datetime,
              onChanged: (_) => setState(() => _legacyAnchorTouched = true))),
            FxIconButton(
              tooltip: '选择起算日期',
              icon: LucideIcons.calendarDays,
              onPressed: () async {
                final value = await showFxDatePicker(
                  context: context,
                  initialDate: _currentRule().anchor ?? DateTime.now(),
                );
                if (value != null && mounted) setState(() {
                  _legacyAnchorTouched = true;
                  _anchorDate.text = HabitScheduleRule.dayKey(value);
                });
              },
            ),
          ]),
        ),
        if (!hourWindow) _timeField(
          key: const ValueKey('habit-editor-anchor-time'),
          title: _mode == 'goal' ? '起算时间' : '执行时间',
          // Reflect effective V3 schedule time without overwriting an empty
          // legacy specific_time field during an unrelated edit.
          value: _parseTime(_anchorTimeFallback),
          onChanged: (v) => setState(() {
            _specificTime = v;
            _anchorTimeFallback = v == null ? '08:00' : _formatTime(v);
          }),
        ),
        ]),
        const SizedBox(height: SlowlightSpacing.md),
        Container(
          padding: const EdgeInsets.all(SlowlightSpacing.md),
          decoration: BoxDecoration(
            color: fxSubtleSurface(context),
            borderRadius: BorderRadius.circular(SlowlightRadius.md),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(child: Text(
                  rule.validationError != null ? rule.validationError! :
                  _explicitDailyGoal ? _dailyGoalSummary : _scheduleSummary(rule),
                  style: SlowlightTypography.cardTitle(context).copyWith(
                    color: rule.validationError != null ? theme.colorScheme.error : null),
                )),
                FxIconButton(
                  key: const ValueKey('habit.schedule.help'),
                  icon: LucideIcons.info, tooltip: '排期预览说明',
                  onPressed: () async {
                    await FxDialog.show<void>(context: context,
                      title: '排期预览说明',
                      child: const Text('预览不等于实际提醒；漏记不顺延周期。'));
                  },
                ),
              ]),
              if (rule.validationError == null)
                if (_mode == 'goal')
                  Text(_explicitDailyGoal ? '每天独立累计，达标后仍可记录。' : '周期内自由安排',
                    style: SlowlightTypography.secondary(context))
                else if (preview.isNotEmpty) ...[
                  Wrap(crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: SlowlightSpacing.md, children: [
                      Text('下次预计执行 ${_scheduleDate(preview.first)}',
                        style: SlowlightTypography.secondary(context)),
                      FxButton(key: const ValueKey('habit-editor-preview-toggle'),
                        label: _previewExpanded ? '收起排期' : '查看排期',
                        size: FxButtonSize.sm, variant: FxButtonVariant.link,
                        onPressed: () => setState(() => _previewExpanded = !_previewExpanded)),
                    ]),
                  if (_previewExpanded)
                    for (var i = 0; i < preview.length; i++)
                      Padding(key: ValueKey('habit-editor-preview-row-$i'),
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Text(_scheduleDate(preview[i]),
                          style: SlowlightTypography.secondary(context))),
                ] else
                  Text('暂无预计执行时间', style: SlowlightTypography.secondary(context)),
            ],
          ),
        ),
        const SizedBox(height: SlowlightSpacing.md),
        FxFormField(
          key: const ValueKey('habit-editor-reminder'),
          label: '提醒',
          child: FxSegmented(
            labels: _mode == 'goal'
                ? const ['不提醒', '每天定时'] : const ['不提醒', '按计划', '每天定时'],
            selectedIndex: _mode == 'goal'
                ? (_reminderMode == 'daily' ? 1 : 0)
                : const ['off','schedule','daily'].indexOf(_reminderMode).clamp(0, 2).toInt(),
            onChanged: (v) => setState(() {
              _reminderMode = (_mode == 'goal' ? const ['off','daily'] :
                  const ['off','schedule','daily'])[v];
              _modeReminderModes[_mode] = _reminderMode;
              if (_reminderMode == 'daily' && _reminder == null) {
                _reminder = _parseTime(_reminderTimeFallback) ??
                    const TimeOfDay(hour: 9, minute: 0);
              }
            }),
          ),
        ),
        if (_reminderMode == 'schedule')
          Text('将在计划执行时间提醒。', style: SlowlightTypography.secondary(context)),
        if (_reminderMode == 'daily') ...[
          const SizedBox(height: 12),
          _timeField(
            title: '每天提醒时间',
            value: _reminder ?? _parseTime(_reminderTimeFallback),
            onChanged: (v) => setState(() {
              _reminder = v;
              _reminderTimeFallback = v == null ? '09:00' : _formatTime(v);
            }),
          ),
        ],
      ],
    );
  }

  Widget _colorChoice(String color, ThemeData theme, {VoidCallback? onChanged}) {
    final parsed = _parseColor(color);
    final selected = _color == color;
    return FxInkWell(
      onTap: () {
        if (!mounted || _submitting) return;
        setState(() => _color = color);
        onChanged?.call();
      },
      borderRadius: BorderRadius.circular(22),
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(
            color: selected
                ? theme.colorScheme.onSurface
                : theme.colorScheme.outline,
            width: selected ? 2 : 1,
          ),
        ),
        child: Center(
          child: Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(color: parsed, shape: BoxShape.circle),
          ),
        ),
      ),
    );
  }

  Widget _fieldLabel(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(
          text,
          style: SlowlightTypography.fieldLabel(
            context,
          ).copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      );

  Widget _timeField({
    Key? key,
    required String title,
    required TimeOfDay? value,
    required ValueChanged<TimeOfDay?> onChanged,
  }) {
    final theme = Theme.of(context);
    return FxFormField(
      key: key,
      label: title,
      child: Container(
        constraints: BoxConstraints(minHeight: SlowlightPlatformDensity.inputMinHeight),
        decoration: BoxDecoration(
          color: fxSurface(context),
          borderRadius: BorderRadius.circular(SlowlightRadius.md),
          border: Border.all(color: theme.colorScheme.outline),
        ),
        child: Row(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(left: 12),
                child: Text(
                  value == null ? '未设置' : _formatTime(value),
                  style: SlowlightTypography.control(context),
                ),
              ),
            ),
            if (value != null)
              FxIconButton(
                tooltip: '清除',
                onPressed: () => onChanged(null),
                icon: LucideIcons.x,
              ),
            FxIconButton(
              tooltip: '选择时间',
              onPressed: () async {
                final picked = await showFxTimePicker(
                  context: context,
                  initialTime: value ?? const TimeOfDay(hour: 8, minute: 0),
                );
                if (picked != null && mounted) onChanged(picked);
              },
              icon: LucideIcons.clock3,
            ),
          ],
        ),
      ),
    );
  }

  TimeOfDay? _parseTime(String value) {
    final parts = value.split(':');
    if (parts.length != 2) return null;
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null) return null;
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
    return TimeOfDay(hour: hour, minute: minute);
  }

  String _formatTime(TimeOfDay value) =>
      '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';

  Color _parseColor(String value) {
    final hex = value.replaceFirst('#', '');
    final parsed = int.tryParse('FF$hex', radix: 16) ?? 0xFF52C41A;
    return Color(parsed);
  }
}
