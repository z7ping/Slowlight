import 'package:timezone/timezone.dart' as tz;

import '../utils/local_time_boundary.dart';
import 'record_draft.dart';
import 'habit_timezone_policy.dart';

enum ReviewPeriod { today, week, month, quarter, year, custom }

/// Civil dates are represented internally as UTC *date labels*, not instants.
/// Conversion to real half-open UTC boundaries happens only in this model.
/// Local uses the device calendar; Cloud uses the confirmed account IANA zone.
class ReviewWindow {
  final ReviewPeriod period;
  final DateTime _first;
  final DateTime _until;
  final DateTime _naturalUntil;
  final DateTime _today;
  final String? accountTimezone;
  final int? accountId;
  final tz.Location? _location;
  final UtcRange utcRange;
  ({ReviewWindow current,ReviewWindow previous})? _comparison;

  ReviewWindow._(this.period, this._first, this._until,
      this._naturalUntil, this._today, this.accountTimezone,
      this.accountId, this._location)
      : utcRange=_buildUtcRange(_first,_until,_location);

  static const maxDays = 366;

  static DateTime _civil(DateTime value) =>
      DateTime.utc(value.year,value.month,value.day);

  static DateTime _parseDay(String? value) {
    if (value == null) throw const FormatException('请选择完整的日期范围');
    if (!validRecordDay(value)) throw const FormatException('日期必须是有效的 YYYY-MM-DD');
    final day = DateTime.parse('${value}T00:00:00Z');
    if (day.year < 1 || day.year > 9998) throw const FormatException('日期超出范围');
    return day;
  }

  static DateTime _earlier(DateTime a,DateTime b) => a.isBefore(b)?a:b;
  static DateTime _add(DateTime date,int days) =>
      DateTime.utc(date.year,date.month,date.day+days);

  factory ReviewWindow.resolve(ReviewPeriod period, {
    DateTime? now, String? accountTimezone, int? accountId,
    String? customStart, String? customEnd,
  }) {
    if ((accountTimezone == null) != (accountId == null) ||
        (accountId != null && accountId <= 0)) {
      throw const FormatException('账号日历未确认');
    }
    final location = accountTimezone == null ? null :
        HabitTimezonePolicy.accountLocation(accountTimezone);
    final instant=(now??DateTime.now()).toUtc();
    final current=_civil(location==null?instant.toLocal():tz.TZDateTime.from(instant,location));
    final tomorrow=_add(current,1);
    late DateTime first,naturalUntil;
    switch(period) {
      case ReviewPeriod.today:
        first=current; naturalUntil=tomorrow;
        break;
      case ReviewPeriod.week:
        first=_add(current,1-current.weekday); naturalUntil=_add(first,7);
        break;
      case ReviewPeriod.month:
        first=DateTime.utc(current.year,current.month);
        naturalUntil=DateTime.utc(current.year,current.month+1);
        break;
      case ReviewPeriod.quarter:
        first=DateTime.utc(current.year,1+((current.month-1)~/3)*3);
        naturalUntil=DateTime.utc(first.year,first.month+3);
        break;
      case ReviewPeriod.year:
        first=DateTime.utc(current.year);
        naturalUntil=DateTime.utc(current.year+1);
        break;
      case ReviewPeriod.custom:
        first=_parseDay(customStart);
        naturalUntil=_add(_parseDay(customEnd),1);
        break;
    }
    final until=period==ReviewPeriod.custom?naturalUntil:_earlier(naturalUntil,tomorrow);
    final days=until.difference(first).inDays;
    if(days<1||days>maxDays) throw const FormatException('日期范围须为 1–366 天');
    final result=ReviewWindow._(period,first,until,naturalUntil,current,
        accountTimezone,accountId,location);
    // A civil day can be skipped by a timezone transition. Never silently
    // normalize its requested boundary to another calendar date.
    result._comparison=result._buildComparison();
    return result;
  }

  String get firstDay => LocalTimeBoundary.dateKey(_first);
  String get lastDay => LocalTimeBoundary.dateKey(_add(_until,-1));
  String get untilDay => LocalTimeBoundary.dateKey(_until);
  int get days => _until.difference(_first).inDays;
  bool get includesFuture => _until.isAfter(_add(_today,1));
  bool get periodOpen => _naturalUntil.isAfter(_today);
  bool get isCloud => accountId!=null;

