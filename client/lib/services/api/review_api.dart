import 'dart:convert';

import '../api_service.dart';
import '../data_mode_manager.dart';
import '../http_util.dart';
import '../local_today_review_service.dart';
import '../local_today_timeline_service.dart';
import '../../models/today_timeline_item.dart';
import '../../models/review_window.dart';
import '../../models/review_core_facts.dart';
import '../../models/review_trend.dart';
import '../../models/review_overview.dart';
import '../../models/review_timeline.dart';
import '../../models/tag.dart';
import '../../repositories/tag_repository.dart';
import '../local_review_timeline.dart';
import '../../repositories/record_repository.dart';
import '../reminder_local.dart';
import '../cloud_record_capability.dart';
import '../auth_service.dart';
import '../review_local_service.dart';
import 'analytics_api.dart';

/// Review 的唯一数据入口。
///
/// 页面只描述“我要回顾什么”，不再自己判断 Local / Cloud。
class ReviewApi {
  const ReviewApi._();

  static Future<Map<String, dynamic>> getTodayReview() async {
    if (DataModeManager().isLocal) {
      return LocalTodayReviewService().computeTodayReview();
    }
    return _getJson('/review/today');
  }

  static Future<List<TodayTimelineItem>> getTodayTimeline() async =>
      (await getPeriodTimeline()).items;

  /// One Local/Cloud evidence contract for today, this week and rolling
  /// 30 days. Observation count is not derived from the capped event list.
  static Future<ReviewPeriodTimeline> getPeriodTimeline({
    String period = 'today',
    int offset = 0,
    int limit = 40,
  }) async {
    if (period != 'today' && period != 'week' && period != 'month') {
      throw ArgumentError.value(period, 'period', 'Unsupported review period');
    }
    if (offset < 0 || offset > 1000000 || limit < 1 || limit > 40) {
      throw RangeError('Invalid review timeline page');
    }
    if (DataModeManager().isLocal) {
      return LocalTodayTimelineService().getPeriodTimeline(
        period: period, offset: offset, limit: limit,
      );
    }
    final data = await _getJson(
      '/review/today/timeline?period=$period&offset=$offset&limit=$limit',
    );
    return ReviewPeriodTimeline.fromJson(data);
  }

  /// Resolve once per request/screen selection, so a refresh crossing
  /// midnight cannot shift one source or comparison into another period.
  static Future<ReviewWindow> resolveWindow(ReviewPeriod period, {
    DateTime? now, String? customStart, String? customEnd,
  }) async {
    final instant=now??DateTime.now();
    final mode=DataModeManager();
    final generation=mode.generation;
    if(mode.isLocal) {
      return ReviewWindow.resolve(period,now:instant,
          customStart:customStart,customEnd:customEnd);
    }
    final account=await AuthService.captureCloudAccountId();
    final user=await AuthService.getUser();
    if(account==null||user==null||user.id!=account||user.timezone==null||
        !mode.isCloud||mode.generation!=generation) {
      throw StateError('云端账号或时区未确认');
    }
    return ReviewWindow.resolve(period,now:instant,accountId:account,
        accountTimezone:user.timezone,customStart:customStart,customEnd:customEnd);
  }

  static Future<bool> _windowValid(ReviewWindow window,int generation) async {
    final mode=DataModeManager();
    if(mode.generation!=generation||mode.isCloud!=window.isCloud)return false;
    if(!window.isCloud)return window.calendarCurrent;
    final account=await AuthService.captureCloudAccountId();
    final user=await AuthService.getUser();
    return mode.generation==generation&&mode.isCloud&&
        account==window.accountId&&user?.id==account&&
        user?.timezone==window.accountTimezone;
  }

  static Future<Map<String,dynamic>> _readCloudWindow(ReviewWindow window,
      String projection,int generation,{Map<String,String>? query,int maxBytes=16*1024}) async {
    ApiService.validateCloudEndpoint();
    final headers=await ApiService.authHeaders();
    if(!await _windowValid(window,generation)||headers['Authorization']==null) {
      throw StateError('回顾账号或凭据已变化');
    }
    final uri=Uri.parse('${ApiService.baseUrl}/review/today/timeline')
        .replace(queryParameters:query??window.queryFor(projection));
    final response=await HttpUtil.get(uri,headers:headers,timeout:ApiService.getTimeout);
    if(!await _windowValid(window,generation))throw StateError('回顾账号或日历已变化');
    if(response.statusCode!=200||response.bodyBytes.length>maxBytes) {
      throw StateError('周期事实读取未确认');
    }
    final json=jsonDecode(response.body);
    if(json is! Map<String,dynamic>)throw const FormatException('周期事实响应无效');
    return json;
  }

