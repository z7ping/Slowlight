import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/services/migration_service.dart';

void main() {
  test('迁移回执必须恰好覆盖原快照 ID，不允许注入额外映射', () {
    final rows = [{'id': 1}, {'id': 2}];
    expect(() => MigrationService.requireExactMapping(rows, {'1': 101, '2': 102}),
        returnsNormally);
    expect(() => MigrationService.requireExactMapping(rows, {'1': 101}),
        throwsStateError);
    expect(() => MigrationService.requireExactMapping(rows, {'1': 101, '2': 102, '9': 109}),
        throwsStateError);
    expect(() => MigrationService.requireExactMapping([], {'9': 109}), throwsStateError);
    expect(() => MigrationService.requireExactMapping([{'id': 1}, {'id': 1}], {'1': 101}),
        throwsStateError);
  });

  test('X11 迁移回执只能恢复到执行迁移时的云端账号', () {
    expect(() => MigrationService.requireRecoveryAccount(25, 25),
        returnsNormally);
    expect(() => MigrationService.requireRecoveryAccount(25, 26),
        throwsStateError);
    expect(() => MigrationService.requireRecoveryAccount(25, null),
        throwsStateError);
    // Legacy rows have no account binding: never guess their owner.
    expect(() => MigrationService.requireRecoveryAccount(null, 25),
        throwsStateError);
    expect(() => MigrationService.requireRecoveryAccount(0, 25),
        throwsStateError);
  });
}
