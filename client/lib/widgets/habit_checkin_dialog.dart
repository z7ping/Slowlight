import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/habit.dart';
import '../models/habit_checkin_error.dart';
import '../models/habit_timezone_policy.dart';
import '../ui/fx.dart';

/// 同一份记录表单：Android 底部弹层，Windows 居中对话框。
/// 显示字段只由 Habit 的 recordType/recordTimeLabel 决定，与名称无关。
class HabitCheckinDialog extends StatefulWidget {
  final Habit habit;
  final DateTime? recordDate;
  final DateTime? confirmedOffScheduleDay;
  final Future<void> Function(Map<String, dynamic>)? onSubmit;
  final Map<String, dynamic>? pendingValue;
  final String? initialError;

  const HabitCheckinDialog(
      {super.key,
      required this.habit,
      this.recordDate,
      this.confirmedOffScheduleDay,
      this.onSubmit,
      this.pendingValue,
      this.initialError});

  static Future<Map<String, dynamic>?> show(
    BuildContext context, {
    required Habit habit,
    DateTime? recordDate,
    DateTime? confirmedOffScheduleDay,
    Future<void> Function(Map<String, dynamic>)? onSubmit,
    Map<String, dynamic>? pendingValue,
    String? initialError,
  }) {
    final platform = Theme.of(context).platform;
    if (platform == TargetPlatform.android || platform == TargetPlatform.iOS) {
      final editorKey = GlobalKey<_HabitCheckinDialogState>();
      return FxSheet.show<Map<String, dynamic>>(
        context: context,
        isScrollControlled: true,
        isDismissible: false,
        enableDrag: false,
        showDragHandle: true,
        onDismissRequested: () async {
          final editor = editorKey.currentState;
          if (editor != null) await editor._requestClose();
        },
        showCloseButton: false,
        backgroundColor: Theme.of(context).colorScheme.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(SlowlightRadius.xl),
          ),
        ),
        builder: (_) => HabitCheckinDialog(
            key: editorKey,
            habit: habit,
            recordDate: recordDate,
            confirmedOffScheduleDay: confirmedOffScheduleDay,
            onSubmit: onSubmit,
            pendingValue: pendingValue,
            initialError: initialError),
      );
    }
    return FxDialog.raw<Map<String, dynamic>>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => FxDialog.surface(
        dialogContext,
        bodyOwnsLayout: true,
        showCloseButton: false,
        child: HabitCheckinDialog(
          habit: habit,
          recordDate: recordDate,
          confirmedOffScheduleDay: confirmedOffScheduleDay,
          onSubmit: onSubmit,
          pendingValue: pendingValue,
          initialError: initialError,
        ),
      ),
    );
  }

  @override
  State<HabitCheckinDialog> createState() => _HabitCheckinDialogState();
}

class _HabitCheckinDialogState extends State<HabitCheckinDialog> {
  late int _durationMin;
  late String _period;
  late TimeOfDay _occurredTime;
  final _note = TextEditingController();
  final _count = TextEditingController(text: '1');
  String? _error;
  String? _saveError;
  bool _submitting = false;
  bool _allowPop = false;
  bool _closePending = false;
  late final String _initialDraft;
  Map<String, dynamic>? _pendingValue;

  static const _periods = <(String, String)>[
    ('', '不限'),
    ('morning', '早晨'),
    ('afternoon', '下午'),
    ('evening', '傍晚'),
    ('night', '晚间'),
  ];
  static const _durations = [5, 10, 15, 20, 30, 45, 60, 90, 120];
  static const _quickDurations = [15, 30, 45, 60];
  bool _moreDurationsOpen = false;
  final _customDuration = TextEditingController();

  bool get _usesDuration =>
      widget.habit.recordType == 'duration' ||
      widget.habit.recordType == 'legacy';
  bool get _usesPeriod =>
      widget.habit.recordType == 'duration' ||
      widget.habit.recordType == 'legacy';

  @override
  void initState() {
    super.initState();
    _durationMin = widget.habit.durationMin > 0 ? widget.habit.durationMin : 30;
    _period = widget.habit.preferredPeriod;
    _occurredTime = TimeOfDay.fromDateTime(DateTime.now());
    _pendingValue = widget.pendingValue;
    _error = widget.initialError;
    if (_pendingValue case final value?) {
      _note.text = value['note']?.toString() ?? '';
      _count.text = value['count_value']?.toString() ?? '1';
      _durationMin = value['duration_min'] as int? ?? _durationMin;
      _period = value['period']?.toString() ?? _period;
      final occurred =
          DateTime.tryParse(value['occurred_at']?.toString() ?? '');
      if (occurred != null) {
        _occurredTime = TimeOfDay.fromDateTime(occurred.toLocal());
      }
    }
    _customDuration.text = _durationMin.toString();
    _initialDraft = _draftFingerprint();
  }

