import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'package:cloudpavilion/api/FileApi.dart';

/// PDF 预览支持。
///
/// 预览走的是「先下载到本地缓存 → 交给系统自带 PdfRenderer 逐页转图像」，
/// 不走第三方 PDF 库：省 APK 体积，字体 / 加密 / 页面尺寸与系统阅读器一致。
///
/// 页面图像按需渲染（只渲染当前可见的几页），大文档也不会一次性吃掉内存。
class PdfService {
  PdfService._();

  static const MethodChannel _ch = MethodChannel('cloudpavilion/pdf');
  static final Dio _dio = Dio();

  /// `uri|name` → 本地缓存路径
  static final Map<String, String> _paths = {};

  /// 正在下载的 key，避免同一个文件被并发下载多份
  static final Set<String> _downloading = {};

  /// 取（必要时先下载）本地 PDF 路径
  ///
  /// [onProgress] 给下载进度（0~1），大文件时界面上至少能看到在动。
  static Future<String> ensureLocal(
    String uri,
    String name, {
    void Function(double progress)? onProgress,
  }) async {
    final key = '$uri|$name';
    final cached = _paths[key];
    if (cached != null && File(cached).existsSync()) return cached;

    // 同一文件已经被另一个页面 / 上一帧触发下载：等它下完复用结果
    if (_downloading.contains(key)) {
      for (var i = 0; i < 1200; i++) {
        await Future.delayed(const Duration(milliseconds: 100));
        final p = _paths[key];
        if (p != null && File(p).existsSync()) return p;
        if (!_downloading.contains(key)) break;
      }
    }

    _downloading.add(key);
    final dir = Directory('${(await getTemporaryDirectory()).path}/pdf_cache');
    final path = '${dir.path}/${_fnv(key)}.pdf';
    try {
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final file = File(path);
      if (!file.existsSync() || file.lengthSync() == 0) {
        final url = await FileApi.getDownloadUrl(uri, download: false);
        await _dio.download(
          url,
          path,
          deleteOnError: true,
          onReceiveProgress: (received, total) {
            if (total > 0) onProgress?.call(received / total);
          },
        );
        if (File(path).lengthSync() == 0) {
          throw Exception('下载到的文件是空的');
        }
      }
      _paths[key] = path;
      return path;
    } catch (e) {
      // 半截文件不能留，否则下次会当成缓存直接打开失败
      try {
        final f = File(path);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
      rethrow;
    } finally {
      _downloading.remove(key);
    }
  }

  /// 打开并取总页数（原生侧会缓存 PdfRenderer）
  static Future<int> pageCount(String path) async {
    final res = await _ch.invokeMethod<Map<dynamic, dynamic>>(
        'open', <String, dynamic>{'path': path});
    return (res?['pages'] as num?)?.toInt() ?? 0;
  }

  /// 渲染第 [page] 页为 JPEG（宽度约 [width] 像素）
  static Future<Uint8List?> render(String path, int page, int width) async {
    try {
      return await _ch.invokeMethod<Uint8List>('render', <String, dynamic>{
        'path': path,
        'page': page,
        'width': width,
      });
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 释放原生侧持有的文件句柄
  static Future<void> close(String path) async {
    try {
      await _ch.invokeMethod('close', <String, dynamic>{'path': path});
    } catch (_) {}
  }

  /// FNV-1a 32 位，给缓存文件起个稳定又不带特殊字符的名字
  static String _fnv(String s) {
    var hash = 0x811c9dc5;
    for (final c in s.codeUnits) {
      hash ^= c;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }
}
