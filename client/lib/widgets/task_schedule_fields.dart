import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../theme/app_theme.dart';
import '../ui/fx.dart';

/// 完整新建与快捷展开共用的日程字段，避免维护两套日期/重复/提醒交互。
class TaskScheduleFields extends StatelessWidget {
  const TaskScheduleFields({
    super.key,
    required this.enabled,
    this.compact = false,
    required this.dueDate,
    required this.onDateChanged,
    required this.dueTime,
    required this.onTimeChanged,
    required this.repeatType,
    required this.onRepeatChanged,
    this.repeatInterval = 1,
    this.onRepeatRuleChanged,
    required this.selectedWeekdays,
    required this.onWeekdayToggled,
    required this.reminderAdvanceMinutes,
    required this.onReminderChanged,
    this.customReminderAt,
    this.onCustomReminderChanged,
  });

  final bool enabled;
  /// 仅改变手机端网格密度，不分叉日期、重复和提醒逻辑。
  final bool compact;
  final DateTime? dueDate;
  final ValueChanged<DateTime?> onDateChanged;
  final TimeOfDay? dueTime;
  final ValueChanged<TimeOfDay?> onTimeChanged;
  final String repeatType;
  final ValueChanged<String> onRepeatChanged;
  final int repeatInterval;
  final ValueChanged<TaskRepeatDraft>? onRepeatRuleChanged;
  final Set<int> selectedWeekdays;
  final ValueChanged<int> onWeekdayToggled;
  final int reminderAdvanceMinutes;
  final ValueChanged<int> onReminderChanged;
  /// Independent reminder instant; does not depend on a task due date.
  final DateTime? customReminderAt;
  final ValueChanged<DateTime?>? onCustomReminderChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FxResponsiveFormGrid(
          minColumnWidth: compact ? 136 : 240,
          maxColumns: 2,
          horizontalGap: compact ? 8 : 12,
          children: [
            _dateField(context),
            _timeField(context),
            _repeatField(context),
            _reminderField(context),
          ],
        ),
        if (customReminderAt != null && onCustomReminderChanged != null)
          Align(alignment: Alignment.centerRight, child: FxIconButton(
            icon: LucideIcons.x, tooltip: '清除指定提醒', iconSize: 15,
            onPressed: enabled ? () => onCustomReminderChanged!(null) : null)),
      ],
    );
  }

  Widget _dateField(BuildContext context) {
    final now = DateTime.now();
    return FxFormField(
      label: '到期日期',
      child: Row(children: [
        Expanded(child: taskQuickDateMenu(
          context: context, value: dueDate, enabled: enabled,
          firstDate: now.subtract(const Duration(days: 365)),
          lastDate: now.add(const Duration(days: 365 * 3)),
          onChanged: onDateChanged,
          child: _picker(context: context,
            text: dueDate == null ? '未设置' : _dateLabel(dueDate!),
            icon: LucideIcons.calendarDays),
        )),
        if (dueDate != null) ...[
          const SizedBox(width: 4),
          FxIconButton(icon: LucideIcons.x, tooltip: '清除到期日期',
            iconSize: 15, onPressed: enabled ? () => onDateChanged(null) : null),
        ],
      ]),
    );
  }

  Widget _timeField(BuildContext context) {
    return FxFormField(
      label: '时间',
      child: Row(children: [
        Expanded(child: taskQuickTimeMenu(
          context: context, value: dueTime, enabled: enabled,
          onChanged: onTimeChanged,
          child: _picker(context: context,
            text: dueTime == null ? '未设置' : formatTaskDueTime(dueTime)!,
            icon: LucideIcons.clock3),
        )),
        if (dueTime != null) ...[
          const SizedBox(width: 4),
          FxIconButton(icon: LucideIcons.x, tooltip: '清除时间',
            iconSize: 15, onPressed: enabled ? () => onTimeChanged(null) : null),
        ],
      ]),
    );
  }

  Widget _repeatField(BuildContext context) => FxFormField(
    label: '重复',
    child: FxInkWell(
      key: const ValueKey('task-repeat-picker'),
      onTap: !enabled ? null : () async {
        final chosen = await showTaskRepeatPicker(context, repeatType, repeatInterval, selectedWeekdays);
        if (chosen == null || !context.mounted) return;
        if (onRepeatRuleChanged != null) {
          onRepeatRuleChanged!(chosen);
        } else {
          onRepeatChanged(chosen.type);
          for (final day in {...selectedWeekdays, ...chosen.weekdays}) {
            if (selectedWeekdays.contains(day) != chosen.weekdays.contains(day)) onWeekdayToggled(day);
          }
        }
      },
      child: _picker(context: context, text: taskRepeatSummary(repeatType, repeatInterval, selectedWeekdays),
        icon: LucideIcons.repeat),
    ),
  );

  Widget _reminderField(BuildContext context) => FxFormField(
    label: '提醒',
    child: taskReminderMenu(
      context: context, dueDate: dueDate, dueTime: dueTime,
      advance: dueDate == null ? -1 : reminderAdvanceMinutes, custom: customReminderAt, enabled: enabled,
      onRelative: onReminderChanged,
      onCustom: onCustomReminderChanged == null ? null : () => _pickCustomReminder(context),
      child: _picker(context: context, key: const ValueKey('task-reminder-menu'),
        text: customReminderAt == null ? taskReminderLabel(dueDate == null ? -1 : reminderAdvanceMinutes)
            : _customReminderLabel(customReminderAt!), icon: LucideIcons.bell),
    ),
  );

  Future<void> _pickCustomReminder(BuildContext context) async {
    if (!enabled || onCustomReminderChanged == null) return;
    final now = DateTime.now();
    final day = customReminderAt ?? dueDate ?? now;
    final time = customReminderAt == null
        ? (dueTime ?? TimeOfDay.fromDateTime(now))
        : TimeOfDay.fromDateTime(customReminderAt!);
    final selected = await showFxDateTimePicker(
      context: context,
      initialDateTime: DateTime(day.year, day.month, day.day, time.hour, time.minute),
      firstDate: now,
      lastDate: now.add(const Duration(days: 365 * 3)),
    );
    if (selected == null || !context.mounted) return;
    onCustomReminderChanged!(selected);
  }

  String _customReminderLabel(DateTime value) {
    final date = value.year.toString() + '-' +
        value.month.toString().padLeft(2, '0') + '-' +
        value.day.toString().padLeft(2, '0');
    return date + ' ' + formatTaskDueTime(TimeOfDay.fromDateTime(value))!;
  }

  Widget _picker({
    Key? key,
    required BuildContext context,
    required String text,
    required IconData icon,
    VoidCallback? onTap,
  }) {
    final theme = Theme.of(context);
    final field = Container(
        key: onTap == null ? key : null,
        constraints: BoxConstraints(minHeight: SlowlightPlatformDensity.inputMinHeight),
        padding: EdgeInsets.symmetric(
          horizontal: SlowlightPlatformDensity.inputHorizontalPadding,
        ),
        decoration: BoxDecoration(
          color: fxSurface(context),
          borderRadius: BorderRadius.circular(SlowlightRadius.md),
          border: Border.all(color: theme.colorScheme.outline),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SlowlightTypography.componentControl(context),
              ),
            ),
            Icon(icon, size: 16, color: theme.colorScheme.onSurfaceVariant),
          ],
        ),
    );
    if (onTap == null) return field;
    return FxInkWell(
      key: key,
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(SlowlightRadius.md),
      hoverColor: theme.colorScheme.onSurface.withValues(alpha: .04),
      focusColor: activePalette.accent.withValues(alpha: .08),
      child: field,
    );
  }

  String _dateLabel(DateTime value) {
    final now = DateTime.now();
    if (value.year == now.year &&
        value.month == now.month &&
        value.day == now.day) {
      return '今天';
    }
    return value.year.toString() + '-' +
        value.month.toString().padLeft(2, '0') + '-' +
        value.day.toString().padLeft(2, '0');
  }
}


