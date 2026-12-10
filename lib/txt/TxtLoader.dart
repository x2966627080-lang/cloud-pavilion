import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/txt/TxtCodec.dart';

/// TXT 读写：从网盘取原始字节 → 自动识别编码 → 文本；保存走 Cloudreve 的
/// `/file/content`（整文件替换，UTF-8）。
class TxtLoader {
  TxtLoader._();

  /// 单文件上限 32MB，再大就不适合在手机上编辑 / 分页了
  static const int maxBytes = 32 * 1024 * 1024;

  static final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 20),
    receiveTimeout: const Duration(minutes: 3),
    sendTimeout: const Duration(minutes: 3),
  ));

  /// 测试用：替换掉网络读取
  static Future<TxtText> Function(FileItemModel item)? loadOverride;

  static Future<TxtText> load(FileItemModel item) async {
    final override = loadOverride;
    if (override != null) return override(item);
    final bytes = await loadBytes(item);
    return TxtCodec.decode(bytes);
  }

  /// 只取原始字节（EPUB 这类自带格式的文件自己解析）
  static Future<Uint8List> loadBytes(FileItemModel item) async {
    if (item.size > maxBytes) {
      throw Exception('文件太大（${(item.size / 1024 / 1024).toStringAsFixed(0)}MB），'
          '建议先下载到本地再看');
    }
    final url = await FileApi.getDownloadUrl(item.path, download: false);
    final resp = await _dio.get<List<int>>(
      url,
      options: Options(responseType: ResponseType.bytes),
    );
    final bytes = Uint8List.fromList(resp.data ?? const <int>[]);
    if (bytes.isEmpty) throw Exception('文件是空的');
    return bytes;
  }

  /// 保存（整文件替换）
  static Future<void> save(String path, String text) =>
      FileApi.updateFileContent(path, text);
}
