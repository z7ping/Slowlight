import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/daily_knowledge.dart';
import '../../models/record_draft.dart';
import '../../repositories/daily_knowledge_repository.dart';
import '../../services/data_mode_manager.dart';
import '../../services/data_change_events.dart';
import '../../ui/fx.dart';
import '../local_record_import_dialog.dart';
import '../record_markdown_body.dart';

/// A Today feature, not a new shared visual component. Flutter owns the
/// horizontal gesture arena and tween; all surfaces/actions use existing Fx.
class DailyKnowledgeSection extends StatefulWidget {
  const DailyKnowledgeSection({super.key, required this.mobile,
    required this.refreshTick, this.openRepository});
  final bool mobile;
  final int refreshTick;
  final Future<DailyKnowledgeRepository> Function()? openRepository;

  @override
  State<DailyKnowledgeSection> createState() => DailyKnowledgeSectionState();
}

class DailyKnowledgeSectionState extends State<DailyKnowledgeSection> {
  DailyKnowledgeRepository? _repo;
  List<DailyKnowledgeItem>? _items;
  String _day = recordDay(DateTime.now());
  String? _error, _feedback;
  bool _loading = true, _busy = false, _hasHistory = false, _libraryOpen = false;
  int _loadVersion = 0;
  bool _hasAlternative = false, _refreshRequested = false;
  StreamSubscription<DataChangeDomain>? _changes;
  DailyKnowledgeChange? _pending;
  bool _retryReady = false, _pendingUndo = false;
  ({DailyKnowledgeItem before, DailyKnowledgeItem after})? _last;
  double _offset = 0, _width = 280;
  Duration _motion = Duration.zero;
  int? _pointer;
  Offset? _start;
  Offset _travel = Offset.zero;

  DailyKnowledgeItem? get _current =>
      _items == null || _items!.isEmpty ? null : _items!.first;
  bool get _canChoose => !_busy && !_loading && !_libraryOpen && _pending == null && _error == null &&
      _current != null && _repo != null;

