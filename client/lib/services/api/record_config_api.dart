import 'dart:convert';

import '../../models/classification_visuals.dart';
import '../../models/record_draft.dart';
import '../../repositories/cloud_record_intent_store.dart';
import '../api_service.dart';
import '../cloud_record_pull.dart';
import '../cloud_record_capability.dart';
import '../http_util.dart';

/// An accepted configuration write can precede cache reconciliation.
/// Never report it as failed solely because the local projection is stale.
typedef RecordConfigSaveResult = ({
  int? localId, int? serverId, int revision, bool cacheReady,
});

class RecordConfigUnconfirmed implements Exception {
  const RecordConfigUnconfirmed();
  @override
  String toString() => '配置写入结果未确认，请先读取云端配置核对，不要直接重试';
}

/// Online-only configuration. No configuration write enters sync_intents.
class CloudRecordConfigApi {
  final CloudRecordIntentStore store;
  CloudRecordConfigApi(this.store);

  Future<RecordConfigSaveResult> saveType({
    required RecordKind kind, required String name,
    int id = 0, int expected = 0, String icon = '', String color = '',
    int sortOrder = 0, bool disabled = false,
  }) {
    final normalized = ClassificationVisuals.normalizeRecordColor(color);
    if (normalized == null || !ClassificationVisuals.acceptsRecordIcon(icon) ||
        sortOrder < 0) invalidRecord();
    return _save('record_types', id, expected, {
      if (id == 0) 'kind': kind.name,
      'name': validateRecordName(name), 'icon': icon, 'color': normalized,
      'sort_order': sortOrder, 'disabled': disabled,
    }, kind: kind);
  }

  Future<RecordConfigSaveResult> saveSource({
    required String name, int id = 0, int expected = 0, bool disabled = false,
  }) => _save('record_sources', id, expected, {
    'name': validateRecordName(name), 'disabled': disabled,
  });

  String _path(String table) =>
      table == 'record_types' ? '/record-types' : '/record-sources';

  Future<Map<String,String>> _headers() async {
    ApiService.validateCloudEndpoint();
    await store.requireValid();
    final headers = await ApiService.authHeaders();
    await store.requireValid();
    if (headers['Authorization'] == null) throw StateError('云端凭据不可用');
    return {...headers, 'X-Slowlight-Account-ID': store.accountId.toString()};
  }

  bool _validFields(Map<String,dynamic> remote, Map<String,Object?> body,
      RecordKind? kind) =>
      (kind == null || remote['kind'] == kind.name) &&
      remote['name'] == body['name'] &&
      remote.containsKey('disabled_at') &&
      (remote['disabled_at'] != null) == body['disabled'] &&
      (kind == null || (remote['icon'] == body['icon'] &&
        remote['color'] == body['color'] && remote['sort_order'] == body['sort_order']));

  Future<RecordConfigSaveResult> _save(String table,int id,int expected,
      Map<String,Object?> body,{RecordKind? kind}) async {
    if (id < 0 || (id == 0 ? expected != 0 : expected < 1)) invalidRecord();
    await store.requireValid();
    int? serverId;
    if (id != 0) {
      final prior = await CloudRecordIntentStore.row(store.db,table,id);
      if (prior['sync_status'] != 'synced' || prior['revision'] != expected ||
          (kind != null && prior['kind'] != kind.name)) {
        throw const RecordException(RecordFailure.conflict);
      }
      final mapped = prior['server_id'];
      if (mapped is! int || mapped <= 0) throw StateError('配置映射未完成');
      serverId = mapped;
    }
    // Preflight precedes the write/unknown-receipt boundary.
    await CloudRecordCapability.requirePreview(store.accountId, valid: store.valid);
    final headers = await _headers();
    final uri = Uri.parse(ApiService.baseUrl + _path(table) +
        (serverId == null ? '' : '/$serverId'));
    late Map<String,dynamic> remote;
    try {
      final wire = jsonEncode({...body, if (id != 0) 'expected_revision':expected});
      final response = serverId == null
          ? await HttpUtil.post(uri,headers:headers,body:wire,timeout:ApiService.postTimeout)
          : await HttpUtil.put(uri,headers:headers,body:wire,timeout:ApiService.postTimeout);
      await store.requireValid();
      if (response.headers['x-slowlight-account-id'] != store.accountId.toString()) {
        throw const RecordConfigUnconfirmed();
      }
      if (response.statusCode != (id == 0 ? 201 : 200)) {
        final error = jsonDecode(response.body);
        final code = error is Map ? error['code'] : null;
        if (response.statusCode == 409 && code == 'record_conflict') {
          throw const RecordException(RecordFailure.conflict);
        }
        if (response.statusCode == 400 && code == 'invalid_record') invalidRecord();
        if (response.statusCode == 404 && code == 'record_not_found') {
          throw const RecordException(RecordFailure.notFound);
        }
        throw const RecordConfigUnconfirmed();
      }
      final parsed = jsonDecode(response.body);
      if (parsed is! Map<String,dynamic>) throw const RecordConfigUnconfirmed();
      final remoteId = parsed['id'], revision = parsed['revision'];
      if (remoteId is! int || remoteId <= 0 ||
          (serverId != null && serverId != remoteId) ||
          revision is! int || (id == 0 ? revision != 1 :
            revision < expected || revision > expected+1) ||
          !_validFields(parsed,body,kind)) throw const RecordConfigUnconfirmed();
      remote = parsed;
    } on RecordException {
      rethrow;
    } catch (_) {
      throw const RecordConfigUnconfirmed();
    }
    final remoteId = remote['id'] as int;
    final revision = remote['revision'] as int;
    try {
      final localId = await CloudRecordPull.applyConfiguration(store.db,table,remote,
          valid:store.valid);
      return (localId:localId,serverId:remoteId,revision:revision,cacheReady:true);
    } catch (_) {
      // Do not repeat a remotely confirmed POST/PUT. The subsequent pull
      // can repair the projection without duplicating configuration.
      return (localId:null,serverId:remoteId,revision:revision,cacheReady:false);
    }
  }

  /// Read-only reconciliation after an uncertain write. Returned IDs are
  /// explicitly server IDs; this does not pretend a name match proves a write.
  Future<List<Map<String,dynamic>>> readRemote({RecordKind? kind}) async {
    final table = kind == null ? 'record_sources' : 'record_types';
    final uri = Uri.parse(ApiService.baseUrl + _path(table)).replace(
      queryParameters: kind == null ? null : {'kind':kind.name});
    final response = await HttpUtil.get(uri,headers:await _headers(),
        timeout:ApiService.getTimeout);
    await store.requireValid();
    if (response.statusCode != 200 ||
        response.headers['x-slowlight-account-id'] != store.accountId.toString()) {
      throw StateError('云端配置读取未确认');
    }
    final raw = jsonDecode(response.body);
    if (raw is! List || raw.any((row) => row is! Map<String,dynamic>)) {
      throw const FormatException('云端配置格式错误');
    }
    final result = raw.cast<Map<String,dynamic>>();
    final ids = <int>{};
    for (final row in result) {
      final id = row['id'];
      if (id is! int || id <= 0 || !ids.add(id) ||
          (kind != null && row['kind'] != kind.name) ||
          row['name'] is! String || row['revision'] is! int ||
          (row['revision'] as int) < 1 || !row.containsKey('disabled_at')) {
        throw const FormatException('云端配置身份无效');
      }
    }
    return result;
  }
}
