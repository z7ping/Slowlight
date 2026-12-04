import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/daily_todo_draft.dart';

void main() {
  final remote = <Map<String, dynamic>>[
    {'field_id': 'fldTitle', 'field_name': '改名后的事项', 'type': 1},
    {'field_id': 'fldDate', 'field_name': '计划日', 'type': 5},
    {'field_id': 'fldStatus', 'field_name': '进展', 'type': 3,
      'property': {'options': [
        {'id': 'opt1', 'name': '未做'},
        {'id': 'opt2', 'name': '已做'},
        {'id': 'opt3', 'name': '不做'},
      ]}},
  ];
  DailyTodoDraft mapped() {
    final draft = DailyTodoDraft();
    draft.fields.addAll({'title': 'fldTitle', 'date': 'fldDate', 'status': 'fldStatus'});
    draft.statuses.addAll({'pending': 'opt1', 'completed': 'opt2', 'cancelled': 'opt3'});
    return draft;
  }

  test('exact IDs survive field and option renames, without changing habits', () {
    final source = mapped();
    final target = DailyTodoDraft()..habits[42] = {'HabitID': 42};
    expect(target.importMapping(source.exportMapping('baseA', 'tblA'), 'baseA', 'tblA', remote), isNull);
    expect(target.fields, source.fields);
    expect(target.statuses, source.statuses);
    expect(target.habits.keys, [42]);
    expect(target.toConfig()['Mapping']['TitleField'], 'fldTitle');
  });

  test('wrong target or stale ID rejects without changing draft', () {
    final draft = mapped();
    final exported = draft.exportMapping('baseA', 'tblA');
    expect(draft.importMapping(exported, 'baseB', 'tblA', remote), isNotNull);
    (exported['field_ids'] as Map)['title'] = 'removed';
    expect(draft.importMapping(exported, 'baseA', 'tblA', remote), isNotNull);
    expect(draft.fields['title'], 'fldTitle');
    expect(draft.statuses['pending'], 'opt1');
  });
}
