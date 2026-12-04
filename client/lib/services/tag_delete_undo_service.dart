import 'dart:convert';
import '../models/tag_deletion.dart';
import '../repositories/local_tag_repository.dart';
import 'api_service.dart';
import 'auth_service.dart';
import 'data_mode_manager.dart';
import 'deletion_undo_receipt.dart';
import 'http_util.dart';

/// P1 data-layer entry point for ordinary tags. Old callers retain the guarded
/// delete path; P3 can wire the existing confirmation UI to this service.
class TagDeletionPreview {
  const TagDeletionPreview._(this.tagId, this.accountId, this.impact);
  final int tagId;
  final int? accountId; // null is Local Data, never an unknown cloud account.
  final TagDeletionImpact impact;
}

class TagDeleteUndoService {
  Future<int?> _account() async {
    if (DataModeManager().isLocal) return null;
    final accountId = (await AuthService.getUser())?.id;
    if (accountId == null || accountId <= 0) throw StateError('请先登录');
    return accountId;
  }

  Future<void> _check(int? expected) async {
    if (await _account() != expected) throw StateError('数据模式或账号已变化，请重新核对');
  }

  Future<TagDeletionPreview> preview(int tagId) async {
    if (tagId <= 0) throw StateError('标签尚未同步');
    final accountId = await _account();
    final TagDeletionImpact impact;
    if (accountId == null) {
      impact = await LocalTagRepository().getDeletionImpact(tagId);
    } else {
      final headers = await ApiService.authHeaders();
      await _check(accountId);
      final response = await HttpUtil.get(Uri.parse('${ApiService.baseUrl}/tags/$tagId/usage'),
          headers: headers).timeout(ApiService.getTimeout);
      if (response.statusCode != 200) throw StateError('标签关联读取失败');
      final parsed = parseTagDeletionImpact(jsonDecode(response.body));
      if (parsed == null) throw StateError('六类标签关联未确认');
      impact = parsed;
    }
    await _check(accountId);
    return TagDeletionPreview._(tagId, accountId, impact);
  }

  Future<TagDeletionUndo> delete(TagDeletionPreview preview) async {
    await _check(preview.accountId);
    if (preview.accountId == null) {
      final undo = await LocalTagRepository().deleteWithUndo(preview.tagId, expectedImpact: preview.impact);
      return TagDeletionUndo(() async { await _check(null); await undo.restore(); });
    }
    final token = newDeletionUndoToken();
    final headers = await ApiService.authHeaders();
    await _check(preview.accountId);
    final uri = Uri.parse('${ApiService.baseUrl}/tags/${preview.tagId}').replace(
        queryParameters: {...tagDeletionQuery(preview.impact), 'undoable': 'true', 'undo_token': token});
    try {
      final response = await HttpUtil.delete(uri, headers: headers).timeout(ApiService.postTimeout);
      if (response.statusCode != 200 || (jsonDecode(response.body) as Map)['undo_token'] != token) {
        throw StateError('标签删除未确认，请刷新核对');
      }
    } catch (_) {
      await _check(preview.accountId);
      if (!await deletionReceiptCommitted('tag', token)) rethrow;
    }
    return TagDeletionUndo(() async {
      await _check(preview.accountId);
      final undoHeaders = await ApiService.authHeaders();
      await _check(preview.accountId);
      final response = await HttpUtil.post(Uri.parse('${ApiService.baseUrl}/tags/undo'),
          headers: undoHeaders, body: jsonEncode({'token': token})).timeout(ApiService.postTimeout);
      if (response.statusCode != 200) throw StateError('标签撤销未确认，请刷新核对');
    });
  }
}
