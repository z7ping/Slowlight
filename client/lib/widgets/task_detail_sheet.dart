import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/tag.dart';
import '../models/task.dart';
import '../models/todo_list.dart';
import '../repositories/observation_tag_repository.dart';
import '../repositories/tag_repository.dart';
import '../services/data_service.dart';
import '../services/data_mode_manager.dart';
import '../services/auth_service.dart';
import '../screens/pomodoro_screen.dart';
import '../repositories/task_repository.dart';
import '../services/api/task_api.dart';
import '../theme/app_theme.dart';
import '../ui/fx.dart';
import 'tag_picker.dart';
import 'task_schedule_fields.dart';

/// 任务编辑：桌面内嵌非模态面板或居中 Dialog，移动端 Sheet。
class TaskDetailSheet extends StatefulWidget {
  final Task task;
  final bool isCreating;
  /// Only edits the initial draft. The stored task is unchanged until Save.
  final String? initialPriority;
  /// Draft-only date/time proposed by calendar drag; never writes on open.
  final DateTime? initialDueDate;
  final TimeOfDay? initialDueTime;
  final List<TodoList> lists;
  final VoidCallback onChanged;
  final VoidCallback? onClose;
  final bool sidePanel;
  final bool modalEditor;
  /// The source task has changed/disappeared while its local draft is open.
  /// Keep the editor readable but block stale writes.
  final bool writeBlocked;
  final ObservationTagRepository? tagsRepository;
  final TagRepository? taskTagsRepository;
  final TaskRepository? hierarchyRepository;
  final ({int generation, int? account})? creationScope;
  final String? parentTitle;
  // A nested editor returns via onClose, but X may close the whole modal.
  final Future<void> Function()? onCloseWhole;

  const TaskDetailSheet({
    super.key,
    required this.task,
    this.isCreating = false,
    this.initialPriority,
    this.initialDueDate,
    this.initialDueTime,
    required this.lists,
    required this.onChanged,
    this.onClose,
    this.sidePanel = false,
    this.modalEditor = false,
    this.writeBlocked = false,
    this.tagsRepository,
    this.taskTagsRepository,
    this.hierarchyRepository,
    this.creationScope,
    this.parentTitle,
    this.onCloseWhole,
  });

  static Future<void> show(
    BuildContext context, {
    required Task task,
    required List<TodoList> lists,
    required VoidCallback onChanged,
    bool isCreating = false,
    String? initialPriority,
    DateTime? initialDueDate,
    TimeOfDay? initialDueTime,
    TagRepository? taskTagsRepository,
    ({int generation, int? account})? creationScope,
  }) async {
    final scope = isCreating ? (creationScope ?? await _captureCreationScope()) : null;
    if (!context.mounted) return;
    // Different tool routes may not have loaded lists yet. Resolve their
    // canonical list options before opening an editor, never treat an empty
    // source as a safe fallback to a guessed list ID.
    late final List<TodoList> availableLists;
    try {
      availableLists = lists.isEmpty ? await DataService().getLists() : lists;
    } catch (_) {
      if (context.mounted) {
        FxNotice.showContent(
          context, const Text('清单读取失败，请重新打开任务详情'),
        );
      }
      return;
    }
    if (!context.mounted) return;
    if (availableLists.isEmpty) {
      FxNotice.showContent(
        context, const Text('清单暂不可用，请先创建或加载清单'),
      );
      return;
    }
    final desktop = !SlowlightPlatformDensity.usesMobileTouchTargets;
    if (desktop) {
      final editorKey = GlobalKey<TaskDetailSheetState>();
      var allowRoutePop = false;
      return FxDialog.raw<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => StatefulBuilder(
          builder: (routeContext, setRouteState) {
            void closeRoute() {
              if (allowRoutePop) return;
              setRouteState(() => allowRoutePop = true);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (routeContext.mounted && !FxDialog.finish<void>(routeContext)) {
                  setRouteState(() => allowRoutePop = false);
                }
              });
            }

            return PopScope(
              canPop: allowRoutePop,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop && !allowRoutePop) {
                  FxDialog.requestDismiss(routeContext, fromBack: true,
                    onDismissRequested: () async {
                      await editorKey.currentState?._requestDesktopClose();
                    });
                }
              },
              child: FxDialog.surface(
                routeContext,
                variant: isCreating ? FxDialogVariant.quick : FxDialogVariant.fullTask,
                bodyOwnsLayout: true,
                showCloseButton: false,
                child: TaskDetailSheet(
                  key: editorKey,
                  task: task,
                  isCreating: isCreating,
                  initialPriority: initialPriority,
                  initialDueDate: initialDueDate,
                  initialDueTime: initialDueTime,
                  lists: availableLists,
                  onChanged: onChanged,
                  taskTagsRepository: taskTagsRepository,
                  creationScope: scope,
                  onClose: closeRoute,
                  sidePanel: true,
                  modalEditor: true,
                ),
              ),
            );
          },
        ),
      );
    }

    final editorKey = GlobalKey<TaskDetailSheetState>();
    return FxSheet.show<void>(
      context: context,
      isScrollControlled: true,
      // OS IME already animates its insets. Don't animate the whole sheet a
      // second time while the autofocus keyboard and sheet are entering.
      animateKeyboardInsets: false,
      showDragHandle: true,
      showCloseButton: false,
      draggable: false,
      isDismissible: false,
      onDismissRequested: () async {
        final editor = editorKey.currentState;
        if (editor != null) await editor._requestMobileClose();
      },
      padding: EdgeInsets.zero,
      backgroundColor: fxSurface(context),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(SlowlightRadius.xl),
        ),
      ),
      // FxSheet owns the surface and keyboard avoidance; avoid an additional
      // clipping/decoration layer in the animated route.
      builder: (sheetContext) => Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1,
        child: ConstrainedBox(
          // The editor wraps its content until this viewport limit, then
          // scrolls its body while keeping the footer reachable.
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(sheetContext).width,
            maxHeight: MediaQuery.sizeOf(sheetContext).height * .88,
          ),
          child: TaskDetailSheet(
            key: editorKey,
            task: task,
            isCreating: isCreating,
            initialPriority: initialPriority,
            initialDueDate: initialDueDate,
            initialDueTime: initialDueTime,
            lists: availableLists,
            onChanged: onChanged,
            taskTagsRepository: taskTagsRepository,
            creationScope: scope,
          ),
        ),
      ),
    );
  }

  static Future<({int generation, int? account})> _captureCreationScope() async {
    final mode = DataModeManager();
    final generation = mode.generation;
    final account = mode.isCloud ? await AuthService.captureCloudAccountId() : null;
    return (generation: generation, account: account);
  }

  /// Task creation uses the same draft editor as editing on each platform.
  /// The draft has no persisted identity; only _save may create it.
  static Future<void> showCreate(
    BuildContext context, {
    List<TodoList>? lists,
    required VoidCallback onChanged,
    int? selectedListId,
    DateTime? initialDueDate,
    TimeOfDay? initialDueTime,
    bool defaultDueToday = true,
    String initialTitle = '',
    String initialPriority = 'none',
    int? systemTagId,
    TagRepository? taskTagsRepository,
  }) async {
    final scope = await _captureCreationScope();
    if (!context.mounted) return;
    List<TodoList> available;
    try {
      available = lists == null || lists.isEmpty
          ? await DataService().getLists()
          : lists;
    } catch (_) {
      if (context.mounted) {
        FxNotice.showContent(context, const Text('清单读取失败，请稍后重试'));
      }
      return;
    }
    if (!context.mounted) return;
    if (available.isEmpty) {
      FxNotice.showContent(context, const Text('请先创建一个清单'));
      return;
    }

    final inboxes = available.where((list) => list.isInbox);
    final preferred = inboxes.isNotEmpty ? inboxes.first : available.first;
    final selected = [
      for (final list in available)
        if (list.id == selectedListId) list,
    ];
    if (selectedListId != null && selected.isEmpty) {
      FxNotice.showContent(context,
          const Text('目标清单暂不可用，请刷新后重新创建任务'));
      return;
    }
    final initialList = selected.isNotEmpty ? selected.first : preferred;
    final now = DateTime.now();
    final draft = Task(
      id: 0,
      listId: initialList.id,
      title: initialTitle,
      priority: initialPriority,
      dueDate: initialDueDate ??
          (defaultDueToday ? DateTime(now.year, now.month, now.day) : null),
      dueTime: initialDueTime == null
          ? null
          : '${initialDueTime.hour.toString().padLeft(2, '0')}:${initialDueTime.minute.toString().padLeft(2, '0')}',
      systemTagId: systemTagId,
      isCompleted: false,
      createdAt: now,
    );
    await show(
      context,
      task: draft,
      lists: available,
      onChanged: onChanged,
      isCreating: true,
      taskTagsRepository: taskTagsRepository,
      creationScope: scope,
    );
  }

  @override
  State<TaskDetailSheet> createState() => TaskDetailSheetState();
}

class TaskDetailSheetState extends State<TaskDetailSheet> {
  late final TextEditingController _title;
  late final TextEditingController _description;
  late int? _listId;
  late String _priority;
  late DateTime? _dueDate;
  late TimeOfDay? _dueTime;
  late String _repeatType;
  late int _repeatInterval;
  late Set<int> _weekdays;
  late DateTime? _reminderAt;
  late int _reminderAdvanceMinutes;
  late bool _mobileReminderCustom;
  late List<Tag> _selectedTags;
  bool _saving = false;
  bool _mobileDirty = false;
  // Rebuild mobile chrome only when the draft/save eligibility changes.
  // Text editing itself is handled by ShadInput's controller.
  bool _mobileTitleNonEmpty = false;
  late final String _initialMobileSnapshot;
  bool _writeResultUnknown = false;
  bool _mobileExpanded = false;
  bool _allowMobilePop = false;
  bool _desktopClosePending = false;
  bool _mobileClosePending = false;
  final _childTitle = TextEditingController();
  final _childFocus = FocusNode();
  final _draftChildren = <TextEditingController>[];
  final _createdChildren = <Task>[];
  bool _draftChildOpen = false;
  Task? _createdParent;
  bool _creationPending = false;
  bool _creationBlocked = false;
  String? _creationStatus;
  late final Future<({int generation, int? account})> _creationScope;
  bool get _creationRowsLocked => _saving || _writeResultUnknown ||
      _creationBlocked || widget.writeBlocked;
  bool get _creationLocked => _creationRowsLocked || _createdParent != null;
  bool get _hasDraftChildren => _draftChildren.isNotEmpty || _childTitle.text.trim().isNotEmpty;
  bool get _validDraftChildren => _draftChildren.every((c) => c.text.trim().isNotEmpty);
  bool get _canSaveCreation => !_saving && !_writeResultUnknown &&
      !_creationBlocked && !widget.writeBlocked && _mobileTitleNonEmpty && _validDraftChildren;
  final _formScroll = ScrollController();
  double _parentOffset = 0;
  bool _sortingChildren = false;
  TaskRepository get _hierarchyRepo =>
      widget.hierarchyRepository ?? DataService().taskRepository;
  List<Task>? _children;
  List<Task>? _parentChoices;
  bool _hierarchyBusy = false;
  bool _hierarchyFailed = false;
  bool _hierarchyPending = false;
  Task? _nestedTask;
  final _nestedKey = GlobalKey<TaskDetailSheetState>();
  bool get _hierarchyAvailable => !widget.isCreating && widget.task.hasHierarchyRelation;
  bool get _hierarchyWritable => !_saving && !_hierarchyBusy &&
      !_hierarchyPending && !_writeResultUnknown && !widget.writeBlocked;