  @override
  void initState() {
    super.initState();
    DataModeManager().addListener(_modeChanged);
    _changes = DataChangeEvents().changes.listen((domain) {
      if (domain == DataChangeDomain.dailyKnowledge) _requestRefresh();
    });
    unawaited(_load());
  }
  @override
  void didUpdateWidget(covariant DailyKnowledgeSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.refreshTick != oldWidget.refreshTick) _requestRefresh();
  }
  @override
  void dispose() {
    DataModeManager().removeListener(_modeChanged);
    unawaited(_changes?.cancel());
    _loadVersion++;
    super.dispose();
  }
  void _modeChanged() {
    if (!mounted) return;
    _loadVersion++;
    setState(() {
      _repo = null; _items = null; _last = null; _pending = null; _hasHistory = false;
      _retryReady = false; _busy = false; _error = null; _feedback = null;
      _offset = 0; _motion = Duration.zero;
      _hasAlternative = false; _refreshRequested = false;
    });
    unawaited(_load());
  }

  void _requestRefresh() {
    if (!mounted) return;
    _refreshRequested = true;
    _drainRefresh();
  }

  void _drainRefresh() {
    if (!mounted || !_refreshRequested || _busy || _loading || _pending != null ||
        _libraryOpen || _pointer != null) return;
    _refreshRequested = false;
    unawaited(_load(keepCurrent: true));
  }

  Future<void> _load({bool keepCurrent = false, int? afterId, DailyKnowledgeItem? preferred}) async {
    if (_busy || _pending != null) return;
    final version = ++_loadVersion;
    final day = recordDay(DateTime.now());
    final current = _day == day && keepCurrent ? _current : null;
    _refreshRequested = false;
    setState(() {
      if (_day != day) {
        _items = null; _last = null; _feedback = null; _day = day; _hasHistory = false;
        _hasAlternative = false;
      }
      _loading = true; _error = null;
    });
    try {
      final repo = _repo ?? await (widget.openRepository ?? DailyKnowledgeRepository.open)();
      final queue = await repo.list(day);
      final history = queue.length < 2
          ? await repo.list(day, view: 'history') : const <DailyKnowledgeItem>[];
      var candidates = queue;
      if (queue.isEmpty) {
        candidates = afterId == null ? history : await repo.list(day, view: 'history', beforeId: afterId);
        if (candidates.isEmpty) candidates = history;
      }
      final selected = preferred ?? current;
      if (selected != null) {
        DailyKnowledgeItem? existing;
        for (final candidate in [...queue, ...history, ...candidates]) {
          if (candidate.id == selected.id) { existing = candidate; break; }
        }
        final match = existing ?? await repo.get(selected.id, day);
        candidates = [match, ...candidates.where((x) => x.id != match.id)];
      } else if (afterId != null && candidates.length > 1 && candidates.first.id == afterId) {
        candidates = [...candidates.skip(1), candidates.first];
      }
      final alternative = {...queue.map((x) => x.id), ...history.map((x) => x.id),
        ...candidates.map((x) => x.id)}.length > 1;
      await repo.verify();
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _repo = repo; _items = candidates; _loading = false;
        _hasHistory = candidates.isNotEmpty || history.isNotEmpty;
        _hasAlternative = alternative;
      });
    } catch (_) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _loading = false;
        _error = _items == null ? '每日一知暂时没有读到' : '刷新未确认 · 上次数据';
      });
    } finally {
      if (mounted && version == _loadVersion) _drainRefresh();
    }
  }

  Duration _duration(int ms) => MediaQuery.disableAnimationsOf(context)
      ? Duration.zero : Duration(milliseconds: ms);

  void _bounce() {
    if (!mounted) return;
    setState(() { _motion = _duration(180); _offset = 0; });
    _drainRefresh();
  }
  void _drag(DragUpdateDetails details) {
    if (!_canChoose) return;
    setState(() {
      _motion = Duration.zero;
      _offset = _travel.dx;
    });
  }
  void _end(DragEndDetails _) {
    if (!_canChoose) { _bounce(); return; }
    final dx = _travel.dx, dy = _travel.dy;
    if (dx.abs() >= math.min(96.0, _width * .28) && dx.abs() > dy.abs() * 1.4) {
      unawaited(_choose(dx > 0));
    } else {
      _bounce();
    }
  }
  Future<void> _choose(bool save) async {
    if (!_canChoose || (!save && !_hasAlternative)) { _bounce(); return; }
    final item = _current!;
    await _write(DailyKnowledgeChange(item, _day,
      saved: save ? true : item.saved, decision: save ? 'save' : 'skip'));
  }

  Future<void> _undo() async {
    final last = _last;
    if (last == null || _busy || _loading || _libraryOpen || _pending != null || _error != null) return;
    await _write(DailyKnowledgeChange(last.after, _day,
      saved: last.before.saved, read: last.before.read, decision: last.before.decision),
      undo: true);
  }

  Future<void> _write(DailyKnowledgeChange change, {bool undo = false}) async {
    final repo = _repo;
    if (repo == null || _busy) return;
    final version = ++_loadVersion;
    setState(() {
      _busy = true; _loading = false; _error = null; _feedback = null;
      _pending = null; _retryReady = false;
      // Keep the confirmed card visible until the repository confirms the write.
      _motion = _duration(180); _offset = _offset.clamp(-40.0, 40.0).toDouble();
    });
    try {
      final updated = await repo.change(change);
      if (!change.confirms(updated)) throw const KnowledgeUnconfirmed();
      if (!mounted || version != _loadVersion) return;
      await _accept(change, updated, undo: undo, version: version);
    } on KnowledgeConflict {
      if (!mounted || version != _loadVersion) return;
      setState(() { _busy = false; _last = null; _offset = 0; _feedback = '状态已变化，重新核对'; });
      await _load();
    } catch (_) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _busy = false; _pending = change; _pendingUndo = undo;
        _feedback = '操作结果未确认，先核对'; _retryReady = false; _offset = 0;
      });
    }
  }

  Future<void> _accept(DailyKnowledgeChange change, DailyKnowledgeItem updated,
      {required bool undo, required int version}) async {
    final motion = _duration(200);
    if (!undo && (_items?.length ?? 0) > 1 && _current?.id == updated.id) {
      setState(() {
        _motion = motion;
        _offset = (change.decision == 'save' ? 1 : -1) * _width * 1.4;
      });
      if (motion != Duration.zero) await Future<void>.delayed(motion);
    }
    if (!mounted || version != _loadVersion) return;
    setState(() {
      final rest = (_items ?? <DailyKnowledgeItem>[]).where((x) => x.id != updated.id);
      _items = [if (undo || rest.isEmpty) updated, ...rest];
      _last = undo ? null : (before: change.prior, after: updated);
      _feedback = undo ? '已撤销' : change.decision == 'save' ? '已收藏' : '已跳过';
      _busy = false; _pending = null; _retryReady = false;
      _motion = Duration.zero; _offset = 0;
    });
    await _load(afterId: undo ? null : updated.id, preferred: undo ? updated : null);
  }

  Future<void> _recover() async {
    final pending = _pending, repo = _repo;
    if (pending == null || repo == null || _busy) return;
    if (_retryReady) {
      await _write(pending, undo: _pendingUndo);
      return;
    }
    final version = ++_loadVersion;
    setState(() => _busy = true);
    try {
      final current = await repo.get(pending.prior.id, pending.day);
      if (!mounted || version != _loadVersion) return;
      if (pending.confirms(current)) {
        await _accept(pending, current, undo: _pendingUndo, version: version);
      } else if (current.revision == pending.prior.revision) {
        setState(() { _busy = false; _retryReady = true; _feedback = '已核对：操作未提交'; });
      } else {
        setState(() {
          _busy = false; _pending = null; _last = null;
          _feedback = '其他设备已修改状态，重新读取';
        });
        await _load();
      }
    } catch (_) {
      if (mounted && version == _loadVersion) {
        setState(() { _busy = false; _feedback = '仍未核对，请联网后重试'; });
      }
    }
  }

  Future<void> _openLibrary([DailyKnowledgeItem? item]) async {
    if (_busy || _pending != null || _libraryOpen) return;
    _libraryOpen = true;
    try {
      final repo = _repo ?? await (widget.openRepository ?? DailyKnowledgeRepository.open)();
      await repo.verify();
      if (!mounted) return;
      final day = _day;
      final key = GlobalKey<_KnowledgeLibraryState>();
      final body = _KnowledgeLibrary(key: key, repository: repo, day: day, initial: item, mobile: widget.mobile);
      if (widget.mobile) {
        await FxSheet.show<void>(context: context, showDragHandle: true,
          dismissible: false, draggable: false, showCloseButton: false,
          title: const Text('每日一知'),
          onDismissRequested: () async { await key.currentState?._requestClose(); },
          builder: (_) => body);
      } else {
        await FxDialog.raw<void>(context: context, barrierDismissible: false,
          builder: (_) => body);
      }
      if (mounted) await _load(keepCurrent: true);
    } catch (_) {
      if (mounted) FxNotice.warning(context, '知识记录暂时不可用，请重新加载');
    } finally {
      _libraryOpen = false;
      if (mounted) { setState(() {}); _drainRefresh(); }
    }
  }

  Widget _surface(Widget child, {EdgeInsetsGeometry? padding, Color? color}) => FxCard(
    expanded: true, color: color ?? fxSurface(context),
    border: Border.all(color: fxBorder(context)), borderRadius: SlowlightRadius.lg,
    padding: padding ?? const EdgeInsets.all(SlowlightSpacing.xl), child: child,
  );

  double _stageHeight(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return scale >= 1.9 ? 300 : scale >= 1.3 ? 240 : 194;
  }

  // The desktop module, including header, recovery and actions, owns the
  // stable geometry. A text-scale change may resize it; changing items may not.
  double _desktopHeight(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    if (_items != null && _items!.isEmpty && !_hasHistory && _error == null) {
      return scale >= 1.9 ? 300 : scale >= 1.3 ? 210 : 160;
    }
    return scale >= 1.9 ? 520 : scale >= 1.3 ? 380 : 280;
  }

  String _fitCategory(BuildContext context, String value, double width) {
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context), maxLines: 1,
    );
    final style = SlowlightTypography.componentChip(context);
    bool fits(String text) {
      painter.text = TextSpan(text: text, style: style);
      painter.layout(maxWidth: math.max(0.0, width - 18));
      return !painter.didExceedMaxLines;
    }
    try {
      if (fits(value)) return value;
      final runes = value.runes.toList(growable: false);
      var low = 0, high = runes.length;
      while (low < high) {
        final middle = (low + high + 1) ~/ 2;
        if (fits('${String.fromCharCodes(runes.take(middle))}…')) {
          low = middle;
        } else {
          high = middle - 1;
        }
      }
      return '${String.fromCharCodes(runes.take(low))}…';
    } finally {
      painter.dispose();
    }
  }

  Widget _desktopCard(DailyKnowledgeItem item) {
    final draft = item.draft;
    final read = _busy || _pending != null ? null : () => _openLibrary(item);
    final caption = SlowlightTypography.caption(context);
    return Stack(fit: StackFit.expand, children: [
      FxInkWell(
        onTap: read,
        mouseCursor: SystemMouseCursors.grab,
        borderRadius: BorderRadius.circular(SlowlightRadius.md),
        focusColor: activePalette.accent.withValues(alpha: .08),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: SlowlightPlatformDensity.iconButtonVisualSize),
            child: Padding(
              padding: EdgeInsets.only(right: SlowlightPlatformDensity.iconButtonVisualSize + SlowlightSpacing.xs),
              child: Text(draft.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: SlowlightTypography.cardTitle(context)),
            ),
          ),
          const SizedBox(height: SlowlightSpacing.xs),
          Row(children: [
            Flexible(child: LayoutBuilder(builder: (context, constraints) =>
              Semantics(label: draft.category, excludeSemantics: true,
                child: FxTooltip(message: draft.category, child: FxChip(
                  label: _fitCategory(context, draft.category, constraints.maxWidth),
                )),
              ),
            )),
            const SizedBox(width: SlowlightSpacing.md),
            Flexible(child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(LucideIcons.clock3, size: SlowlightIconSize.xs, color: caption.color),
              const SizedBox(width: SlowlightSpacing.xs),
              Flexible(child: Text('${draft.minutes} 分钟阅读', maxLines: 1,
                overflow: TextOverflow.ellipsis, style: caption)),
            ])),
          ]),
          const SizedBox(height: SlowlightSpacing.xs),
          Expanded(child: LayoutBuilder(builder: (context, constraints) {
            final style = SlowlightTypography.body(context);
            final strut = StrutStyle.fromTextStyle(style, forceStrutHeight: true);
            final metrics = TextPainter(text: TextSpan(text: '正文', style: style),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              strutStyle: strut)..layout();
            final lines = (constraints.maxHeight / metrics.preferredLineHeight).floor();
            metrics.dispose();
            if (lines < 1) return const SizedBox.shrink();
            return Align(alignment: Alignment.topLeft, child: Text(draft.summary,
              key: const ValueKey('knowledge.preview'),
              maxLines: lines, overflow: TextOverflow.ellipsis,
              strutStyle: strut, style: style));
          })),
        ]),
      ),
      Positioned(top: 0, right: 0, child: FxIconButton(
        key: const ValueKey('knowledge.save'), tooltip: '收藏',
        icon: LucideIcons.heart, onPressed: _canChoose ? () => _choose(true) : null,
      )),
    ]);
  }

  Widget _stage() {
    final item = _current;
    // Android keeps its original bordered stack; desktop has one outer FxCard.
    Widget frame(Widget child) => widget.mobile ? _surface(child) : child;
    final stage = LayoutBuilder(
      builder: (context, constraints) {
        _width = constraints.maxWidth;
        if (_loading && _items == null) {
          return frame(const FxSkeletonGroup(child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            crossAxisAlignment: CrossAxisAlignment.start, children: [
              FxSkeleton(width: 92), FxSkeleton(height: 16),
              FxSkeleton(), FxSkeleton(width: 108),
            ])));
        }
        if (item == null) {
          return frame(Center(child: Column(mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error ?? (_items == null ? '每日一知暂时没有读到' : '暂无知识内容'),
                textAlign: TextAlign.center, style: SlowlightTypography.cardTitle(context)),
              const SizedBox(height: SlowlightSpacing.md),
              Text(_error != null ? '可重新读取' : '新内容到达后会在这里展示；历史与收藏可继续阅读。',
                textAlign: TextAlign.center, style: SlowlightTypography.secondary(context)),
              if (_error != null) FxButton(label: '重新加载', variant: FxButtonVariant.outline,
                size: FxButtonSize.sm, onPressed: _loading ? null : _load),
            ])));
        }
        final draft = item.draft;
        final card = !widget.mobile ? _desktopCard(item) : _surface(
          SizedBox(height: _stageHeight(context) - 12 - (widget.mobile ? 24 : 20) - 2,
          child: FxInkWell(
            onTap: _busy || _pending != null ? null : () => _openLibrary(item),
            mouseCursor: SystemMouseCursors.grab,
            borderRadius: BorderRadius.circular(SlowlightRadius.lg),
            focusColor: activePalette.accent.withValues(alpha: .08),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                Row(children: [
                  Expanded(child: Text('${draft.category} · ${draft.minutes} 分钟',
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: SlowlightTypography.caption(context))),
                  const SizedBox(width: SlowlightSpacing.xs),
                  Text(draft.publishDay == _day ? '今天' : draft.publishDay.substring(5),
                    style: SlowlightTypography.caption(context)),
                ]),
                Flexible(child: Text(draft.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: SlowlightTypography.cardTitle(context))),
                Flexible(child: Text(draft.summary, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: SlowlightTypography.secondary(context))),
                Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Flexible(child: Text('阅读全文', style: SlowlightTypography.caption(context))),
                  const Icon(LucideIcons.chevronRight, size: SlowlightIconSize.sm),
                ]),
              ]),
          )),
          padding: EdgeInsets.symmetric(horizontal: widget.mobile ? 14 : 12,
            vertical: widget.mobile ? 12 : 10),
        );
        final next = _hasAlternative;
        return ClipRect(child: Stack(fit: StackFit.expand, children: [
          if (widget.mobile && next) ...[
            Positioned(top: 12, left: 12, right: 12, bottom: 0,
              child: _surface(const SizedBox.shrink(), color: fxSubtleSurface(context),
                padding: EdgeInsets.zero)),
            Positioned(top: 6, left: 6, right: 6, bottom: 6,
              child: _surface(const SizedBox.shrink(), padding: EdgeInsets.zero)),
          ],
          Positioned(top: 0, left: widget.mobile ? 2 : 0,
            right: widget.mobile ? 2 : 0, bottom: widget.mobile ? 12 : 0,
            child: Listener(
              onPointerDown: (e) {
                if (_pointer != null) return;
                _pointer = e.pointer; _start = e.position; _travel = Offset.zero;
              },
              onPointerMove: (e) {
                if (e.pointer == _pointer && _start != null) _travel = e.position - _start!;
              },
              onPointerUp: (e) {
                if (e.pointer == _pointer) {
                  _pointer = null; _start = null;
                  scheduleMicrotask(_drainRefresh);
                }
              },
              onPointerCancel: (e) {
                if (e.pointer == _pointer) { _pointer = null; _start = null; _bounce(); }
              },
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragUpdate: _canChoose ? _drag : null,
                onHorizontalDragEnd: _canChoose ? _end : null,
                onHorizontalDragCancel: _canChoose ? _bounce : null,
                child: TweenAnimationBuilder<double>(
                  key: ValueKey(item.id), tween: Tween<double>(begin: 0, end: _offset),
                  duration: _motion, curve: Curves.easeOut,
                  builder: (context, value, child) {
                    final reduced = MediaQuery.disableAnimationsOf(context);
                    return Transform.translate(offset: Offset(reduced ? 0 : value, 0),
                      child: Transform.rotate(angle: reduced ? 0 : (value * .0012).clamp(-.38, .38).toDouble(),
                        child: Stack(fit: StackFit.expand, children: [
                          child!,
                          if (value.abs() > 24 && !_busy)
                            Positioned(top: 34, right: 12, child: FxChip(
                              label: value > 0 ? '收藏' : '跳过')),
                        ])));
                  },
                  child: card,
                ),
              ),
            ),
          ),
        ]));
      },
    );
    return widget.mobile ? SizedBox(height: _stageHeight(context), child: stage) : stage;
  }

  @override
  Widget build(BuildContext context) {
    final actions = <Widget>[
      if (_current != null) FxButton(key: const ValueKey('knowledge.skip'), label: '跳过', icon: LucideIcons.x,
        variant: FxButtonVariant.ghost, size: FxButtonSize.sm, onPressed: _canChoose && _hasAlternative ? () => _choose(false) : null),
      if (_current != null) FxButton(key: const ValueKey('knowledge.save'), label: '收藏',
        icon: widget.mobile ? LucideIcons.bookOpen : LucideIcons.heart,
        variant: FxButtonVariant.ghost, size: FxButtonSize.sm, onPressed: _canChoose ? () => _choose(true) : null),
    ];
    final status = Wrap(crossAxisAlignment: WrapCrossAlignment.center,
      spacing: SlowlightSpacing.xs, children: [
        if (_error != null || _feedback != null || _busy)
          Text(_busy ? '正在核对…' : _error ?? _feedback!,
            style: SlowlightTypography.caption(context)),
        if (_pending != null)
          FxButton(label: _retryReady ? '重试' : '核对结果', size: FxButtonSize.sm,
            variant: FxButtonVariant.outline, onPressed: _busy ? null : _recover)
        else if (_error != null && _current != null)
          FxButton(label: '重新加载', size: FxButtonSize.sm,
            variant: FxButtonVariant.ghost, onPressed: _loading ? null : _load)
        else if (_last != null)
          FxButton(label: '撤销', size: FxButtonSize.sm, variant: FxButtonVariant.ghost,
            onPressed: _busy || _error != null ? null : _undo),
      ]);
    final header = FxSectionHeader(title: '每日一知',
      titleStyle: widget.mobile ? SlowlightTypography.body(context).copyWith(fontWeight: FontWeight.w600) : null,
      trailingWidget: FxButton(label: '历史与收藏', variant: FxButtonVariant.ghost,
        size: FxButtonSize.sm, onPressed: _busy || _pending != null ? null : () => _openLibrary()));
    final item = _current;
    final content = widget.mobile
      ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          header,
          const SizedBox(height: SlowlightSpacing.md),
          _stage(),
          Center(child: Wrap(spacing: SlowlightSpacing.xl, children: actions)),
          ConstrainedBox(constraints: const BoxConstraints(minHeight: 44), child: status),
        ])
      : SizedBox(height: _desktopHeight(context), child: _surface(
          SizedBox(height: _desktopHeight(context) - 2 * SlowlightSpacing.xxxl - 2,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              header,
              const SizedBox(height: SlowlightSpacing.xs),
              Expanded(child: _stage()),
              if (item != null || _pending != null || _last != null || _busy) status,
              if (item != null)
                OverflowBar(alignment: MainAxisAlignment.spaceBetween,
                  overflowAlignment: OverflowBarAlignment.end, children: [
                    FxButton(label: '阅读全文', variant: FxButtonVariant.link,
                      size: FxButtonSize.sm, onPressed: _busy || _pending != null
                        ? null : () => _openLibrary(item)),
                    FxButton(key: const ValueKey('knowledge.skip'), label: '换一篇',
                      variant: FxButtonVariant.ghost, size: FxButtonSize.sm,
                      onPressed: _canChoose && _hasAlternative ? () => _choose(false) : null),
                  ]),
            ])),
          padding: const EdgeInsets.all(SlowlightSpacing.xxxl)));
    return KeyedSubtree(key: const ValueKey('today.section.knowledge'), child: content);
  }
}