String _taskDateKey(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

/// Shared civil-day options, including the next calendar week's Monday.
List<({String label, DateTime date})> taskQuickDates(DateTime now) => [
  (label: '今天', date: DateTime(now.year, now.month, now.day)),
  (label: '明天', date: DateTime(now.year, now.month, now.day + 1)),
  (label: '后天', date: DateTime(now.year, now.month, now.day + 2)),
  (label: '下周一', date: DateTime(now.year, now.month, now.day + 8 - now.weekday)),
];

const taskQuickTimes = <(TimeOfDay, String)>[
  (TimeOfDay(hour: 9, minute: 0), '上午'),
  (TimeOfDay(hour: 12, minute: 0), '中午'),
  (TimeOfDay(hour: 14, minute: 0), '下午'),
  (TimeOfDay(hour: 18, minute: 0), '傍晚'),
  (TimeOfDay(hour: 21, minute: 0), '晚上'),
];

String _quickDateDetail(DateTime date, DateTime today) => date.year == today.year
    ? '${date.month}月${date.day}日' : _taskDateKey(date);

/// FxMenu owns the visual row, surface and keyboard handling.
Widget taskScheduleMenuLabel(BuildContext context, String label, {
  String? detail,
  bool selected = false,
  bool separate = false,
  bool submenu = false,
}) {
  final colors = Theme.of(context).colorScheme;
  final row = Row(key: ValueKey('task.detail.option.$label'), children: [
    Expanded(child: Text(label)),
    if (detail != null) ...[
      const SizedBox(width: SlowlightSpacing.xs),
      Flexible(child: Text(detail, textAlign: TextAlign.end,
        style: SlowlightTypography.caption(context).copyWith(color: colors.onSurfaceVariant))),
    ],
    if (selected || submenu) ...[
      const SizedBox(width: SlowlightSpacing.xs),
      Icon(selected ? LucideIcons.check : LucideIcons.chevronRight,
        size: SlowlightIconSize.sm,
        color: selected ? activePalette.accent : colors.onSurfaceVariant),
    ],
  ]);
  if (!separate) return row;
  return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const FxSeparator.horizontal(height: 1),
      const SizedBox(height: SlowlightSpacing.xs),
      row,
    ]);
}

