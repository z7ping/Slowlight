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

  test('preview distinguishes optional, required, duplicate, incompatible and stale mappings', () {
    final draft = mapped();
    expect(draft.fieldMappingState(remote, 'title'), DailyTodoMappingState.mapped);
    expect(draft.fieldMappingState(remote, 'category'), DailyTodoMappingState.optionalUnmapped);
    expect(draft.validate(remote), isNull);
    draft.fields.remove('date');
    expect(draft.fieldMappingState(remote, 'date'), DailyTodoMappingState.requiredUnmapped);
    expect(draft.validate(remote), isNotNull);
    draft.fields['date'] = 'fldDate';
    draft.fields['category'] = 'fldTitle';
    expect(draft.fieldMappingState(remote, 'title'), DailyTodoMappingState.duplicate);
    expect(draft.fieldMappingState(remote, 'category'), DailyTodoMappingState.duplicate);
    expect(draft.validate(remote), isNotNull);
    draft.fields['category'] = 'fldDate';
    expect(draft.fieldMappingState(remote, 'category'), DailyTodoMappingState.incompatible);
    draft.fields['category'] = 'removed';
    expect(draft.fieldMappingState(remote, 'category'), DailyTodoMappingState.stale);
    draft.fields.remove('category');
    expect(draft.validate(remote), isNull);
  });

  test('status preview validates option IDs and highlights both duplicate rows', () {
    final draft = mapped();
    draft.statuses['completed'] = 'opt1';
    expect(draft.statusMappingState(remote, 'pending'), DailyTodoMappingState.duplicate);
    expect(draft.statusMappingState(remote, 'completed'), DailyTodoMappingState.duplicate);
    expect(draft.validate(remote), isNotNull);
    draft.statuses['completed'] = 'removed';
    expect(draft.statusMappingState(remote, 'completed'), DailyTodoMappingState.stale);
    draft.statuses.remove('completed');
    expect(draft.statusMappingState(remote, 'completed'), DailyTodoMappingState.requiredUnmapped);
    draft.fields.remove('status');
    expect(draft.statusMappingState(remote, 'pending'), DailyTodoMappingState.unavailable);
    draft.fields['status'] = 'fldStatus';
    draft.statuses['completed'] = 'opt2';
    expect(draft.validate(remote), isNull);
  });

}
