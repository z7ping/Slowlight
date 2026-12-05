import 'dart:convert';

import '../api_service.dart';
import '../data_mode_manager.dart';
import '../http_util.dart';
import '../local_today_review_service.dart';
import '../local_today_timeline_service.dart';
import '../../models/today_timeline_item.dart';
import '../../models/review_window.dart';
import '../../models/review_core_facts.dart';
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

  static Future<ReviewCoreFacts> getCoreFacts(ReviewWindow window) async {
    final mode=DataModeManager();
    final generation=mode.generation;
    Future<bool> valid() async {
      if(mode.generation!=generation||mode.isCloud!=window.isCloud)return false;
      if(!window.isCloud)return true;
      final account=await AuthService.captureCloudAccountId();
      final user=await AuthService.getUser();
      return mode.generation==generation&&mode.isCloud&&
          account==window.accountId&&user?.id==account&&
          user?.timezone==window.accountTimezone;
    }
    if(!await valid())throw StateError('回顾账号或日历已变化');
    if(!window.isCloud) {
      final result=await LocalTodayTimelineService().getCoreFacts(window);
      if(!await valid())throw StateError('回顾数据模式已变化');
      return result;
    }
    ApiService.validateCloudEndpoint();
    final headers=await ApiService.authHeaders();
    if(!await valid()||headers['Authorization']==null) {
      throw StateError('回顾账号或凭据已变化');
    }
    final uri=Uri.parse('${ApiService.baseUrl}/review/today/timeline')
        .replace(queryParameters:window.query);
    final response=await HttpUtil.get(uri,headers:headers,timeout:ApiService.getTimeout);
    if(!await valid())throw StateError('回顾账号或日历已变化');
    if(response.statusCode!=200||response.bodyBytes.length>16*1024) {
      throw StateError('周期事实读取未确认');
    }
    final json=jsonDecode(response.body);
    if(json is! Map<String,dynamic>)throw const FormatException('周期事实响应无效');
    return ReviewCoreFacts.fromJson(window,json);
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