  static Future<ReviewTrend> getTrend(ReviewWindow window) async {
    final generation=DataModeManager().generation;
    if(!await _windowValid(window,generation))throw StateError('回顾账号或日历已变化');
    final read=window.trendReadWindow;
    final result=read==null?ReviewTrend.fromRows(window,const []):window.isCloud
      ? ReviewTrend.fromJson(window,await _readCloudWindow(read,'core_trend',generation,
          query:{...read.queryFor('core_trend'),'bucket_days':window.trendBucketDays.toString()}))
      : await LocalTodayTimelineService().getTrend(window);
    if(!await _windowValid(window,generation))throw StateError('回顾账号或日历已变化');
    return result;
  }

  static Future<ReviewCoreFacts> getCoreFacts(ReviewWindow window) async {
    final generation=DataModeManager().generation;
    if(!await _windowValid(window,generation))throw StateError('回顾账号或日历已变化');
    final result=window.isCloud
        ? ReviewCoreFacts.fromJson(window,await _readCloudWindow(window,'core_counts',generation))
        : await LocalTodayTimelineService().getCoreFacts(window);
    if(!await _windowValid(window,generation))throw StateError('回顾账号或日历已变化');
    return result;
  }

  static Future<ReviewExtendedFacts> getExtendedFacts(ReviewWindow window) async {
    final generation=DataModeManager().generation;
    Future<bool> valid()=>_windowValid(window,generation);
    if(!await valid())throw StateError('回顾账号或日历已变化');
    if(window.isCloud) {
      // Existing preview gate stays closed by default. Read authoritative
      // server aggregates, not a locally cached/pending record projection.
      if(!RecordRepository.available)return ReviewExtendedFacts.notEnabled;
      ReviewExtendedFacts result;
      try {
        final caps=await CloudRecordCapability.requirePreview(window.accountId!,valid:valid);
        if(caps.restHistoryVersion!=1)throw StateError('休息读取协议未确认');
        result=ReviewExtendedFacts.fromJson(window,
            await _readCloudWindow(window,'extended_counts',generation));
      } catch (_) {
        result=ReviewExtendedFacts.unavailable;
      }
      if(!await valid())throw StateError('回顾账号或日历已变化');
      return result;
    }

    Future<({ReviewMeasure output,ReviewMeasure summary})> records() async {
      try {
        final repo=await RecordRepository.open();
        final counts=await repo.reviewCounts(window.firstDay,window.lastDay);
        return (output:ReviewMeasure(counts.outputs,ReviewCoverage.confirmed),
            summary:ReviewMeasure(counts.summaries,ReviewCoverage.confirmed));
      } catch (_) {
        return (output:const ReviewMeasure.unavailable(),summary:const ReviewMeasure.unavailable());
      }
    }

    Future<ReviewMeasure> rests() async {
      try {
        final range=window.utcRange;
        final result=await ReminderLocal().actualRests(range.localStart,range.localEnd);
        final seconds=result.rows.fold<int>(0,(total,row)=>total+row.seconds);
        return ReviewMeasure(result.rows.length,
            result.complete?ReviewCoverage.confirmed:ReviewCoverage.partial,seconds:seconds);
      } catch (_) {
        return const ReviewMeasure.unavailable();
      }
    }

    final recordFuture=records(), restFuture=rests();
    final counts=await recordFuture, rest=await restFuture;
    if(!await valid())throw StateError('回顾数据模式已变化');
    return ReviewExtendedFacts(output:counts.output,summary:counts.summary,rest:rest);
  }

  /// Preserve successfully read sources when another source fails; a mode
  /// or account change invalidates the entire response instead.
  static Future<ReviewOverview> getOverview(ReviewWindow window) async {
    final generation=DataModeManager().generation;
    if(!await _windowValid(window,generation))throw StateError('回顾账号或日历已变化');
    Future<ReviewCoreFacts?> core() async {
      try { return await getCoreFacts(window); }
      catch (_) { return null; }
    }
    final results=await Future.wait<Object?>([core(),getExtendedFacts(window)]);
    if(!await _windowValid(window,generation))throw StateError('回顾账号或日历已变化');
    return ReviewOverview(window,results[0] as ReviewCoreFacts?,
        results[1] as ReviewExtendedFacts);
  }

