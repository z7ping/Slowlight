import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/services/data_change_events.dart';

void main() {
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
