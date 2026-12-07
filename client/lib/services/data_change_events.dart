import 'dart:async';
import 'data_mode_manager.dart';

enum DataChangeDomain { dailyKnowledge, workspace, sessions, records }

/// In-process invalidations; repositories remain the authoritative read path.
class DataChangeEvents {
  static final DataChangeEvents _instance = DataChangeEvents._();
  factory DataChangeEvents() => _instance;
  DataChangeEvents._();

  final _changes = StreamController<({DataChangeDomain domain, int generation})>.broadcast();
  Stream<DataChangeDomain> get changes => _changes.stream
      .where((event) => event.generation == DataModeManager().generation)
      .map((event) => event.domain);
  void publish(DataChangeDomain domain) =>
      _changes.add((domain: domain, generation: DataModeManager().generation));
  void revalidate() {
    publish(DataChangeDomain.dailyKnowledge);
    publish(DataChangeDomain.workspace);
    publish(DataChangeDomain.sessions);
    // Records require confirmed projection pull before notifying readers.
  }

  Future<T> afterLocalWrite<T>(Future<T> Function() write,
      {DataChangeDomain domain = DataChangeDomain.workspace}) async {
    final mode = DataModeManager();
    final generation = mode.generation;
    final local = mode.isLocal;
    final result = await write();
    if (local && mode.isLocal && generation == mode.generation) publish(domain);
    return result;
  }
}