Widget taskQuickDateMenu({
  required BuildContext context,
  required Widget child,
  required DateTime? value,
  required DateTime firstDate,
  required DateTime lastDate,
  required ValueChanged<DateTime?> onChanged,
  bool enabled = true,
  bool preferAbove = false,
  BoxConstraints? constraints,
  String? tooltip,
}) {
  final now = DateTime.now();
  final first = DateUtils.dateOnly(firstDate), last = DateUtils.dateOnly(lastDate);
  final options = taskQuickDates(now).where((v) => !v.date.isBefore(first) && !v.date.isAfter(last)).toList();
  final matches = options.where((v) => DateUtils.isSameDay(v.date, value));
  final selected = value == null ? 'none' : matches.isEmpty ? 'custom' : matches.first.label;
  return FxMenu<String>(
    tooltip: tooltip,
    enabled: enabled,
    preferAbove: preferAbove,
    constraints: constraints ?? const BoxConstraints(minWidth: 200, maxWidth: 260),
    initialValue: selected,
    itemBuilder: (ctx) => [
      for (final option in options)
        FxMenuItem(value: option.label,
          child: taskScheduleMenuLabel(ctx, option.label,
            detail: _quickDateDetail(option.date, now), selected: option.label == selected)),
      FxMenuItem(value: 'custom', height: 48, enabled: !first.isAfter(last),
        child: taskScheduleMenuLabel(ctx, '其他日期…',
          separate: true, submenu: true, selected: selected == 'custom')),
      FxMenuItem(value: 'none', child: taskScheduleMenuLabel(ctx, '不设置日期', selected: selected == 'none')),
    ],
    onSelected: (choice) async {
      if (!context.mounted) return;
      if (choice == 'none') { onChanged(null); return; }
      if (choice != 'custom') { onChanged(options.firstWhere((v) => v.label == choice).date); return; }
      final picked = await showFxDatePicker(context: context,
        initialDate: value ?? now, firstDate: first, lastDate: last);
      if (picked != null && context.mounted) onChanged(picked);
    },
    child: child,
  );
}

Widget taskQuickTimeMenu({
  required BuildContext context,
  required Widget child,
  required TimeOfDay? value,
  required ValueChanged<TimeOfDay?> onChanged,
  bool enabled = true,
  bool preferAbove = false,
  BoxConstraints? constraints,
  String? tooltip,
}) {
  final selected = value == null ? 'none' : taskQuickTimes.any((v) => v.$1 == value)
      ? formatTaskDueTime(value)! : 'custom';
  return FxMenu<String>(
    tooltip: tooltip,
    enabled: enabled,
    preferAbove: preferAbove,
    constraints: constraints ?? const BoxConstraints(minWidth: 200, maxWidth: 260),
    initialValue: selected,
    itemBuilder: (ctx) => [
      for (final option in taskQuickTimes)
        FxMenuItem(value: formatTaskDueTime(option.$1)!,
          child: taskScheduleMenuLabel(ctx, formatTaskDueTime(option.$1)!,
            detail: option.$2, selected: formatTaskDueTime(option.$1) == selected)),
      FxMenuItem(value: 'custom', height: 48,
        child: taskScheduleMenuLabel(ctx, '其他时间…',
          separate: true, submenu: true, selected: selected == 'custom')),
      FxMenuItem(value: 'none', child: taskScheduleMenuLabel(ctx, '不设置时间', selected: selected == 'none')),
    ],
    onSelected: (choice) async {
      if (!context.mounted) return;
      if (choice == 'none') { onChanged(null); return; }
      if (choice != 'custom') {
        final parts = choice.split(':');
        onChanged(TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1])));
        return;
      }
      final picked = await showFxTimePicker(context: context, initialTime: value ?? TimeOfDay.now());
      if (picked != null && context.mounted) onChanged(picked);
    },
    child: child,
  );
}


