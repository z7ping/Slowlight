import 'review_core_facts.dart';
import 'review_window.dart';

class ReviewTrendBucket {
  final ReviewWindow window;
  final int taskCount,habitCount,observationCount;
  const ReviewTrendBucket(this.window,this.taskCount,this.habitCount,this.observationCount);
  int get total=>taskCount+habitCount+observationCount;
}

class ReviewTrend {
  final ReviewWindow window;
  final List<ReviewTrendBucket> buckets;
  ReviewTrend._(this.window,List<ReviewTrendBucket> buckets):buckets=List.unmodifiable(buckets);

  factory ReviewTrend.fromRows(ReviewWindow window,Object? raw){
    final expected=window.trendBuckets;
    if(raw is! List||raw.length!=expected.length){
      throw const FormatException('记录趋势范围不完整');
    }
    final buckets=<ReviewTrendBucket>[];
    for(var i=0;i<expected.length;i++){
      final row=raw[i],w=expected[i];
      if(row is! Map||row['from_day']!=w.firstDay||row['until_day']!=w.untilDay){
        throw const FormatException('记录趋势日期未确认');
      }
      final counts=[row['task_count'],row['habit_count'],row['observation_count']];
      if(counts.any((v)=>v is! int||v<0))throw const FormatException('记录趋势数量未确认');
      buckets.add(ReviewTrendBucket(w,counts[0] as int,counts[1] as int,counts[2] as int));
    }
    return ReviewTrend._(window,buckets);
  }

  factory ReviewTrend.fromJson(ReviewWindow window,Map<String,dynamic> json){
    final read=window.trendReadWindow;
    if(read==null||json['bucket_days']!=window.trendBucketDays){
      throw const FormatException('记录趋势分组未确认');
    }
    ReviewCoreFacts.requireCloudEnvelope(read,json,'core_trend');
    return ReviewTrend.fromRows(window,json['buckets']);
  }
}
