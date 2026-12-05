import 'review_window.dart';

/// Only the four native evidence sources plus first-party reflection are
/// covered here. Independent outputs, summaries and reminder rests are NOT
/// implied zero; they are added by the next aggregation stage.
class ReviewCoreFacts {
  static const kinds = [
    'task_completed','habit_checked','session_ended','observation','reflection',
  ];

  final ReviewWindow window;
  final Map<String,int> counts;
  final int focusSeconds;

  ReviewCoreFacts._(this.window,Map<String,int> counts,this.focusSeconds)
      : counts=Map.unmodifiable(counts);

  int get taskCount=>counts['task_completed']!;
  int get habitCount=>counts['habit_checked']!;
  int get focusCount=>counts['session_ended']!;
  int get observationCount=>counts['observation']!;
  int get reflectionCount=>counts['reflection']!;

  factory ReviewCoreFacts.fromRows(ReviewWindow window,Object? raw) {
    if(raw is! List||raw.length!=kinds.length) {
      throw const FormatException('周期原生事实不完整');
    }
    final counts=<String,int>{};
    var focusSeconds=0;
    for(final value in raw) {
      if(value is! Map)throw const FormatException('周期原生事实无效');
      final kind=value['kind'],count=value['count'],seconds=value['duration_seconds'];
      if(kind is! String||!kinds.contains(kind)||counts.containsKey(kind)||
          count is! int||count<0||seconds is! int||seconds<0||
          (kind!='session_ended'&&seconds!=0)||
          (kind=='session_ended'&&((count==0&&seconds!=0)||seconds<count))) {
        throw const FormatException('周期原生事实计数无效');
      }
      counts[kind]=count;
      if(kind=='session_ended')focusSeconds=seconds;
    }
    return ReviewCoreFacts._(window,counts,focusSeconds);
  }

  static void requireCloudEnvelope(ReviewWindow window,Map<String,dynamic> json,
      String projection) {
    final range=window.utcRange;
    final from=DateTime.tryParse(json['from_utc']?.toString()??'');
    final until=DateTime.tryParse(json['until_utc']?.toString()??'');
    if(!window.isCloud||json['window_version']!=1||
        json['projection']!=projection||
        json['account_id'] is! int||json['account_id']!=window.accountId||
        json['timezone']!=window.accountTimezone||
        json['from_day']!=window.firstDay||json['until_day']!=window.untilDay||
        from==null||until==null||!from.isUtc||!until.isUtc||
        !from.isAtSameMomentAs(DateTime.parse(range.startUtc))||
        !until.isAtSameMomentAs(DateTime.parse(range.endUtc))) {
      throw const FormatException('周期事实范围或账号未确认');
    }
  }

  factory ReviewCoreFacts.fromJson(ReviewWindow window,Map<String,dynamic> json) {
    requireCloudEnvelope(window,json,'core_counts');
    return ReviewCoreFacts.fromRows(window,json['core_counts']);
  }
}