  /// Open once for a filter/period selection. Preview capability failure
  /// preserves native facts and makes extended coverage explicitly unknown.
  /// Subsequent pages stay in the same scope until the user refreshes.
  static Future<ReviewTimelineSelection> openTimeline(ReviewWindow window,{
    String? kind,int? tagId,
  }) async {
    final generation=DataModeManager().generation;
    if((kind!=null&&!ReviewTimelineSelection.kinds.contains(kind))||
        (tagId!=null&&tagId<=0))throw ArgumentError('Invalid review filter');
    Future<bool> valid()=>_windowValid(window,generation);
    if(!await valid())throw StateError('回顾账号或日历已变化');
    var coverage=ReviewCoverage.confirmed;
    if(window.isCloud) {
      coverage=ReviewCoverage.notEnabled;
      if(RecordRepository.available) {
        coverage=ReviewCoverage.unavailable;
        try {
          final caps=await CloudRecordCapability.requirePreview(window.accountId!,valid:valid);
          if(caps.restHistoryVersion==1)coverage=ReviewCoverage.protocolOnly;
        } catch (_) {
          // No implicit fallback to a stale cache or to another account.
        }
      }
    }
    if(!await valid())throw StateError('回顾账号或日历已变化');
    return ReviewTimelineSelection(window,kind:kind,tagId:tagId,
        extendedCoverage:coverage,modeGeneration:generation);
  }

  /// TagRepository uses SQLite IDs in Local and server IDs in Cloud,
  /// exactly the namespace required by the timeline filter.
  static Future<List<Tag>> getWindowTags(ReviewWindow window) async {
    final generation=DataModeManager().generation;
    if(!await _windowValid(window,generation))throw StateError('回顾账号或日历已变化');
    final tags=window.isCloud?await ApiService.getTags():await TagRepository().getTags();
    if(!await _windowValid(window,generation))throw StateError('回顾账号或日历已变化');
    final ids=<int>{};
    if(tags.any((tag)=>tag.id<=0||!ids.add(tag.id))) {
      throw const FormatException('标签身份未确认');
    }
    return tags;
  }

  static Future<ReviewTimelinePage> getTimelinePage(ReviewTimelineSelection selection,{
    int limit=40,ReviewTimelineCursor? before,
  }) async {
    selection.validatePage(limit,before);
    final window=selection.window,generation=selection.modeGeneration;
    if(!await _windowValid(window,generation))throw StateError('回顾账号或日历已变化');
    if(window.isCloud&&selection.includesExtended&&!RecordRepository.available) {
      throw StateError('云端记录尚未开放');
    }
    final ReviewTimelinePage page;
    if(!selection.includesNative&&!selection.includesExtended) {
      // This is not a confirmed empty source. The selection carries its
      // unavailable/notEnabled coverage so UI must present that state.
      page=ReviewTimelinePage.fromRows(selection,const [],limit:limit,hasMore:false,before:before);
    } else if(window.isCloud) {
      final data=await _readCloudWindow(window,'timeline',generation,
          query:selection.query(limit,before),maxBytes:512*1024);
      page=ReviewTimelinePage.fromJson(selection,data,limit:limit,before:before);
    } else {
      page=await LocalReviewTimeline.load(selection,limit:limit,before:before);
    }
    if(!await _windowValid(window,generation))throw StateError('回顾账号或日历已变化');
    return page;
  }

  static Future<Map<String, dynamic>> getTasksReview({int days = 7}) async {
    if (DataModeManager().isLocal) {
      return ReviewLocalService().computeTasksReview(days);
    }
    return _getJson('/review/tasks?days=$days');
  }

  static Future<Map<String, dynamic>> getOutputStats({String period = 'week'}) {
    return AnalyticsApi.getOutputStats(period: period);
  }

  static Future<Map<String, dynamic>> _getJson(String path) async {
    final headers = await ApiService.authHeaders();
    final response = await HttpUtil.get(
      Uri.parse('${ApiService.baseUrl}$path'),
      headers: headers,
    ).timeout(ApiService.getTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception('获取回顾数据失败: ${response.statusCode}');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map) throw StateError('Review API response must be object');
    return Map<String, dynamic>.from(decoded);
  }
}