  String _draftFingerprint() => [
    _note.text,
    _count.text,
    '$_durationMin',
    _period,
    _occurredTime.toString(),
    // Unapplied custom input is still a draft and must not vanish on Back.
    if (_moreDurationsOpen &&
        _customDuration.text.trim() != _durationMin.toString())
      _customDuration.text.trim(),
  ].join('\\u0000');

  Future<void> _requestClose() async {
    if (_submitting || _closePending) return;
    final unknown = _pendingValue != null;
    if (unknown || _draftFingerprint() != _initialDraft) {
      _closePending = true;
      try {
        final confirmed = await FxDialog.confirm(
          context: context,
          title: unknown ? '打卡结果未确认' : '放弃未保存的记录？',
          content: unknown
              ? '保存可能已经成功。请先核对习惯明细，避免重复打卡。'
              : '关闭后将丢失当前填写的习惯记录。',
          confirmText: unknown ? '返回核对' : '放弃修改',
          destructive: !unknown,
          draftDiscard: !unknown,
        );
        if (confirmed != true || !mounted) return;
      } finally {
        _closePending = false;
      }
    }
    if (!mounted) return;
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !FxDialog.finish<Map<String, dynamic>>(context)) {
        setState(() => _allowPop = false);
      }
    });
  }

  void _complete(Map<String, dynamic> value) {
    // Desktop Escape and mobile Back share the draft-protecting PopScope.
    // Release it only after a confirmed successful submission.
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !FxDialog.finish<Map<String, dynamic>>(context, value)) {
        setState(() => _allowPop = false);
      }
    });
  }

  @override
  void dispose() {
    _note.dispose();
    _count.dispose();
    _customDuration.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mobile = theme.platform == TargetPlatform.android ||
        theme.platform == TargetPlatform.iOS;
    final mobileCancelAction = FxButton(
      label: '取消',
      expanded: true,
      size: FxButtonSize.lg,
      variant: FxButtonVariant.outline,
      onPressed: _submitting ? null : () => unawaited(_requestClose()),
    );
    final mobileSubmitAction = FxButton(
      key: const ValueKey('habit-checkin-primary-action'),
      label: _submitLabel,
      expanded: true,
      size: FxButtonSize.lg,
      onPressed: _submitting ? null : _submit,
    );
    return PopScope(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          FxDialog.requestDismiss(context,
            fromBack: true, onDismissRequested: _requestClose);
        }
      },
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .82,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SlowlightSpacing.xxxl,
                  vertical: SlowlightSpacing.md,
                ),
                child: Row(
                  children: [
                    Text(widget.habit.icon,
                      style: const TextStyle(fontSize: SlowlightTypography.pageTitleSize)),
                    const SizedBox(width: SlowlightSpacing.md),
                    Expanded(child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(widget.habit.name,
                          style: mobile ? SlowlightTypography.cardTitle(context)
                              : SlowlightTypography.componentDialogTitle(context)),
                        if ((widget.recordDate ?? widget.confirmedOffScheduleDay) case final day?)
                          Text('记录日期：${day.year}年${day.month}月${day.day}日',
                            style: SlowlightTypography.secondary(context)),
                      ],
                    )),
                    if (!mobile)
                      FxDialog.closeButton(context,
                        enabled: !_submitting,
                        onDismissRequested: _requestClose),
                  ],
                ),
              ),
              FxSeparator.horizontal(height: 1, color: fxDivider(context)),
              Flexible(
                fit: FlexFit.loose,
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    mobile ? 16 : 20, 16, mobile ? 16 : 20, 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
              ExcludeFocus(
                  excluding: _submitting || _pendingValue != null,
                  child: AbsorbPointer(
                      absorbing: _submitting || _pendingValue != null,
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (mobile) ...[
                              _label('此刻的想法（选填）'),
                              const SizedBox(height: SlowlightSpacing.md),
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minHeight: 88,
                                  maxHeight: 160,
                                ),
                                child: FxInput(
                                  key: const ValueKey('habit-checkin-thoughts'),
                                  controller: _note,
                                  minLines: 3,
                                  maxLines: 6,
                                  autofocus: false,
                                  placeholder: '记录此刻的感受、想法……',
                                ),
                              ),
                              const SizedBox(height: SlowlightSpacing.xxxl),
                            ],
                            if (_usesDuration) ...[
                              if (mobile)
                                _mobileDurationChoices()
                              else ...[
                                _label('实际时长（分钟）'),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: _durations
                                      .map((value) => FxChoiceChip(
                                            label: '$value 分钟',
                                            selected: _durationMin == value,
                                            onTap: () => setState(() {
                                              _durationMin = value;
                                              _error = null;
                                            }),
                                          ))
                                      .toList(),
                                ),
                              ],
                              const SizedBox(height: 14),
                            ],
                            if (widget.habit.recordType == 'count') ...[
                              FxInput(
                                controller: _count,
                                label: '完成次数（${widget.habit.recordUnit}）',
                                keyboardType: TextInputType.number,
                                errorText:
                                    _pendingValue == null ? _error : null,
                                onChanged: (_) => setState(() => _error = null),
                              ),
                              const SizedBox(height: 14),
                            ],
                            if (widget.habit.recordTimeLabel.isNotEmpty) ...[
                              _label(widget.habit.recordTimeLabel),
                              const SizedBox(height: 8),
                              FxButton(
                                label:
                                    '${_occurredTime.hour.toString().padLeft(2, '0')}:${_occurredTime.minute.toString().padLeft(2, '0')}',
                                variant: FxButtonVariant.outline,
                                onPressed: () async {
                                  final picked = await showFxTimePicker(
                                    context: context,
                                    initialTime: _occurredTime,
                                  );
                                  if (picked != null && mounted) {
                                    setState(() {
                                      _occurredTime = picked;
                                      _error = null;
                                    });
                                  }
                                },
                              ),
                              const SizedBox(height: 14),
                            ],
                            if (_usesPeriod) ...[
                              _label('时间段'),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: _periods
                                    .map((item) => FxChoiceChip(
                                          label: item.$2,
                                          selected: _period == item.$1,
                                          onTap: () =>
                                              setState(() => _period = item.$1),
                                        ))
                                    .toList(),
                              ),
                              const SizedBox(height: 14),
                            ],
                            if (!mobile)
                              FxInput(
                                controller: _note,
                                label: '备注（选填）',
                                maxLines: 2,
                                placeholder: widget.recordDate == null
                                    ? '记录今天的感受……'
                                    : '记录这一天的感受……',
                              ),
                          ]))),
              if (_saveError case final message?) ...[
                const SizedBox(height: 8),
                Text(message, style: TextStyle(color: theme.colorScheme.error)),
              ],
              if (_error != null &&
                  (widget.habit.recordType != 'count' ||
                      _pendingValue != null)) ...[
                const SizedBox(height: 8),
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ],
                    ],
                  ),
                ),
              ),
              FxSeparator.horizontal(height: 1, color: fxDivider(context)),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  mobile ? 16 : 20, 12, mobile ? 16 : 20, 16),
                child: mobile
                    ? Row(
                        key: const ValueKey('habit-checkin-mobile-footer'),
                        children: [
                          Expanded(flex: 4, child: mobileCancelAction),
                          const SizedBox(width: SlowlightSpacing.md),
                          Expanded(flex: 6, child: mobileSubmitAction),
                        ],
                      )
                    : FxDialogActions(
                        actions: [
                          FxButton(
                            label: '取消',
                            variant: FxButtonVariant.outline,
                            onPressed: _submitting
                                ? null
                                : () => unawaited(_requestClose()),
                          ),
                          FxButton(
                            key: const ValueKey('habit-checkin-primary-action'),
                            label: _submitLabel,
                            onPressed: _submitting ? null : _submit,
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _mobileDurationChoices() {
    final isQuick = _quickDurations.contains(_durationMin);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: _label('实际时长')),
            Text(
              '$_durationMin 分钟',
              style: SlowlightTypography.secondary(context),
            ),
          ],
        ),
        const SizedBox(height: SlowlightSpacing.md),
        Wrap(
          key: const ValueKey('habit-checkin-quick-durations'),
          spacing: SlowlightSpacing.xs,
          runSpacing: SlowlightSpacing.xs,
          children: [
            for (final value in _quickDurations)
              FxChoiceChip(
                label: '$value',
                selected: _durationMin == value,
                onTap: () => setState(() {
                  _durationMin = value;
                  _moreDurationsOpen = false;
                  _error = null;
                }),
              ),
            FxChoiceChip(
              label: '更多',
              selected: _moreDurationsOpen || !isQuick,
              onTap: () => setState(() {
                _moreDurationsOpen = !_moreDurationsOpen;
                if (_moreDurationsOpen) {
                  _customDuration.text = _durationMin.toString();
                }
              }),
            ),
          ],
        ),
        if (_moreDurationsOpen) ...[
          const SizedBox(height: SlowlightSpacing.md),
          Wrap(
            key: const ValueKey('habit-checkin-more-durations'),
            spacing: SlowlightSpacing.xs,
            runSpacing: SlowlightSpacing.xs,
            children: [
              for (final value in _durations)
                if (!_quickDurations.contains(value))
                  FxChoiceChip(
                    label: '$value',
                    selected: _durationMin == value,
                    onTap: () => setState(() {
                      _durationMin = value;
                      _moreDurationsOpen = false;
                      _error = null;
                    }),
                  ),
            ],
          ),
          const SizedBox(height: SlowlightSpacing.md),
          Row(
            children: [
              Expanded(
                child: FxInput(
                  key: const ValueKey('habit-checkin-custom-duration'),
                  controller: _customDuration,
                  keyboardType: TextInputType.number,
                  placeholder: '自定义分钟数（1～1440）',
                  onChanged: (_) => setState(() => _error = null),
                ),
              ),
              const SizedBox(width: SlowlightSpacing.md),
              FxButton(
                label: '使用',
                size: FxButtonSize.sm,
                onPressed: () {
                  final duration = int.tryParse(_customDuration.text.trim());
                  if (duration == null || duration < 1 || duration > 1440) {
                    setState(() => _error = '请输入 1～1440 的整数分钟');
                    return;
                  }
                  setState(() {
                    _durationMin = duration;
                    _moreDurationsOpen = false;
                    _error = null;
                  });
                },
              ),
            ],
          ),
        ],
      ],
    );
  }

  String get _submitLabel => _submitting
      ? '保存中…'
      : _pendingValue != null
          ? '重试保存'
          : widget.recordDate == null
              ? '确认打卡'
              : '确认补卡';

  Future<void> _submit() async {
    if (_submitting) return;
    if (_pendingValue case final value?) {
      await _save(value);
      return;
    }
    if (_usesDuration &&
        _moreDurationsOpen &&
        _customDuration.text.trim() != _durationMin.toString()) {
      setState(() => _error = '请先点击「使用」应用自定义分钟数');
      return;
    }
    int? countValue;
    if (widget.habit.recordType == 'count') {
      countValue = int.tryParse(_count.text.trim());
      if (countValue == null || countValue <= 0) {
        setState(() => _error = '请填写大于 0 的实际次数');
        return;
      }
    }
    String? occurredAt;
    if (widget.habit.recordTimeLabel.isNotEmpty) {
      final now = DateTime.now();
      final day = widget.recordDate ?? widget.confirmedOffScheduleDay ?? now;
      final chosen = DateTime(
        day.year,
        day.month,
        day.day,
        _occurredTime.hour,
        _occurredTime.minute,
      );
      if (chosen.isAfter(now)) {
        setState(() => _error = '实际时间不能晚于当前时间');
        return;
      }
      occurredAt = chosen.toUtc().toIso8601String();
    }
    HapticFeedback.lightImpact();
    await _save({
      if (_usesDuration) 'duration_min': _durationMin,
      if (_usesPeriod) 'period': _period,
      if (countValue != null) 'count_value': countValue,
      if (occurredAt != null) 'occurred_at': occurredAt,
      'note': _note.text.trim(),
    });
  }

  Future<void> _save(Map<String, dynamic> value) async {
    if (widget.onSubmit == null) {
      _complete(value);
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
      _saveError = null;
    });
    try {
      await widget.onSubmit!(value);
      if (!mounted) return;
      setState(() => _submitting = false);
      _complete(value);
    } on HabitCheckinCancelled {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _pendingValue = null;
      });
    } on HabitKnownWriteBlock catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _pendingValue = null; // the write did not go through
        _saveError = error.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _pendingValue = Map<String, dynamic>.unmodifiable(value);
        _error = '保存结果未确认，输入已保留。可重试保存；关闭后请先核对明细，避免重复记录。';
      });
    }
  }

  Widget _label(String title) => Text(
        title,
        style: SlowlightTypography.fieldLabel(context),
      );
}