const taskReminderOptions = <int, String>{
  -1: '不提醒', 0: '准时', 5: '提前 5 分钟', 10: '提前 10 分钟',
  15: '提前 15 分钟', 30: '提前 30 分钟', 60: '提前 1 小时',
};
String taskReminderLabel(int minutes) => taskReminderOptions[minutes] ?? '提前 $minutes 分钟';
String taskReminderPreview(DateTime? day, TimeOfDay? time, int minutes) {
  final instant = buildTaskReminderAt(dueDate: day, dueTime: time, advanceMinutes: minutes);
  if (instant == null) return '先安排日期';
  final clock = formatTaskDueTime(TimeOfDay.fromDateTime(instant))!;
  return DateUtils.isSameDay(instant, day) ? clock : '${_taskDateKey(instant)} $clock';
}
Widget taskReminderMenu({
  required BuildContext context, required Widget child,
  required DateTime? dueDate, required TimeOfDay? dueTime,
  required int advance, required DateTime? custom,
  required ValueChanged<int> onRelative, required VoidCallback? onCustom,
  bool enabled = true, bool preferAbove = false, BoxConstraints? constraints,
}) {
  final selected = custom != null ? 'custom' : (dueDate == null ? -1 : advance).toString();
  final choices = {...taskReminderOptions,
    if (advance >= 0 && !taskReminderOptions.containsKey(advance)) advance: taskReminderLabel(advance)};
  return FxMenu<String>(
    enabled: enabled, preferAbove: preferAbove,
    constraints: constraints ?? const BoxConstraints(minWidth: 220, maxWidth: 300),
    initialValue: selected,
    itemBuilder: (ctx) => [
      for (final option in choices.entries)
        FxMenuItem(value: option.key.toString(), enabled: option.key < 0 || dueDate != null,
          child: taskScheduleMenuLabel(ctx, option.value,
            detail: option.key < 0 ? null : taskReminderPreview(dueDate, dueTime, option.key),
            separate: option.key == 0, selected: selected == option.key.toString())),
      if (onCustom != null)
        FxMenuItem(value: 'custom', height: 48,
          child: taskScheduleMenuLabel(ctx, '指定日期与时间…',
            separate: true, submenu: true, selected: selected == 'custom')),
    ],
    onSelected: (value) {
      if (!context.mounted) return;
      if (value == 'custom') { onCustom?.call(); return; }
      final minutes = int.parse(value);
      if (minutes < 0 || dueDate != null) onRelative(minutes);
    },
    child: child,
  );
}
typedef TaskRepeatDraft = ({String type, int interval, Set<int> weekdays});
const taskRepeatOptions = <String, String>{
  'none': '不重复', 'daily': '每天', 'weekly': '每周', 'monthly': '每月', 'yearly': '每年',
};
const _repeatUnits = {'daily':'天', 'weekly':'周', 'monthly':'月', 'yearly':'年'};
const _weekLabels = ['一','二','三','四','五','六','日'];
String taskRepeatSummary(String type, int interval, Set<int> weekdays) {
  final label = taskRepeatOptions[type] ?? taskRepeatOptions['none']!;
  if (type == 'none') return label;
  final cadence = interval <= 1 ? label : '每 $interval ${_repeatUnits[type] ?? ''}';
  if (type != 'weekly' || weekdays.isEmpty) return cadence;
  final ordered = weekdays.where((day) => day >= 1 && day <= 7).toList()..sort();
  return '$cadence · ${ordered.map((day) => '周${_weekLabels[day - 1]}').join('、')}';
}
/// Empty weekly days preserve the server's existing every-N-weeks fallback.
Future<TaskRepeatDraft?> showTaskRepeatPicker(BuildContext context,
    String initialType, int initialInterval, Set<int> initialWeekdays) async {
  var type = taskRepeatOptions.containsKey(initialType) ? initialType : 'none';
  final days = {...initialWeekdays};
  final controller = TextEditingController(text: initialInterval.toString());
  final draft = ValueNotifier<TaskRepeatDraft?>(null);
  void sync() {
    final interval = int.tryParse(controller.text);
    draft.value = type == 'none' ? (type: type, interval: 1, weekdays: <int>{})
      : interval == null || interval < 1 ? null
      : (type: type, interval: interval, weekdays: type == 'weekly' ? {...days} : <int>{});
  }
  sync();
  final body = StatefulBuilder(builder: (ctx, refresh) {
    void change(VoidCallback action) { refresh(action); sync(); }
    final interval = int.tryParse(controller.text);
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final option in taskRepeatOptions.entries)
        FxListTile(key: ValueKey('task.repeat.frequency.${option.key}'),
          density: FxListTileDensity.compact, selected: option.key == type,
          title: Text(option.value),
          trailing: option.key == type ? const Icon(LucideIcons.check, size: SlowlightIconSize.sm) : null,
          onTap: () => change(() {
            if (type != option.key) {
              type = option.key; controller.text = '1';
              if (type != 'weekly') days.clear();
            }
          })),
      if (type != 'none') ...[
        const FxSeparator.horizontal(height: 12),
        Row(children: [
          const Text('每'),
          const SizedBox(width: SlowlightSpacing.xs),
          FxIconButton(icon: LucideIcons.minus, tooltip: '减少间隔',
            onPressed: interval == null || interval <= 1 ? null : () => change(() => controller.text = (interval - 1).toString())),
          Expanded(child: FxInput(key: const ValueKey('task.repeat.interval'),
            controller: controller, keyboardType: TextInputType.number, onChanged: (_) => change(() {}))),
          FxIconButton(icon: LucideIcons.plus, tooltip: '增加间隔',
            onPressed: interval == null || interval < 1 || interval + 1 <= interval
              ? null : () => change(() => controller.text = (interval + 1).toString())),
          const SizedBox(width: SlowlightSpacing.xs), Text(_repeatUnits[type]!),
        ]),
        if (interval == null || interval < 1)
          Text('请输入正整数间隔', style: SlowlightTypography.caption(ctx).copyWith(color: Theme.of(ctx).colorScheme.error)),
      ],
      if (type == 'weekly') ...[
        const SizedBox(height: SlowlightSpacing.md), const Text('选择星期'),
        Wrap(spacing: SlowlightSpacing.xs, runSpacing: SlowlightSpacing.xs, children: [
          for (var day = 1; day <= 7; day++)
            FxChoiceChip(label: _weekLabels[day - 1], selected: days.contains(day),
              onTap: () => change(() { if (!days.add(day)) days.remove(day); })),
        ]),
      ],
      const SizedBox(height: SlowlightSpacing.md),
      ValueListenableBuilder<TaskRepeatDraft?>(valueListenable: draft,
        builder: (_, value, __) => FxCard(child: Text(value == null ? '请修正重复间隔'
          : taskRepeatSummary(value.type, value.interval, value.weekdays)))),
    ]);
  });
  Widget footer(BuildContext ctx) => ValueListenableBuilder<TaskRepeatDraft?>(
    valueListenable: draft, builder: (_, value, __) => FxDialogActions(actions: [
      FxButton(label: '取消', variant: FxButtonVariant.outline, onPressed: () => FxDialog.requestDismiss(ctx)),
      FxButton(label: '确定', onPressed: value == null ? null : () => FxDialog.finish(ctx, value)),
    ]));
  try {
    if (SlowlightPlatformDensity.usesMobileTouchTargets) {
      return await FxSheet.show<TaskRepeatDraft>(context: context, title: const Text('重复与周期'),
        builder: (_) => body, footerBuilder: footer);
    }
    return await FxDialog.show<TaskRepeatDraft>(context: context, title: '重复与周期',
      variant: FxDialogVariant.quick, child: body, footerBuilder: footer);
  } finally { controller.dispose(); draft.dispose(); }
}
String? formatTaskDueTime(TimeOfDay? time) {
  if (time == null) return null;
  return time.hour.toString().padLeft(2, '0') + ':' +
      time.minute.toString().padLeft(2, '0');
}

String formatTaskRepeatDays(String repeatType, Set<int> selectedWeekdays) {
  if (repeatType != 'weekly' || selectedWeekdays.isEmpty) return '';
  return (selectedWeekdays.toList()..sort()).join(',');
}

DateTime? buildTaskReminderAt({
  required DateTime? dueDate,
  required TimeOfDay? dueTime,
  required int advanceMinutes,
}) {
  if (advanceMinutes < 0 || dueDate == null) return null;
  final time = dueTime ?? const TimeOfDay(hour: 9, minute: 0);
  return DateTime(
    dueDate.year,
    dueDate.month,
    dueDate.day,
    time.hour,
    time.minute,
  ).subtract(Duration(minutes: advanceMinutes));
}