  @override
  void initState() {
    super.initState();
    final task = widget.task;
    _creationScope = widget.creationScope != null
        ? Future.value(widget.creationScope!)
        : widget.isCreating
            ? TaskDetailSheet._captureCreationScope()
            : Future.value((generation: DataModeManager().generation, account: null));
    _title = TextEditingController(text: task.title);
    _mobileTitleNonEmpty = _title.text.trim().isNotEmpty;
    _description = TextEditingController(text: task.description ?? '');
    _listId = task.listId;
    _priority = task.priority;
    _dueDate = task.dueDate;
    _dueTime = _parseTime(task.dueTime);
    _repeatType = task.repeatType;
    _repeatInterval = task.repeatInterval;
    _weekdays =
        task.repeatDays.isEmpty
            ? <int>{}
            : task.repeatDays
                .split(',')
                .map(int.tryParse)
                .whereType<int>()
                .toSet();
    _reminderAt = task.reminderAt;
    _reminderAdvanceMinutes = task.reminderAdvanceMinutes;
    _mobileReminderCustom = _reminderAt != null &&
        _reminderAt != buildTaskReminderAt(
          dueDate: _dueDate,
          dueTime: _dueTime,
          advanceMinutes: _reminderAdvanceMinutes,
        );
    _selectedTags = List<Tag>.from(task.tags);
    _mobileDirty = false;
    _initialMobileSnapshot = _mobileFormSnapshot();
    // Moving a task is an unsaved edit, not an immediate data mutation.
    // Take the snapshot before applying the requested target quadrant.
    if (!widget.isCreating) {
      if (widget.initialPriority != null) {
        _priority = widget.initialPriority!;
      }
      if (widget.initialDueDate != null || widget.initialDueTime != null) {
        _dueDate = widget.initialDueDate ?? _dueDate;
        _dueTime = widget.initialDueTime ?? _dueTime;
        _mobileRecomputeRelativeReminder();
      }
      _mobileDirty = _mobileFormSnapshot() != _initialMobileSnapshot;
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    _childTitle.dispose();
    for (final child in _draftChildren) { child.dispose(); }
    _childFocus.dispose();
    _formScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final nested = _nestedTask;
    if (nested != null) {
      return TaskDetailSheet(
        key: _nestedKey, task: nested, lists: widget.lists,
        sidePanel: widget.sidePanel, modalEditor: widget.modalEditor,
        writeBlocked: widget.writeBlocked,
        taskTagsRepository: widget.taskTagsRepository,
        hierarchyRepository: widget.hierarchyRepository,
        parentTitle: widget.task.title,
        onCloseWhole: widget.modalEditor || !widget.sidePanel
            ? (widget.onCloseWhole ?? _requestWholeClose) : null,
        onChanged: widget.onChanged,
        onClose: () {
          setState(() => _nestedTask = null);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _formScroll.hasClients) {
              _formScroll.jumpTo(_parentOffset.clamp(0.0,
                  _formScroll.position.maxScrollExtent).toDouble());
            }
          });
          _loadChildren();
        },
      );
    }
    if (!widget.sidePanel) return _mobileEditor();
    return Column(
      mainAxisSize: widget.modalEditor ? MainAxisSize.min : MainAxisSize.max,
      children: [
        _header(),
        FxSeparator.horizontal(height: 1, color: fxDivider(context)),
        Flexible(
          fit: widget.modalEditor ? FlexFit.loose : FlexFit.tight,
          child: SingleChildScrollView(
            controller: _formScroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: widget.modalEditor
                ? const EdgeInsets.symmetric(horizontal: SlowlightSpacing.xxxl, vertical: SlowlightSpacing.xl)
                : const EdgeInsets.fromLTRB(20, 14, 20, 18),
            child: _form(),
          ),
        ),
        if (!widget.isCreating) ...[
          FxSeparator.horizontal(height: 1, color: fxDivider(context)),
          _footer(),
        ],
      ],
    );
  }


  String _mobileFormSnapshot() => [
        _title.text.trim(),
        _description.text.trim(),
        _mobileValueSnapshot(),
        if (widget.isCreating) jsonEncode([..._draftChildren.map((c) => c.text.trim()), _childTitle.text.trim()]),
      ].join('\u0000');

  /// Used by the workspace refresh to preserve an unsubmitted draft even if
  /// a remote refresh no longer contains its original task.
  bool get hasUncommittedWork => _saving || _writeResultUnknown ||
      _hierarchyBusy || _childTitle.text.trim().isNotEmpty ||
      (_nestedKey.currentState?.hasUncommittedWork ?? false) ||
      _mobileFormSnapshot() != _initialMobileSnapshot;

  /// Desktop side panels share the same full-field snapshot as the mobile editor.
  /// Do not let list selection discard a draft or interrupt an in-flight save.
  Future<bool> confirmLeaveSidePanel() async {
    if (_hierarchyBusy || _saving) return false;
    if (_nestedTask != null) {
      final child = _nestedKey.currentState;
      if (child == null || !await child.confirmLeaveSidePanel() || !mounted) {
        return false;
      }
    }
    // The hidden parent remains mounted and may still own a draft.
    // Closing the entire stack must protect it as well as its visible child.
    if (_hierarchyBusy || _saving) return false;
    if (_writeResultUnknown) {
      final leave = await FxDialog.confirm(
        context: context,
        title: '任务变更结果未确认',
        content: '请求可能已完成。关闭后请核对任务列表或详情，避免重复操作。',
        confirmText: '关闭并核对',
      );
      return mounted && leave == true;
    }
    if (_createdParent == null && _mobileFormSnapshot() == _initialMobileSnapshot &&
        _childTitle.text.trim().isEmpty &&
        !(widget.isCreating && _title.text.trim().isNotEmpty)) return true;
    final discard = await FxDialog.confirm(
      context: context,
      title: '放弃未保存的修改？',
      content: _createdParent != null ? '父任务已创建；关闭将丢弃剩余子任务草稿，不会撤销已创建任务。' : '切换任务或关闭详情后，当前未保存的修改将丢失。',
      confirmText: '放弃修改',
      destructive: true,
      draftDiscard: true,
    );
    return mounted && discard == true;
  }

  Future<void> _requestWholeClose() async {
    if (_desktopClosePending || _mobileClosePending || _allowMobilePop) return;
    _desktopClosePending = true;
    try {
      if (!await confirmLeaveSidePanel() || !mounted) return;
      _close();
    } finally {
      _desktopClosePending = false;
    }
  }

  Future<void> _requestDesktopClose() async {
    if (_nestedTask != null) {
      await _nestedKey.currentState?._requestDesktopClose();
      return;
    }
    if (_desktopClosePending) return;
    _desktopClosePending = true;
    try {
      if (!await confirmLeaveSidePanel() || !mounted) return;
      _close();
    } finally {
      _desktopClosePending = false;
    }
  }

  void _mobileChanged([String? _]) {
    final dirty = _mobileFormSnapshot() != _initialMobileSnapshot;
    final titleNonEmpty = _title.text.trim().isNotEmpty;
    if (dirty == _mobileDirty && titleNonEmpty == _mobileTitleNonEmpty) {
      return; // Avoid rebuilding the entire sheet on every keystroke.
    }
    setState(() {
      _mobileDirty = dirty;
      _mobileTitleNonEmpty = titleNonEmpty;
    });
  }

  Future<void> _changeCancellation() async {
    final task = widget.task;
    if (!_hierarchyWritable || widget.isCreating || task.isCompleted) return;
    if (hasUncommittedWork) {
      FxNotice.showContent(context, const Text('请先保存修改，再更改任务状态'));
      return;
    }
    setState(() => _saving = true);
    try {
      final updated = await DataService().taskRepository.setCancellation(task);
      widget.onChanged();
      if (!mounted) return;
      FxNotice.showContent(context, Text(updated.isCancelled ? '任务已取消' : '已恢复待办'));
      _close();
    } on TaskCancellationUnavailable {
      if (!mounted) return;
      setState(() => _saving = false);
      FxNotice.showContent(context, const Text('请联网刷新任务后再更改状态'));
    } catch (error) {
      if (!mounted) return;
      final rejected = error is TaskUpdateException && error.confirmedNotUpdated;
      setState(() {
        _saving = false;
        _writeResultUnknown = !rejected;
      });
      FxNotice.showContent(context, Text(rejected
          ? '状态更新未生效，请刷新任务后重试'
          : '任务状态结果未确认，请关闭并核对'));
    }
  }

  Future<void> _mobileToggleCompleted() async {
    if (_saving || _hierarchyBusy || _hierarchyPending || widget.writeBlocked ||
        _writeResultUnknown || widget.isCreating || widget.task.isCancelled) return;
    if (_mobileDirty || _childTitle.text.trim().isNotEmpty) {
      FxNotice.showContent(context, const Text('请先保存修改，再更改任务状态'));
      return;
    }
    setState(() => _saving = true);
    try {
      final task = widget.task;
      await DataService().setTaskCompletion(task.id, null,
          completed: !task.isCompleted, expectedCompleted: task.isCompleted,
          expectedCompletedAt: task.completedAt);
      widget.onChanged();
      if (mounted) _close();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _writeResultUnknown = true;
      });
      FxNotice.showContent(
        context,
        const Text('任务状态结果未确认，请关闭并核对，避免重复操作'),
      );
    }
  }

  Future<void> _requestMobileClose({bool backFromSystem = false}) async {
    if (_nestedTask != null) {
      await _nestedKey.currentState?._requestMobileClose(backFromSystem: backFromSystem);
      return;
    }
    if (_saving || _hierarchyBusy || _allowMobilePop || _mobileClosePending) return;
    // FxSheet already consumed MediaQuery's insets in the form subtree.
    if (backFromSystem && View.of(context).viewInsets.bottom > 0) {
      FocusManager.instance.primaryFocus?.unfocus();
      return;
    }
    _mobileClosePending = true;
    try {
      if (_mobileDirty || _writeResultUnknown || _createdParent != null || _childTitle.text.trim().isNotEmpty ||
          (widget.isCreating && _title.text.trim().isNotEmpty)) {
        final discard = await FxDialog.confirm(
          context: context,
          title: _writeResultUnknown
              ? '任务变更结果未确认'
              : widget.isCreating ? '放弃新建任务？' : '放弃未保存的修改？',
          content: _writeResultUnknown
              ? '请求可能已完成。请关闭后核对任务列表或详情，避免重复操作。'
              : _createdParent != null
                  ? '父任务已创建；关闭将丢弃剩余子任务草稿，不会撤销已创建任务。'
              : widget.isCreating
                  ? '尚未创建任务，关闭后将丢弃填写的内容。'
                  : '本次编辑尚未保存，关闭后不会写入任务。',
          confirmText: _writeResultUnknown ? '关闭并核对' : '放弃修改',
          destructive: true,
          draftDiscard: !_writeResultUnknown,
        );
        if (discard != true || !mounted) return;
      }
      _close();
    } finally {
      _mobileClosePending = false;
    }
  }

  Widget _mobileEditor() {
    return PopScope(
      canPop: _allowMobilePop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          FxDialog.requestDismiss(context, fromBack: true,
            onDismissRequested: () => _requestMobileClose(backFromSystem: true));
        }
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _header(),
          FxSeparator.horizontal(height: 1, color: fxDivider(context)),
          Flexible(
            fit: FlexFit.loose,
            child: SingleChildScrollView(
              controller: _formScroll,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(
                SlowlightSpacing.xl,
                SlowlightSpacing.md,
                SlowlightSpacing.xl,
                SlowlightSpacing.xl,
              ),
              child: _mobileMainForm(),
            ),
          ),
        ],
      ),
    );
  }

  // New tasks share one compact composer across the existing desktop/mobile shells.
  Widget _creationComposer() {
    final selected = widget.lists.where((list) => list.id == _listId);
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day).add(const Duration(days: 1));
    final due = _dueDate == null ? '不安排' : DateUtils.isSameDay(_dueDate, now)
        ? '今天' : DateUtils.isSameDay(_dueDate, tomorrow) ? '明天' : _dateLabel(_dueDate!);
    return FxCard(
      key: const ValueKey('task.detail.workspace'),
      padding: const EdgeInsets.symmetric(horizontal: SlowlightSpacing.md, vertical: SlowlightSpacing.xs),
      expanded: true, borderRadius: SlowlightRadius.lg, color: fxSurface(context),
      border: Border.all(color: Theme.of(context).colorScheme.primary),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        FxInput(key: const ValueKey('task.detail.title'), controller: _title,
          enabled: !_creationLocked, autofocus: true, plain: true, showPlainFocusUnderline: false,
          minLines: 1, maxLines: 6, maxLength: 180, keyboardType: TextInputType.multiline,
          textInputAction: TextInputAction.newline, onPressedOutside: (_) {},
          onChanged: _mobileChanged, style: SlowlightTypography.emphasizedInput(context),
          placeholder: '要做什么？'),
        FxInput(key: const ValueKey('task.detail.description'), controller: _description,
          enabled: !_creationLocked, plain: true, showPlainFocusUnderline: false,
          minLines: 1, maxLines: 4, keyboardType: TextInputType.multiline,
          textInputAction: TextInputAction.newline, onPressedOutside: (_) {},
          onChanged: _mobileChanged, style: SlowlightTypography.componentSecondary(context),
          placeholder: '添加描述…'),
        _creationChildren(),
        const SizedBox(height: SlowlightSpacing.xs),
        Wrap(key: const ValueKey('task.detail.quickbar'), spacing: SlowlightSpacing.xs,
          runSpacing: SlowlightSpacing.xs, crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _mobilePropertyRow('list', LucideIcons.folder, '清单', selected.isEmpty ? '未选择' : selected.first.name, quick: true),
            _mobilePropertyRow('due', LucideIcons.calendarDays, '日期', due, quick: true),
            _mobilePropertyRow('priority', LucideIcons.flag, '优先级', switch (_priority) {
              'urgent_important' => '重要 · 紧急', 'important' => '重要 · 不紧急',
              'urgent' => '不重要 · 紧急', _ => '不重要 · 不紧急',
            }, quick: true),
            _mobilePropertyRow('tags', LucideIcons.tag, '标签', _selectedTags.isEmpty ? '未设置' : _selectedTags.map((t) => t.name).join('、'), quick: true),
            _mobilePropertyRow('time', LucideIcons.clock3, '时间', _dueTime == null ? '未设置' : _timeLabel(_dueTime!), quick: true),
            _mobilePropertyRow('repeat', LucideIcons.repeat, '重复', taskRepeatSummary(_repeatType, _repeatInterval, _weekdays), quick: true),
            _mobilePropertyRow('reminder', LucideIcons.bell, '提醒', _mobileReminderLabel(), quick: true),
            if (widget.sidePanel)
              FxButton(key: const ValueKey('task.detail.primaryAction'), size: FxButtonSize.sm,
                label: _saving ? '添加中…' : _createdParent != null ? '继续添加剩余子任务' : '添加任务',
                onPressed: _canSaveCreation ? _save : null)
            else _mobileInlineAction(),
          ]),
        if (_creationStatus != null || _writeResultUnknown)
          Padding(padding: const EdgeInsets.only(top: SlowlightSpacing.xs),
            child: Text(_creationStatus ?? '任务变更结果未确认，请先核对',
              key: const ValueKey('task.detail.status'), style: SlowlightTypography.caption(context))),
      ]),
    );
  }

  void _draftChanged() => _mobileDirty = _mobileFormSnapshot() != _initialMobileSnapshot;

  void _commitDraftChild() {
    if (_creationLocked || _repeatType != 'none') return;
    final value = _childTitle.text.trim();
    if (value.isEmpty || (_childTitle.value.composing.isValid && !_childTitle.value.composing.isCollapsed)) return;
    setState(() {
      _draftChildren.add(TextEditingController(text: value));
      _childTitle.clear();
      _draftChanged();
    });
    _childFocus.requestFocus();
  }

  void _moveDraftChild(int from, int to) {
    if (_creationRowsLocked || from < _createdChildren.length ||
        to < _createdChildren.length || from >= _draftChildren.length ||
        to >= _draftChildren.length) return;
    setState(() { _draftChildren.insert(to, _draftChildren.removeAt(from)); _draftChanged(); });
  }

  void _removeDraftChild(int index) {
    if (_creationRowsLocked || index < _createdChildren.length ||
        index >= _draftChildren.length) return;
    final removed = _draftChildren[index];
    setState(() { _draftChildren.removeAt(index); _draftChanged(); });
    WidgetsBinding.instance.addPostFrameCallback((_) => removed.dispose());
  }

  Widget _creationChildren() {
    final writable = !_creationRowsLocked && _repeatType == 'none';
    final style = SlowlightTypography.componentSecondary(context);
    return Column(key: const ValueKey('task.create.children'),
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (var i = 0; i < _draftChildren.length; i++)
          Row(key: ObjectKey(_draftChildren[i]), children: [
            const Icon(LucideIcons.circle, size: SlowlightIconSize.sm),
            const SizedBox(width: SlowlightSpacing.xs),
            Expanded(child: FxInput(controller: _draftChildren[i], enabled: writable && i >= _createdChildren.length,
              plain: true, showPlainFocusUnderline: false, maxLength: 180,
              style: style, placeholder: '子任务名称', onPressedOutside: (_) {},
              onChanged: (_) => setState(_draftChanged))),
            if (i < _createdChildren.length)
              Text(_createdChildren[i].syncStatus == 'synced' ? '已创建' : '待同步', style: style)
            else if (widget.sidePanel) ...[
              FxIconButton(icon: LucideIcons.chevronUp, tooltip: '上移', onPressed: writable && i > _createdChildren.length ? () => _moveDraftChild(i, i - 1) : null),
              FxIconButton(icon: LucideIcons.chevronDown, tooltip: '下移', onPressed: writable && i + 1 < _draftChildren.length ? () => _moveDraftChild(i, i + 1) : null),
              FxIconButton(icon: LucideIcons.x, tooltip: '移除子任务', onPressed: writable ? () => _removeDraftChild(i) : null),
            ] else
              FxMenu<String>(tooltip: '子任务操作', enabled: writable,
                child: const SizedBox(width: SlowlightControlSize.minTouchTarget, height: SlowlightControlSize.minTouchTarget,
                  child: Icon(LucideIcons.ellipsis, size: SlowlightIconSize.sm)),
                itemBuilder: (_) => [
                  FxMenuItem<String>(value: 'up', enabled: i > _createdChildren.length, child: const Text('上移')),
                  FxMenuItem<String>(value: 'down', enabled: i + 1 < _draftChildren.length, child: const Text('下移')),
                  FxMenuItem<String>(value: 'remove', child: const Text('移除子任务')),
                ],
                onSelected: (value) {
                  if (value == 'up') _moveDraftChild(i, i - 1);
                  if (value == 'down') _moveDraftChild(i, i + 1);
                  if (value == 'remove') _removeDraftChild(i);
                }),
          ]),
        if (_draftChildOpen && _createdParent == null)
          Row(children: [
            Expanded(child: FxInput(key: const ValueKey('task.create.childInput'),
              controller: _childTitle, focusNode: _childFocus, enabled: writable,
              plain: true, showPlainFocusUnderline: false, maxLength: 180, style: style,
              placeholder: '子任务名称', onPressedOutside: (_) {}, textInputAction: TextInputAction.done,
              onSubmitted: (_) => _commitDraftChild(), onChanged: (_) => setState(_draftChanged))),
            FxIconButton(icon: LucideIcons.plus, tooltip: '添加并继续',
              onPressed: writable && _childTitle.text.trim().isNotEmpty ? _commitDraftChild : null),
            FxIconButton(icon: LucideIcons.x, tooltip: '取消添加', onPressed: writable ? () =>
              setState(() { _childTitle.clear(); _draftChildOpen = false; _draftChanged(); }) : null),
          ])
        else if (_createdParent == null)
          FxButton(key: const ValueKey('task.create.addChild'), label: '添加子任务',
            icon: LucideIcons.plus, variant: FxButtonVariant.ghost, size: FxButtonSize.sm,
            onPressed: writable ? () {
              setState(() => _draftChildOpen = true);
              WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _childFocus.requestFocus(); });
            } : null),
        if (_repeatType != 'none') Text('重复任务不能添加子任务', style: style)
        else if (_hasDraftChildren && _createdParent == null) Text('有子任务时不能设置重复', style: style),
      ],
    );
  }

  Future<bool> _checkCreationSource() async {
    final scope = await _creationScope;
    final mode = DataModeManager();
    if (mode.generation != scope.generation) return false;
    if (!mode.isCloud) return scope.account == null;
    final account = await AuthService.captureCloudAccountId();
    return scope.account != null && account == scope.account &&
        mode.isCloud && mode.generation == scope.generation;
  }

  void _stopCreation(String message) {
    if (!mounted) return;
    setState(() { _saving = false; _creationBlocked = true; _creationStatus = message; });
    if (_createdParent != null) widget.onChanged();
    if (mounted) FxNotice.showContent(context, Text(message));
  }

  Widget _mobileMainForm() {
    if (widget.isCreating) return _creationComposer();
    final theme = Theme.of(context);
    final selectedList = [
      for (final list in widget.lists)
        if (list.id == _listId) list.name,
    ];
    final listLabel = selectedList.isNotEmpty ? selectedList.first : '未选择';
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day)
        .add(const Duration(days: 1));
    final dueLabel = _dueDate == null
        ? '不安排'
        : DateUtils.isSameDay(_dueDate, now)
            ? '今天'
            : DateUtils.isSameDay(_dueDate, tomorrow)
                ? '明天'
                : _dateLabel(_dueDate!);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FxCard(
          key: const ValueKey('task.detail.workspace'),
          padding: const EdgeInsets.symmetric(
            horizontal: SlowlightSpacing.md,
            vertical: SlowlightSpacing.xs,
          ),
          expanded: true,
          borderRadius: SlowlightRadius.lg,
          color: fxSurface(context),
          border: Border.all(color: theme.colorScheme.primary),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!widget.isCreating && !widget.task.isCancelled) FxIconButton(
                    key: const ValueKey('task.detail.complete'),
                    icon: widget.task.isCompleted
                        ? LucideIcons.circleCheck
                        : LucideIcons.circle,
                    iconSize: SlowlightIconSize.xl,
                    tooltip: widget.isCreating
                        ? '创建后可完成任务'
                        : widget.task.isCompleted
                            ? '恢复待办'
                            : '完成任务',
                    foregroundColor: widget.task.isCompleted
                        ? AppTheme.success
                        : theme.colorScheme.onSurfaceVariant,
                    onPressed: _saving || _hierarchyBusy || _hierarchyPending ||
                        widget.writeBlocked || _writeResultUnknown || widget.isCreating
                        ? null
                        : _mobileToggleCompleted,
                  ),
                  if (!widget.isCreating)
                    const SizedBox(width: SlowlightSpacing.md),
                  Expanded(
                    child: FxInput(
                      key: const ValueKey('task.detail.title'),
                      controller: _title,
                      enabled: !_saving,
                      autofocus: widget.isCreating,
                      // Quick attribute popovers are part of this text editor.
                      // Tapping them must not close Android's IME.
                      onPressedOutside: (_) {},
                      plain: true,
                      showPlainFocusUnderline: false,
                      // Give the task itself room before secondary properties.
                      // Four visible lines remain editable when the keyboard opens.
                      minLines: 4,
                      maxLines: 6,
                      keyboardType: TextInputType.multiline,
                      textInputAction: TextInputAction.newline,
                      contentPadding: const EdgeInsets.symmetric(
                        vertical: SlowlightSpacing.xs,
                      ),
                      style: SlowlightTypography.emphasizedInput(context),
                      placeholder: '要做什么？',
                      maxLength: 180,
                      onChanged: _mobileChanged,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: SlowlightSpacing.xs),
              // Fit controls to their content; only list/date may shrink on
              // narrow screens. Touch targets stay >=44dp without wide pills.
              Row(
                key: const ValueKey('task.detail.quickbar'),
                children: [
                  Flexible(
                    fit: FlexFit.loose,
                    child: _mobilePropertyRow(
                      'list', LucideIcons.folder, '清单', listLabel,
                      quick: true,
                    ),
                  ),
                  const SizedBox(width: SlowlightSpacing.xs),
                  Flexible(
                    fit: FlexFit.loose,
                    child: _mobilePropertyRow(
                      'due', LucideIcons.calendarDays, '日期', dueLabel,
                      quick: true,
                    ),
                  ),
                  const SizedBox(width: SlowlightSpacing.xs),
                  _mobilePropertyRow(
                    'priority', LucideIcons.flag, '优先级',
                    switch (_priority) {
                      'urgent_important' => '重要 · 紧急',
                      'important' => '重要 · 不紧急',
                      'urgent' => '不重要 · 紧急',
                      'none' => '不重要 · 不紧急',
                      _ => '未设置',
                    },
                    quick: true,
                  ),
                  const SizedBox(width: SlowlightSpacing.xs),
                  _mobilePropertyRow(
                    'tags', LucideIcons.tag, '标签',
                    _selectedTags.isEmpty
                        ? '未设置'
                        : _selectedTags.map((tag) => tag.name).join('、'),
                    quick: true,
                  ),
                  const Spacer(),
                  // The task's primary action belongs to the input workbench,
                  // not a separate footer above the keyboard.
                  _mobileInlineAction(),
                ],
              ),
            ],
          ),
        ),
        if (_hierarchyAvailable) _hierarchySection(),
        const SizedBox(height: SlowlightSpacing.md),
        FxInkWell(
          key: const ValueKey('task.detail.moreSettings'),
          onTap: () => setState(() => _mobileExpanded = !_mobileExpanded),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: SlowlightControlSize.minTouchTarget,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '更多设置',
                    style: SlowlightTypography.componentSecondary(context),
                  ),
                ),
                Icon(
                  _mobileExpanded
                      ? LucideIcons.chevronUp
                      : LucideIcons.chevronDown,
                  size: SlowlightIconSize.sm,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        if (_mobileExpanded) ...[
          FxInput(
            key: const ValueKey('task.detail.description'),
            controller: _description,
            enabled: !_saving,
            minLines: 1,
            maxLines: 4,
            style: SlowlightTypography.componentSecondary(context),
            placeholder: '描述（可选）',
            onChanged: _mobileChanged,
          ),
          const SizedBox(height: SlowlightSpacing.md),
          FxResponsiveFormGrid(
            minColumnWidth: 136,
            maxColumns: 2,
            horizontalGap: SlowlightSpacing.xs,
            verticalGap: SlowlightSpacing.xs,
            children: [
              _mobilePropertyRow(
                'time', LucideIcons.clock3, '时间',
                _dueTime == null ? '未设置' : _timeLabel(_dueTime!),
                compactSetting: true,
              ),
              _mobilePropertyRow(
                'repeat', LucideIcons.repeat, '重复',
                taskRepeatSummary(_repeatType, _repeatInterval, _weekdays),
                compactSetting: true,
              ),
              _mobilePropertyRow(
                'reminder', LucideIcons.bell, '提醒',
                _mobileReminderLabel(),
                compactSetting: true,
              ),
            ],
          ),
        ],
        // Saved is the resting state; don't reserve a status row for it.
        if (_writeResultUnknown || (!widget.isCreating && _mobileDirty))
          Padding(
            padding: const EdgeInsets.only(top: SlowlightSpacing.xs),
            child: Text(
              _writeResultUnknown
                  ? '任务变更结果未确认，请先核对'
                  : '有未保存的修改',
              key: const ValueKey('task.detail.status'),
              style: SlowlightTypography.caption(context).copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }

  // FxMenu already owns the floating surface. Do not nest another FxCard:
  // it creates a second border, shadow and 16dp of wasted padding.
  Widget _mobilePropertyGroup(List<Widget> rows) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
  }

  Color _mobilePriorityColor(String priority) => switch (priority) {
        'urgent_important' => AppTheme.priorityHigh,
        'important' => AppTheme.priorityMedium,
        'urgent' => AppTheme.priorityLow,
        _ => Theme.of(context).colorScheme.onSurfaceVariant,
      };

  /// Single-select popovers should fit their options, not fill the task sheet.
  /// Allow a wider surface only when the system text scale needs it.
  double _mobilePropertyMenuWidth(String field) {
    final baseWidth = switch (field) {
      'due' || 'time' => 260.0,
      'priority' => 220.0,
      'list' => 236.0,
      'tags' => 276.0,
      'reminder' => 300.0,
      _ => 224.0,
    };
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.5).toDouble();
    final available = MediaQuery.sizeOf(context).width -
        SlowlightSpacing.xxxl * 2;
    return math.min(available, baseWidth * scale);
  }

  Widget _mobilePropertyRow(
    String field,
    IconData icon,
    String label,
    String value, {
    bool quick = false,
    bool compactSetting = false,
  }) {
    final theme = Theme.of(context);
    // Priority is conveyed by the semantic-coloured flag; the full quadrant
    // label remains available through the menu and tooltip.
    final showQuickValue = field == 'list' || field == 'due' ||
        (field == 'tags' && _selectedTags.isNotEmpty) ||
        (widget.isCreating && ((field == 'time' && _dueTime != null) || (field == 'repeat' && _repeatType != 'none') || (field == 'reminder' && _reminderAt != null)));
    final triggerKey = ValueKey('task.detail.property.$field');
    final isConfigured = switch (field) {
      'list' => _listId != null && _listId! > 0,
      'due' => _dueDate != null,
      'priority' => _priority != 'none',
      'tags' => _selectedTags.isNotEmpty,
      'time' => _dueTime != null,
      'repeat' => _repeatType != 'none',
      'reminder' => _reminderAt != null,
      _ => false,
    };
    final selectedColor = field == 'priority'
        ? _mobilePriorityColor(_priority)
        : activePalette.accent;
    final content = quick
        ? Container(
            key: triggerKey,
            constraints: BoxConstraints(
              minWidth: widget.isCreating && widget.sidePanel ? SlowlightPlatformDensity.iconButtonVisualSize : SlowlightControlSize.minTouchTarget,
              minHeight: widget.isCreating && widget.sidePanel ? SlowlightPlatformDensity.iconButtonVisualSize : SlowlightControlSize.minTouchTarget,
              maxWidth: math.min(MediaQuery.sizeOf(context).width * .5, widget.isCreating && widget.sidePanel ? SlowlightDialogWidth.quick / 2 : double.infinity),
            ),
            decoration: BoxDecoration(
              // Selected state is carried by the icon, not a wide tinted tile.
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(SlowlightRadius.md),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: SlowlightSpacing.xs,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    size: SlowlightIconSize.md,
                    color: isConfigured
                        ? selectedColor
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                  if (showQuickValue) ...[
                    const SizedBox(width: SlowlightSpacing.xs),
                    Flexible(
                      child: Text(
                        field == 'tags' ? '${_selectedTags.length}' : value,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: SlowlightTypography.componentSecondary(context)
                            .copyWith(color: theme.colorScheme.onSurface),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          )
        : compactSetting
            ? Container(
                key: triggerKey,
                constraints: const BoxConstraints(
                  minHeight: 56,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: SlowlightSpacing.md,
                  vertical: SlowlightSpacing.xs,
                ),
                decoration: BoxDecoration(
                  color: fxSurface(context),
                  borderRadius: BorderRadius.circular(SlowlightRadius.md),
                  border: Border.all(color: fxBorder(context)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Icon(icon, size: SlowlightIconSize.sm,
                            color: theme.colorScheme.onSurfaceVariant),
                        const SizedBox(width: SlowlightSpacing.xs),
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SlowlightTypography.caption(context)
                                .copyWith(color: theme.colorScheme.onSurfaceVariant),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: SlowlightSpacing.xs),
                    Text(
                      value,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: SlowlightTypography.componentControl(context),
                    ),
                  ],
                ),
              )
            : ConstrainedBox(
                key: triggerKey,
                constraints: const BoxConstraints(
                  minHeight: SlowlightControlSize.minTouchTarget,
                ),
                child: Row(
                  children: [
                    Icon(icon,
                        size: SlowlightIconSize.md,
                        color: theme.colorScheme.onSurfaceVariant),
                    const SizedBox(width: SlowlightSpacing.xl),
                    Expanded(
                      child: Text(
                        label,
                        style: SlowlightTypography.componentControl(context),
                      ),
                    ),
                    Flexible(
                      child: Text(
                        value,
                        maxLines: 1,
                        textAlign: TextAlign.end,
                        overflow: TextOverflow.ellipsis,
                        style: SlowlightTypography.componentSecondary(context)
                            .copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ),
                    const SizedBox(width: SlowlightSpacing.md),
                    Icon(LucideIcons.chevronDown,
                        size: SlowlightIconSize.xs,
                        color: theme.colorScheme.onSurfaceVariant),
                  ],
                ),
              );
    final menuWidth = _mobilePropertyMenuWidth(field);
    // Give the framework's keyboard-safe route a predictable menu extent.
    // Long lists/tags scroll INSIDE this bound; short menus never reserve
    // an unnecessary 320dp or depend on first-frame content measurement.
    final estimatedHeight = switch (field) {
      'list' => widget.lists.length * SlowlightControlSize.minTouchTarget +
          SlowlightSpacing.md,
      'priority' || 'due' => 4 * SlowlightControlSize.minTouchTarget +
          SlowlightSpacing.md,
      _ => 320.0,
    };
    final scheduleEnabled = !_saving && !_hierarchyBusy && !_hierarchyPending &&
        !_writeResultUnknown && !widget.writeBlocked && !(widget.isCreating && _creationLocked);
    final scheduleConstraints = BoxConstraints(
      minWidth: menuWidth, maxWidth: menuWidth,
      maxHeight: math.min(360.0, MediaQuery.sizeOf(context).height * .45),
    );
    if (field == 'due') {
      final now = DateTime.now();
      return taskQuickDateMenu(context: context, value: _dueDate,
        firstDate: now.subtract(const Duration(days: 365)),
        lastDate: now.add(const Duration(days: 365 * 3)),
        onChanged: _setScheduleDate, enabled: scheduleEnabled,
        preferAbove: quick, constraints: scheduleConstraints,
        tooltip: quick ? '$label：$value' : null, child: content);
    }
    if (field == 'time') {
      return taskQuickTimeMenu(context: context, value: _dueTime,
        onChanged: _setScheduleTime, enabled: scheduleEnabled,
        preferAbove: quick, constraints: scheduleConstraints,
        tooltip: quick ? '$label：$value' : null, child: content);
    }
    if (field == 'reminder') {
      return _scheduleReminderMenu(content, enabled: scheduleEnabled, preferAbove: quick, constraints: scheduleConstraints);
    }
    if (field == 'repeat') {
      return FxInkWell(onTap: scheduleEnabled && widget.task.parentTaskId == null &&
        (_children?.length ?? widget.task.subtaskCount) == 0 && !(widget.isCreating && _hasDraftChildren) ? _editRepeatRule : null, child: content);
    }
    return FxMenu<String>(
      enabled: scheduleEnabled &&
          !(field == 'list' && widget.task.parentTaskId != null) &&
          !(field == 'repeat' && (widget.task.parentTaskId != null ||
              (_children?.length ?? widget.task.subtaskCount) > 0)),
      tooltip: quick ? '$label：$value' : null,
      // Quick properties open above their icon so the keyboard cannot mask
      // the anchored selection. FxMenu caps the list to available headroom.
      preferAbove: quick,
      // Keep text focus and the keyboard while picking an inline property.
      constraints: BoxConstraints(
        minWidth: menuWidth,
        maxWidth: menuWidth,
        maxHeight: math.min(
          320.0,
          math.min(estimatedHeight, MediaQuery.sizeOf(context).height * .45),
        ),
      ),
      contentBuilder: (popoverContext, dismiss) => StatefulBuilder(
        builder: (popoverContext, refreshPopover) {
          final options = _mobilePropertyPage(
            field, dismiss, () => refreshPopover(() {}),
          );
          const padding = EdgeInsets.all(SlowlightSpacing.xs);
          if (field == 'tags') {
            final done = FxDialogActions(
              actions: [
                FxButton(
                  label: '完成',
                  size: FxButtonSize.sm,
                  onPressed: dismiss,
                ),
              ],
            );
            return Padding(
              padding: padding,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Flexible(child: SingleChildScrollView(child: options)),
                  const SizedBox(height: SlowlightSpacing.xs),
                  done,
                ],
              ),
            );
          }
          return SingleChildScrollView(
            padding: padding,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (field != 'list' && field != 'due' && field != 'priority')
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      SlowlightSpacing.md, SlowlightSpacing.xs,
                      SlowlightSpacing.md, SlowlightSpacing.xs,
                    ),
                    child: Text(
                      label,
                      style: SlowlightTypography.caption(popoverContext).copyWith(
                        color: Theme.of(popoverContext).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                options,
              ],
            ),
          );
        },
      ),
      child: content,
    );
  }

  Widget _mobileChoice(
    String label, {
    required bool selected,
    required VoidCallback? onTap,
    Color? selectionColor,
    IconData? leadingIcon,
    Color? leadingColor,
  }) {
    final theme = Theme.of(context);
    final highlightColor = selectionColor ?? activePalette.accent;
    return FxInkWell(
      onTap: _saving ? null : onTap,
      borderRadius: BorderRadius.circular(SlowlightRadius.md),
      child: Opacity(
        opacity: onTap == null ? .42 : 1,
        child: Container(
          key: ValueKey('task.detail.option.$label'),
          constraints: const BoxConstraints(
            minHeight: SlowlightControlSize.minTouchTarget,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: SlowlightSpacing.xl,
            vertical: SlowlightSpacing.xs,
          ),
          decoration: BoxDecoration(
            color: selected
                ? highlightColor.withValues(alpha: .09)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(SlowlightRadius.md),
          ),
          child: Row(
            children: [
              if (leadingIcon != null) ...[
                Icon(
                  leadingIcon,
                  size: SlowlightIconSize.md,
                  color: leadingColor ?? highlightColor,
                ),
                const SizedBox(width: SlowlightSpacing.xs),
              ],
              Expanded(
                child: Text(
                  label,
                  style: SlowlightTypography.componentControl(context).copyWith(
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
              if (selected)
                Icon(
                  LucideIcons.check,
                  size: SlowlightIconSize.sm,
                  color: highlightColor,
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _mobileValueSnapshot() {
    final days = _weekdays.toList()..sort();
    final tags = _selectedTags.map((tag) => tag.id).toList()..sort();
    return [
      _listId,
      _dueDate?.toIso8601String(),
      _priority,
      _repeatType,
      _repeatInterval,
      days.join(','),
      _dueTime?.hour,
      _dueTime?.minute,
      _reminderAt?.toIso8601String(),
      _reminderAdvanceMinutes,
      _reminderAt != null && _mobileReminderCustom,
      tags.join(','),
    ].join('|');
  }

  void _mobileRecomputeRelativeReminder() {
    if (_mobileReminderCustom) return;
    if (_dueDate == null) {
      // Removing a due date also removes its relative reminder metadata.
      // Otherwise the saved task reports "no reminder" but retains an
      // orphan reminderAdvanceMinutes value.
      _reminderAt = null;
      _reminderAdvanceMinutes = 0;
      return;
    }
    if (_reminderAt == null) return;
    _reminderAt = buildTaskReminderAt(
      dueDate: _dueDate,
      dueTime: _dueTime,
      advanceMinutes: _reminderAdvanceMinutes,
    );
  }

  String _mobileReminderLabel() {
    if (_reminderAt == null) return '不提醒';
    if (!_mobileReminderCustom) {
      return switch (_reminderAdvanceMinutes) {
        0 => '准时',
        5 => '提前 5 分钟',
        10 => '提前 10 分钟',
        15 => '提前 15 分钟',
        30 => '提前 30 分钟',
        60 => '提前 1 小时',
        _ => '提前 ${_reminderAdvanceMinutes} 分钟',
      };
    }
    return '${_dateLabel(_reminderAt!)} '
        '${_timeLabel(TimeOfDay.fromDateTime(_reminderAt!))}';
  }

  void _mobileSelect(
    VoidCallback change, {
    bool stay = false,
    required VoidCallback dismiss,
    required VoidCallback refreshPopover,
  }) {
    if (widget.isCreating && _creationLocked) {
      dismiss();
      return;
    }
    final oldDueDate = _dueDate;
    final oldDueTime = _dueTime;
    setState(() {
      change();
      if (oldDueDate != _dueDate || oldDueTime != _dueTime) {
        _mobileRecomputeRelativeReminder();
      }
      _mobileDirty = _mobileFormSnapshot() != _initialMobileSnapshot;
    });
    if (stay) {
      refreshPopover();
    } else {
      dismiss();
    }
  }

  Widget _mobilePropertyPage(
    String field,
    VoidCallback dismiss,
    VoidCallback refreshPopover,
  ) {
    final theme = Theme.of(context);
    Widget group(List<Widget> children) => _mobilePropertyGroup(children);
    switch (field) {
      case 'list':
        return group([
          if (widget.lists.isEmpty)
            Text('清单暂时不可用',
                style: SlowlightTypography.secondary(context))
          else
            for (final list in widget.lists)
              _mobileChoice(
                '${list.icon} ${list.name}',
                selected: _listId == list.id,
                onTap: () => _mobileSelect(() => _listId = list.id, dismiss: dismiss, refreshPopover: refreshPopover),
              ),
        ]);
      case 'priority':
        return group([
          for (final option in const [
            ('none', '不重要 · 不紧急'),
            ('urgent_important', '重要 · 紧急'),
            ('important', '重要 · 不紧急'),
            ('urgent', '不重要 · 紧急'),
          ])
            _mobileChoice(
              option.$2,
              selected: _priority == option.$1,
              selectionColor: _mobilePriorityColor(option.$1),
              leadingIcon: LucideIcons.flag,
              leadingColor: _mobilePriorityColor(option.$1),
              onTap: () => _mobileSelect(() => _priority = option.$1, dismiss: dismiss, refreshPopover: refreshPopover),
            ),
        ]);
      case 'tags':
        return TagPicker(
          label: '标签',
          inlineCreation: true,
          compactGrid: true,
          enabled: !_saving,
          repository: widget.taskTagsRepository,
          selectedTags: _selectedTags,
          onChanged: (tags) => _mobileSelect(() {
            _selectedTags = tags;
          }, stay: true, dismiss: dismiss, refreshPopover: refreshPopover),
        );
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _mobileInlineAction() {
    final canSave = widget.isCreating ? _canSaveCreation :
        !widget.writeBlocked && !_saving && !_writeResultUnknown &&
        !_hierarchyBusy && !_hierarchyPending && _childTitle.text.trim().isEmpty && _mobileDirty;
    return FxIconButton(
      key: const ValueKey('task.detail.primaryAction'),
      icon: widget.isCreating ? LucideIcons.arrowUp : LucideIcons.check,
      iconSize: SlowlightIconSize.sm,
      variant: FxIconButtonVariant.primary,
      compactPrimaryVisual: true,
      busy: _saving,
      tooltip: _writeResultUnknown
          ? '结果待核对'
          : widget.isCreating
              ? (_saving ? '添加中…' : _createdParent != null ? '继续添加剩余子任务' : '添加任务')
              : (_saving ? '保存中…' : '保存修改'),
      onPressed: canSave ? _save : null,
    );
  }

  void _close() {
    if (widget.onClose != null) {
      widget.onClose!();
    } else if (!widget.sidePanel && !_allowMobilePop) {
      setState(() => _allowMobilePop = true);
      // PopScope must rebuild before the route is allowed to exit.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !FxDialog.finish<void>(context)) {
          setState(() => _allowMobilePop = false);
        }
      });
    } else {
      FxDialog.finish<void>(context);
    }
  }

  Widget _header() {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        widget.modalEditor ? SlowlightSpacing.xxxl : (widget.sidePanel ? 20 : 16),
        widget.modalEditor ? SlowlightSpacing.md : (widget.sidePanel ? 10 : 0),
        widget.modalEditor ? SlowlightSpacing.xxxl : 10,
        widget.modalEditor ? SlowlightSpacing.md : (widget.sidePanel ? 8 : 4),
      ),
      child: Column(
        children: [
          // The sheet is intentionally non-draggable. Omit a misleading
          // drag handle and the extra header whitespace it introduced.
          Row(
            children: [
              if (widget.parentTitle != null)
                FxIconButton(icon: LucideIcons.chevronLeft,
                  tooltip: '返回父任务', onPressed: _saving || _hierarchyBusy
                      ? null : () {
                        if (widget.sidePanel) { _requestDesktopClose(); }
                        else { _requestMobileClose(); }
                      }),
              Expanded(
                child: Text(
                  widget.parentTitle ?? (widget.isCreating
                      ? (widget.sidePanel ? '新建任务' : '添加任务')
                      : '任务详情'),
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: widget.modalEditor
                      ? SlowlightTypography.componentDialogTitle(context)
                      : SlowlightTypography.cardTitle(context).copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                ),
              ),
              if (_hierarchyPending)
                const FxChip(label: '待同步'),
              if (widget.task.isCancelled)
                const FxChip(label: '已取消'),
              if (widget.task.isCompleted)
                FxChip(
                  label: '已完成',
                  backgroundColor: activePalette.accent.withValues(alpha: .12),
                  foregroundColor: activePalette.accent,
                  borderRadius: SlowlightRadius.pill,
                ),
              if (!widget.isCreating && (!widget.sidePanel || !widget.task.isCompleted ||
                  (_hierarchyAvailable && (!widget.task.isCompleted ||
                    widget.task.parentTaskId != null ||
                    (!widget.task.isRepeat && (_children?.length ?? widget.task.subtaskCount) == 0))))) ...[
                const SizedBox(width: 4),
                FxMenu<String>(
                  tooltip: '更多操作',
                  enabled: _hierarchyWritable,
                  child: const SizedBox(
                    width: 44,
                    height: 44,
                    child: Icon(LucideIcons.ellipsis, size: 20),
                  ),
                  itemBuilder: (context) => [
                    if (!widget.task.isCompleted)
                      FxMenuItem<String>(
                        value: 'change-cancellation',
                        child: Text(widget.task.isCancelled ? '恢复待办' : '取消任务'),
                      ),
                    if (_hierarchyAvailable && widget.task.isPending)
                      FxMenuItem<String>(value: 'focus', enabled: widget.task.id > 0,
                        child: const Text('开始专注')),
                    if (_hierarchyAvailable && widget.task.parentTaskId != null)
                      const FxMenuItem<String>(value: 'detach', child: Text('转为普通任务')),
                    if (_hierarchyAvailable && widget.task.parentTaskId == null &&
                        !widget.task.isRepeat && (_children?.length ?? widget.task.subtaskCount) == 0)
                      const FxMenuItem<String>(value: 'attach', child: Text('转为子任务')),
                    if (!widget.sidePanel)
                    FxMenuItem<String>(
                      value: 'delete',
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            LucideIcons.trash2,
                            size: 16,
                            color: Theme.of(context).colorScheme.error,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '删除任务',
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  onSelected: (value) {
                    if (value == 'change-cancellation') _changeCancellation();
                    if (value == 'delete') _delete();
                    if (value == 'focus') _openTaskFocus();
                    if (value == 'attach') _chooseParent();
                    if (value == 'detach') _mutateHierarchy(
                        () => _hierarchyRepo.setParent(widget.task, null), close: true);
                  },
                ),
              ],
              if (widget.modalEditor)
                FxDialog.closeButton(context,
                  enabled: !_saving && !_hierarchyBusy,
                  onDismissRequested: widget.onCloseWhole ?? _requestWholeClose,
                )
              else if (widget.parentTitle == null || widget.onCloseWhole != null)
              FxIconButton(
                tooltip: '关闭',
                onPressed: _saving || _hierarchyBusy
                    ? null
                    : () {
                        final closeWhole = widget.onCloseWhole;
                        if (closeWhole != null) {
                          FxDialog.requestDismiss(context, onDismissRequested: closeWhole);
                        } else if (widget.sidePanel) {
                          _requestDesktopClose();
                        } else {
                          _requestMobileClose();
                        }
                      },
                icon: LucideIcons.x,
                foregroundColor: theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _form() {
    if (widget.isCreating) return _creationComposer();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FxInput(
          controller: _title,
          enabled: !_saving,
          autofocus: widget.modalEditor && widget.isCreating,
          onChanged: _mobileChanged,
          style: SlowlightTypography.emphasizedInput(context),
          placeholder: '任务标题',
        ),
        if (_hierarchyAvailable) _hierarchySection(),
        const SizedBox(height: 8),
        FxInput(
          controller: _description,
          enabled: !_saving,
          minLines: 2,
          maxLines: 4,
          style: SlowlightTypography.componentSecondary(context),
          placeholder: '描述（可选）',
        ),
        const SizedBox(height: 24),
        _fieldLabel('清单'),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: widget.lists
              .map((list) => FxChoiceChip(
                    label: '${list.icon} ${list.name}',
                    selected: _listId == list.id,
                    onTap: _saving || _hierarchyBusy || _hierarchyPending ||
                        widget.task.parentTaskId != null
                        ? null : () => setState(() => _listId = list.id),
                  ))
              .toList(growable: false),
        ),
        const SizedBox(height: 16),
        _fieldLabel('优先级'),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _priorityChip('none', '不重要 · 不紧急'),
            _priorityChip('urgent_important', '高'),
            _priorityChip('important', '中'),
            _priorityChip('urgent', '低'),
          ],
        ),
        const SizedBox(height: 24),
        FxSeparator.horizontal(height: 1, color: fxDivider(context)),
        const SizedBox(height: 16),
        Text('时间安排', style: SlowlightTypography.sectionTitle(context)),
        const SizedBox(height: 12),
        FxResponsiveFormGrid(
          minColumnWidth: 136,
          maxColumns: 2,
          horizontalGap: 8,
          verticalGap: 10,
          children: [
            _pickerField(
              label: '到期日期',
              value: _dueDate == null ? '未设置' : _dateLabel(_dueDate!),
              icon: LucideIcons.calendarDays,
              menu: (child) {
                final now = DateTime.now();
                return taskQuickDateMenu(context: context, child: child,
                  value: _dueDate, enabled: !_saving && !widget.writeBlocked,
                  firstDate: now.subtract(const Duration(days: 365)),
                  lastDate: now.add(const Duration(days: 365 * 3)),
                  onChanged: _setScheduleDate);
              },
              onClear: _dueDate == null ? null : () => setState(() {
                _dueDate = null;
                _mobileRecomputeRelativeReminder();
              }),
            ),
            _pickerField(
              label: '时间',
              value: _dueTime == null ? '未设置' : _timeLabel(_dueTime!),
              icon: LucideIcons.clock3,
              menu: (child) => taskQuickTimeMenu(context: context, child: child,
                value: _dueTime, enabled: !_saving && !widget.writeBlocked,
                onChanged: _setScheduleTime),
              onClear: _dueTime == null ? null : () => setState(() {
                _dueTime = null;
                _mobileRecomputeRelativeReminder();
              }),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _settingRow(label: '重复', value: taskRepeatSummary(_repeatType, _repeatInterval, _weekdays),
          icon: LucideIcons.repeat, onTap: _saving || widget.writeBlocked || _hierarchyBusy ||
            _hierarchyPending || widget.task.parentTaskId != null ||
            (_children?.length ?? widget.task.subtaskCount) > 0 ? null : _editRepeatRule),
        const SizedBox(height: 8),
        _scheduleReminderMenu(_settingRow(label: '提醒', value: _mobileReminderLabel(),
          icon: LucideIcons.bell, onTap: null), enabled: !_saving && !widget.writeBlocked),
        const SizedBox(height: 16),
        FxSeparator.horizontal(height: 1, color: fxDivider(context)),
        const SizedBox(height: 16),
        // 历史 system_tag_id 仅透传兼容，不再作为可编辑的分类概念展示。
        TagPicker(
          label: '标签',
          enabled: !_saving,
          repository: widget.taskTagsRepository,
          selectedTags: _selectedTags,
          onChanged: (tags) => setState(() => _selectedTags = tags),
        ),
      ],
    );
  }

  Widget _settingRow({
    required String label,
    required String value,
    required IconData icon,
    required VoidCallback? onTap,
  }) {
    final colors = Theme.of(context).colorScheme;
    final row = ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            Icon(icon, size: 16, color: colors.onSurfaceVariant),
            const SizedBox(width: 8),
            Text(label, style: SlowlightTypography.componentControl(context)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                value,
                maxLines: 1,
                textAlign: TextAlign.end,
                overflow: TextOverflow.ellipsis,
                style: SlowlightTypography.componentSecondary(context)
                    .copyWith(color: colors.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: 8),
            Icon(LucideIcons.chevronRight, size: 16, color: colors.onSurfaceVariant),
          ],
        ),
    );
    return onTap == null ? row : FxInkWell(
      onTap: _saving ? null : onTap, borderRadius: BorderRadius.circular(SlowlightRadius.md), child: row);
  }

  Widget _priorityChip(String value, String label) => FxChoiceChip(
    label: label,
    selected: _priority == value,
    selectionColor: value == 'none'
        ? Theme.of(context).colorScheme.onSurface
        : _mobilePriorityColor(value),
    onTap: _saving ? null : () => setState(() => _priority = value),
  );

  Widget _pickerField({
    required String label,
    required String value,
    required IconData icon,
    required Widget Function(Widget) menu,
    VoidCallback? onClear,
  }) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _fieldLabel(label),
        Row(
          children: [
            Expanded(
              child: menu(Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: theme.scaffoldBackgroundColor,
                    borderRadius: BorderRadius.circular(SlowlightRadius.md),
                    border: Border.all(color: fxBorder(context)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SlowlightTypography.secondary(context),
                        ),
                      ),
                      Icon(icon, size: 15,
                          color: theme.colorScheme.onSurfaceVariant),
                    ],
                  ),
                )),
            ),
            if (onClear != null) ...[
              const SizedBox(width: 4),
              FxIconButton(
                icon: LucideIcons.x,
                tooltip: '清除$label',
                iconSize: 15,
                onPressed: _saving ? null : onClear,
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _fieldLabel(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: SlowlightTypography.componentFieldLabel(context).copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  Widget _footer() {
    return SafeArea(
      top: false,
      child: Padding(
        padding: widget.modalEditor
            ? const EdgeInsets.symmetric(horizontal: SlowlightSpacing.xxxl, vertical: SlowlightSpacing.md)
            : const EdgeInsets.fromLTRB(20, 10, 20, 14),
        child: widget.sidePanel
            ? FxDialogActions(
                leading: widget.isCreating ? null : FxButton(
                  label: '删除',
                  icon: LucideIcons.trash2,
                  variant: FxButtonVariant.ghost,
                  onPressed: widget.writeBlocked || _saving || _hierarchyBusy ||
                      _hierarchyPending || _writeResultUnknown || widget.isCreating ? null : _delete,
                ),
                actions: [
                  if (widget.isCreating)
                    FxButton(label: '取消', variant: FxButtonVariant.outline,
                      onPressed: _saving ? null : _requestDesktopClose),
                  FxButton(
                    label: _writeResultUnknown
                        ? '结果待核对'
                        : _saving ? '保存中…' : widget.isCreating ? '创建任务' : '保存修改',
                    onPressed: widget.writeBlocked || _saving || _hierarchyBusy ||
                        _hierarchyPending || _writeResultUnknown || _childTitle.text.trim().isNotEmpty ||
                        (widget.isCreating && !_mobileTitleNonEmpty)
                        ? null : _save,
                  ),
                ],
              )
            : SizedBox(
                width: double.infinity,
                child: FxButton(
                  label: _writeResultUnknown
                      ? '结果待核对'
                      : _saving ? '保存中…' : '保存修改',
                  onPressed: widget.writeBlocked || _saving || _hierarchyBusy ||
                        _hierarchyPending || _writeResultUnknown || _childTitle.text.trim().isNotEmpty
                        ? null : _save,
                ),
              ),
      ),
    );
  }

  void _setScheduleDate(DateTime? value) {
    if (!mounted) return;
    _mobileSelect(() => _dueDate = value, dismiss: () {}, refreshPopover: () {});
  }

  void _setScheduleTime(TimeOfDay? value) {
    if (!mounted) return;
    _mobileSelect(() => _dueTime = value, dismiss: () {}, refreshPopover: () {});
  }

  Future<void> _editRepeatRule() async {
    if (widget.isCreating && (_hasDraftChildren || _creationLocked)) return;
    final selected = await showTaskRepeatPicker(context, _repeatType, _repeatInterval, _weekdays);
    if (!mounted || selected == null ||
        (widget.isCreating && (_hasDraftChildren || _creationLocked))) return;
    _mobileSelect(() { _repeatType = selected.type; _repeatInterval = selected.interval; _weekdays = {...selected.weekdays}; },
      dismiss: () {}, refreshPopover: () {});
  }
  Widget _scheduleReminderMenu(Widget child, {required bool enabled, bool preferAbove = false, BoxConstraints? constraints}) =>
    taskReminderMenu(context: context, child: child, dueDate: _dueDate, dueTime: _dueTime,
      advance: _reminderAt == null ? -1 : _reminderAdvanceMinutes, custom: _mobileReminderCustom ? _reminderAt : null,
      enabled: enabled, preferAbove: preferAbove, constraints: constraints,
      onRelative: (minutes) => _mobileSelect(() {
        _mobileReminderCustom = false; _reminderAdvanceMinutes = minutes < 0 ? 0 : minutes;
        _reminderAt = buildTaskReminderAt(dueDate: _dueDate, dueTime: _dueTime, advanceMinutes: minutes);
      }, dismiss: () {}, refreshPopover: () {}), onCustom: _pickReminder);

  Future<void> _pickReminder() async {
    final now = DateTime.now();
    final day = _reminderAt ?? _dueDate ?? now;
    final time = _reminderAt == null
        ? (_dueTime ?? TimeOfDay.fromDateTime(now))
        : TimeOfDay.fromDateTime(_reminderAt!);
    final selected = await showFxDateTimePicker(
      context: context,
      initialDateTime: DateTime(day.year, day.month, day.day, time.hour, time.minute),
      firstDate: now,
      lastDate: now.add(const Duration(days: 365 * 3)),
    );
    if (selected == null || !mounted || (widget.isCreating && _creationLocked)) return;
    setState(() {
      _reminderAt = selected;
      _reminderAdvanceMinutes = 0;
      _mobileReminderCustom = true;
      _mobileDirty = _mobileFormSnapshot() != _initialMobileSnapshot;
    });
  }

  Future<void> _openTaskFocus() async {
    if (!_canMutateHierarchy() || !widget.task.isPending || widget.task.id <= 0 ||
        _childTitle.text.trim().isNotEmpty) return;
    final generation = DataModeManager().generation;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => PomodoroScreen(
        initialTask: widget.task, initialTaskGeneration: generation),
    ));
    if (mounted && generation == DataModeManager().generation) widget.onChanged();
  }

  Future<void> _loadChildren() async {
    if (!_hierarchyAvailable || _hierarchyBusy || widget.task.parentTaskId != null) return;
    setState(() { _hierarchyBusy = true; _hierarchyFailed = false; });
    try {
      final children = await _hierarchyRepo.getChildren(widget.task);
      if (!mounted) return;
      setState(() => _children = children);
      widget.onChanged();
    } catch (_) {
      if (mounted) setState(() => _hierarchyFailed = true);
    } finally {
      if (mounted) setState(() => _hierarchyBusy = false);
    }
  }

  bool _canMutateHierarchy() {
    if (!_hierarchyWritable) return false;
    if (_mobileFormSnapshot() != _initialMobileSnapshot) {
      FxNotice.showContent(context, const Text('请先保存任务修改'));
      return false;
    }
    return true;
  }

  Future<void> _mutateHierarchy(Future<void> Function() write,
      {bool close = false, bool clearDraft = false, bool refresh = true}) async {
    if (!_canMutateHierarchy()) return;
    setState(() => _hierarchyBusy = true);
    try {
      await write();
      if (!mounted) return;
      if (clearDraft) _childTitle.clear();
      if (refresh && !close && widget.task.parentTaskId == null) {
        final children = await _hierarchyRepo.getChildren(widget.task);
        if (!mounted) return;
        setState(() => _children = children);
      }
      if (!mounted) return;
      setState(() { _hierarchyBusy = false; _hierarchyFailed = false; });
      widget.onChanged();
      if (close && mounted) _close();
      else if (clearDraft && mounted) _restoreChildFocus();
    } on TaskHierarchyPending {
      if (!mounted) return;
      setState(() { _hierarchyBusy = false; _hierarchyPending = true; });
      FxNotice.showContent(context, const Text('已保存待同步，云端结果尚未确认'));
      widget.onChanged();
    } catch (_) {
      if (!mounted) return;
      setState(() { _hierarchyBusy = false; _hierarchyFailed = true; _writeResultUnknown = true; });
      FxNotice.showContent(context, const Text('子任务操作未确认，请关闭并刷新核对，避免重复提交'));
    }
  }

  void _restoreChildFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _children != null && _hierarchyWritable) {
        _childFocus.requestFocus();
      }
    });
  }

  Future<void> _addChild() async {
    final title = _childTitle.text.trim();
    if (title.isEmpty) return;
    await _mutateHierarchy(() async {
      final child = await _hierarchyRepo.createChild(widget.task, title);
      if (!mounted) return;
      // The confirmed creation receipt is the row identity. Keep it visible
      // and retain the input focus even when the new child is queued offline.
      setState(() => _children = [
        ...?_children?.where((t) => t.id != child.id),
        child,
      ]);
    }, clearDraft: true, refresh: false);
  }

  Future<void> _chooseParent() async {
    if (!_canMutateHierarchy()) return;
    setState(() => _hierarchyBusy = true);
    try {
      final tasks = await _hierarchyRepo.getTasksByListId(widget.task.listId);
      if (!mounted) return;
      setState(() => _parentChoices = tasks.where((t) => t.id != widget.task.id &&
          t.parentTaskId == null && !t.isRepeat).toList());
    } catch (_) {
      if (mounted) FxNotice.showContent(context, const Text('可选父任务读取失败'));
    } finally {
      if (mounted) setState(() => _hierarchyBusy = false);
    }
  }

  Widget _hierarchySection() {
    final task = widget.task;
    final children = _children;
    final writable = _hierarchyWritable;
    final repo = _hierarchyRepo;
    final textStyle = SlowlightTypography.componentSecondary(context);
    if (task.parentTaskId != null) return const SizedBox.shrink();
    if (task.isRepeat) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: SlowlightSpacing.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text('子任务', style: textStyle.copyWith(fontWeight: FontWeight.w600))),
          if ((children?.length ?? task.subtaskCount) > 0)
            Text(children == null
              ? '${task.completedSubtask}/${task.subtaskCount}'
              : '${children.where((t) => t.isCompleted).length}/${children.length}',
              style: textStyle),
          if (children != null && children.length > 1)
            FxIconButton(icon: _sortingChildren ? LucideIcons.check : LucideIcons.chevronUp,
              tooltip: _sortingChildren ? '完成排序' : '调整顺序',
              onPressed: writable ? () => setState(() => _sortingChildren = !_sortingChildren) : null),
          FxIconButton(icon: children == null ? LucideIcons.chevronDown : LucideIcons.chevronUp,
            tooltip: children == null ? '展开子任务' : '收起子任务',
            onPressed: _hierarchyBusy ? null : () {
              if (children == null) { _loadChildren(); }
              else if (_childTitle.text.trim().isEmpty) { setState(() { _children = null; _sortingChildren = false; }); }
              else { FxNotice.showContent(context, const Text('请先添加或清空子任务输入')); }
            }),
        ]),
        if (_hierarchyBusy)
          Padding(padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xs),
            child: Text(children == null ? '正在读取子任务…' : '正在处理…', style: textStyle)),
        if (_hierarchyFailed)
          FxButton(label: '重新读取', variant: FxButtonVariant.ghost,
              size: FxButtonSize.sm, onPressed: _hierarchyBusy ? null : _loadChildren),
        if (children != null) ...[
          if (widget.sidePanel && _sortingChildren && children.length > 1)
            ReorderableListView.builder(
              shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false, itemCount: children.length,
              onReorder: (from, to) => _moveChild(from, to > from ? to - 1 : to),
              itemBuilder: (context, i) => _hierarchyChildRow(children, i),
            )
          else
            for (var i = 0; i < children.length; i++)
              _hierarchyChildRow(children, i),
          Row(children: [
            Expanded(child: FxInput(controller: _childTitle, focusNode: _childFocus,
                enabled: writable, placeholder: '添加子任务', style: textStyle,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) { if (_hierarchyWritable) _addChild(); },
                onChanged: (_) => setState(() {}))),
            FxIconButton(icon: LucideIcons.plus, tooltip: '添加子任务',
                onPressed: writable && _childTitle.text.trim().isNotEmpty ? _addChild : null),
          ]),
        ],
        if (children == null && task.subtaskCount == 0 && !_hierarchyFailed)
          Align(alignment: Alignment.centerLeft, child: FxButton(
            label: '添加子任务', variant: FxButtonVariant.ghost, size: FxButtonSize.sm,
            onPressed: writable ? () async {
              await _loadChildren();
              if (mounted && _children != null) _restoreChildFocus();
            } : null)),
        if (_parentChoices != null)
          Row(children: [
            Expanded(child: Text('选择父任务', style: textStyle)),
            FxIconButton(icon: LucideIcons.x, tooltip: '取消选择',
              onPressed: writable ? () => setState(() => _parentChoices = null) : null),
          ]),
        if (_parentChoices != null)
          if (_parentChoices!.isEmpty)
            Text('当前清单没有可选父任务', style: textStyle)
          else
            for (final parent in _parentChoices!)
              FxInkWell(onTap: writable ? () => _mutateHierarchy(
                  () => repo.setParent(task, parent.id), close: true) : null,
                child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: SlowlightControlSize.minTouchTarget),
                    child: Align(alignment: Alignment.centerLeft,
                      child: Text(parent.title, style: textStyle, maxLines: 2,
                        overflow: TextOverflow.ellipsis)))),
      ]),
    );
  }

  Widget _hierarchyChildRow(List<Task> children, int i) {
    final child = children[i];
    final writable = _hierarchyWritable;
    final textStyle = SlowlightTypography.componentSecondary(context);
    final meta = <String>[
      if (child.dueDate != null) _dateLabel(child.dueDate!),
      if (child.dueTime != null && child.dueTime!.isNotEmpty) child.dueTime!,
      if (child.priority != 'none') switch (child.priority) {
        'urgent_important' || 'high' => '重要 · 紧急',
        'important' => '重要',
        'urgent' => '紧急',
        _ => child.priority,
      },
      if (child.isCancelled) '已取消',
      if (child.isCompleted && child.completedAt != null) '已完成 ${_dateLabel(child.completedAt!)}',
      if (child.syncStatus == 'conflict') '同步冲突'
      else if (child.syncStatus != 'synced') '待同步',
    ];
    return ConstrainedBox(
      key: ValueKey('task.child.${child.id}'),
      constraints: const BoxConstraints(minHeight: SlowlightControlSize.minTouchTarget),
      child: Row(children: [
        if (widget.sidePanel && _sortingChildren && children.length > 1)
          ReorderableDragStartListener(index: i, enabled: writable,
            child: const Icon(LucideIcons.gripVertical, size: SlowlightIconSize.sm)),
        FxIconButton(
          icon: child.isCompleted ? LucideIcons.circleCheck : LucideIcons.circle,
          tooltip: child.isCancelled ? '已取消' : child.isCompleted ? '恢复待办' : '完成子任务',
          onPressed: writable && !child.isCancelled ? () => _mutateHierarchy(() async {
            await _hierarchyRepo.setTaskCompletion(child.id,
                completed: !child.isCompleted, expectedCompleted: child.isCompleted,
                expectedCompletedAt: child.completedAt);
          }) : null,
        ),
        const SizedBox(width: SlowlightSpacing.xs),
        Expanded(child: FxInkWell(onTap: writable ? () {
          if (!_canMutateHierarchy() || _childTitle.text.trim().isNotEmpty) return;
          _parentOffset = _formScroll.hasClients ? _formScroll.offset : 0;
          setState(() => _nestedTask = child);
        } : null, child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: SlowlightControlSize.minTouchTarget),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: SlowlightSpacing.xs),
            child: Column(mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(child.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: textStyle.copyWith(decoration: child.isCompleted
                      ? TextDecoration.lineThrough : null)),
                if (meta.isNotEmpty)
                  Text(meta.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis,
                    style: SlowlightTypography.caption(context)),
              ]),
          ),
        ))),
        if (_sortingChildren && widget.sidePanel) ...[
          FxIconButton(icon: LucideIcons.chevronUp, tooltip: '上移',
              onPressed: writable && i > 0 ? () => _moveChild(i, i - 1) : null),
          FxIconButton(icon: LucideIcons.chevronDown, tooltip: '下移',
              onPressed: writable && i + 1 < children.length ? () => _moveChild(i, i + 1) : null),
        ] else if (_sortingChildren)
          FxMenu<String>(tooltip: '调整子任务顺序', enabled: writable,
            child: const SizedBox(width: 44, height: 44,
              child: Icon(LucideIcons.ellipsis, size: SlowlightIconSize.sm)),
            itemBuilder: (_) => [
              FxMenuItem<String>(value: 'up', enabled: i > 0, child: const Text('上移')),
              FxMenuItem<String>(value: 'down', enabled: i + 1 < children.length, child: const Text('下移')),
            ],
            onSelected: (value) {
              if (value == 'up') _moveChild(i, i - 1);
              if (value == 'down') _moveChild(i, i + 1);
            }),
      ]),
    );
  }

  Future<void> _moveChild(int from, int to) async {
    final children = _children;
    if (children == null || from == to || from < 0 || to < 0 ||
        from >= children.length || to >= children.length) return;
    final ordered = children.map((t) => t.id).toList();
    ordered.insert(to, ordered.removeAt(from));
    await _mutateHierarchy(() => _hierarchyRepo.reorderChildren(
        widget.task, children, ordered));
  }

  Future<void> _save() async {
    if (_hierarchyPending) {
      FxNotice.showContent(context, const Text('父子关系尚未同步，请关闭后核对'));
      return;
    }
    if (_hierarchyBusy || (!widget.isCreating && _childTitle.text.trim().isNotEmpty)) {
      FxNotice.showContent(context, const Text('请先完成子任务操作或清空输入'));
      return;
    }
    if (widget.writeBlocked) {
      FxNotice.showContent(
        context, const Text('任务已在其他位置变更，当前草稿已保留；请先核对再编辑'),
      );
      return;
    }
    if (_saving || _writeResultUnknown || _creationBlocked) return;
    if (widget.isCreating && (!_validDraftChildren || (_hasDraftChildren && _repeatType != 'none'))) {
      FxNotice.showContent(context, const Text('请填写子任务名称，且父子任务不能设置重复'));
      return;
    }
    if (widget.isCreating && _createdParent == null && _childTitle.text.trim().isNotEmpty) {
      _commitDraftChild();
      if (_childTitle.text.trim().isNotEmpty) return;
    }
    final title = _title.text.trim();
    final listId =
        _listId ?? (widget.lists.isEmpty ? null : widget.lists.first.id);
    if (title.isEmpty || listId == null ||
        !widget.lists.any((list) => list.id == listId)) {
      FxNotice.showContent(
        context,
        Text(title.isEmpty
            ? '请输入任务名称'
            : '请先选择已确认的清单后再保存'),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final Task saved;
      if (widget.isCreating) {
        if (!await _checkCreationSource()) {
          _stopCreation('数据来源已变化或账号未确认，请关闭后重新核对任务');
          return;
        }
        if (!mounted) return;
        final repository = TaskRepository(creationScope: await _creationScope);
        if (!mounted) return;
        saved = _createdParent ?? await repository.create(
          listId: listId,
          title: title,
          description:
              _description.text.trim().isEmpty ? null : _description.text.trim(),
          priority: _priority,
          dueDate: _dueDate,
          dueTime: _dueTime == null ? null : _timeLabel(_dueTime!),
          repeatType: _repeatType,
          repeatInterval: _repeatInterval,
          repeatDays:
              _weekdays.isEmpty ? '' : (_weekdays.toList()..sort()).join(','),
          reminderAt: _reminderAt,
          reminderAdvanceMinutes: _reminderAdvanceMinutes,
          tagIds: _selectedTags.map((tag) => tag.id).toList(),
          systemTagId: widget.task.systemTagId,
        );
        if (!mounted) return;
        if (saved.id == 0 || saved.listId != listId || saved.parentTaskId != null) {
          throw StateError('父任务创建回执未确认');
        }
        _createdParent = saved;
        _creationPending = _creationPending || saved.syncStatus != 'synced';
        if (_draftChildren.isNotEmpty && !saved.hasHierarchyRelation) {
          _stopCreation('父任务已创建，当前数据源不支持子任务；剩余草稿已保留');
          return;
        }
        while (_createdChildren.length < _draftChildren.length) {
          if (!await _checkCreationSource()) {
            _stopCreation('数据来源已变化，已停止添加剩余子任务，请核对已创建任务');
            return;
          }
          if (!mounted) return;
          final child = await repository.createChild(saved, _draftChildren[_createdChildren.length].text.trim());
          if (!mounted) return;
          if (child.id == 0 || !child.hasHierarchyRelation || child.parentTaskId != saved.id ||
              child.listId != saved.listId || _createdChildren.any((item) => item.id == child.id)) {
            throw StateError('子任务创建回执未确认');
          }
          _createdChildren.add(child);
          _creationPending = _creationPending || child.syncStatus != 'synced';
        }
      } else {
        saved = await DataService().updateTask(
          localId: widget.task.id,
          serverId: null,
          listId: listId,
          title: title,
          description:
              _description.text.trim().isEmpty ? null : _description.text.trim(),
          priority: _priority,
          dueDate: _dueDate,
          dueTime: _dueTime == null ? null : _timeLabel(_dueTime!),
          repeatType: _repeatType,
          repeatInterval: _repeatInterval,
          repeatDays:
              _weekdays.isEmpty ? '' : (_weekdays.toList()..sort()).join(','),
          reminderAt: _reminderAt,
          reminderAdvanceMinutes: _reminderAdvanceMinutes,
          tagIds: _selectedTags.map((tag) => tag.id).toList(),
          systemTagId: widget.task.systemTagId,
          taskType: widget.task.taskType,
          moodBefore: widget.task.moodBefore,
          moodAfter: widget.task.moodAfter,
          isMilestone: widget.task.isMilestone,
          relatedQuestId: widget.task.relatedQuestId,
          obsidianLink: widget.task.obsidianLink,
          outputLevel: widget.task.outputLevel,
        );
      }
      if (mounted && (saved.syncStatus != 'synced' || _creationPending)) {
        FxNotice.showContent(context, const Text('已保存在本机，等待同步'));
      }
      widget.onChanged();
      if (mounted) _close();
    } catch (e) {
      if (!mounted) return;
      // A timed-out create may already be stored remotely. Disable a second
      // create attempt unless the data layer explicitly confirmed no write.
      final uncertain = widget.isCreating
          ? (e is! TaskCreateException || !e.confirmedNotCreated)
          : (e is! TaskUpdateException || !e.confirmedNotUpdated);
      final partial = widget.isCreating && _createdParent != null;
      setState(() {
        _saving = false;
        _writeResultUnknown = uncertain;
        if (partial) {
          _creationStatus = '父任务已创建，子任务已确认 ${_createdChildren.length}/${_draftChildren.length}。'
              + (uncertain ? '剩余结果未确认，请关闭后核对，避免重复创建。' : '其余未创建，可继续添加。');
        }
      });
      if (partial) widget.onChanged();
      if (!mounted) return;
      FxNotice.showContent(
        context,
        Text(_creationStatus ?? (uncertain
            ? '任务变更结果未确认，请关闭后核对，避免重复操作'
            : widget.isCreating
                ? '创建失败，请检查输入后重试'
                : '修改未生效，请检查后重试')),
      );
    }
  }

  Future<void> _delete() async {
    if (widget.writeBlocked || _saving || _hierarchyBusy || _hierarchyPending || _writeResultUnknown || widget.isCreating) return;
    final confirmed = await FxDialog.confirm(
      context: context,
      title: '删除任务',
      content: widget.task.subtaskCount > 0
          ? '删除「${widget.task.title}」？直属子任务将保留为普通任务。'
          : '确定删除「${widget.task.title}」吗？',
      confirmText: '删除',
      destructive: true,
    );
    if (confirmed != true || !mounted || _saving || _hierarchyBusy || _hierarchyPending) return;
    setState(() => _saving = true);
    final notice = FxNotice.capture(context);
    final task = widget.task;
    try {
      await DataService().deleteTask(task.id, null);
      widget.onChanged();
      if (!mounted) return;
      _close();
      notice.clear();
      notice.showContent(
        Text('已删除「${task.title}」'),
        action: task.parentTaskId != null || task.subtaskCount > 0 ? null : FxNoticeAction(
          label: '撤销',
          onPressed: () async {
            try {
              await DataService().createTask(
                listId: task.listId,
                title: task.title,
                description: task.description,
                priority: task.priority,
                dueDate: task.dueDate,
                dueTime: task.dueTime,
                repeatType: task.repeatType,
                repeatInterval: task.repeatInterval,
                repeatDays: task.repeatDays,
                reminderAt: task.reminderAt,
                reminderAdvanceMinutes: task.reminderAdvanceMinutes,
                tagIds: task.tags.map((tag) => tag.id).toList(),
                systemTagId: task.systemTagId,
                taskType: task.taskType,
                moodBefore: task.moodBefore,
                moodAfter: task.moodAfter,
                isMilestone: task.isMilestone,
                relatedQuestId: task.relatedQuestId,
                obsidianLink: task.obsidianLink,
                outputLevel: task.outputLevel,
              );
              widget.onChanged();
            } catch (_) {}
          },
        ),
        duration: const Duration(seconds: 8),
        placement: FxNoticePlacement.undo,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _writeResultUnknown = e is! TaskUpdateException || !e.confirmedNotUpdated;
        });
      }
      notice.showContent(Text(e is TaskUpdateException && e.confirmedNotUpdated
          ? '删除未生效，请刷新核对'
          : '删除结果未确认，请关闭并核对'));
    }
  }

  TimeOfDay? _parseTime(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final parts = raw.split(':');
    if (parts.length < 2) return null;
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null) return null;
    return TimeOfDay(hour: hour, minute: minute);
  }

  String _timeLabel(TimeOfDay value) =>
      '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';

  String _dateLabel(DateTime value) =>
      '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
}
