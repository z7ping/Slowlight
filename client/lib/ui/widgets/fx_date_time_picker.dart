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
  final ValueChanged<DateTime>? onChanged;
  final bool fixedSixWeeks;
  final DateTimeRange? initialRange;
  final ValueChanged<DateTimeRange>? onRangeChanged;
  final int? maxRangeDays;

  const _FxDatePickerDialog({
    super.key,
    required this.initialDate,
    required this.firstDate,
    required this.lastDate,
    this.onChanged,
    this.fixedSixWeeks = true,
    this.initialRange,
    this.onRangeChanged,
    this.maxRangeDays,
  });

  @override
  State<_FxDatePickerDialog> createState() => _FxDatePickerDialogState();
}

class _FxDatePickerDialogState extends State<_FxDatePickerDialog> {
  late DateTime _focusedMonth;
  late DateTime _selectedDate;
  DateTimeRange? _selectedRange;
  bool _selectingEnd = false;
  late final TextEditingController _yearController;

  static const _weekdayHeaders = ['一', '二', '三', '四', '五', '六', '日'];

  @override
  void initState() {
    super.initState();
    _selectedDate = widget.initialDate;
    _selectedRange = widget.initialRange;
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
    final lastDay = DateTime(month.year, month.month + 1, 0).day;
    final slots = widget.fixedSixWeeks ? 42 : ((offset + lastDay + 6) ~/ 7) * 7;
    return List.generate(slots, (i) => DateTime(month.year, month.month, i - offset + 1));
  }