  // Natural periods keep their response identity as the elapsed window grows.
  String get naturalLastDay => LocalTimeBoundary.dateKey(_add(_naturalUntil,-1));
  String get responseQuestionId => switch(period){
    ReviewPeriod.week => 'review-week:$firstDay:$naturalLastDay',
    ReviewPeriod.custom => 'review-custom:$firstDay:$lastDay',
    _ => 'review-${period.name}:$firstDay',
  };

  DateTime calendarInstant(DateTime instant) => _location==null
      ? instant.toLocal() : tz.TZDateTime.from(instant,_location!);
  String dayOf(DateTime instant) => LocalTimeBoundary.dateKey(calendarInstant(instant));
  bool get calendarCurrent => isCloud||(_boundary(_first,null).toUtc()==utcRange.localStart.toUtc()&&
      _boundary(_until,null).toUtc()==utcRange.localEnd.toUtc());


  static DateTime _boundary(DateTime day,tz.Location? location) {
    final value=location==null?
        LocalTimeBoundary.dayStart(day):
        tz.TZDateTime(location,day.year,day.month,day.day);
    if (LocalTimeBoundary.dateKey(value)!=LocalTimeBoundary.dateKey(day)) {
      throw const FormatException('日历边界无法确定');
    }
    return value;
  }

  static UtcRange _buildUtcRange(DateTime first,DateTime until,tz.Location? location) {
    final start=_boundary(first,location),end=_boundary(until,location);
    if(!end.isAfter(start))throw const FormatException('日历时间范围无效');
    return LocalTimeBoundary.range(start,end);
  }

  /// Compare equal civil-day coverage, never a partial week/month to a full
  /// prior period. If the previous natural period is shorter, both sides
  /// are shortened to the same number of days; the full overview is unchanged.
  ({ReviewWindow current,ReviewWindow previous})? get comparison => _comparison;

  ({ReviewWindow current,ReviewWindow previous})? _buildComparison() {
    if(includesFuture)return null;
    final priorStart=switch(period) {
      ReviewPeriod.today=>_add(_first,-1),
      ReviewPeriod.week=>_add(_first,-7),
      ReviewPeriod.month=>DateTime.utc(_first.year,_first.month-1),
      ReviewPeriod.quarter=>DateTime.utc(_first.year,_first.month-3),
      ReviewPeriod.year=>DateTime.utc(_first.year-1),
      ReviewPeriod.custom=>_add(_first,-days),
    };
    if(priorStart.year<1)return null;
    final available=_first.difference(priorStart).inDays;
    final matched=available<days?available:days;
    ReviewWindow slice(DateTime start,DateTime end,DateTime naturalEnd)=>
      ReviewWindow._(period,start,end,naturalEnd,_today,accountTimezone,accountId,_location);
    return (current:slice(_first,_add(_first,matched),_naturalUntil),
        previous:slice(priorStart,_add(priorStart,matched),_first));
  }

  /// At most twelve buckets, using civil dates rather than elapsed hours.
  /// Fixed natural-period grouping does not shift earlier bins on refresh.
  int get trendBucketDays => switch(period){
    ReviewPeriod.today || ReviewPeriod.week => 1,
    ReviewPeriod.month => 7,
    ReviewPeriod.quarter => 14,
    ReviewPeriod.year => 31,
    ReviewPeriod.custom => (days+11)~/12,
  };

  ReviewWindow? get trendReadWindow {
    final end=_earlier(_until,_add(_today,1));
    return end.isAfter(_first)?ReviewWindow._(period,_first,end,end,_today,accountTimezone,accountId,_location):null;
  }

  List<ReviewWindow> get trendBuckets {
    final result=<ReviewWindow>[];
    final until=_earlier(_until,_add(_today,1));
    for(var first=_first;first.isBefore(until);){
      final end=_earlier(_add(first,trendBucketDays),until);
      result.add(ReviewWindow._(period,first,end,end,_today,accountTimezone,accountId,_location));
      first=end;
    }
    return List.unmodifiable(result);
  }

  /// Project the same frozen civil/UTC window with another explicit read contract.
  Map<String,String> get query => queryFor('core_counts');

  Map<String,String> queryFor(String projection) {
    final range=utcRange;
    return {
      'window_version':'1','projection':projection,
      'from_day':firstDay,'until_day':untilDay,
      'from_utc':range.startUtc,'until_utc':range.endUtc,
      if(isCloud) 'account_id':accountId.toString(),
      if(isCloud) 'timezone':accountTimezone!,
    };
  }
}
