import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 一个从系统分享进来的文件（已由原生侧复制到应用缓存）
class SharedFile {
  final String path;
  final String name;
  final String mime;
  final int size;

  const SharedFile({
    required this.path,
    required this.name,
    required this.mime,
    required this.size,
  });

  factory SharedFile.fromMap(Map<String, dynamic> m) => SharedFile(
        path: (m['path'] ?? '').toString(),
        name: (m['name'] ?? '').toString(),
        mime: (m['mime'] ?? '').toString(),
        size: int.tryParse((m['size'] ?? '0').toString()) ?? 0,
      );
}

/// 系统「分享到云阁」接收器。
///
/// 相册 / 文件管理器点「发送」选到云阁时，原生侧会把文件复制到缓存，
/// 然后通过 channel 推过来；冷启动时则由 [init] 主动取一次积压。
class ShareIntake {
  ShareIntake._();
  static final ShareIntake instance = ShareIntake._();

  static const MethodChannel _ch = MethodChannel('cloudreve/share');

  /// 待处理的分享文件，界面监听后弹确认框上传
  final ValueNotifier<List<SharedFile>> pending =
      ValueNotifier<List<SharedFile>>(const []);

  /// 上次分享里读不出内容的文件数（云相册未下载 / 未给相册权限）
  final ValueNotifier<int> failedCount = ValueNotifier<int>(0);

  bool _inited = false;

  Future<void> init() async {
    if (_inited) return;
    _inited = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'onShare') _handlePayload(call.arguments);
      return null;
    });
    try {
      final res = await _ch.invokeMethod<dynamic>('consumeInitial');
      _handlePayload(res);
    } catch (_) {
      // 通道不可用（非 Android 平台）时忽略
    }
  }

  /// 原生侧回传结构：{files: [...], failed: [...]}
  void _handlePayload(dynamic payload) {
    List<dynamic> files = const [];
    List<dynamic> failed = const [];
    if (payload is Map) {
      final f = payload['files'];
      final e = payload['failed'];
      if (f is List) files = f;
      if (e is List) failed = e;
    } else if (payload is List) {
      files = payload; // 兼容旧结构
    }
    if (failed.isNotEmpty) failedCount.value = failed.length;

    final items = <SharedFile>[];
    for (final e in files) {
      if (e is Map) {
        final sf = SharedFile.fromMap(Map<String, dynamic>.from(e));
        // 0 字节的复制结果是无效的（相册云端照片常见），不要进队列
        if (sf.path.isNotEmpty && sf.size > 0) items.add(sf);
      }
    }
    if (items.isEmpty) return;
    pending.value = List<SharedFile>.of(pending.value)..addAll(items);
  }

  /// 处理完（或用户放弃）后清空
  void clear() => pending.value = const [];

  /// 清掉分享中转目录里过期文件（原生侧只删 24h 前的，不影响正在上传的）
  Future<void> clearCache() async {
    try {
      await _ch.invokeMethod('clearCache');
    } catch (_) {}
  }
}
