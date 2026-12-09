import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../db/local_db.dart';
import '../db/local_product_core_schema.dart';
import '../models/dimension.dart';
import '../models/reflection_entry.dart';
import '../models/review_window.dart';
import '../services/auth_service.dart';
import '../services/api/reflection_api.dart';
import '../services/api/review_api.dart';
import '../services/cloud_sync_coordinator.dart';
import '../services/data_mode_manager.dart';
import '../services/data_change_events.dart';
import '../utils/habit_record_key.dart';
import 'cloud_reflection_cache_repository.dart';

/// Reflection / Observation 的统一数据边界。
///
/// Local Data → SQLite；Cloud Data → Server-first + account-scoped Cloud Cache。
/// 反思是用户解释自己数据的第一方数据，不属于 AI 配置，也不依赖 AI。
class ReflectionRepository {
  final CloudReflectionCacheRepository _cloudCache =
      CloudReflectionCacheRepository();

  Future<ReflectionEntry> create({
    required String content,
    String entryType = 'reflection',
    String? questionId,
    String? dimensionKey,
    Map<String, dynamic> context = const {},
    List<int> tagIds = const [],
  }) => _create(content:content,entryType:entryType,questionId:questionId,
    dimensionKey:dimensionKey,context:context,tagIds:tagIds);

  static Future<void> _assertScope(ReviewWindow? window,int generation) async {
    if(window==null)return;
    final mode=DataModeManager();
    if(mode.generation!=generation||mode.isCloud!=window.isCloud||!window.calendarCurrent){
      throw StateError('回顾账号或日历已变化');
    }
    if(window.isCloud){
      final account=await AuthService.captureCloudAccountId();
      final user=await AuthService.getUser();
      if(mode.generation!=generation||!mode.isCloud||account!=window.accountId||
          user?.id!=account||user?.timezone!=window.accountTimezone){
        throw StateError('回顾账号或日历已变化');
      }
    }
  }

  Future<ReflectionEntry> createForReview(ReviewWindow window,String content) {
    if(window.includesFuture)throw StateError('未来周期不可保存回应');
    return _create(content:content,questionId:window.responseQuestionId,scope:window,
      context:{
        'source':window.period==ReviewPeriod.week?'weekly_review':'period_review',
        'period':window.period.name,'period_start':window.firstDay,
        'period_end':window.naturalLastDay,
        if(window.period==ReviewPeriod.week)...{
          'week_start':window.firstDay,'week_end':window.naturalLastDay,
        },
      });
  }

  /// Only an exact confirmed response may be edited; Cloud edits are
  /// server-first and never become another create intent.
  Future<ReflectionEntry> updateReviewResponse(ReviewWindow window, ReflectionEntry base,
      String content,{String? questionId}) async {
    final generation=DataModeManager().generation;
    final text=content.trim(), revision=base.revision;
    bool matches(ReflectionEntry entry)=>questionId==null
        ? _matchesReview(entry,window) : _matchesQuestion(entry,questionId,window);
    if(window.includesFuture||base.id<=0||revision==null||DateTime.tryParse(revision)==null||
        !matches(base)||text.isEmpty||utf8.encode(text).length>256*1024||
        (questionId!=null&&(window.period!=ReviewPeriod.today||window.dayOf(DateTime.now())!=window.firstDay))){
      throw StateError('回应身份或版本未确认');
    }
    await _assertScope(window,generation);
    if(window.isCloud){
      final saved=await ReflectionApi.updateContent(base.id,text,revision,expectedAccountId:window.accountId!);
      await _assertScope(window,generation);
      if(saved.id!=base.id||!matches(saved)||saved.content!=text||
          saved.revision==null||DateTime.tryParse(saved.revision!)==null||
          !saved.createdAt.isAtSameMomentAs(base.createdAt))throw const FormatException('更新回执未确认');
      await _cloudCache.cacheRemote([saved],expectedAccountId:window.accountId);
      await _assertScope(window,generation);
      DataChangeEvents().publish(DataChangeDomain.workspace);
      return saved;
    }
    await LocalProductCoreSchema.ensureReady();
    final db=await LocalDb().database;
    return DataChangeEvents().afterLocalWrite(()=>db.transaction((txn) async{
      await _assertScope(window,generation);
      final rows=await txn.query('reflections',where:"id = ? AND deleted_at IS NULL AND entry_type = 'reflection'",
        whereArgs:[base.id],limit:1);
      if(rows.length!=1||!matches(_fromLocalRow(rows.single))||
          rows.single['updated_at']!=revision||rows.single['content']!=base.content){
        throw StateError('回应版本已变化，请核对');
      }
      if(text==base.content)return _fromLocalRow(rows.single);
      final previous=DateTime.parse(revision);
      var now=DateTime.now().toUtc();
      if(!now.isAfter(previous))now=previous.toUtc().add(const Duration(microseconds:1));
      final changed=await txn.update('reflections',{'content':text,'updated_at':now.toIso8601String()},
        where:'id = ? AND updated_at = ? AND deleted_at IS NULL',whereArgs:[base.id,revision]);
      if(changed!=1)throw StateError('回应版本已变化，请核对');
      await _assertScope(window,generation);
      return _fromLocalRow((await txn.query('reflections',where:'id = ?',whereArgs:[base.id])).single);
    }));
  }

