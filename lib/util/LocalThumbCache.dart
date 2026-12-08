import 'dart:collection';
import 'dart:typed_data';

/// 相册缩略图字节缓存（assetId → 缩略图 JPEG）。
///
/// 网格里已经解码过的缩略图，打开大图时可以直接拿来当首帧：
/// Hero 飞行和看图层的第一眼都是这张缩略图，不会先黑一下再出图。
/// 只放内存，进程结束即释放；超过上限按插入顺序淘汰最旧的，
/// 而不是整表清空——整表清空会让回滚到的页面全部闪一遍灰块。
class LocalThumbCache {
  static const int _max = 900;
  static final LinkedHashMap<String, Uint8List> _bytes =
      LinkedHashMap<String, Uint8List>();

  static Uint8List? get(String assetId) => _bytes[assetId];

  /// 文件被删掉后把缓存一并丢掉，避免缩略图残留在格子里
  static void remove(String assetId) => _bytes.remove(assetId);

  static void put(String assetId, Uint8List data) {
    _bytes.remove(assetId);
    _bytes[assetId] = data;
    while (_bytes.length > _max) {
      _bytes.remove(_bytes.keys.first);
    }
  }
}

