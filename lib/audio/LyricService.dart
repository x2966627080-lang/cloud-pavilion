import 'dart:convert';
import 'dart:io';

import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/audio/Lyric.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/model/FileListPage.dart';
import 'package:cloudpavilion/thumb/FolderRevision.dart';

/// 歌词加载：优先找**同目录同名 `.lrc`**（国内音乐收藏最常见的形式），
/// 没有就返回 null，界面显示「暂无歌词」。
///
/// 为什么不做在线歌词搜索：这是个自建网盘的播放器，不联外网歌词库；
/// 用户把 `.lrc` 和歌曲放一起就能用，简单且不会泄露听歌记录。
class LyricService {
  LyricService._();

  static final LyricService instance = LyricService._();

  /// 找不到歌词的缓存有效期：用户随时可能补一个 .lrc 进来
  static const Duration ttl = Duration(minutes: 5);

  /// 目录列表来源（测试里可替换）
  static Future<List<FileItemModel>> Function(String dirUri) lister =
      _defaultLister;

  static Future<List<FileItemModel>> _defaultLister(String dirUri) async {
    final data = await FileApi.listFiles(dirUri, pageSize: 200);
    return FileListPage.fromData(data).items;
  }

  final Map<String, Lyric?> _cache = <String, Lyric?>{};
  final Map<String, DateTime> _cacheAt = <String, DateTime>{};
  final Map<String, Future<Lyric?>> _inflight = <String, Future<Lyric?>>{};

  /// 已经加载好的歌词（没有则 null）。界面可同步读，避免闪烁。
  Lyric? peek(String uri) => _cache[uri];

  Future<Lyric?> load(String uri) {
    if (uri.isEmpty) return Future<Lyric?>.value(null);
    final at = _cacheAt[uri];
    if (at != null && DateTime.now().difference(at) <= ttl) {
      return Future<Lyric?>.value(_cache[uri]);
    }
    final running = _inflight[uri];
    if (running != null) return running;
    final f = _load(uri);
    _inflight[uri] = f;
    return f.whenComplete(() => _inflight.remove(uri));
  }

  Future<Lyric?> _load(String uri) async {
    Lyric? lyric;
    try {
      final lrcUri = await _findLrc(uri);
      if (lrcUri != null) {
        final text = await _downloadText(lrcUri);
        if (text != null) lyric = Lyric.parse(text);
      }
    } catch (_) {
      lyric = null;
    }
    _cache[uri] = lyric;
    _cacheAt[uri] = DateTime.now();
    return lyric;
  }

  /// 在音频所在目录里找同名 .lrc
  Future<String?> _findLrc(String audioUri) async {
    final dir = FolderRevision.parentOf(audioUri);
    if (dir == audioUri) return null;
    final files = await lister(dir);
    final base = _baseName(audioUri);
    if (base.isEmpty) return null;

    String? contains;
    for (final f in files) {
      if (f.isDir) continue;
      final name = f.name.toLowerCase();
      if (!name.endsWith('.lrc')) continue;
      final lb = _baseName(f.name);
      if (lb == base) return f.path; // 同名：最准确
      if (contains == null && (lb.contains(base) || base.contains(lb))) {
        contains = f.path;
      }
    }
    return contains;
  }

  /// 去掉扩展名并小写：`晴天.MP3` → `晴天`
  static String _baseName(String name) {
    var n = name;
    final slash = n.lastIndexOf('/');
    if (slash >= 0) n = n.substring(slash + 1);
    final dot = n.lastIndexOf('.');
    if (dot > 0) n = n.substring(0, dot);
    return n.trim().toLowerCase();
  }

  Future<String?> _downloadText(String uri) async {
    // 走直链：自建网盘的下载地址本身带签名，不需要额外鉴权头
    final url = await FileApi.getDownloadUrl(uri, download: false);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.getUrl(Uri.parse(url));
      final resp = await req.close();
      if (resp.statusCode >= 400) return null;
      final out = BytesBuilder(copy: false);
      const max = 1024 * 1024; // 歌词不会超过 1MB
      var got = 0;
      await for (final chunk in resp) {
        out.add(chunk);
        got += chunk.length;
        if (got >= max) break;
      }
      // LRC 绝大多数是 UTF-8；带 GBK 的会显示成乱码，
      // 但至少不会崩溃（allowMalformed）
      return utf8.decode(out.takeBytes(), allowMalformed: true);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  void clear() {
    _cache.clear();
    _cacheAt.clear();
  }
}