  Widget _buildMonthView(DateTime month) {
    final colors = Theme.of(context).colorScheme;
    final today = DateUtils.dateOnly(DateTime.now());
    final dayFont = SlowlightTypography.resolvedControlSize;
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
                  fontSize: SlowlightTypography.resolvedCaptionSize,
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
              final range = _selectedRange;
              final rangeStart = range != null && isSameDay(day, range.start);
              final rangeEnd = range != null && isSameDay(day, range.end);
              final inside = enabled && range != null &&
                  day.isAfter(range.start) && day.isBefore(range.end);
              final selected = enabled && (range == null
                  ? isSameDay(day, _selectedDate) : rangeStart || rangeEnd);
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
                      (rangeStart ? '，开始日期' : '') +
                      (rangeEnd ? '，结束日期' : '') +
                      (inside ? '，范围内' : '') +
                      (enabled ? '' : '，不可选择'),
                  enabled: enabled,
                  selected: selected,
                  button: true,
                  child: FxInkWell(
                    key: ValueKey(dayKey),
                    onTap: enabled
                        ? () => _selectDate(day)
                        : null,
                    child: Container(
                      height: cellHeight,
                      color: inside ? colors.primary.withValues(alpha: 0.09) : null,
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
    if (_selectedRange != null) {
      final anchor = _selectingEnd ? _selectedRange!.start : date;
      final range = _orderedDateRange(anchor, date);
      setState(() {
        _selectedRange = range;
        _selectedDate = date;
        _selectingEnd = !_selectingEnd;
      });
      widget.onRangeChanged?.call(range);
      return;
    }
    setState(() {
      _selectedDate = date;
      _focusedMonth = DateTime(date.year, date.month);
      _yearController.text = '${date.year}';
    });
    widget.onChanged?.call(date);
  }

  bool _validRange(DateTimeRange range) =>
      _inRange(range.start) && _inRange(range.end) &&
      (widget.maxRangeDays == null || _civilRangeDays(range) <= widget.maxRangeDays!);

  void _selectRange(DateTimeRange range) {
    if (!_validRange(range)) return;
    setState(() {
      _selectedRange = range;
      _selectingEnd = false;
      _focusedMonth = DateTime(range.start.year, range.start.month);
      _yearController.text = '${_focusedMonth.year}';
    });
    widget.onRangeChanged?.call(range);
  }

  Widget _rangeHeader(DateTimeRange range, DateTime today) {
    final presets = [
      (label: '今天', start: today),
      (label: '本周', start: DateTime(today.year, today.month, today.day - today.weekday + 1)),
      (label: '最近7天', start: DateTime(today.year, today.month, today.day - 6)),
      (label: '本月', start: DateTime(today.year, today.month, 1)),
      (label: '最近30天', start: DateTime(today.year, today.month, today.day - 29)),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: SlowlightSpacing.xs,
          runSpacing: SlowlightSpacing.xs,
          children: [
            for (final preset in presets)
              if (_validRange(DateTimeRange(start: preset.start, end: today)))
                FxButton(
                  label: preset.label,
                  size: FxButtonSize.sm,
                  variant: isSameDay(range.start, preset.start) && isSameDay(range.end, today)
                      ? FxButtonVariant.outline : FxButtonVariant.ghost,
                  onPressed: () => _selectRange(DateTimeRange(start: preset.start, end: today)),
                ),
          ],
        ),
        const SizedBox(height: SlowlightSpacing.md),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('开始日期', style: SlowlightTypography.caption(context)),
                Text(DateFormat('yyyy-MM-dd').format(range.start)),
              ],
            )),
            Expanded(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('结束日期', style: SlowlightTypography.caption(context)),
                Text(DateFormat('yyyy-MM-dd').format(range.end)),
              ],
            )),
          ],
        ),
        Text(_selectingEnd ? '请选择结束日期' : '请选择开始日期',
          style: SlowlightTypography.caption(context)),
        const SizedBox(height: SlowlightSpacing.md),
      ],
    );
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
        if (_selectedRange case final range?) _rangeHeader(range, today),
        _monthNavigation(),
        if (_selectedRange != null)
          LayoutBuilder(builder: (ctx, constraints) {
            final first = DateTime(widget.firstDate.year, widget.firstDate.month);
            final last = DateTime(widget.lastDate.year, widget.lastDate.month);
            final dual = !SlowlightPlatformDensity.usesMobileTouchTargets &&
                constraints.maxWidth >= SlowlightDialogWidth.quick &&
                MediaQuery.textScalerOf(ctx).scale(1) <= 1.5 &&
                first.isBefore(last);
            if (!dual) return _buildMonthView(_focusedMonth);
            // Keep two adjacent legal months, including the upper boundary.
            final left = !_focusedMonth.isBefore(last)
                ? DateTime(last.year, last.month - 1) : _focusedMonth;
            final right = DateTime(left.year, left.month + 1);
            Widget monthPanel(DateTime month) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(DateFormat('yyyy年M月').format(month),
                  style: SlowlightTypography.caption(ctx)),
                _buildMonthView(month),
              ],
            );
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: monthPanel(left)),
                const SizedBox(width: SlowlightSpacing.xl),
                Expanded(child: monthPanel(right)),
              ],
            );
          })
        else
          AnimatedSwitcher(
            duration: MediaQuery.of(context).disableAnimations
                ? Duration.zero : const Duration(milliseconds: 170),
            child: KeyedSubtree(
              key: ValueKey('fx.date.month.${_focusedMonth.year}-${_focusedMonth.month}'),
              child: _buildMonthView(_focusedMonth),
            ),
          ),
        const SizedBox(height: SlowlightSpacing.md),
        if (_selectedRange == null && shortcuts.isNotEmpty)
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
        if (_selectedRange == null) Align(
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
// FxDateRangePicker — 复用日期月历，一次回填两个自然日
// ═══════════════════════════════════════════

DateTimeRange _orderedDateRange(DateTime a, DateTime b) =>
    a.isAfter(b) ? DateTimeRange(start: b, end: a) : DateTimeRange(start: a, end: b);

// Civil-day counting is independent of daylight-saving changes.
int _civilRangeDays(DateTimeRange range) {
  final start = DateTime.utc(range.start.year, range.start.month, range.start.day);
  final end = DateTime.utc(range.end.year, range.end.month, range.end.day);
  return end.difference(start).inDays + 1;
}

/// Select a complete inclusive range. Callers keep their own day bounds.
Future<DateTimeRange?> showFxDateRangePicker({
  required BuildContext context,
  required DateTime initialStart,
  required DateTime initialEnd,
  required DateTime firstDate,
  required DateTime lastDate,
  int? maxDays,
  String title = '选择日期范围',
}) async {
  final first = DateUtils.dateOnly(firstDate);
  final last = DateUtils.dateOnly(lastDate);
  if (first.isAfter(last) || (maxDays != null && maxDays < 1)) return null;
  DateTime bounded(DateTime day) {
    final value = DateUtils.dateOnly(day);
    return value.isBefore(first) ? first : value.isAfter(last) ? last : value;
  }
  final initial = _orderedDateRange(bounded(initialStart), bounded(initialEnd));
  final selected = ValueNotifier<DateTimeRange>(initial);
  try {
    return await _showPickerSurface<DateTimeRange>(
      context: context,
      title: title,
      calendar: true,
      body: _FxDatePickerDialog(
        initialDate: initial.start,
        firstDate: first,
        lastDate: last,
        initialRange: initial,
        maxRangeDays: maxDays,
        onRangeChanged: (value) => selected.value = value,
      ),
      footer: (ctx) => ValueListenableBuilder<DateTimeRange>(
        valueListenable: selected,
        builder: (_, range, __) {
          final days = _civilRangeDays(range);
          final valid = maxDays == null || days <= maxDays;
          return FxDialogActions(
            leading: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('共 $days 天'),
                if (!valid)
                  Text('日期范围须为 1–$maxDays 天',
                    style: SlowlightTypography.caption(ctx).copyWith(
                      color: Theme.of(ctx).colorScheme.error,
                    )),
              ],
            ),
            actions: [
              FxButton(
                label: '取消',
                variant: FxButtonVariant.outline,
                onPressed: () => FxDialog.requestDismiss(ctx),
              ),
              FxButton(
                label: '确定',
                onPressed: valid ? () {
                  FxDialog.finish(ctx, range);
                } : null,
              ),
            ],
          );
        },
      ),
    );
  } finally {
    selected.dispose();
  }
}

