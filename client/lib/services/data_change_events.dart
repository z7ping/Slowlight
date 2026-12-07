import 'dart:async';

enum DataChangeDomain { dailyKnowledge, workspace }

/// In-process invalidations; repositories remain the authoritative read path.
class DataChangeEvents {
  static final DataChangeEvents _instance = DataChangeEvents._();
  factory DataChangeEvents() => _instance;
  DataChangeEvents._();

  final _changes = StreamController<DataChangeDomain>.broadcast();
  Stream<DataChangeDomain> get changes => _changes.stream;
  void publish(DataChangeDomain domain) => _changes.add(domain);
  void revalidate() {
    for (final domain in DataChangeDomain.values) {
      publish(domain);
    }
  }
}