  /// An exact same-account, same-day lookup, not an inference from a capped
  /// recent history list. Older responses to a repeating rule do not suppress it.
  Future<ReflectionEntry?> findTodayQuestionResponse(String questionId,{String? expectedDay}) async {
    final generation=DataModeManager().generation;
    final window=await ReviewApi.resolveWindow(ReviewPeriod.today);
    if(expectedDay!=null&&expectedDay!=window.firstDay)throw StateError('日期已变化，请重新读取今日提问');
    final found=await _findTodayQuestionResponse(questionId,window,generation);
    if(window.dayOf(DateTime.now())!=window.firstDay)throw StateError('日期已变化，请重新读取今日提问');
    return found;
  }

  static bool _matchesQuestion(ReflectionEntry entry,String questionId,ReviewWindow window) =>
      entry.id!=0&&entry.entryType=='reflection'&&entry.questionId==questionId&&
      entry.content.trim().isNotEmpty&&
      (entry.context['question_day']!=null?entry.context['question_day']==window.firstDay:window.utcRange.contains(entry.createdAt));

  Future<ReflectionEntry?> _findTodayQuestionResponse(String questionId,ReviewWindow window,int generation) async {
    if(questionId.trim().isEmpty)throw ArgumentError('问题身份缺失');
    await _assertScope(window,generation);
    final start=window.utcRange.localStart.toUtc(),end=window.utcRange.localEnd.toUtc();
    if(!window.isCloud){
      await LocalProductCoreSchema.ensureReady();
      final db=await LocalDb().database;
      final rows=await db.query('reflections',where:"deleted_at IS NULL AND entry_type = 'reflection' AND question_id = ? AND created_at >= ? AND created_at < ?",
        whereArgs:[questionId,start.toIso8601String(),end.toIso8601String()],orderBy:'created_at DESC, id DESC',limit:1);
      await _assertScope(window,generation);
      return rows.isEmpty?null:_fromLocalRow(rows.first);
    }
    final pending=await _cloudCache.pendingByQuestionId(questionId,expectedAccountId:window.accountId,start:start,end:end,questionDay:window.firstDay);
    await _assertScope(window,generation);
    try{
      // A delayed Cloud sync can save yesterday's response after midnight.
      // Read by exact rule ID and use the saved question_day, falling back
      // to creation time only for legacy records without that field.
      final seen=<int>{};
      for(var offset=0;offset<10000;offset+=100){
        final remote=await ReflectionApi.recent(limit:100,offset:offset,questionId:questionId,expectedAccountId:window.accountId);
        await _assertScope(window,generation);
        if(remote.length>100||remote.any((entry)=>entry.id<=0||entry.entryType!='reflection'||
            entry.questionId!=questionId||!seen.add(entry.id))){
          throw const FormatException('今日回应查询结果未确认');
        }
        final matches=remote.where((e)=>_matchesQuestion(e,questionId,window));
        if(matches.isNotEmpty){
          final entry=matches.first;
          await _cloudCache.cacheRemote([entry],expectedAccountId:window.accountId);
          await _assertScope(window,generation);
          return entry;
        }
        if(remote.length<100)return pending;
      }
      throw const FormatException('回应历史查询超出安全范围');
    }catch(error){
      await _assertScope(window,generation);
      if(pending!=null&&_matchesQuestion(pending,questionId,window)&&_isTransientNetworkError(error))return pending;
      rethrow;
    }
  }

