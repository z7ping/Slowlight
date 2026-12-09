import 'dart:math' as math;
import 'fx_cursor.dart';
import 'fx_input.dart';
import 'fx_select.dart';
import 'package:flutter/services.dart';
import 'fx_button.dart';
import 'fx_action_layout.dart';
import 'fx_icon_button.dart';
import 'fx_dialog.dart';
import 'fx_sheet.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:intl/intl.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'package:table_calendar/table_calendar.dart';
import '../app_theme.dart';
import '../typography_tokens.dart';
import '../layout_tokens.dart';

// ═══════════════════════════════════════════
// FxDatePicker — 统一的日期选择器（Android Sheet / Windows Dialog）
// ═══════════════════════════════════════════

/// 日历日选择：范围、初始选中和“今天/昨天”均按本地自然日判断。
Future<DateTime?> showFxDatePicker({
  required BuildContext context,
  required DateTime initialDate,
  DateTime? firstDate,
  DateTime? lastDate,
  String title = '选择日期',
}) async {
  final first = DateUtils.dateOnly(firstDate ?? DateTime(2020));
  final last = DateUtils.dateOnly(lastDate ?? DateTime(2030));
  if (first.isAfter(last)) return null;
  final initial = DateUtils.dateOnly(initialDate);
  final safeInitial = initial.isBefore(first)
      ? first
      : initial.isAfter(last)
          ? last
          : initial;

  final selected = ValueNotifier<DateTime>(safeInitial);
  final picker = _FxDatePickerDialog(
    initialDate: safeInitial,
    firstDate: first,
    lastDate: last,
    onChanged: (date) => selected.value = date,
  );
  Widget footer(BuildContext ctx) => ValueListenableBuilder<DateTime>(
    valueListenable: selected,
    builder: (_, date, __) => FxDialogActions(
      leading: Text(DateFormat('yyyy-MM-dd').format(date)),
      actions: [
        FxButton(
          label: '取消',
          variant: FxButtonVariant.outline,
          onPressed: () => FxDialog.requestDismiss(ctx),
        ),
        FxButton(
          label: '确定',
          onPressed: () => FxDialog.finish(ctx, date),
        ),
      ],
    ),
  );

  try {
    if (SlowlightPlatformDensity.usesMobileTouchTargets) {
      final width = MediaQuery.sizeOf(context).width -
          MediaQuery.paddingOf(context).horizontal;
      final narrow = width < SlowlightControlSize.minTouchTarget * 7 +
          SlowlightSpacing.xxxl * 2;
      return await FxSheet.show<DateTime>(
        context: context,
        title: Text(title),
        showCloseButton: true,
        builder: (_) => picker,
        managedBodyPadding: narrow
            ? const EdgeInsets.symmetric(
                horizontal: SlowlightSpacing.xs,
                vertical: SlowlightSpacing.xxxl,
              )
            : null,
        footerBuilder: footer,
      );
    }
    return await FxDialog.show<DateTime>(
      context: context,
      title: title,
      variant: FxDialogVariant.confirm,
      child: picker,
      footerBuilder: footer,
    );
  } finally {
    selected.dispose();
  }
}

class _FxDatePickerDialog extends StatefulWidget {
  final DateTime initialDate;
  final DateTime firstDate;
  final DateTime lastDate;
  final ValueChanged<DateTime> onChanged;

  const _FxDatePickerDialog({
    super.key,
    required this.initialDate,
    required this.firstDate,
    required this.lastDate,
    required this.onChanged,
  });

  @override
  State<_FxDatePickerDialog> createState() => _FxDatePickerDialogState();
}

class _FxDatePickerDialogState extends State<_FxDatePickerDialog> {
  late DateTime _focusedMonth;
  late DateTime _selectedDate;
  late final TextEditingController _yearController;

  static const _weekdayHeaders = ['一', '二', '三', '四', '五', '六', '日'];

  @override
  void initState() {
    super.initState();
    _selectedDate = widget.initialDate;
    _focusedMonth = DateTime(widget.initialDate.year, widget.initialDate.month);
    _yearController = TextEditingController(text: '${_focusedMonth.year}');
  }