// ═══════════════════════════════════════════
// FxTimePicker — 时分草稿，复用 FxInput/FxIconButton
// ═══════════════════════════════════════════

String _twoDigits(int value) => value.toString().padLeft(2, '0');

String _clockLabel(TimeOfDay time) =>
    '${_twoDigits(time.hour)}:${_twoDigits(time.minute)}';

/// 统一完整时分弹层；仅在日期组合场景收紧窄屏月历外围留白。
Future<T?> _showPickerSurface<T>({
  required BuildContext context,
  required String title,
  required Widget body,
  required WidgetBuilder footer,
  bool calendar = false,
}) {
  if (SlowlightPlatformDensity.usesMobileTouchTargets) {
    final width = MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal;
    final narrow = width < SlowlightControlSize.minTouchTarget * 7 +
        SlowlightSpacing.xxxl * 2;
    return FxSheet.show<T>(
      context: context,
      title: Text(title),
      builder: (_) => body,
      footerBuilder: footer,
      managedBodyPadding: calendar && narrow
          ? const EdgeInsets.symmetric(
              horizontal: SlowlightSpacing.xs,
              vertical: SlowlightSpacing.xxxl,
            )
          : null,
    );
  }
  return FxDialog.show<T>(
    context: context,
    title: title,
    variant: calendar ? FxDialogVariant.fullTask : FxDialogVariant.confirm,
    child: body,
    footerBuilder: footer,
  );
}

/// 24 小时制，仅返回合法小时和分钟；取消不提交草稿。
Future<TimeOfDay?> showFxTimePicker({
  required BuildContext context,
  required TimeOfDay initialTime,
  String title = '选择时间',
}) async {
  final selected = ValueNotifier<TimeOfDay?>(initialTime);
  try {
    return await _showPickerSurface<TimeOfDay>(
      context: context,
      title: title,
      body: _FxTimePickerBody(
        initialTime: initialTime,
        onChanged: (value) => selected.value = value,
        showHelp: true,
      ),
      footer: (ctx) => ValueListenableBuilder<TimeOfDay?>(
        valueListenable: selected,
        builder: (_, time, __) => FxDialogActions(
          leading: Text(time == null ? '--:--' : _clockLabel(time)),
          actions: [
            FxButton(
              label: '取消',
              variant: FxButtonVariant.outline,
              onPressed: () => FxDialog.requestDismiss(ctx),
            ),
            FxButton(
              label: '确定',
              onPressed: time == null ? null : () {
                FxDialog.finish(ctx, time);
              },
            ),
          ],
        ),
      ),
    );
  } finally {
    selected.dispose();
  }
}

// shadcn_ui 0.26.5's ShadTimePicker always builds three fields and its
// controller clamps invalid inputs. Compose the existing FxInput and
// FxIconButton instead; keep all minute-only behavior in this shared body.
class _FxTimePickerBody extends StatefulWidget {
  const _FxTimePickerBody({
    super.key,
    required this.initialTime,
    required this.onChanged,
    this.compact = false,
    this.showHelp = false,
  });

  final TimeOfDay initialTime;
  final ValueChanged<TimeOfDay?> onChanged;
  final bool compact;
  final bool showHelp;

  @override
  State<_FxTimePickerBody> createState() => _FxTimePickerBodyState();
}

class _FxTimePickerBodyState extends State<_FxTimePickerBody> {
  late final TextEditingController _hour;
  late final TextEditingController _minute;