  Future<ReflectionEntry> _create({
    required String content,
    String entryType='reflection',String? questionId,String? dimensionKey,
    Map<String,dynamic> context=const {},List<int> tagIds=const [],
    ReviewWindow? scope,
  }) async {
    final generation=DataModeManager().generation;
    if(scope!=null)await _assertScope(scope,generation);
    final isQuestion=scope==null&&entryType=='reflection'&&(questionId?.isNotEmpty??false)&&
        (context['source']=='today'||context['source']=='review');
    final questionWindow=isQuestion?await ReviewApi.resolveWindow(ReviewPeriod.today):null;
    final effectiveScope=scope??questionWindow;
    if(effectiveScope!=null)await _assertScope(effectiveScope,generation);
    final normalized = content.trim();
    if (normalized.isEmpty) throw ArgumentError('反思内容不能为空');
    if (tagIds.length > 64 || tagIds.any((id) => id <= 0)) {
      throw ArgumentError.value(tagIds, 'tagIds', '最多 64 个有效标签 ID');
    }
    final uniqueTagIds = tagIds.toSet().toList(growable: false);
    // One opaque identity must survive a lost direct POST response and its
    // offline queued replay; the server already deduplicates client_request_id.
    final clientRequestId = questionWindow!=null?'question:${questionWindow.firstDay}:$questionId':
        ReflectionApi.periodClientRequestId(questionId) ?? 'reflection:${createHabitRecordKey()}';
    if(questionWindow!=null){
      if(clientRequestId.length>100)throw StateError('问题身份过长');
      if(context['question_day']!=null&&context['question_day']!=questionWindow.firstDay)throw StateError('日期已变化，请重新读取今日提问');
      final existing=await _findTodayQuestionResponse(questionId!,questionWindow,generation);
      if(questionWindow.dayOf(DateTime.now())!=questionWindow.firstDay)throw StateError('日期已变化，请重新读取今日提问');
      if(existing!=null){
        if(existing.content!=normalized)throw StateError('今天已有回应，请先核对');
        return existing;
      }
      context={...context,'question_day':questionWindow.firstDay};
    }
    final type = _normalizeEntryType(entryType);
    final key = _normalizeDimensionKey(dimensionKey);
    if (DataModeManager().isLocal) {
      return DataChangeEvents().afterLocalWrite(() => _createLocal(
        content: normalized,
        entryType: type,
        questionId: questionId,
        dimensionKey: key,
        context: context,
        tagIds: uniqueTagIds,scope:effectiveScope,generation:generation,questionWindow:questionWindow,
      ));
    }

    try {
      final remote = await ReflectionApi.create(
        content: normalized,
        entryType: type,
        questionId: questionId,
        dimensionKey: key,
        context: context,
        tagIds: uniqueTagIds,
        clientRequestId: clientRequestId,expectedAccountId:effectiveScope?.accountId,
      );
      if(effectiveScope!=null)await _assertScope(effectiveScope,generation);
      if(scope!=null&&(!_matchesReview(remote,scope)||remote.content!=normalized||remote.id<=0)){
        throw const FormatException('保存回应回执未确认');
      }
      if(questionWindow!=null&&(!_matchesQuestion(remote,questionId!,questionWindow)||remote.content!=normalized||remote.id<=0)){
        throw const FormatException('今日回应回执未确认');
      }
      await _cloudCache.cacheRemote([remote],expectedAccountId:effectiveScope?.accountId);
      if(effectiveScope!=null)await _assertScope(effectiveScope,generation);
      return remote;
    } catch (error) {
      if (!_isTransientNetworkError(error)) rethrow;
      if(effectiveScope!=null)await _assertScope(effectiveScope,generation);
      final pending = await _cloudCache.createPending(
        content: normalized,
        entryType: type,
        questionId: questionId,
        dimensionKey: key,
        context: context,
        tagIds: uniqueTagIds,
        clientRequestId: clientRequestId,expectedAccountId:effectiveScope?.accountId,
      );
      if(effectiveScope!=null)await _assertScope(effectiveScope,generation);
      await CloudSyncCoordinator().refreshStandalonePendingCount();
      unawaited(CloudSyncCoordinator().syncNow());
      return pending;
    }
  }