/// The same read-only library/detail route on both platforms. History uses
/// bounded keyset pages; content is rendered with the existing safe Markdown.
class _KnowledgeLibrary extends StatefulWidget {
  const _KnowledgeLibrary({super.key, required this.repository, required this.day,
    required this.initial, required this.mobile});
  final DailyKnowledgeRepository repository;
  final String day;
  final DailyKnowledgeItem? initial;
  final bool mobile;
  @override
  State<_KnowledgeLibrary> createState() => _KnowledgeLibraryState();
}

class _KnowledgeLibraryState extends State<_KnowledgeLibrary> {
  List<DailyKnowledgeItem> _rows = [];
  DailyKnowledgeItem? _item;
  String _view = 'history';
  bool _loading = false, _more = false, _busy = false, _fresh = false, _invalid = false;
  String? _error;
  int _version = 0;
  DailyKnowledgeChange? _pending;

  @override
  void initState() {
    super.initState();
    DataModeManager().addListener(_invalidate);
    if (widget.initial == null) unawaited(_load());
    else unawaited(_readItem(widget.initial!.id));
  }
  @override
  void dispose() { DataModeManager().removeListener(_invalidate); _version++; super.dispose(); }

  void _invalidate() {
    if (!mounted) return;
    _version++;
    setState(() { _invalid = true; _item = null; _rows = []; _pending = null; _loading = false; _busy = false; _fresh = false; _more = false; _error = '数据模式已变化，请关闭后重新打开'; });
  }

