import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slowlight/models/daily_knowledge.dart';
import 'package:slowlight/models/record_draft.dart';
import 'package:slowlight/services/data_change_events.dart';
import 'package:slowlight/repositories/daily_knowledge_repository.dart';
import 'package:slowlight/widgets/dashboard/daily_knowledge_section.dart';
import '../support/fx_test_host.dart';

class _Repo implements DailyKnowledgeRepository {
  final rows = <int, DailyKnowledgeItem>{};
  _Repo() {
    for (final id in [1,2]) {
      rows[id] = DailyKnowledgeItem(id: id, draft: DailyKnowledgeDraft(
        source: 'test', externalId: '$id', publishDay: recordDay(DateTime.now()),
        title: '知识 $id', category: '测试', summary: '摘要', body: '正文', minutes: 2),
        saved: false, read: false, decision: '', revision: 1);
    }
  }
  @override
  bool get isLocal => true;
  @override
  Future<void> verify() async {}
  @override
  Future<void> ingest(DailyKnowledgeDraft draft) async {}
  @override
  Future<DailyKnowledgeItem> get(int id, String day) async => rows[id]!;
  @override
  Future<List<DailyKnowledgeItem>> list(String day, {String view = 'queue', int? beforeId}) async =>
    rows.values.where((i) => (view != 'queue' || i.decision.isEmpty) &&
      (view != 'saved' || i.saved) && (beforeId == null || i.id < beforeId)).toList()
      ..sort((a,b) => view == 'queue' ? a.id.compareTo(b.id) : b.id.compareTo(a.id));
  @override
  Future<DailyKnowledgeItem> change(DailyKnowledgeChange value) async {
    final prior = rows[value.prior.id]!;
    final updated = DailyKnowledgeItem(id: prior.id, draft: prior.draft, saved: value.saved,
      read: value.read, decision: value.decision, revision: prior.revision + (value.unchanged ? 0 : 1));
    rows[prior.id] = updated;
    return updated;
  }
}

void main() {
  testWidgets('Windows 知识历史使用公共固定标题、X 与页尾', (tester) async {
    final repo = _Repo();
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(body: Center(
      child: SizedBox(width: 340, child: DailyKnowledgeSection(
        mobile: false, refreshTick: 0, openRepository: () async => repo))))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('历史与收藏'));
    await tester.pumpAndSettle();
    final close = find.byKey(const ValueKey('fx.dialog.close'));
    expect(close, findsOneWidget);
    expect(find.byKey(const ValueKey('fx.dialog.title')), findsOneWidget);
    expect(find.byKey(const ValueKey('fx.dialog.footer')), findsOneWidget);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(close, findsNothing);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });
  testWidgets('exhausted queue rotates through history', (tester) async {
    final repo = _Repo();
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(body: Center(
      child: SizedBox(width: 340, child: DailyKnowledgeSection(
        mobile: false, refreshTick: 0, openRepository: () async => repo))))));
    await tester.pumpAndSettle();
    for (final id in [2, 1, 2]) {
      await tester.tap(find.byKey(const ValueKey('knowledge.skip')));
      await tester.pumpAndSettle();
      expect(find.text('知识 $id'), findsOneWidget);
      expect(find.text('暂无知识内容'), findsNothing);
    }
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });
  testWidgets('change notification refreshes candidates without changing current', (tester) async {
    final repo = _Repo()..rows.remove(2);
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(body: Center(
      child: SizedBox(width: 340, child: DailyKnowledgeSection(
        mobile: false, refreshTick: 0, openRepository: () async => repo))))));
    await tester.pumpAndSettle();
    repo.rows[2] = _Repo().rows[2]!;
    DataChangeEvents().publish(DataChangeDomain.dailyKnowledge);
    await tester.pumpAndSettle();
    expect(find.text('知识 1'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('knowledge.skip')));
    await tester.pumpAndSettle();
    expect(find.text('知识 2'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });
  testWidgets('single knowledge remains visible after save and undo', (tester) async {
    final repo = _Repo()..rows.remove(2);
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(body: Center(
      child: SizedBox(width: 340, child: DailyKnowledgeSection(
        mobile: false, refreshTick: 0, openRepository: () async => repo))))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('knowledge.save')));
    await tester.pumpAndSettle();
    expect(repo.rows[1]!.saved, isTrue);
    expect(find.text('知识 1'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(repo.rows[1]!.saved, isFalse);
    expect(find.text('知识 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  testWidgets('Windows reading module uses available lines and keeps its height', (tester) async {
    final repo = _Repo();
    final prior = repo.rows[1]!;
    repo.rows[1] = DailyKnowledgeItem(id: prior.id, draft: DailyKnowledgeDraft(
      source: 'test', externalId: '1', publishDay: prior.draft.publishDay,
      title: '知识 1', category: '测试', summary: List.filled(20, '这是需要充分展示的知识内容。').join(),
      body: '正文', minutes: 2), saved: false, read: false, decision: '', revision: 1);
    await tester.pumpWidget(buildFxTestHost(home: Scaffold(body: Center(
      child: SizedBox(width: 340, child: DailyKnowledgeSection(
        mobile: false, refreshTick: 0, openRepository: () async => repo))))));
    await tester.pumpAndSettle();
    final module = find.byKey(const ValueKey('today.section.knowledge'));
    final preview = find.byKey(const ValueKey('knowledge.preview'));
    expect(tester.getSize(module).height, 280);
    expect(tester.widget<Text>(preview).maxLines, greaterThan(2));
    expect(find.text('2 分钟阅读'), findsOneWidget);
    expect(find.text('换一篇'), findsOneWidget);
    expect(tester.getTopLeft(find.text('知识 1')).dy,
      lessThan(tester.getTopLeft(find.text('测试')).dy));
    await tester.tap(find.byKey(const ValueKey('knowledge.skip')));
    await tester.pumpAndSettle();
    expect(find.text('知识 2'), findsOneWidget);
    expect(tester.getSize(module).height, 280);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(tester.getSize(module).height, 280);
    expect(find.text('知识 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeFxTestHost(tester);
  });

  for (final mobile in [false, true]) {
    testWidgets('knowledge swipe and button undo mobile=$mobile', (tester) async {
      final repo = _Repo();
      await tester.pumpWidget(buildFxTestHost(home: Scaffold(body: Center(
        child: SizedBox(width: 340, child: DailyKnowledgeSection(
          mobile: mobile, refreshTick: 0, openRepository: () async => repo))))));
      await tester.pumpAndSettle();
      expect(find.text('知识 1'), findsOneWidget);
      await tester.drag(find.text('知识 1'), const Offset(120, 0));
      await tester.pumpAndSettle();
      expect(repo.rows[1]!.saved, isTrue);
      expect(find.text('知识 2'), findsOneWidget);
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(repo.rows[1]!.saved, isFalse);
      expect(find.text('知识 1'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('knowledge.skip')));
      await tester.pumpAndSettle();
      expect(repo.rows[1]!.decision, 'skip');
      expect(find.text('知识 2'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeFxTestHost(tester);
    });
  }
}