  Future<List<ReflectionEntry>> recent({int limit = 20}) async {
    final safeLimit = limit.clamp(1, 100).toInt();
    if (DataModeManager().isLocal) return _recentLocal(safeLimit);

    try {
      final remote = await ReflectionApi.recent(limit: safeLimit);
      await _cloudCache.cacheRemote(remote);
      // 从 cache 返回，确保尚未补交的离线 Reflection 不会因在线 GET 而暂时消失。
      return _cloudCache.recent(limit: safeLimit);
    } catch (error) {
      if (!_isTransientNetworkError(error)) rethrow;
      return _cloudCache.recent(limit: safeLimit);
    }
  }

  /// Search first-party history, not just recent(100).
  /// Bounded results are marked incomplete when more exist.
  Future<({List<ReflectionEntry> entries, bool complete})> searchContent(
      String keyword) async {
    final term = keyword.trim();
    if (term.isEmpty || term.runes.length > 200) {
      throw ArgumentError.value(keyword, 'keyword', '关键词应为 1–200 字');
    }
    final literal = term.toLowerCase()
        .replaceAll('!', '!!')
        .replaceAll('%', '!%')
        .replaceAll('_', '!_');
    if (DataModeManager().isLocal) {
      await LocalProductCoreSchema.ensureReady();
      final db = await LocalDb().database;
      final rows = await db.query(
        'reflections',
        where: "deleted_at IS NULL AND LOWER(content) LIKE ? ESCAPE '!'",
        whereArgs: ['%$literal%'],
        orderBy: 'created_at DESC, id DESC',
        limit: 501,
      );
      return (
        entries: rows.take(500).map(_fromLocalRow).toList(growable: false),
        complete: rows.length <= 500,
      );
    }

    final fetched = <ReflectionEntry>[];
    try {
      final ids = <int>{};
      const pageSize = 100;
      for (var offset = 0; offset <= 500; offset += pageSize) {
        final page = await ReflectionApi.recent(
          search: term,
          offset: offset,
          limit: pageSize,
        );
        // An old server may ignore the keyword and return unrelated data.
        if (page.any((entry) =>
            entry.id <= 0 ||
            !entry.content.toLowerCase().contains(term.toLowerCase()) ||
            !ids.add(entry.id))) {
          throw const FormatException('服务端不支持完整历史检索');
        }
        fetched.addAll(page);
        if (page.length < pageSize) {
          await _cloudCache.cacheRemote(fetched);
          final pending = await _cloudCache.searchContent(
            term, pendingOnly: true,
          );
          final merged = <int, ReflectionEntry>{
            // Local unsynced observations must remain reachable even when
            // the remote 500-entry result cap is hit.
            for (final entry in pending) entry.id: entry,
            for (final entry in fetched) entry.id: entry,
          };
          return (
            entries: merged.values.take(500).toList(growable: false),
            complete: merged.length <= 500,
          );
        }
        if (fetched.length == 500) break;
      }
      final pending = await _cloudCache.searchContent(
        term, pendingOnly: true,
      );
      final merged = <int, ReflectionEntry>{
        for (final entry in pending) entry.id: entry,
        for (final entry in fetched) entry.id: entry,
      };
      return (
        entries: merged.values.take(500).toList(growable: false),
        complete: false,
      );
    } catch (error) {
      if (!_isTransientNetworkError(error) && error is! FormatException) {
        rethrow;
      }
      final cached = await _cloudCache.searchContent(term);
      final merged = <int, ReflectionEntry>{
        for (final entry in cached) entry.id: entry,
        for (final entry in fetched) entry.id: entry,
      };
      return (
        entries: merged.values.take(500).toList(growable: false),
        complete: false,
      );
    }
  }

