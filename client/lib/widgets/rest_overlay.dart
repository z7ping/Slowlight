import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/reminder_service.dart';
import '../ui/fx.dart';

/// 全局休息遮罩 — 不依赖任何特定页面，通过 navigatorKey 挂载。
/// 内部监听 ReminderService，状态离开 rest 时自动关闭。
void showRestOverlay(BuildContext context) {
  final service = ReminderService();
  final isMicro = service.state == 'micro_rest';

  showGeneralDialog(
    context: context,
    barrierDismissible: false,
    barrierLabel: '',
    transitionDuration: Duration.zero,
    pageBuilder: (_, __, ___) {
      return RestOverlay(
        isMicroRest: isMicro,
        restSeconds: service.remainingSeconds,
        strict: service.isCurrentRestStrict,
        allowPostpone: service.isCurrentRestPostponeAllowed,
      );
    },
  );
}

class RestOverlay extends StatefulWidget {
  final bool isMicroRest;
  final int restSeconds;
  final bool strict;
  final bool allowPostpone;

  const RestOverlay({
    super.key,
    required this.isMicroRest,
    required this.restSeconds,
    required this.strict,
    required this.allowPostpone,
  });

  @override
  State<RestOverlay> createState() => _RestOverlayState();
}

class _RestOverlayState extends State<RestOverlay>
    with SingleTickerProviderStateMixin {
  bool _dismissed = false;
  bool _actionPending = false;
  late final AnimationController _breathController;

  // 休息遮罩是独立高保真场景，这些字号只属于该组件，不扩散为全局 Token。
  static const double _modeLabelFontSize = 11;
  static const double _timerFontSize = 38;
  static const double _tipFontSize = 14.5;
  static const double _breathLabelFontSize = 12;
  static const double _strictStatusFontSize = 11;

  static const List<String> _tips = [
    '站起来走走，活动一下筋骨',
    '看看远处，让眼睛休息一下',
    '喝杯水，补充水分',
    '做几个深呼吸，放松身心',
    '伸展手臂和肩膀',
    '闭目养神，放空大脑',
  ];

  late final String _tip;

  @override
  void initState() {
    super.initState();
    _tip = (List.of(_tips)..shuffle()).first;
    _breathController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 4),
    );
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // ReminderService owns the only countdown and completion decision.
    // A second widget timer could drift or end a rest while Windows sleeps.
    ReminderService().addListener(_onReminderChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      if (_breathController.isAnimating) {
        _breathController.stop();
      }
      _breathController.value = 0.5;
    } else if (!_breathController.isAnimating) {
      _breathController.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _breathController.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    ReminderService().removeListener(_onReminderChanged);
    super.dispose();
  }

  void _onReminderChanged() {
    if (_dismissed || !mounted) return;
    final service = ReminderService();
    if (service.state != 'micro_rest' && service.state != 'long_rest') {
      // Do not mark a rest as completed locally; follow the service state.
      _dismissed = true;
      Navigator.of(context).pop();
    } else {
      setState(() {});
    }
  }

  void _skipRest() {
    if (_dismissed || _actionPending) return;
    final service = ReminderService();
    if (service.isCurrentRestStrict ||
        (service.state != 'micro_rest' && service.state != 'long_rest')) {
      return;
    }
    setState(() => _actionPending = true);
    service.skipRest();
  }

  void _postponeRest() {
    if (_dismissed || _actionPending) return;
    final service = ReminderService();
    if (!service.isCurrentRestPostponeAllowed ||
        (service.state != 'micro_rest' && service.state != 'long_rest')) {
      return;
    }
    setState(() => _actionPending = true);
    service.postponeRest();
  }

  @override
  Widget build(BuildContext context) {
    final service = ReminderService();
    final active = service.state == 'micro_rest' ||
        service.state == 'long_rest';
    final remaining = active ? service.remainingSeconds : widget.restSeconds;
    final total = active ? service.totalSeconds : widget.restSeconds;
    final isMicro = active ? service.state == 'micro_rest' : widget.isMicroRest;
    final strict = active ? service.isCurrentRestStrict : widget.strict;
    final allowPostpone = active
        ? service.isCurrentRestPostponeAllowed
        : widget.allowPostpone;
    final m = remaining ~/ 60;
    final s = remaining % 60;
    final progress = total <= 0
        ? 0.0
        : (remaining / total).clamp(0.0, 1.0).toDouble();
    final modeLabel = isMicro ? 'MICRO BREAK' : 'LONG BREAK';

    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                SlowlightSemanticColor.restGradientStart,
                SlowlightSemanticColor.restGradientMiddle,
                SlowlightSemanticColor.restGradientEnd,
              ],
              stops: [0, .55, 1],
            ),
          ),
          child: SafeArea(
            child: Stack(
              children: [
                Positioned(
                  top: 14,
                  left: 18,
                  child: Text(
                    modeLabel,
                    style: const TextStyle(
                      color: Colors.white54,
                      fontSize: _modeLabelFontSize,
                      fontWeight: FontWeight.w500,
                      letterSpacing: 3,
                    ),
                  ),
                ),
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AnimatedBuilder(
                          animation: _breathController,
                          builder: (context, child) {
                            final t = Curves.easeInOut
                                .transform(_breathController.value);
                            final haloSize = 204 + t * 24;
                            return Stack(
                              alignment: Alignment.center,
                              children: [
                                Container(
                                  key: const ValueKey('rest.breathing.halo'),
                                  width: haloSize,
                                  height: haloSize,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: SlowlightSemanticColor.amberDark
                                        .withValues(alpha: 0.06 + t * 0.07),
                                  ),
                                ),
                                child!,
                              ],
                            );
                          },
                          child: FxProgressRing(
                            value: progress,
                            size: 196,
                            strokeWidth: 5,
                            color: SlowlightSemanticColor.amberDark,
                            backgroundColor:
                                Colors.white.withValues(alpha: .12),
                            semanticsLabel:
                                isMicro ? '小憩剩余时间' : '长休息剩余时间',
                            semanticsValue: '$remaining 秒',
                            child: Container(
                              width: 162,
                              height: 162,
                              decoration: const BoxDecoration(
                                color: SlowlightSemanticColor.restTimerSurface,
                                shape: BoxShape.circle,
                              ),
                              child: Center(
                                child: Text(
                                  '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: _timerFontSize,
                                    fontWeight: FontWeight.w300,
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          '吸气 4 秒 · 呼气 4 秒',
                          key: const ValueKey('rest.breathing.guide'),
                          style: TextStyle(
                            color: SlowlightSemanticColor.amberDark
                                .withValues(alpha: 0.85),
                            fontSize: _breathLabelFontSize,
                            letterSpacing: 1.5,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _tip,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: _tipFontSize,
                            height: 1.5,
                          ),
                        ),
                        if (allowPostpone) ...[
                          const SizedBox(height: 14),
                          FxButton(
                            label: _actionPending ? '处理中…' : '延后 5 分钟',
                            variant: FxButtonVariant.ghost,
                            size: FxButtonSize.sm,
                            foregroundColor: Colors.white54,
                            onPressed: _actionPending ? null : _postponeRest,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                Positioned(
                  right: 18,
                  bottom: 14,
                  child: strict
                      ? const Text(
                          '严格模式 · 不可跳过',
                          style: TextStyle(
                            color: Colors.white38,
                            fontSize: _strictStatusFontSize,
                            height: 1.4,
                          ),
                        )
                      : FxButton(
                          label: _actionPending ? '处理中…' : '跳过',
                          variant: FxButtonVariant.ghost,
                          size: FxButtonSize.sm,
                          foregroundColor: Colors.white38,
                          onPressed: _actionPending ? null : _skipRest,
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
