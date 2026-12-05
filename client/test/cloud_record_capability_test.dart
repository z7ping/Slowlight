import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slowlight/services/cloud_record_capability.dart';

void main() {
  final contract = <String,dynamic>{
    'version': 1, 'account_id': 7, 'record_domain_version': 1,
    'record_intents_version': 1, 'rest_facts_version': 0,
    'release_ready': false,
  };
  http.Response response(Map<String,dynamic> value, {int code = 200}) =>
      http.Response(jsonEncode({'record_capabilities': value}), code);
  test('preview support is not production readiness', () {
    final result = CloudRecordCapability.parse(response(contract), 7);
    expect(result.restFactsVersion, 0);
    expect(result.restHistoryVersion, 0);
    final readReady = CloudRecordCapability.parse(response({...contract,
      'rest_facts_version':1, 'rest_history_version':1}),7);
    expect(readReady.restHistoryVersion,1);
    expect(readReady.releaseReady,isFalse);
    expect(() => CloudRecordCapability.parse(response({...contract,
      'rest_facts_version':1,'release_ready':true}),7),throwsFormatException);
    expect(result.releaseReady, isFalse);
    for (final invalid in [
      {...contract, 'version': 2},
      {...contract, 'account_id': 8},
      {...contract, 'record_domain_version': 0},
      {...contract, 'record_intents_version': 0},
      {...contract, 'release_ready': true},
      {...contract, 'rest_facts_version': 99},
      {...contract, 'rest_history_version': 99},
      {...contract, 'account_id': 7.0},
    ]) {
      expect(() => CloudRecordCapability.parse(response(invalid), 7),
          throwsFormatException);
    }
    expect(() => CloudRecordCapability.parse(http.Response('{"lists":[]}', 200), 7),
        throwsFormatException);
    expect(() => CloudRecordCapability.parse(response(contract, code: 403), 7),
        throwsFormatException);
  });
  test('probe refuses stale account and missing credentials before request', () async {
    var calls = 0;
    Future<http.Response> get(Uri uri, Map<String,String> headers) async {
      calls++;
      return response(contract);
    }
    await expectLater(CloudRecordCapability.requirePreview(7,
      valid: () async => false, headers: () async => {'Authorization':'Bearer test'},
      get: get), throwsStateError);
    await expectLater(CloudRecordCapability.requirePreview(7,
      valid: () async => true, headers: () async => {}, get: get), throwsStateError);
    expect(calls, 0);
  });
  test('probe binds requested account and rejects account changes during HTTP', () async {
    var valid = true;
    await expectLater(CloudRecordCapability.requirePreview(7,
      valid: () async => valid,
      headers: () async => {'Authorization':'Bearer test'},
      get: (uri, headers) async {
        expect(uri.path, endsWith('/sync/changes'));
        expect(uri.queryParameters['record_account_id'], '7');
        expect(uri.queryParameters['record_capabilities'], '1');
        valid = false;
        return response(contract);
      }), throwsStateError);
  });
}