  @override
  void dispose() {
    _yearController.dispose();
    super.dispose();
  }

  bool _inRange(DateTime day) =>
      !day.isBefore(widget.firstDate) && !day.isAfter(widget.lastDate);

  List<DateTime> _daysInMonth(DateTime month) {
    final firstDay = DateTime(month.year, month.month, 1);
    final offset = firstDay.weekday - 1;
    // Construct civil dates directly: adding 24h can cross a DST boundary.
    return List.generate(42, (i) => DateTime(month.year, month.month, i - offset + 1));
  }

  Widget _buildMonthView(DateTime month) {
    final colors = Theme.of(context).colorScheme;
    final today = DateUtils.dateOnly(DateTime.now());
    final dayFont = SlowlightTypography.buttonSize;
    final cellHeight = math.max(
      SlowlightPlatformDensity.usesMobileTouchTargets
          ? SlowlightControlSize.minTouchTarget
          : SlowlightControlSize.button,
      MediaQuery.textScalerOf(context).scale(dayFont * 1.5) +
          SlowlightSpacing.xs * 2,
    );
    final days = _daysInMonth(month);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: _weekdayHeaders.map((label) => Expanded(
            child: SizedBox(
              height: cellHeight,
              child: Center(child: Text(
                label,
                style: TextStyle(
                  fontSize: SlowlightTypography.secondarySize,
                  fontWeight: FontWeight.w500,
                  color: colors.onSurfaceVariant,
                ),
              )),
            ),
          )).toList(),
        ),
        ...List.generate(days.length ~/ 7, (week) {
          return Row(
            children: days.skip(week * 7).take(7).map((day) {
              final current = day.year == month.year && day.month == month.month;
              final enabled = current && _inRange(day);
              final selected = enabled && isSameDay(day, _selectedDate);
              final isToday = enabled && isSameDay(day, today);
              if (!current) {
                return Expanded(child: SizedBox(height: cellHeight));
              }
              final textColor = selected
                  ? colors.surface
                  : enabled
                      ? colors.onSurface
                      : colors.onSurfaceVariant.withValues(alpha: 0.36);
              final visualSize = cellHeight - SlowlightSpacing.xs * 2;
              final dayKey = 'fx.date.day.${day.year}-${day.month}-${day.day}';
              return Expanded(
                child: Semantics(
                  label: '${day.year}年${day.month}月${day.day}日' +
                      (isToday ? '，今天' : '') +
                      (enabled ? '' : '，不可选择'),
                  enabled: enabled,
                  selected: selected,
                  button: true,
                  child: FxInkWell(
                    key: ValueKey(dayKey),
                    onTap: enabled
                        ? () => _selectDate(day)
                        : null,
                    child: SizedBox(
                      height: cellHeight,
                      child: Center(
                        child: Container(
                          width: visualSize,
                          height: visualSize,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: selected ? colors.onSurface : null,
                            border: isToday && !selected
                                ? Border.all(color: colors.outlineVariant)
                                : null,
                          ),
                          child: Text(
                            '${day.day}',
                            style: TextStyle(
                              fontSize: dayFont,
                              fontWeight: selected || isToday
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: textColor,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          );
        }),
      ],
    );
  }

  bool get _canGoPrev {
    final prev = DateTime(_focusedMonth.year, _focusedMonth.month - 1);
    return !prev.isBefore(DateTime(widget.firstDate.year, widget.firstDate.month));
  }

  bool get _canGoNext {
    final next = DateTime(_focusedMonth.year, _focusedMonth.month + 1);
    return !next.isAfter(DateTime(widget.lastDate.year, widget.lastDate.month));
  }

  void _focusMonth(int year, int month) {
    final first = DateTime(widget.firstDate.year, widget.firstDate.month);
    final last = DateTime(widget.lastDate.year, widget.lastDate.month);
    final requested = DateTime(year, month);
    final safe = requested.isBefore(first) ? first :
        requested.isAfter(last) ? last : requested;
    setState(() {
      _focusedMonth = safe;
      _yearController.text = '${safe.year}';
    });
  }

  void _selectDate(DateTime date) {
    if (!_inRange(date)) return;
    setState(() {
      _selectedDate = date;
      _focusedMonth = DateTime(date.year, date.month);
      _yearController.text = '${date.year}';
    });
    widget.onChanged(date);
  }

  Widget _monthNavigation() {
    final firstMonth = _focusedMonth.year == widget.firstDate.year
        ? widget.firstDate.month : 1;
    final lastMonth = _focusedMonth.year == widget.lastDate.year
        ? widget.lastDate.month : 12;
    final span = widget.lastDate.year - widget.firstDate.year + 1;
    // Existing callers may allow almost 10,000 years; do not eagerly build
    // thousands of menu rows. Direct numeric year entry handles broad ranges.
    final year = span <= 120
        ? FxSelect<int>(
            key: const ValueKey('fx.date.year'),
            value: _focusedMonth.year,
            options: [
              for (int y = widget.firstDate.year; y <= widget.lastDate.year; y++)
                FxSelectOption(value: y, label: '${y}年'),
            ],
            onChanged: (value) {
              if (value != null) _focusMonth(value, _focusedMonth.month);
            },
          )
        : FxInput(
            key: const ValueKey('fx.date.year.input'),
            controller: _yearController,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(4)],
            placeholder: '年份',
            onSubmitted: (value) {
              final entered = int.tryParse(value);
              if (entered == null || entered < widget.firstDate.year ||
                  entered > widget.lastDate.year) {
                _yearController.text = '${_focusedMonth.year}';
                return;
              }
              _focusMonth(entered, _focusedMonth.month);
            },
          );
    final fields = Row(children: [
      Expanded(child: year),
      const SizedBox(width: SlowlightSpacing.xs),
      Expanded(child: FxSelect<int>(
        key: const ValueKey('fx.date.month.select'),
        value: _focusedMonth.month,
        options: [
          for (int m = firstMonth; m <= lastMonth; m++)
            FxSelectOption(value: m, label: '${m}月'),
        ],
        onChanged: (value) {
          if (value != null) _focusMonth(_focusedMonth.year, value);
        },
      )),
    ]);
    final prev = FxIconButton(
      key: const ValueKey('fx.date.previous'),
      icon: LucideIcons.chevronLeft,
      tooltip: '上个月',
      onPressed: _canGoPrev
          ? () => _focusMonth(_focusedMonth.year, _focusedMonth.month - 1)
          : null,
    );
    final next = FxIconButton(
      key: const ValueKey('fx.date.next'),
      icon: LucideIcons.chevronRight,
      tooltip: '下个月',
      onPressed: _canGoNext
          ? () => _focusMonth(_focusedMonth.year, _focusedMonth.month + 1)
          : null,
    );
    // At larger font scales let the selectors use the full body width.
    if (MediaQuery.textScalerOf(context).scale(1) > 1.5) {
      return Column(children: [
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          prev,
          Text(DateFormat('yyyy年M月').format(_focusedMonth)),
          next,
        ]),
        fields,
      ]);
    }
    return Row(children: [prev, Expanded(child: fields), next]);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final today = DateUtils.dateOnly(DateTime.now());
    final shortcuts = [
      (label: '昨天', date: DateTime(today.year, today.month, today.day - 1)),
      (label: '今天', date: today),
      (label: '明天', date: DateTime(today.year, today.month, today.day + 1)),
    ].where((item) => _inRange(item.date));
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _monthNavigation(),
        AnimatedSwitcher(
          duration: MediaQuery.of(context).disableAnimations
              ? Duration.zero : const Duration(milliseconds: 170),
          child: KeyedSubtree(
            key: ValueKey('fx.date.month.${_focusedMonth.year}-${_focusedMonth.month}'),
            child: _buildMonthView(_focusedMonth),
          ),
        ),
        const SizedBox(height: SlowlightSpacing.md),
        if (shortcuts.isNotEmpty)
          Wrap(
            spacing: SlowlightSpacing.xs,
            children: [
              for (final item in shortcuts)
                FxButton(
                  label: item.label,
                  size: FxButtonSize.sm,
                  variant: isSameDay(item.date, _selectedDate)
                      ? FxButtonVariant.outline : FxButtonVariant.ghost,
                  onPressed: () => _selectDate(item.date),
                ),
            ],
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: Text(
            '可选日期：${DateFormat('yyyy-MM-dd').format(widget.firstDate)} — ${DateFormat('yyyy-MM-dd').format(widget.lastDate)}',
            style: SlowlightTypography.caption(context).copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

// ═══════════════════════════════════════════
// FxTimePicker — ShadCN 时间选择器
// ═══════════════════════════════════════════

/// 显示时间选择弹窗，返回 TimeOfDay
Future<TimeOfDay?> showFxTimePicker({
  required BuildContext context,
  required TimeOfDay initialTime,
  String title = '选择时间',
}) async {
  final initial = ShadTimeOfDay(
    hour: initialTime.hour,
    minute: initialTime.minute,
    second: 0,
  );

  ShadTimeOfDay selected = initial;

  final result = await FxDialog.show<bool>(
    context: context,
    title: title,
    variant: FxDialogVariant.confirm,
    showCloseButton: !SlowlightPlatformDensity.usesMobileTouchTargets,
    child: Builder(builder: (ctx) => OverflowBar(
      alignment: MainAxisAlignment.center,
      overflowAlignment: OverflowBarAlignment.end,
      spacing: SlowlightSpacing.xs,
      children: [
        ShadTimePicker(
          initialValue: initial,
          hourLabel: const Text('时'),
          minuteLabel: const Text('分'),
          secondLabel: const Text('秒'),
          onChanged: (v) => selected = v,
        ),
        FxIconButton(
          key: const ValueKey('fx.time.input.help'),
          icon: LucideIcons.info,
          tooltip: '时间输入说明',
          onPressed: () async {
            await FxDialog.show<void>(
              context: ctx,
              title: '时间输入说明',
              child: const Text('点击数字可直接输入'),
            );
          },
        ),
      ],
    )),
    footerBuilder: (ctx) => FxDialogActions(
      actions: [
        FxButton(
          label: '取消',
          variant: FxButtonVariant.outline,
          onPressed: () => Navigator.of(ctx).pop(false),
        ),
        FxButton(
          label: '确定',
          onPressed: () => Navigator.of(ctx).pop(true),
        ),
      ],
    ),
  );

  if (result == true) {
    return TimeOfDay(hour: selected.hour, minute: selected.minute);
  }
  return null;
}

// ═══════════════════════════════════════════
// FxDateTimePicker — 日期+时间组合选择器
// ═══════════════════════════════════════════

/// 先选日期再选时间，返回合并后的 DateTime
Future<DateTime?> showFxDateTimePicker({
  required BuildContext context,
  required DateTime initialDateTime,
  DateTime? firstDate,
  DateTime? lastDate,
}) async {
  final date = await showFxDatePicker(
    context: context,
    initialDate: initialDateTime,
    firstDate: firstDate,
    lastDate: lastDate,
    title: '选择日期',
  );
  if (date == null || !context.mounted) return null;

  final time = await showFxTimePicker(
    context: context,
    initialTime: TimeOfDay(
      hour: initialDateTime.hour,
      minute: initialDateTime.minute,
    ),
  );
  if (time == null) return null;

  return DateTime(date.year, date.month, date.day, time.hour, time.minute);
}

// ═══════════════════════════════════════════
// FxCalendar — 主题化日历视图组件
// ═══════════════════════════════════════════

class FxCalendar<T> extends StatelessWidget {
  final DateTime firstDay;
  final DateTime lastDay;
  final DateTime focusedDay;
  final DateTime? selectedDay;
  final bool Function(DateTime)? selectedDayPredicate;
  final void Function(DateTime, DateTime)? onDaySelected;
  final void Function(DateTime)? onPageChanged;
  final List<T> Function(DateTime) eventLoader;
  final Widget Function(BuildContext, DateTime, List<T>)? markerBuilder;
  final String locale;

  const FxCalendar({
    super.key,
    required this.firstDay,
    required this.lastDay,
    required this.focusedDay,
    this.selectedDay,
    this.selectedDayPredicate,
    this.onDaySelected,
    this.onPageChanged,
    required this.eventLoader,
    this.markerBuilder,
    this.locale = 'zh_CN',
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final onSurface = isDark
        ? AppTheme.primaryLight
        : Theme.of(context).colorScheme.onSurface;

    // TableCalendar 的日期点击内部使用 InkResponse；Sheet 路由没有 Material
    // 表面，适配层在这里提供透明承载，不引入另一套日历视觉。
    return Material(
      type: MaterialType.transparency,
      child: TableCalendar<T>(
      firstDay: firstDay,
      lastDay: lastDay,
      focusedDay: focusedDay,
      selectedDayPredicate: selectedDayPredicate ??
          (day) => selectedDay != null ? isSameDay(selectedDay!, day) : false,
      locale: locale,
      // TableCalendar 默认星期行只有 16dp，系统大字号会裁切中文星期。
      daysOfWeekHeight: MediaQuery.textScalerOf(context)
              .scale(SlowlightTypography.buttonSize * 1.5) +
          SlowlightSpacing.xs,
      startingDayOfWeek: StartingDayOfWeek.monday,
      headerStyle: HeaderStyle(
        titleCentered: true,
        formatButtonVisible: false,
        headerMargin: const EdgeInsets.only(bottom: 0),
        headerPadding: const EdgeInsets.symmetric(vertical: 2),
        titleTextFormatter: (date, locale) =>
            '${date.year}年${date.month}月',
        titleTextStyle: TextStyle(
          fontSize: SlowlightTypography.bodySize,
          height: 1.3,
          fontWeight: FontWeight.w600,
          color: onSurface,
        ),
        leftChevronIcon:
            Icon(LucideIcons.chevronLeft, color: AppTheme.warmGray500),
        rightChevronIcon:
            Icon(LucideIcons.chevronRight, color: AppTheme.warmGray500),
      ),
      daysOfWeekStyle: DaysOfWeekStyle(
        weekdayStyle: TextStyle(
          fontSize: SlowlightTypography.buttonSize,
          fontWeight: FontWeight.w500,
          color: AppTheme.warmGray500,
          height: 1.5,
        ),
        weekendStyle: TextStyle(
          fontSize: SlowlightTypography.buttonSize,
          fontWeight: FontWeight.w500,
          color: AppTheme.priorityHigh,
          height: 1.5,
        ),
      ),
      calendarStyle: CalendarStyle(
        outsideDaysVisible: false,
        defaultTextStyle: TextStyle(
          fontSize: SlowlightTypography.buttonSize,
          fontWeight: FontWeight.w500,
          color: onSurface,
          height: 1.5,
        ),
        weekendTextStyle: TextStyle(
          fontSize: SlowlightTypography.buttonSize,
          fontWeight: FontWeight.w500,
          color: AppTheme.priorityHigh,
          height: 1.5,
        ),
        todayDecoration: BoxDecoration(
          color: AppTheme.primaryLight,
          shape: BoxShape.circle,
        ),
        todayTextStyle: TextStyle(
          fontSize: SlowlightTypography.buttonSize,
          fontWeight: FontWeight.w600,
          color: AppTheme.primary,
          height: 1.5,
        ),
        selectedDecoration: BoxDecoration(
          color: AppTheme.primary,
          shape: BoxShape.circle,
        ),
        selectedTextStyle: const TextStyle(
          fontSize: SlowlightTypography.buttonSize,
          fontWeight: FontWeight.w600,
          color: AppTheme.white,
          height: 1.5,
        ),
        tablePadding: EdgeInsets.zero,
      ),
      eventLoader: eventLoader,
      onDaySelected: onDaySelected,
      onPageChanged: onPageChanged,
      calendarBuilders: CalendarBuilders(
        markerBuilder: markerBuilder,
      ),
      ),
    );
  }
}