  /// Exact civil-calendar month rather than an unreliable recent(100)
  /// sample. A Cloud cache fallback is explicitly incomplete.
  Future<({List<ReflectionEntry> entries, bool complete})> month(
      DateTime month) async {
    final start = DateTime(month.year, month.month).toUtc();
    final end = DateTime(month.year, month.month + 1).toUtc();
    if (DataModeManager().isLocal) {
      await LocalProductCoreSchema.ensureReady();
      final db = await LocalDb().database;
      final rows = await db.query(
        'reflections',
        where: 'deleted_at IS NULL AND created_at >= ? AND created_at < ?',
        whereArgs: [
          start.toIso8601String(),
          end.toIso8601String(),
        ],
        orderBy: 'created_at DESC, id DESC',
      );
      return (
        entries: rows.map(_fromLocalRow).toList(growable: false),
        complete: true,
      );
    }

    final fetched = <ReflectionEntry>[];
    try {
      final fetchedIds = <int>{};
      const pageSize = 100;
      for (var offset = 0; ; offset += pageSize) {
        if (offset >= 100000) {
          throw StateError('单月观察记录数量超出安全分页范围');
        }
        final page = await ReflectionApi.recent(
          limit: pageSize,
          offset: offset,
          startAt: start,
          endAt: end,
        );
        // Detect older Cloud endpoints which do not recognize ranges.
        if (page.any((item) =>
            item.createdAt.isBefore(start) ||
            !item.createdAt.isBefore(end))) {
          throw const FormatException('服务器未返回指定月份的观察记录');
        }
        if (page.any((item) => !fetchedIds.add(item.id))) {
          throw const FormatException('日历观察分页未推进，不能确认完整历史');
        }
        fetched.addAll(page);
        if (page.length < pageSize) break;
      }
      await _cloudCache.cacheRemote(fetched);
      final pending = await _cloudCache.month(
        start, end, pendingOnly: true,
      );
      final byId = <int, ReflectionEntry>{
        for (final entry in fetched) entry.id: entry,
        for (final entry in pending) entry.id: entry,
      };
      return (entries: byId.values.toList(growable: false), complete: true);
    } catch (error) {
      if (!_isTransientNetworkError(error) && error is! FormatException) {
        rethrow;
      }
      // Old or malformed pagination cannot prove a complete month. Keep
      // confirmed cache facts but mark the calendar source as incomplete.
      final cached = await _cloudCache.month(start, end);
      final confirmed = <int, ReflectionEntry>{
        for (final entry in cached) entry.id: entry,
        // Preserve valid pages fetched before the failed network request.
        for (final entry in fetched) entry.id: entry,
      };
      return (
        entries: confirmed.values.toList(growable: false),
        complete: false,
      );
    }
  }

  /// Exact period lookup. Never infer absence from a recent(100) window.
  /// A successful Cloud GET is required before an absent response is trusted.
  Future<ReflectionEntry?> findPeriodResponse(
    String questionId, {
    String? legacyWeekStart,
    String? legacyWeekEnd,
  }) => _findPeriodResponse(questionId,legacyWeekStart:legacyWeekStart,legacyWeekEnd:legacyWeekEnd);

  static bool _matchesReview(ReflectionEntry entry,ReviewWindow window)=>
      entry.entryType=='reflection'&&entry.id!=0&&entry.content.trim().isNotEmpty&&
      (entry.questionId==window.responseQuestionId||
       (window.period==ReviewPeriod.week&&(entry.questionId??'').isEmpty&&
        entry.context['source']=='weekly_review'&&entry.context['week_start']==window.firstDay&&
        entry.context['week_end']==window.naturalLastDay));

  Future<ReflectionEntry?> findForReview(ReviewWindow window) async {
    final entry=await _findPeriodResponse(window.responseQuestionId,scope:window,
      legacyWeekStart:window.period==ReviewPeriod.week?window.firstDay:null,
      legacyWeekEnd:window.period==ReviewPeriod.week?window.naturalLastDay:null);
    if(entry!=null&&!_matchesReview(entry,window))throw const FormatException('周期回应身份未确认');
    return entry;
  }