  Future<void> _load({bool append = false}) async {
    if (_busy || _invalid) return;
    final version = ++_version, view = _view;
    final cursor = append && _rows.isNotEmpty ? _rows.last.id : null;
    setState(() { _loading = true; _error = null; });
    try {
      final rows = await widget.repository.list(widget.day, view: view, beforeId: cursor);
      if (!mounted || version != _version) return;
      setState(() { _rows = [if (append) ..._rows, ...rows]; _more = rows.length == 20; _loading = false; });
    } catch (_) {
      if (mounted && version == _version) setState(() { _error = '历史读取未确认'; _loading = false; });
    }
  }
  Future<void> _readItem(int id) async {
    if (_invalid) return;
    final version = ++_version;
    setState(() { _loading = true; _error = null; _fresh = false; });
    try {
      final row = await widget.repository.get(id, widget.day);
      if (!mounted || version != _version) return;
      final pending = _pending;
      setState(() {
        _item = row; _loading = false; _pending = null; _fresh = true;
        if (pending != null && !pending.confirms(row) && row.revision == pending.prior.revision) {
          _error = '已核对：操作未提交，可重新操作';
        } else if (pending != null && !pending.confirms(row)) {
          _error = '状态已变化，已读取当前结果';
        }
      });
    } catch (_) {
      if (mounted && version == _version) setState(() {
        _error = '知识状态未确认，请重新读取'; _loading = false;
      });
    }
  }
  Future<void> _change({bool? saved, bool? read}) async {
    final item = _item;
    if (item == null || _busy || _loading || _pending != null || !_fresh || _invalid) return;
    final change = DailyKnowledgeChange(item, widget.day, saved: saved, read: read);
    setState(() { _busy = true; _error = null; });
    try {
      final updated = await widget.repository.change(change);
      if (!change.confirms(updated)) throw const KnowledgeUnconfirmed();
      if (mounted && !_invalid) setState(() { _item = updated; _busy = false; });
    } catch (_) {
      if (mounted && !_invalid) setState(() {
        _busy = false; _pending = change; _error = '结果未确认，请先核对';
      });
    }
  }
  Future<void> _import() async {
    if (_busy || _loading || _invalid || !widget.repository.isLocal) return;
    setState(() { _busy = true; _error = null; });
    bool refresh = false;
    try {
      final file = await openFile(acceptedTypeGroups: const [
        XTypeGroup(label: 'JSON', extensions: ['json'], mimeTypes: ['application/json'],
          uniformTypeIdentifiers: ['public.json']),
      ]);
      if (file == null || !mounted) return;
      final draft = DailyKnowledgeDraft.parse(jsonDecode(utf8.decode(await readRecordImportFile(file))));
      if (!mounted) return;
      final accepted = await FxDialog.confirm(context: context, title: '导入知识卡片？',
        content: '${draft.title}\n${draft.source} · ${draft.publishDay}', confirmText: '导入');
      if (accepted != true || !mounted) return;
      await widget.repository.ingest(draft);
      if (!mounted) return;
      refresh = true;
      FxNotice.success(context, '知识卡片已导入');
    } on KnowledgeConflict {
      if (mounted) setState(() => _error = '相同来源和外部 ID 已存在不同内容，未覆盖');
    } catch (_) {
      if (mounted) setState(() => _error = '导入未确认，请核对 JSON 格式与知识记录');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (refresh) await _load();
      }
    }
  }
  void _history() {
    setState(() { _item = null; _pending = null; _rows = []; _error = null; });
    unawaited(_load());
  }
  Future<void> _openSource(String url) async {
    if (!RecordMarkdownBody.canOpenLink(url)) return;
    try {
      if (!await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication) && mounted) {
        FxNotice.warning(context, '无法打开来源链接');
      }
    } catch (_) { if (mounted) FxNotice.warning(context, '无法打开来源链接'); }
  }
  Widget _detail(DailyKnowledgeItem item) {
    final draft = item.draft;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(draft.title, style: SlowlightTypography.sectionTitle(context)),
      const SizedBox(height: SlowlightSpacing.md),
      Text('${draft.category} · ${draft.publishDay} · ${draft.minutes} 分钟',
        style: SlowlightTypography.secondary(context)),
      const SizedBox(height: SlowlightSpacing.xl),
      RecordMarkdownBody(data: draft.body),
      const SizedBox(height: SlowlightSpacing.xl),
      Text('来源：${draft.source}', style: SlowlightTypography.secondary(context)),
      if (draft.sourceUrl.isNotEmpty)
        FxButton(label: '打开来源链接', variant: FxButtonVariant.ghost,
          onPressed: () => _openSource(draft.sourceUrl)),
    ]);
  }

  Widget _historyRows() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    for (final row in _rows) ...[
      FxInkWell(onTap: _busy ? null : () {
        setState(() => _item = row); unawaited(_readItem(row.id));
      }, child: Padding(padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xl),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(row.draft.title, style: SlowlightTypography.body(context)),
          const SizedBox(height: SlowlightSpacing.xs),
          Text('${row.draft.publishDay} · ${row.draft.category}${row.saved ? ' · 已收藏' : ''}${row.read ? ' · 已读' : ''}',
            style: SlowlightTypography.caption(context)),
        ]))),
      if (row != _rows.last) const FxSeparator.horizontal(height: 1),
    ],
    if (_rows.isEmpty && !_loading && _error == null)
      Padding(padding: const EdgeInsets.all(SlowlightSpacing.xxxl),
        child: Text(_view == 'saved' ? '暂无收藏' : '暂无知识内容', style: SlowlightTypography.secondary(context))),
    if (_more && !_loading) FxButton(label: '加载更多', variant: FxButtonVariant.ghost,
      onPressed: () => _load(append: true)),
  ]);

  bool _closing = false;

  Future<void> _requestClose() async {
    if (_busy || _closing || !mounted) return;
    _closing = true;
    try {
      if (_pending != null) {
        final leave = await FxDialog.confirm(context: context,
          title: '知识状态尚未核对',
          content: '关闭不代表操作已撤销。重新打开此条知识，先核对状态再操作。',
          confirmText: '关闭', cancelText: '继续核对');
        if (leave != true || !mounted) return;
      }
      if (!_busy) FxDialog.finish<void>(context);
    } finally { _closing = false; }
  }

  @override
  Widget build(BuildContext context) {
    final item = _item;
    final locked = _busy || _loading || _pending != null || _invalid || (item != null && !_fresh);
    final body = Column(mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (item == null)
            FxActionBar(actions: [
              for (final entry in const [('history','历史'),('saved','收藏')])
                FxButton(label: entry.$2, size: FxButtonSize.sm,
                  variant: _view == entry.$1 ? FxButtonVariant.secondary : FxButtonVariant.ghost,
                  onPressed: _busy || _invalid ? null : () {
                    if (_view == entry.$1) return;
                    setState(() { _view = entry.$1; _rows = []; }); unawaited(_load());
                  }),
              if (widget.repository.isLocal)
                FxButton(label: '导入 JSON', size: FxButtonSize.sm, variant: FxButtonVariant.outline,
                  onPressed: locked ? null : _import),
            ]),
          if (_error != null)
            FxActionBar(leading: Text(_error!, style: SlowlightTypography.secondary(context)), actions: [
              FxButton(label: item != null ? '核对状态' : '重新读取',
                variant: FxButtonVariant.outline, size: FxButtonSize.sm,
                onPressed: _busy || _loading || _invalid ? null : () async {
                  if (item != null) await _readItem(item.id); else await _load();
                }),
            ]),
          if (_loading) const Center(child: FxSpinner()),
          if (item == null) _historyRows() else _detail(item),
        ]);
    final actions = FxDialogActions(
            leading: item == null ? null : FxButton(label: '返回历史', variant: FxButtonVariant.ghost,
              onPressed: _busy || _pending != null ? null : _history),
            actions: [
              FxButton(label: '关闭', variant: FxButtonVariant.outline,
                onPressed: _busy ? null : () => FxDialog.requestDismiss(context, onDismissRequested: _requestClose)),
              if (item != null) ...[
                FxButton(label: item.saved ? '取消收藏' : '收藏', variant: FxButtonVariant.ghost,
                  onPressed: locked ? null : () => _change(saved: !item.saved)),
                if (!item.read) FxButton(label: '标记已读', onPressed: locked ? null : () => _change(read: true)),
              ],
            ]);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) FxDialog.requestDismiss(context, fromBack: true,
          onDismissRequested: _requestClose);
      },
      child: widget.mobile
        ? ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .72),
            child: Column(mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Flexible(child: SingleChildScrollView(primary: false, child: body)),
                const SizedBox(height: SlowlightSpacing.md), actions,
              ]))
        : FxDialog.surface(context, title: '每日一知',
            closeEnabled: !_busy, child: body, footerBuilder: (_) => actions),
    );
  }
}
