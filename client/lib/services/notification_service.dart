import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:local_notifier/local_notifier.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

import '../brand.dart';
import '../models/task.dart';
import '../models/habit_schedule_rule.dart';
import '../models/habit_occurrence.dart';
import '../models/habit_timezone_policy.dart';
import '../repositories/habit_repository.dart';
import 'api_service.dart';
import 'auth_service.dart';
import 'data_mode_manager.dart';
import 'data_service.dart';

class NotificationService {
  static final NotificationService _instance = NotificationService._();
  factory NotificationService() => _instance;
  NotificationService._();

  static const _androidChannelId = 'slowlight_reminders';
  static const _androidIcon = '@mipmap/ic_launcher';

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  bool _androidNotificationDenied = false;
  final Map<int, Timer> _desktopPending = <int, Timer>{};

  /// 是否是桌面端（Windows/macOS/Linux，排除 Web）
  bool get _isDesktop => !kIsWeb && {
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.linux,
  }.contains(defaultTargetPlatform);

  /// 用户设置的跳转回调（外部可注入，便于测试）
  void Function(int taskId)? onTaskTap;

  /// 通知点击后暂存的任务 ID（HomeScreen 启动后检查并跳转）
  static int? pendingTaskId;

  /// 初始化通知服务
  Future<void> init() async {
    if (_initialized) return;

    // Web 平台不支持本地通知，直接跳过
    if (kIsWeb) {
      _initialized = true;
      return;
    }

    if (_isDesktop) {
      await LocalNotifier.instance.setup(
        appName: kTechnicalAppName,
      );
    } else {
      // 移动端：使用 flutter_local_notifications
      // 初始化时区
      tz.initializeTimeZones();
      // Schedule absolute instants in UTC. The OS supplied DateTime retains
      // the device's civil timezone, including future DST changes; a fixed
      // Shanghai location would shift notifications for other users.
      tz.setLocalLocation(tz.UTC);

      const androidSettings = AndroidInitializationSettings(_androidIcon);
      const iosSettings = DarwinInitializationSettings(
        requestAlertPermission: true,
        requestBadgePermission: true,
        requestSoundPermission: true,
      );

      const settings = InitializationSettings(
        android: androidSettings,
        iOS: iosSettings,
      );

      await _plugin.initialize(
        settings,
        onDidReceiveNotificationResponse: _onMobileNotificationTapped,
      );

      // 请求普通通知权限（Android 13+）。精确闹钟属于独立特殊权限，
      // 不在启动时强行跳转系统设置；调度时若未授权则自动降级为非精确提醒。
      if (defaultTargetPlatform == TargetPlatform.android) {
        final granted = await _plugin
            .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
            ?.requestNotificationsPermission();
        _androidNotificationDenied = granted == false;
      }
    }

    _initialized = true;
  }

  /// 移动端通知点击回调
  void _onMobileNotificationTapped(NotificationResponse response) {
    final action = response.actionId;
    final payload = response.payload;

    if (action == 'snooze_5' && payload != null) {
      final taskId = int.tryParse(payload.replaceFirst('task_', ''));
      if (taskId != null) _snooze(taskId, 5);
    } else if (action == 'snooze_15' && payload != null) {
      final taskId = int.tryParse(payload.replaceFirst('task_', ''));
      if (taskId != null) _snooze(taskId, 15);
    } else if (payload != null && payload.startsWith('task_')) {
      final taskId = int.tryParse(payload.replaceFirst('task_', ''));
      if (taskId != null) {
        pendingTaskId = taskId;
        onTaskTap?.call(taskId);
      }
    }
  }

  /// 延迟提醒
  Future<void> _snooze(int taskId, int minutes, {String? taskTitle}) async {
    final scheduledTime = DateTime.now().add(Duration(minutes: minutes));
    await scheduleNotification(
      // Desktop can reuse the task's timer slot, so cancel(taskId) also
      // cancels a deferred reminder. Keep Android's existing ID contract.
      id: _isDesktop ? taskId : taskId + 100000,
      title: '📋 任务提醒（延迟 $minutes 分钟）',
      body: taskTitle ?? '稍后提醒的任务',
      scheduledTime: scheduledTime,
      payload: 'task_$taskId',
    );
  }

