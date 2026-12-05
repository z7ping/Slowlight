import 'review_core_facts.dart';
import 'review_window.dart';

/// Unknown is not zero. Partial values are only the confirmed subset.
/// Protocol-only rest history cannot certify pre-upgrade device history.
enum ReviewCoverage { confirmed, partial, unavailable, notEnabled, protocolOnly }

class ReviewMeasure {
  final int? count;
  final int? seconds;
  final ReviewCoverage coverage;

  const ReviewMeasure(this.count,this.coverage,{this.seconds});
  const ReviewMeasure.unavailable()
      : count=null,seconds=null,coverage=ReviewCoverage.unavailable;
  const ReviewMeasure.notEnabled()
      : count=null,seconds=null,coverage=ReviewCoverage.notEnabled;

  bool get comparable => coverage==ReviewCoverage.confirmed && count!=null;
}

class ReviewExtendedFacts {
  final ReviewMeasure output;
  final ReviewMeasure summary;
  final ReviewMeasure rest;
  const ReviewExtendedFacts({
    required this.output,required this.summary,required this.rest,
  });

  static const unavailable=ReviewExtendedFacts(
      output:ReviewMeasure.unavailable(),summary:ReviewMeasure.unavailable(),
      rest:ReviewMeasure.unavailable());
  static const notEnabled=ReviewExtendedFacts(
      output:ReviewMeasure.notEnabled(),summary:ReviewMeasure.notEnabled(),
      rest:ReviewMeasure.notEnabled());

  factory ReviewExtendedFacts.fromJson(ReviewWindow window,Map<String,dynamic> json) {
    ReviewCoreFacts.requireCloudEnvelope(window,json,'extended_counts');
    final raw=json['extended_counts'];
    final invalidRest=json['rest_invalid_count'];
    if(raw is! List||raw.length!=3||invalidRest is! int||invalidRest<0||
        json['rest_coverage']!='verified_protocol_only') {
      throw const FormatException('周期扩展事实覆盖范围未确认');
    }
    final values=<String,ReviewMeasure>{};
    for(final row in raw){
      if(row is! Map)throw const FormatException('扩展事实无效');
      final kind=row['kind'],count=row['count'],seconds=row['duration_seconds'];
      if(kind is! String||!const ['output','summary','rest'].contains(kind)||
          values.containsKey(kind)||count is! int||count<0||seconds is! int||seconds<0||
          (kind!='rest'&&seconds!=0)||
          (kind=='rest'&&((count==0&&seconds!=0)||seconds<count))) {
        throw const FormatException('扩展事实计数无效');
      }
      values[kind]=ReviewMeasure(count,
          kind=='rest'?(invalidRest>0?ReviewCoverage.partial:ReviewCoverage.protocolOnly):ReviewCoverage.confirmed,
          seconds:kind=='rest'?seconds:null);
    }
    return ReviewExtendedFacts(output:values['output']!,
        summary:values['summary']!,rest:values['rest']!);
  }
}

/// All overview metrics keep their source coverage, independently of pages.
/// A summary is reference material, not an additional completed output.
class ReviewOverview {
  final ReviewWindow window;
  final ReviewCoreFacts? core;
  final ReviewExtendedFacts extended;
  const ReviewOverview(this.window,this.core,this.extended);

  ReviewMeasure measure(String kind) {
    switch(kind) {
      case 'output': return extended.output;
      case 'summary': return extended.summary;
      case 'rest': return extended.rest;
    }
    if(!ReviewCoreFacts.kinds.contains(kind))throw ArgumentError.value(kind,'kind');
    final facts=core;
    if(facts==null)return const ReviewMeasure.unavailable();
    return ReviewMeasure(facts.counts[kind]!,ReviewCoverage.confirmed,
        seconds:kind=='session_ended'?facts.focusSeconds:null);
  }
}
