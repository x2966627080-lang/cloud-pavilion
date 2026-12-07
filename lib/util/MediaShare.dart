import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';

/// 本机相册的「打开方式 / 分享」。
///
/// 走 Android 的 MediaStore：直接把相册记录以 `content://media/...` 交给系统，
/// **不复制、不压缩**，所以既能秒开，微信 / QQ 拿到的也是原图。
/// 原生实现在 `MainActivity` 的 `cloudpavilion/media` 通道里。
class MediaShare {
  static const MethodChannel _ch = MethodChannel('cloudpavilion/media');

  static String _kindOf(AssetEntity a) {
    if (a.type == AssetType.video) return 'video';
    if (a.type == AssetType.audio) return 'audio';
    return 'image';
  }

  /// 单个文件「打开方式」。
  ///
  /// 返回 `null` 表示已经拉起系统选择器；否则是失败原因（直接可以拿去提示用户）。
  static Future<String?> openWith(AssetEntity a) async {
    try {
      final ok = await _ch.invokeMethod<bool>('viewMedia', {
        'id': a.id,
        'kind': _kindOf(a),
      });
      return (ok ?? false) ? null : '打开失败';
    } on MissingPluginException {
      return '当前平台不支持「打开方式」';
    } on PlatformException catch (e) {
      return e.message ?? '打开失败';
    } catch (_) {
      return '打开失败';
    }
  }

  /// 分享一个或多个文件。
  ///
  /// 单张走 `ACTION_SEND`，多张走 `ACTION_SEND_MULTIPLE`，都由系统分享面板接手。
  /// 返回 `null` 表示已经拉起分享面板；否则是失败原因。
  static Future<String?> share(List<AssetEntity> items) async {
    if (items.isEmpty) return '没有可分享的文件';
    try {
      final ok = await _ch.invokeMethod<bool>('shareMedia', {
        'ids': items.map((e) => e.id).toList(),
        'kinds': items.map(_kindOf).toList(),
      });
      return (ok ?? false) ? null : '分享失败';
    } on MissingPluginException {
      return '当前平台不支持分享';
    } on PlatformException catch (e) {
      return e.message ?? '分享失败';
    } catch (_) {
      return '分享失败';
    }
  }
}