  Future<ReflectionEntry?> _findPeriodResponse(String questionId,{
    String? legacyWeekStart,String? legacyWeekEnd,ReviewWindow? scope,
  }) async {
    final generation=DataModeManager().generation;
    if(scope!=null)await _assertScope(scope,generation);
    if (questionId.trim().isEmpty) {
      throw ArgumentError.value(questionId, 'questionId');
    }
    if (DataModeManager().isLocal) {
      final entry=await _findLocalPeriodResponse(
        questionId,
        legacyWeekStart: legacyWeekStart,
        legacyWeekEnd: legacyWeekEnd,
      );
      if(scope!=null)await _assertScope(scope,generation);
      return entry;
    }
    final List<ReflectionEntry> remote;
    try {
      remote=await ReflectionApi.recent(
        limit:1,questionId:questionId,legacyWeekStart:legacyWeekStart,
        legacyWeekEnd:legacyWeekEnd,expectedAccountId:scope?.accountId);
    } catch(error){
      if(scope==null||!_isTransientNetworkError(error))rethrow;
      await _assertScope(scope,generation);
      final pending=await _cloudCache.pendingByQuestionId(questionId,expectedAccountId:scope.accountId);
      await _assertScope(scope,generation);
      // A pending fact can be displayed offline; absence never authorizes a write.
      if(pending==null)rethrow;
      return pending;
    }
    if(scope!=null)await _assertScope(scope,generation);
    if(scope!=null&&(remote.length>1||remote.any((entry)=>entry.id<=0||!_matchesReview(entry,scope)))){
      throw const FormatException('周期回应身份未确认');
    }
    await _cloudCache.cacheRemote(remote,expectedAccountId:scope?.accountId);
    if(scope!=null)await _assertScope(scope,generation);
    if (remote.isNotEmpty) return remote.first;
    // The server returned no confirmed response, but an offline submission
    // can still be pending in the account-scoped cache.
    final pending=await _cloudCache.pendingByQuestionId(questionId,expectedAccountId:scope?.accountId);
    if(scope!=null)await _assertScope(scope,generation);
    return pending;
  }

  Future<ReflectionEntry?> _findLocalPeriodResponse(
    String questionId, {
    String? legacyWeekStart,
    String? legacyWeekEnd,
  }) async {
    await LocalProductCoreSchema.ensureReady();
    final db = await LocalDb().database;
    final legacy = legacyWeekStart != null && legacyWeekEnd != null;
    final rows = await db.query(
      'reflections',
      where: legacy
          ? 'deleted_at IS NULL AND entry_type = \'reflection\' AND (question_id = ? OR '
              '((question_id IS NULL OR question_id = \'\') AND '
              'entry_type = ? AND context_json LIKE ? AND '
              'context_json LIKE ? AND context_json LIKE ?))'
          : 'deleted_at IS NULL AND entry_type = \'reflection\' AND question_id = ?',
      whereArgs: legacy
          ? [
              questionId,
              'reflection',
              '%"source":"weekly_review"%',
              '%"week_start":"$legacyWeekStart"%',
              '%"week_end":"$legacyWeekEnd"%',
            ]
          : [questionId],
      orderBy: 'created_at DESC, id DESC',
      limit: 1,
    );
    return rows.isEmpty ? null : _fromLocalRow(rows.first);
  }

