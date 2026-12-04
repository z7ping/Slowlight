import 'dart:async';
import 'dart:convert';

import '../services/api_service.dart';
import '../services/auth_service.dart';
import '../services/cloud_sync_coordinator.dart';
import '../services/deletion_undo_receipt.dart';
import '../services/http_util.dart';
import 'local_tag_repository.dart';
import 'observation_tag_repository.dart';
import '../models/tag.dart';
import '../models/task.dart';
import '../services/cloud_api_service.dart';
import '../services/data_mode_manager.dart';
import '../services/data_source.dart';
import '../services/local_api_service.dart';

/// 标签 Repository，封装标签相关数据源切换逻辑
///
/// 通过 [ApiDataSource] 抽象层访问数据，自动适配本地模式（SQLite）
/// 和云端模式（Go 后端）。调用者无需关心底层数据源的实现细节。
///
/// ```dart
/// // 使用默认数据源（根据 DataModeManager 自动切换）
/// final repo = TagRepository();
///
/// // 显式指定数据源（用于测试或特殊场景）
/// final repo = TagRepository(dataSource: mockDataSource);
/// ```
class TagRepository {
  final ApiDataSource? _fixedDataSource;

  TagRepository({ApiDataSource? dataSource})
      : _fixedDataSource = dataSource;

  /// 动态选择数据源：固定源 > 按当前模式
  ApiDataSource get _dataSource => _fixedDataSource ?? (
    DataModeManager().isLocal ? LocalApiService() : CloudApiService()
  );

  // ===== 标签查询 =====

  /// 获取所有标签
  Future<List<Tag>> getTags() => _dataSource.getTags();

  /// 获取指定标签下的任务
  Future<List<Task>> getTasksByTag(int tagId) => _dataSource.getTasksByTag(tagId);

  // ===== 标签操作 =====

  /// 创建标签
  Future<Tag> createTag({required String name, required String color}) =>
      _dataSource.createTag(name: name, color: color);

  /// 更新标签
  Future<Tag> updateTag({required int id, String? name, String? color}) =>
      _dataSource.updateTag(id: id, name: name, color: color);

  /// 删除标签
  Future<void> deleteTag(int tagId) => _dataSource.deleteTag(tagId);
 
  // Explicit confirmed deletion does not enter the old offline sync queue.
  // Reuse the current data mode and the same durable receipt contract.
  Future<ObservationTagUsage> getDeletionImpact(int tagId) async {
    if (_fixedDataSource != null) {
      throw StateError('指定数据源未提供可撤销删除契约');
    }
    if (DataModeManager().isLocal) {
      return LocalTagRepository().getDeletionImpact(tagId);
    }
    final response = await HttpUtil.get(
      Uri.parse('${ApiService.baseUrl}/tags/$tagId/usage'),
      headers: await ApiService.authHeaders(),
    ).timeout(ApiService.getTimeout);
    if (response.statusCode != 200) throw StateError('标签关联数量未确认');
    final data = jsonDecode(response.body);
    if (data is! Map) throw const FormatException('标签关联响应格式错误');
    int count(String key) {
      final value = data[key];
      if (value is! int || value < 0) {
        throw const FormatException('标签关联数量不完整');
      }
      return value;
    }
    return (tasks: count('tasks'), habits: count('habits'),
      sessions: count('sessions'), reflections: count('reflections'),
      outputs: count('outputs'), summaries: count('summaries'));
  }

  Future<ObservationTagDeletionUndo> deleteWithUndo(
      int tagId, {required ObservationTagUsage expectedImpact}) async {
    if (_fixedDataSource != null) {
      throw StateError('指定数据源未提供可撤销删除契约');
    }
    if (DataModeManager().isLocal) {
      return LocalTagRepository().deleteWithUndo(tagId,
          expectedImpact: expectedImpact);
    }
    final session = await AuthService.getToken();
    if (session == null || session.startsWith('local:')) {
      throw StateError('请先登录云端账号');
    }
    final token = newDeletionUndoToken();
    final uri = Uri.parse('${ApiService.baseUrl}/tags/$tagId').replace(
      queryParameters: {
        'expected_tasks': '${expectedImpact.tasks}',
        'expected_habits': '${expectedImpact.habits}',
        'expected_sessions': '${expectedImpact.sessions}',
        'expected_reflections': '${expectedImpact.reflections}',
        'expected_outputs': '${expectedImpact.outputs}',
        'expected_summaries': '${expectedImpact.summaries}',
        'undoable': 'true', 'undo_token': token,
      });
    final headers = await ApiService.authHeaders();
    if (session != await AuthService.getToken() || !DataModeManager().isCloud) {
      throw StateError('账号或数据模式已变化，请重新核对');
    }
    try {
      final response = await HttpUtil.delete(uri, headers: headers)
          .timeout(ApiService.postTimeout);
      if (response.statusCode != 200) throw StateError('标签删除结果未确认');
      final data = jsonDecode(response.body);
      if (data is! Map || data['undo_token'] != token) {
        throw StateError('标签撤销凭据未确认');
      }
    } catch (_) {
      if (session != await AuthService.getToken() ||
          !DataModeManager().isCloud ||
          !await deletionReceiptCommitted('tag', token)) rethrow;
    }
    unawaited(CloudSyncCoordinator().syncNow());
    return ObservationTagDeletionUndo(() async {
      final currentHeaders = await ApiService.authHeaders();
      if (session != await AuthService.getToken() || !DataModeManager().isCloud) {
        throw StateError('账号或数据模式已变化，不能撤销');
      }
      final response = await HttpUtil.post(
        Uri.parse('${ApiService.baseUrl}/tags/undo'),
        headers: currentHeaders, body: jsonEncode({'token': token}),
      ).timeout(ApiService.postTimeout);
      if (response.statusCode != 200) throw StateError('标签撤销未确认');
      unawaited(CloudSyncCoordinator().syncNow());
    });
  }
}

