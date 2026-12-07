import 'dart:io';

import 'package:flutter/services.dart';

/// 把「系统下载目录」里的相对路径补成绝对路径。
///
/// Android 10+ 走 MediaStore 保存时，savePath 是 `Download/xxx.jpg` 这种
/// 相对路径，直接用 File 读不到；补上外部存储根目录才能读缩略图 / 删除。
/// 文件不存在时原样返回，交给原生侧走 MediaStore 兜底。
String resolveLocalPath(String path) {
  if (path.isEmpty) return path;
  if (File(path).existsSync()) return path;
  if (!path.startsWith('/')) {
    final abs = '/storage/emulated/0/$path';
    if (File(abs).existsSync()) return abs;
  }
  return path;
}

/// 本地文件系统操作（打开 / 分享 / 删除），全部走原生通道。
///
/// 统一返回错误文案：null 表示成功，字符串表示给用户看的失败原因。
/// 文件通过 FileProvider 换成 content:// 交给目标 App，不需要复制。
class LocalFileActions {
  static const MethodChannel _downloads =
      MethodChannel('cloudreve/downloads');
  static const MethodChannel _media = MethodChannel('cloudpavilion/media');

  /// 用系统「打开方式」选择器打开本地文件
  static Future<String?> open({
    required String path,
    required String name,
  }) async {
    try {
      await _downloads.invokeMethod<bool>('openFile', {
        'path': path,
        'fileName': name,
      });
      return null;
    } on PlatformException catch (e) {
      return e.message ?? '打开失败';
    } catch (e) {
      return '打开失败：$e';
    }
  }

  /// 把本地文件分享到其它 App（微信 / QQ / 邮件……）
  static Future<String?> share({
    required String path,
    required String name,
  }) async {
    try {
      await _media.invokeMethod<bool>('shareFile', {
        // 系统下载目录给的是相对路径，先补成绝对路径，FileProvider 才认
        'path': resolveLocalPath(path),
        'name': name,
      });
      return null;
    } on PlatformException catch (e) {
      return e.message ?? '分享失败';
    } catch (e) {
      return '分享失败：$e';
    }
  }

  /// 一次分享多个本地文件（传输页多选后批量发送）
  ///
  /// 单文件走 ACTION_SEND，多文件走 ACTION_SEND_MULTIPLE，全部经 FileProvider
  /// 换成 content:// 交给系统分享面板。
  static Future<String?> shareMany(
      List<({String path, String name})> items) async {
    if (items.isEmpty) return '没有可分享的文件';
    try {
      await _media.invokeMethod<bool>('shareFiles', {
        'items': items
            .map((e) => {
                  'path': resolveLocalPath(e.path),
                  'name': e.name,
                })
            .toList(),
      });
      return null;
    } on PlatformException catch (e) {
      return e.message ?? '分享失败';
    } catch (e) {
      return '分享失败：$e';
    }
  }
}
