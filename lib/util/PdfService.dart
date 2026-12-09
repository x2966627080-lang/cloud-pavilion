import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

import 'package:cloudpavilion/api/FileApi.dart';

/// PDF 本地缓存。
///
/// 云端文件必须先落到本地文件，才能交给 pdfx 打开（它要一个真实的文件路径，
/// 不支持直接给 URL）。所以这里只负责「下载 / 复用缓存」，
/// 渲染与手势由 [PdfDocumentView] + pdfx 完成。
class PdfService {
  PdfService._();

  static final Dio _dio = Dio();

  /// uri|name → 本地缓存路径
  static final Map<String, String> _paths = {};

  /// 正在下载的同一文件，共用一次下载任务（避免并发下多份）
  static final Map<String, Future<String>> _pending = {};

  /// 缓存保留天数，超期的在下次打开 PDF 时清掉
  static const int _keepDays = 3;

  static bool _cleaned = false;

  /// 取（必要时先下载）本地 PDF 路径
  ///
  /// [onProgress] 给下载进度（0~1），大文件时界面上至少能看到在动。
  static Future<String> ensureLocal(
    String uri,
    String name, {
    void Function(double progress)? onProgress,
  }) {
    final key = '$uri|$name';
    final cached = _paths[key];
    if (cached != null && File(cached).existsSync()) return Future.value(cached);
    return _pending.putIfAbsent(
      key,
      () => _download(key, uri, onProgress)
          .whenComplete(() => _pending.remove(key)),
    );
  }

  static Future<String> _download(
    String key,
    String uri,
    void Function(double progress)? onProgress,
  ) async {
    final dir = Directory('${(await getTemporaryDirectory()).path}/pdf_cache');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    if (!_cleaned) {
      _cleaned = true;
      _cleanOld(dir);
    }

    final path = '${dir.path}/${_fnv(key)}.pdf';
    final file = File(path);
    // 之前下过一半的文件（进程被杀等）不能当缓存用，删掉重下
    if (file.existsSync() && file.lengthSync() > 0) {
      _paths[key] = path;
      onProgress?.call(1);
      return path;
    }
    try {
      final url = await FileApi.getDownloadUrl(uri, download: false);
      await _dio.download(
        url,
        path,
        deleteOnError: true,
        onReceiveProgress: (received, total) {
          if (total > 0) onProgress?.call(received / total);
        },
      );
      if (!File(path).existsSync() || File(path).lengthSync() == 0) {
        throw Exception('下载到的文件是空的');
      }
      _paths[key] = path;
      return path;
    } catch (e) {
      // 半截文件不能留，否则下次会当成缓存直接打开失败
      try {
        if (file.existsSync()) file.deleteSync();
      } catch (_) {}
      rethrow;
    }
  }

  /// 清掉放太久的 PDF，免得一遍遍打开把临时目录塞满
  static void _cleanOld(Directory dir) {
    try {
      final deadline =
          DateTime.now().subtract(const Duration(days: _keepDays));
      for (final e in dir.listSync()) {
        if (e is! File) continue;
        try {
          if (e.statSync().modified.isBefore(deadline)) e.deleteSync();
        } catch (_) {}
      }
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