  /// 立即发送通知
  Future<void> showNotification({
    required int id,
    required String title,
    required String body,
    String? payload,
  }) async {
    if (_isDesktop) {
      final taskId = payload != null && payload.startsWith('task_')
          ? int.tryParse(payload.substring('task_'.length))
          : null;
      final canSnooze =
          defaultTargetPlatform == TargetPlatform.windows && taskId != null;
      // A new native identifier per Windows task toast prevents callbacks
      // registered for a previous toast from acting on a later reminder.
      final notification = LocalNotification(
        identifier: canSnooze ? null : 'task_$id',
        title: title,
        body: body,
        actions: canSnooze
            ? [
                LocalNotificationAction(text: '5 分钟后'),
                LocalNotificationAction(text: '15 分钟后'),
              ]
            : null,
      );
      var handled = false;
      notification.onClick = () {
        if (handled || taskId == null) return;
        handled = true;
        pendingTaskId = taskId;
        onTaskTap?.call(taskId);
      };
      if (canSnooze && taskId != null) {
        notification.onClickAction = (index) async {
          if (handled || (index != 0 && index != 1)) return;
          handled = true;
          try {
            await _snooze(taskId, index == 0 ? 5 : 15, taskTitle: body);
          } catch (e) {
            handled = false;
            debugPrint('[Notification] snooze scheduling failed: ${e.runtimeType}');
          }
        };
      }
      await notification.show();
    } else {
      const androidDetails = AndroidNotificationDetails(
        _androidChannelId,
        '任务提醒',
        channelDescription: '所行映我任务截止提醒',
        icon: _androidIcon,
        importance: Importance.high,
        priority: Priority.high,
        showWhen: true,
        actions: [
          AndroidNotificationAction('snooze_5', '5 分钟后', showsUserInterface: false),
          AndroidNotificationAction('snooze_15', '15 分钟后', showsUserInterface: false),
        ],
      );
      const iosDetails = DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      );
      const details = NotificationDetails(
        android: androidDetails,
        iOS: iosDetails,
      );
      await _plugin.show(id, title, body, details, payload: payload);
    }
  }

  Future<AndroidScheduleMode> _androidScheduleMode() async {
    if (defaultTargetPlatform != TargetPlatform.android) {
      return AndroidScheduleMode.exactAllowWhileIdle;
    }
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    final canExact = await android?.canScheduleExactNotifications();
    return canExact == false
        ? AndroidScheduleMode.inexactAllowWhileIdle
        : AndroidScheduleMode.exactAllowWhileIdle;
  }

  /// 定时通知
  static tz.TZDateTime toScheduleInstant(DateTime planned) =>
      tz.TZDateTime.from(planned.toUtc(), tz.UTC);

  Future<void> scheduleNotification({
    required int id,
    required String title,
    required String body,
    required DateTime scheduledTime,
    String? payload,
  }) async {
    if (_isDesktop) {
      // Cancel old desktop reminder when the same ID is rescheduled.
      _desktopPending.remove(id)?.cancel();
      final delay = scheduledTime.difference(DateTime.now());
      if (delay.isNegative) return;
      _desktopPending[id] = Timer(delay, () async {
        _desktopPending.remove(id);
        await showNotification(id: id, title: title, body: body, payload: payload);
        // Refill habit slots only after a habit notification. Deferring a
        // task must not requery or reschedule unrelated habit reminders.
        if (payload != null && payload.startsWith('habit_')) {
          try { await scheduleHabitReminders(); } catch (e) {
            debugPrint('[Notification] failed to refill habit reminders: ' + e.runtimeType.toString());
          }
        }
      });
    } else {
      final tzTime = toScheduleInstant(scheduledTime);
      if (tzTime.isBefore(tz.TZDateTime.now(tz.local))) {
        await showNotification(id: id, title: title, body: body, payload: payload);
        return;
      }
      const androidDetails = AndroidNotificationDetails(
        _androidChannelId,
        '任务提醒',
        channelDescription: '所行映我任务截止提醒',
        icon: _androidIcon,
        importance: Importance.high,
        priority: Priority.high,
        showWhen: true,
        actions: [
          AndroidNotificationAction('snooze_5', '5 分钟后', showsUserInterface: false),
          AndroidNotificationAction('snooze_15', '15 分钟后', showsUserInterface: false),
        ],
      );
      const iosDetails = DarwinNotificationDetails(
        presentAlert: true,
        presentBadge: true,
        presentSound: true,
      );
      const details = NotificationDetails(
        android: androidDetails,
        iOS: iosDetails,
      );
      await _plugin.zonedSchedule(
        id,
        title,
        body,
        tzTime,
        details,
        androidScheduleMode: await _androidScheduleMode(),
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
        payload: payload,
      );
    }
  }

  /// 取消指定通知
  Future<void> cancel(int id) async {
    _desktopPending.remove(id)?.cancel();
    if (!_isDesktop) {
      await _plugin.cancel(id);
      await _plugin.cancel(id + 100000);
    }
    // local_notifier 不支持取消已显示的通知
  }

  /// 取消所有通知
  Future<void> cancelAll() async {
    for (final timer in _desktopPending.values) { timer.cancel(); }
    _desktopPending.clear();
    if (!_isDesktop) {
      await _plugin.cancelAll();
    }
  }

  int _habitNotificationId(int habitId, int index) =>
      1100000000 + (habitId.abs() % 1000000) * 16 + index;

  Future<void> cancelHabitReminders(int habitId) async {
    for (var i=0;i<8;i++) { await cancel(_habitNotificationId(habitId,i)); }
  }

  /// Reminders are independent of logs. Android schedules OS notifications,
  /// Windows uses cancellable in-process timers.
  Future<void> scheduleHabitReminders() async {
    await init();
    final habits = await HabitRepository().getAll();
    if (_androidNotificationDenied && habits.any((h) =>
        h.scheduleRule['reminder_mode'] == 'daily' ||
        h.scheduleRule['reminder_mode'] == 'schedule')) {
      throw StateError('系统通知权限未开启，请在 Android 设置中允许应用发送提醒');
    }
    final now = DateTime.now();
    final cloud = DataModeManager().isCloud;
    final accountZone = cloud ? (await AuthService.getUser())?.timezone : null;
    HabitTimezoneMismatch? blocked;
    for (final habit in habits) {
      await cancelHabitReminders(habit.id);
      if (habit.scheduleRule.isEmpty) continue; // Legacy remains unchanged.
      final rule = HabitScheduleRule.fromJson(habit.scheduleRule, legacyFrequency:habit.frequency);
      if (rule.validationError != null || rule.reminderMode=='off') continue;
      if (cloud) {
        try {
          HabitTimezonePolicy.requireCompatibleDeviceCalendar(accountZone);
        } on HabitTimezoneMismatch catch (error) {
          // Do not schedule an incorrect recurring reminder in a different
          // calendar. The habit remains recorded; scheduling is independent.
          blocked = error;
          continue;
        }
      }
      final planned=<DateTime>[];
      if (rule.reminderMode=='daily') {
        final p=HabitScheduleRule.minute(rule.reminderTime);
        for (var day=0;day<9&&planned.length<8;day++) {
          final at=DateTime(now.year,now.month,now.day+day,p~/60,p%60);
          if(at.isAfter(now))planned.add(at);
        }
      } else if (rule.reminderMode=='schedule') {
        planned.addAll(rule.nextAfter(now, count:8));
      }
      final cancelled = habit.cancelledOccurrenceKeys.toSet();
      planned.removeWhere((at) =>
          cancelled.contains('day:${HabitScheduleRule.dayKey(at)}') ||
          (rule.reminderMode == 'schedule' && rule.unit == 'hour' &&
              cancelled.contains(HabitOccurrence.slotKey(at))));
      for(var i=0;i<planned.length;i++) {
        await scheduleNotification(
          id:_habitNotificationId(habit.id,i),
          title:'习惯提醒',
          body:habit.name,
          scheduledTime:planned[i],
          payload:'habit_'+habit.id.toString(),
        );
      }
    }
    if (blocked != null) {
      throw HabitTimezoneMismatch(
          '云端账号与设备时区不一致；不兼容的习惯提醒已暂停，请核对账号时区');
    }
  }

  /// 检查并调度待提醒任务
  Future<void> cancelTaskReminder(int id, {required int generation}) async {
    if (kIsWeb || id <= 0 || generation != DataModeManager().generation) return;
    try {
      await init();
      if (generation == DataModeManager().generation) await cancel(id);
    } catch (e) {
      debugPrint('[Notification] task cancellation failed: ${e.runtimeType}');
    }
  }

  Future<void> refreshTaskReminder(Task task, {required int generation}) async {
    if (kIsWeb || task.id <= 0 || generation != DataModeManager().generation) return;
    try {
      await init();
      if (generation != DataModeManager().generation) return;
      final at = task.reminderAt;
      if (!task.isPending || at == null || !at.isAfter(DateTime.now())) {
        await cancel(task.id);
        return;
      }
      final advance = task.reminderAdvanceMinutes;
      final suffix = advance > 0 ? '（提前 ${advance}分钟）' : '';
      await scheduleNotification(id: task.id, title: '任务提醒$suffix',
          body: task.title, scheduledTime: at, payload: 'task_${task.id}');
    } catch (e) {
      debugPrint('[Notification] task reminder failed: ${e.runtimeType}');
    }
  }

  Future<void> checkAndScheduleReminders() async {
    try {
      final generation = DataModeManager().generation;
      final tasks = await DataService().getAllTasks();
      if (generation != DataModeManager().generation) return;
      for (final task in tasks) {
        if (generation != DataModeManager().generation) return;
        await refreshTaskReminder(task, generation: generation);
      }
    } catch (e) {
      debugPrint('[Notification] reminder scheduling failed: ${e.runtimeType}');
    }
    try {
      await scheduleHabitReminders();
    } catch (e) {
      debugPrint('[Notification] habit reminder scheduling failed: ${e.runtimeType}');
    }
  }
}
