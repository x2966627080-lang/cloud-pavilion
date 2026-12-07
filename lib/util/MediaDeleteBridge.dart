import 'package:flutter/services.dart';

/// Android 原生「静默删除本机相册文件」的桥。
///
/// 为什么需要它：Android 11+ 删除相册里**其它应用创建**的照片时，
/// photo_manager 会走 `MediaStore.createDeleteRequest`，系统必然弹一次
/// 「要允许云阁删除这张照片吗？」。这是系统强制的，只有 App 拿到
/// 「所有文件访问权限」（MANAGE_EXTERNAL_STORAGE）才能直接
/// `ContentResolver.delete` 静默删掉，全程不打扰。
///
/// 同时提供删除后的**真实存在性查询**：photo_manager 的 `deleteWithIds`
/// 在 Android 11+ 返回的是「请求的 id」而不是「真正删掉的 id」，
/// 拿它判断会误报「照片被系统阻止、并未删除」。
class MediaDeleteBridge {
  static const MethodChannel _channel = MethodChannel('cloudpavilion/media');

  /// 通道不可用（非 Android / 原生未注册）时置 false，后续直接走退路
  static bool _available = true;

  static bool get available => _available;

  /// 是否已获得「所有文件访问权限」
  static Future<bool> hasAllFilesAccess() async {
    if (!_available) return false;
    try {
      return await _channel.invokeMethod<bool>('hasAllFilesAccess') ?? false;
    } catch (_) {
      _available = false;
      return false;
    }
  }

  /// 跳到「所有文件访问」授权页（Android 11+）
  static Future<void> openAllFilesAccess() async {
    if (!_available) return;
    try {
      await _channel.invokeMethod('openAllFilesAccess');
    } catch (_) {
      _available = false;
    }
  }

  /// 静默删除（无系统弹窗），返回**真正删掉**的 id 列表。
  ///
  /// 返回 null 表示原生通道不可用 / 没有权限，调用方应退回系统确认路径。
  static Future<List<String>?> deleteMedia(List<String> ids) async {
    if (!_available) return null;
    try {
      final r = await _channel.invokeMethod<Map<Object?, Object?>>(
        'deleteMedia',
        {'ids': ids},
      );
      if (r == null) return null;
      if (r['needPermission'] == true) return null;
      final deleted = r['deleted'];
      if (deleted is List) {
        return deleted.map((e) => e.toString()).toList();
      }
      return null;
    } catch (_) {
      _available = false;
      return null;
    }
  }

  /// 这批 id 里**仍然存在**的（以 MediaStore 查询为准）。
  /// 返回 null 表示查询不可用。
  static Future<Set<String>?> existingIds(List<String> ids) async {
    if (!_available || ids.isEmpty) return null;
    try {
      final r = await _channel.invokeMethod<List<Object?>>(
        'existsMedia',
        {'ids': ids},
      );
      if (r == null) return null;
      return r.map((e) => e.toString()).toSet();
    } catch (_) {
      _available = false;
      return null;
    }
  }
}
