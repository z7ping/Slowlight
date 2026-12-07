import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/services/data_change_events.dart';
import 'package:slowlight/services/data_mode_manager.dart';

void main() {
  test('queued event from obsolete generation is not delivered', () async {
    final bus = DataChangeEvents();
    final events = <DataChangeDomain>[];
    final sub = bus.changes.listen(events.add);
    try {
      bus.publish(DataChangeDomain.workspace);
      DataModeManager().resetForTesting();
      bus.publish(DataChangeDomain.sessions);
      await Future<void>.delayed(Duration.zero);
      expect(events, [DataChangeDomain.sessions]);
    } finally {
      await sub.cancel();
    }
  });

  test('failed writes never publish, cloud writes are not mislabeled local', () async {
    DataModeManager().resetForTesting();
    final bus = DataChangeEvents();
    final events = <DataChangeDomain>[];
    final sub = bus.changes.listen(events.add);
    try {
      await expectLater(bus.afterLocalWrite<int>(() async => throw StateError('failed')), throwsStateError);
      expect(await bus.afterLocalWrite(() async => 7),7);
      await Future<void>.delayed(Duration.zero);
      expect(events,isEmpty);
    } finally {
      await sub.cancel();
    }
  });

  test('domain invalidation and reconnect revalidation share one event bus', () async {
    final bus = DataChangeEvents();
    final events = <DataChangeDomain>[];
    final sub = bus.changes.listen(events.add);
    try {
      bus.publish(DataChangeDomain.workspace);
      await Future<void>.delayed(Duration.zero);
      expect(events, [DataChangeDomain.workspace]);
      events.clear();
      bus.revalidate();
      await Future<void>.delayed(Duration.zero);
      expect(events, [DataChangeDomain.dailyKnowledge, DataChangeDomain.workspace, DataChangeDomain.sessions]);
    } finally {
      await sub.cancel();
    }
  });
}