  @override
  void initState() {
    super.initState();
    _hour = TextEditingController(text: _twoDigits(widget.initialTime.hour));
    _minute = TextEditingController(text: _twoDigits(widget.initialTime.minute));
  }

  @override
  void dispose() {
    _hour.dispose();
    _minute.dispose();
    super.dispose();
  }

  int? _read(TextEditingController controller, int max) {
    final raw = controller.text;
    if (!RegExp(r'^\d{1,2}$').hasMatch(raw)) return null;
    final number = int.tryParse(raw);
    return number != null && number >= 0 && number <= max ? number : null;
  }

  void _changed() {
    final h = _read(_hour, 23);
    final m = _read(_minute, 59);
    setState(() {});
    widget.onChanged(h == null || m == null ? null : TimeOfDay(hour: h, minute: m));
  }

  void _set(TextEditingController controller, int number) {
    final text = _twoDigits(number);
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _step(TextEditingController controller, int max, int delta) {
    final value = _read(controller, max);
    if (value == null) return;
    _set(controller, (value + delta + max + 1) % (max + 1));
    _changed();
  }

  Widget _field({
    required String label,
    required String id,
    required TextEditingController controller,
    required int max,
  }) {
    final valid = _read(controller, max) != null;
    final up = FxIconButton(
      key: ValueKey('fx.time.$id.up'),
      icon: LucideIcons.chevronUp,
      tooltip: '$label增加',
      onPressed: valid ? () => _step(controller, max, 1) : null,
    );
    final down = FxIconButton(
      key: ValueKey('fx.time.$id.down'),
      icon: LucideIcons.chevronDown,
      tooltip: '$label减少',
      onPressed: valid ? () => _step(controller, max, -1) : null,
    );
    final input = CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowUp):
            () => _step(controller, max, 1),
        const SingleActivator(LogicalKeyboardKey.arrowDown):
            () => _step(controller, max, -1),
      },
      child: Semantics(
        label: label,
        child: FxInput(
          key: ValueKey('fx.time.$id.input'),
          controller: controller,
          keyboardType: TextInputType.number,
          onChanged: (_) => _changed(),
        ),
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: SlowlightTypography.caption(context)),
        if (!widget.compact) up,
        input,
        if (widget.compact)
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [down, up])
        else
          down,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final valid = _read(_hour, 23) != null && _read(_minute, 59) != null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(child: _field(label: '小时', id: 'hour', controller: _hour, max: 23)),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: SlowlightSpacing.md),
              child: Text(':'),
            ),
            Expanded(child: _field(label: '分钟', id: 'minute', controller: _minute, max: 59)),
          ],
        ),
        if (!valid)
          Text(
            '请输入 00–23 小时、00–59 分钟',
            style: SlowlightTypography.caption(context).copyWith(
              color: Theme.of(context).colorScheme.error,
            ),
          ),
        const SizedBox(height: SlowlightSpacing.md),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: SlowlightSpacing.xs,
          runSpacing: SlowlightSpacing.xs,
          children: [
            for (final value in [0, 15, 30, 45])
              FxButton(
                key: ValueKey('fx.time.minute.$value'),
                label: '${_twoDigits(value)} 分',
                size: FxButtonSize.sm,
                variant: _read(_minute, 59) == value
                    ? FxButtonVariant.outline : FxButtonVariant.ghost,
                onPressed: () {
                  _set(_minute, value);
                  _changed();
                },
              ),
            FxButton(
              label: '现在',
              variant: FxButtonVariant.ghost,
              size: FxButtonSize.sm,
              onPressed: () {
                final now = TimeOfDay.now();
                _set(_hour, now.hour);
                _set(_minute, now.minute);
                _changed();
              },
            ),
            if (widget.showHelp)
              FxIconButton(
                key: const ValueKey('fx.time.input.help'),
                icon: LucideIcons.info,
                tooltip: '时间输入说明',
                onPressed: () async {
                  await FxDialog.show<void>(
                    context: context,
                    title: '时间输入说明',
                    child: const Text('点击数字可直接输入'),
                  );
                },
              ),
          ],
        ),
      ],
    );
  }
}

// ═══════════════════════════════════════════
// FxDateTimePicker — 一次选择、一次回填
// ═══════════════════════════════════════════