  Future<ReflectionEntry> _createLocal({
    required String content,
    required String entryType,
    String? questionId,
    String? dimensionKey,
    required Map<String, dynamic> context,
    required List<int> tagIds,
    ReviewWindow? scope,required int generation,ReviewWindow? questionWindow,
  }) async {
    await LocalProductCoreSchema.ensureReady();
    final db = await LocalDb().database;
    final now = DateTime.now().toUtc().toIso8601String();
    return db.transaction((txn) async {
      if(scope!=null)await _assertScope(scope,generation);
      if(questionWindow!=null){
        final rows=await txn.query('reflections',where:"deleted_at IS NULL AND entry_type = 'reflection' AND question_id = ? AND created_at >= ? AND created_at < ?",
          whereArgs:[questionId,questionWindow.utcRange.startUtc,questionWindow.utcRange.endUtc],orderBy:'created_at DESC, id DESC',limit:1);
        if(rows.isNotEmpty){final found=_fromLocalRow(rows.first);if(found.content!=content)throw StateError('今天已有回应，请先核对');return found;}
      }
      if(ReflectionApi.periodClientRequestId(questionId)!=null){
        final rows=await txn.query('reflections',where:"deleted_at IS NULL AND entry_type = ? AND question_id = ?",
          whereArgs:[entryType,questionId],orderBy:'created_at DESC, id DESC',limit:1);
        if(rows.isNotEmpty){
          final found=_fromLocalRow(rows.first);
          if(found.content!=content)throw StateError('已有周期回应，请先核对');
          return found;
        }
      }
      if (tagIds.isNotEmpty) {
        final placeholders = List.filled(tagIds.length, '?').join(',');
        final matches = await txn.rawQuery(
          'SELECT id FROM tags WHERE id IN ($placeholders)',
          tagIds,
        );
        if (matches.length != tagIds.length) {
          throw StateError('标签不存在，观察记录未保存');
        }
      }
      if(scope!=null)await _assertScope(scope,generation);
      final id = await txn.insert('reflections', {
        'entry_type': entryType,
        'question_id': questionId,
        'dimension_key': dimensionKey,
        'content': content,
        'context_json': jsonEncode(context),
        'created_at': now,
        'updated_at': now,
      });
      for (final tagId in tagIds) {
        await txn.insert('reflection_tags', {
          'reflection_id': id,
          'tag_id': tagId,
        });
      }
      return ReflectionEntry(
        id: id,
        entryType: entryType,
        questionId: questionId,
        dimensionKey: dimensionKey,
        content: content,
        context: context,
        createdAt: DateTime.parse(now).toLocal(),
        revision: now,
      );
    });
  }

  Future<List<ReflectionEntry>> _recentLocal(int limit) async {
    await LocalProductCoreSchema.ensureReady();
    final db = await LocalDb().database;
    final rows = await db.query(
      'reflections',
      where: 'deleted_at IS NULL',
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return rows.map(_fromLocalRow).toList();
  }

  ReflectionEntry _fromLocalRow(Map<String, Object?> row) {
    Map<String, dynamic> context = const {};
    try {
      final decoded = jsonDecode(row['context_json'] as String? ?? '{}');
      if (decoded is Map) context = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return ReflectionEntry(
      id: row['id'] as int,
      entryType: row['entry_type'] as String? ?? 'reflection',
      questionId: row['question_id'] as String?,
      dimensionKey: row['dimension_key'] as String?,
      content: row['content'] as String? ?? '',
      context: context,
      createdAt: DateTime.parse(row['created_at'] as String).toLocal(),
      revision: row['updated_at'] as String?,
    );
  }

  bool _isTransientNetworkError(Object error) {
    if (error is TimeoutException ||
        error is SocketException ||
        error is http.ClientException) {
      return true;
    }
    final text = error.toString().toLowerCase();
    return text.contains('socketexception') ||
        text.contains('timeoutexception') ||
        text.contains('failed host lookup') ||
        text.contains('connection refused') ||
        text.contains('connection reset') ||
        text.contains('network is unreachable') ||
        text.contains('clientexception');
  }

  String _normalizeEntryType(String value) {
    final normalized = value.trim().isEmpty ? 'reflection' : value.trim();
    if (normalized != 'reflection' && normalized != 'observation') {
      throw ArgumentError('entryType 仅支持 reflection / observation');
    }
    return normalized;
  }

  String? _normalizeDimensionKey(String? value) {
    final normalized = value?.trim();
    if (normalized == null || normalized.isEmpty) return null;
    if (DimensionKey.fromValue(normalized) == null) {
      throw ArgumentError('无效的观察维度: $normalized');
    }
    return normalized;
  }
}
