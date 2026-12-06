import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/services/notification_service.dart';

void main() {
  testWidgets('Windows native task actions defer once and retain the title',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('local_notifier');
    const codec = StandardMethodCodec();
    final shown = <Map<dynamic, dynamic>>[];
    final service = NotificationService();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'notify') {
        shown.add(Map<dynamic, dynamic>.from(call.arguments as Map));
      }
      return true;
    });
    try {

      Future<void> activate(Map<dynamic, dynamic> toast, int index) async {
        await messenger.handlePlatformMessage(
          channel.name,
          codec.encodeMethodCall(MethodCall('onLocalNotificationClickAction', {
            'notificationId': toast['identifier'],
            'actionIndex': index,
          })),
          (_) {},
        );
      }

      await service.init();
      await service.showNotification(
        id: 42, title: '任务提醒', body: '汇总资料', payload: 'task_42',
      );
      expect(shown.single['actions'], [
        {'type': 'button', 'text': '5 分钟后'},
        {'type': 'button', 'text': '15 分钟后'},
      ]);
      final original = shown.single;
      await activate(original, 2); // Unknown action must be ignored.
      await activate(original, 0);
      await activate(original, 1); // A duplicate callback must not replace 5 min.
      await tester.pump(const Duration(minutes: 4, seconds: 50));
      expect(shown, hasLength(1));
      await tester.pump(const Duration(seconds: 15));
      expect(shown, hasLength(2));
      expect(shown.last['body'], '汇总资料');
      expect(shown.last['title'], contains('延迟 5 分钟'));
      expect(shown.last['identifier'], isNot(original['identifier']));
      expect(NotificationService.pendingTaskId, isNull);

      await activate(shown.last, 1);
      await tester.pump(const Duration(minutes: 14, seconds: 50));
      expect(shown, hasLength(2));
      await tester.pump(const Duration(seconds: 15));
      expect(shown, hasLength(3));
      expect(shown.last['title'], contains('延迟 15 分钟'));
      expect(shown.last['body'], '汇总资料');
      await activate(shown.last, 0);
      await service.cancel(42);
      await tester.pump(const Duration(minutes: 6));
      expect(shown, hasLength(3));

      await service.showNotification(
        id: 99, title: '习惯提醒', body: '喝水', payload: 'habit_99',
      );
      expect(shown.last['actions'], isEmpty);
    } finally {
      await service.cancelAll();
      service.onTaskTap = null;
      NotificationService.pendingTaskId = null;
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