Future<DateTime?> showFxDateTimePicker({
  required BuildContext context,
  required DateTime initialDateTime,
  DateTime? firstDate,
  DateTime? lastDate,
}) async {
  final first = DateUtils.dateOnly(firstDate ?? DateTime(2020));
  final last = DateUtils.dateOnly(lastDate ?? DateTime(2030));
  if (first.isAfter(last)) return null;
  final initial = DateUtils.dateOnly(initialDateTime);
  final safe = initial.isBefore(first) ? first : initial.isAfter(last) ? last : initial;
  final date = ValueNotifier<DateTime>(safe);
  final time = ValueNotifier<TimeOfDay?>(TimeOfDay.fromDateTime(initialDateTime));
  final dateKey = GlobalKey<_FxDatePickerDialogState>();
  final timeKey = GlobalKey<_FxTimePickerBodyState>();

  try {
    return await _showPickerSurface<DateTime>(
      context: context,
      title: '选择日期与时间',
      calendar: true,
      body: LayoutBuilder(builder: (ctx, constraints) {
        final sideBySide = !SlowlightPlatformDensity.usesMobileTouchTargets &&
            constraints.maxWidth >= SlowlightDialogWidth.quick &&
            MediaQuery.textScalerOf(ctx).scale(1) <= 1.5;
        final calendar = _FxDatePickerDialog(
          key: dateKey,
          initialDate: safe,
          firstDate: first,
          lastDate: last,
          fixedSixWeeks: false,
          onChanged: (value) => date.value = value,
        );
        final clock = _FxTimePickerBody(
          key: timeKey,
          initialTime: TimeOfDay.fromDateTime(initialDateTime),
          compact: !sideBySide,
          onChanged: (value) => time.value = value,
        );
        if (sideBySide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 3, child: calendar),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: SlowlightSpacing.xl),
                child: SizedBox(
                  height: SlowlightControlSize.button * 5,
                  child: VerticalDivider(
                    width: 1,
                    color: Theme.of(ctx).colorScheme.outlineVariant,
                  ),
                ),
              ),
              Expanded(flex: 2, child: clock),
            ],
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            calendar,
            const SizedBox(height: SlowlightSpacing.md),
            const Divider(),
            clock,
          ],
        );
      }),
      footer: (ctx) => ValueListenableBuilder<DateTime>(
        valueListenable: date,
        builder: (_, day, __) => ValueListenableBuilder<TimeOfDay?>(
          valueListenable: time,
          builder: (_, clock, __) => FxDialogActions(
            leading: Text('${DateFormat('yyyy-MM-dd').format(day)} ${clock == null ? '--:--' : _clockLabel(clock)}'),
            actions: [
              FxButton(
                label: '取消',
                variant: FxButtonVariant.outline,
                onPressed: () => FxDialog.requestDismiss(ctx),
              ),
              FxButton(
                label: '确定',
                onPressed: clock == null ? null : () {
                  FxDialog.finish(ctx, DateTime(day.year, day.month, day.day, clock.hour, clock.minute));
                },
              ),
            ],
          ),
        ),
      ),
    );
  } finally {
    date.dispose();
    time.dispose();
  }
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
              .scale(SlowlightTypography.resolvedCaptionSize * 1.5) +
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
          fontSize: SlowlightTypography.resolvedSectionTitleSize,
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
          fontSize: SlowlightTypography.resolvedCaptionSize,
          fontWeight: FontWeight.w500,
          color: AppTheme.warmGray500,
          height: 1.5,
        ),
        weekendStyle: TextStyle(
          fontSize: SlowlightTypography.resolvedCaptionSize,
          fontWeight: FontWeight.w500,
          color: AppTheme.priorityHigh,
          height: 1.5,
        ),
      ),
      calendarStyle: CalendarStyle(
        outsideDaysVisible: false,
        defaultTextStyle: TextStyle(
          fontSize: SlowlightTypography.resolvedControlSize,
          fontWeight: FontWeight.w500,
          color: onSurface,
          height: 1.5,
        ),
        weekendTextStyle: TextStyle(
          fontSize: SlowlightTypography.resolvedControlSize,
          fontWeight: FontWeight.w500,
          color: AppTheme.priorityHigh,
          height: 1.5,
        ),
        todayDecoration: BoxDecoration(
          color: AppTheme.primaryLight,
          shape: BoxShape.circle,
        ),
        todayTextStyle: TextStyle(
          fontSize: SlowlightTypography.resolvedControlSize,
          fontWeight: FontWeight.w600,
          color: AppTheme.primary,
          height: 1.5,
        ),
        selectedDecoration: BoxDecoration(
          color: AppTheme.primary,
          shape: BoxShape.circle,
        ),
        selectedTextStyle: TextStyle(
          fontSize: SlowlightTypography.resolvedControlSize,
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
