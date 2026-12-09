import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:cloudpavilion/exception/BusinessException.dart';
import 'package:cloudpavilion/exception/DebugReportException.dart';
import 'package:cloudpavilion/exception/LockConflictException.dart';
import 'package:cloudpavilion/thumb/FolderRevision.dart';
import 'package:cloudpavilion/util/AsyncGate.dart';
import 'package:cloudpavilion/util/DioUtil.dart';
import 'package:cloudpavilion/util/SpUtils.dart';
import 'package:cloudpavilion/util/TimeFlowDecoder.dart';

/// 文件相关 V4 API（URI 定位）
class FileApi {
  /// 用户文件根目录 URI
  static const String myRootUri = 'cloudreve://my';

  // ---------- 内存缓存（切页秒开，数据变更时失效） ----------

  /// 文件列表缓存（目录+排序 维度，短 TTL）
  static const Duration _listTtl = Duration(seconds: 60);
  static final Map<String, _ListCacheEntry> _listCache = {};

  /// 文件信息缓存（music:* 等元数据，避免播放切歌反复请求）
  static const Duration _infoTtl = Duration(minutes: 10);
  static final Map<String, _InfoCacheEntry> _infoCache = {};

  /// 使指定目录（或全部）的列表缓存失效（上传/删除/移动/重命名后调用）
  static void invalidateListCache({String? uri}) {
    if (uri == null) {
      _listCache.clear();
      return;
    }
    _listCache.removeWhere((key, _) => key.startsWith('$uri|'));
  }

  /// 账号切换 / 重新登录时清空全部缓存，避免跨账号数据串用
  static void clearAllCache() {
    _listCache.clear();
    _infoCache.clear();
    // 直链 URL 缓存随账号一并清空，防止跨账号复用
    _urlCache.clear();
    _urlCacheExpiryAt.clear();
    _thumbInflight.clear();
    _urlCacheLoaded = false;
    // 重置落盘链，避免 pending 写把旧账号直链缓存写回
    _urlCacheSaveTimer?.cancel();
    _urlCacheSaveTimer = null;
    _urlCacheWriteChain = Future.value();
    SpUtils.remove(_urlCachePrefKey);
  }

  // ---------- 下载直链缓存（持久化：有效期内复用同一 URL） ----------
  //
  // Cloudreve 直链带有效期（默认 1 小时），每次请求都会签发新 URL；
  // just_audio 的整曲缓存 key = sha256(URL)，URL 一旦变化缓存即失效、整曲重下。
  // 这里把 URL 持久化到本地，有效期内复用同一 URL，保证缓存 key 稳定。

  static const String _urlCachePrefKey = 'download_url_cache_v1';
  static final Map<String, String> _urlCache = {};
  static final Map<String, int> _urlCacheExpiryAt = {};
  static bool _urlCacheLoaded = false;
  /// 落盘串行链，避免并发写同一 key 互相覆盖
  static Future<void> _urlCacheWriteChain = Future.value();

  /// 合并落盘的延时器（详见 [_saveUrlCache]）
  static Timer? _urlCacheSaveTimer;

  /// 站点前缀：不同服务器不共享直链缓存
  static Future<String> _sitePrefix() async {
    final base = await SpUtils.getString('CurrentBaseUrl');
    return base.isEmpty ? 'default' : base;
  }

  static Future<void> _loadUrlCache() async {
    if (_urlCacheLoaded) return;
    _urlCacheLoaded = true;
    try {
      final raw = await SpUtils.getString(_urlCachePrefKey);
      if (raw.isEmpty) return;
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final now = DateTime.now().millisecondsSinceEpoch;
      map.forEach((key, v) {
        final e = v as Map<String, dynamic>;
        final exp = (e['expiresAt'] as num?)?.toInt() ?? 0;
        if (exp > now) {
          _urlCache[key] = e['url'] as String;
          _urlCacheExpiryAt[key] = exp;
        }
      });
    } catch (_) {}
  }

  /// 读取一条直链缓存：**必须校验有效期**。
  ///
  /// 直链 TTL 默认 1 小时，而 App 常驻后台可能远超这个时长；若只判断 key 存在，
  /// 就会把过期 URL 交给图片/播放器/下载器，表现为裂图、403 与下载失败。
  /// 命中过期项时立即从内存中移除（服务端仍会签发新 URL，由调用方重新请求）。
  @visibleForTesting
  static String? readUrlCacheForTest(String key) => _readUrlCache(key);

  /// 写入直链缓存（仅供测试构造用例；只写内存，不落盘）
  @visibleForTesting
  static void writeUrlCacheForTest(
      String key, String url, int expiresAtMs) {
    _urlCache[key] = url;
    _urlCacheExpiryAt[key] = expiresAtMs;
  }

  /// 清空直链缓存（仅供测试隔离用例）
  @visibleForTesting
  static void clearUrlCacheForTest() {
    _urlCache.clear();
    _urlCacheExpiryAt.clear();
  }

  static String? _readUrlCache(String key) {
    final url = _urlCache[key];
    if (url == null) return null;
    final expiresAt = _urlCacheExpiryAt[key] ?? 0;
    if (expiresAt <= DateTime.now().millisecondsSinceEpoch) {
      _urlCache.remove(key);
      _urlCacheExpiryAt.remove(key);
      return null;
    }
    return url;
  }

  /// 写入一条直链缓存并异步落盘（失败不影响主流程）
  /// 丢弃某个文件的直链缓存（直链失效 / 文件被覆盖后重新取）
  static Future<void> invalidateUrlCache(String uri,
      {bool download = true}) async {
    await _loadUrlCache();
    final key = '${await _sitePrefix()}|$uri|$download';
    _urlCache.remove(key);
    _urlCacheExpiryAt.remove(key);
  }

  static void _saveUrlCache(String key, String url, int expiresAtMs) {
    _urlCache[key] = url;
    _urlCacheExpiryAt[key] = expiresAtMs;
    // 合并落盘：一屏缩略图会连续写几十条，若每条都把整个 map 序列化一次，
    // 就是几十次「JSON 编码 + SharedPreferences 全量写」，主线程会明显发顿。
    // 这里只记脏标记，1.2 秒内没有新写入才真正落盘一次。
    _urlCacheSaveTimer?.cancel();
    _urlCacheSaveTimer = Timer(
        const Duration(milliseconds: 1200), _flushUrlCache);
  }

  static void _flushUrlCache() {
    _urlCacheSaveTimer?.cancel();
    _urlCacheSaveTimer = null;
    _urlCacheWriteChain = _urlCacheWriteChain.then((_) async {
      try {
        final now = DateTime.now().millisecondsSinceEpoch;
        final map = <String, dynamic>{};
        _urlCache.forEach((k, u) {
          final exp = _urlCacheExpiryAt[k];
          if (exp != null && exp > now) {
            map[k] = {'url': u, 'expiresAt': exp};
          }
        });
        await SpUtils.setString(_urlCachePrefKey, jsonEncode(map));
      } catch (_) {}
    });
  }

  /// 丢弃某个文件的缩略图直链缓存（直链 403/404 失效后重新申请）
  static Future<void> invalidateThumbUrl(String uri) async {
    await _loadUrlCache();
    final key = '${await _sitePrefix()}|thumb|$uri';
    _urlCache.remove(key);
    _urlCacheExpiryAt.remove(key);
  }

  /// 获取单个文件信息（含 metadata，如 music:title / music:artist 等）
  /// [extended] 为 true 时请求扩展信息（所有者 / 共享状态 / 存储实体等），用于详情展示
  static Future<Map<String, dynamic>> getFileInfo(String uri,
      {bool extended = false}) async {
    final key = '$uri|extended:$extended';
    final cached = _infoCache[key];
    if (cached != null && !cached.isExpired) return cached.data;
    var result = await DioUtil().request('/api/v4/file/info',
        method: DioMethod.get,
        params: {'uri': uri, if (extended) 'extended': 'true'});
    final data = result['data'];
    final map = data is Map
        ? Map<String, dynamic>.from(data)
        : <String, dynamic>{};
    _infoCache[key] = _InfoCacheEntry(map, DateTime.now());
    return map;
  }

  /// 文件列表
  /// 返回响应中的 data（含 files/parent/pagination）
  /// [orderBy]: name/size/updated_at/created_at
  /// [useCache] 为 false 时强制刷新（下拉刷新场景），成功后同样写入缓存
  /// [page] **从 0 开始**：服务端偏移分页按 `Offset(page * page_size)` 取数，
  /// 传 1 会跳过首页。仅在关闭游标分页的站点生效。
  /// [nextPageToken] 游标分页 token。Cloudreve V4 默认开启游标分页
  /// （`use_cursor_pagination=1`），此时 `page` 参数被服务端忽略，
  /// 翻页唯一可靠的方式是把上一页返回的 `pagination.next_token` 回传。
  static Future<Map<String, dynamic>> listFiles(String uri,
      {int page = 0,
      int pageSize = 100,
      String? orderBy,
      String? orderDirection,
      String? nextPageToken,
      bool useCache = true}) async {
    final key =
        '$uri|$page|$pageSize|$orderBy|$orderDirection|$nextPageToken';
    if (useCache) {
      final cached = _listCache[key];
      if (cached != null && !cached.isExpired) return cached.data;
    }
    var result = await DioUtil().request('/api/v4/file',
        method: DioMethod.get,
        params: {
          'uri': uri,
          'page': page,
          'page_size': pageSize,
          if (orderBy != null && orderBy.isNotEmpty) 'order_by': orderBy,
          if (orderDirection != null && orderDirection.isNotEmpty)
            'order_direction': orderDirection,
          if (nextPageToken != null && nextPageToken.isNotEmpty)
            'next_page_token': nextPageToken,
        });
    final data = result['data'];
    final map = data is Map
        ? Map<String, dynamic>.from(data)
        : <String, dynamic>{};
    _listCache[key] = _ListCacheEntry(map, DateTime.now());
    return map;
  }

  /// 新建文件/文件夹（type: 'file' | 'folder'）
  static Future<void> createFile(String uri, String type,
      {bool errOnConflict = false}) async {
    await DioUtil().request('/api/v4/file/create',
        method: DioMethod.post,
        data: {'uri': uri, 'type': type, 'err_on_conflict': errOnConflict});
    invalidateListCache();
    // 所在目录多了一个条目：父目录的「里面有什么」要重取
    FolderRevision.bumpForUris([uri]);
  }

  /// 新建文件夹。
  ///
  /// [errOnConflict] 为 true 时，同名已存在会让服务端**报错**；
  /// 为 false（默认）时 Cloudreve 会**自动改名**成「名字 (2)」——
  /// 这正是「每删一次相册就多出一个相册备份文件夹」的根源，
  /// 所以凡是不想产生重复目录的地方都必须传 true。
  static Future<void> createFolder(String parentUri, String name,
      {bool errOnConflict = false}) async {
    final uri =
        parentUri.endsWith('/') ? '$parentUri$name' : '$parentUri/$name';
    await createFile(uri, 'folder', errOnConflict: errOnConflict);
  }

  /// 重命名
  static Future<void> renameFile(String uri, String newName) async {
    await DioUtil().request('/api/v4/file/rename',
        method: DioMethod.post, data: {'uri': uri, 'new_name': newName});
    invalidateListCache();
    // 改名后旧文件多不在候选里，但同目录其它文件的顺序会变，一并重取
    FolderRevision.bumpForUris([uri]);
  }

  /// 删除（默认进回收站；skipSoftDelete=true 为彻底删除）
  /// 若目标被占用（锁冲突 Code=40073），抛出 [LockConflictException] 供「强制解锁」处理；
  /// 其它非 0 业务码（无权限 / 参数错误等）由 `DioUtil.request` 统一抛 [BusinessException]
  static Future<void> deleteFiles(List<String> uris,
      {bool skipSoftDelete = false}) async {
    try {
      await DioUtil().request('/api/v4/file',
          method: DioMethod.delete,
          data: {'uris': uris, 'skip_soft_delete': skipSoftDelete});
    } on BusinessException catch (e) {
      // 文件被占用（40073）：抛 LockConflictException 供「强制解锁」处理
      if (e.code == 40073) {
        throw LockConflictException(_conflictTokens(e.data));
      }
      rethrow;
    }
    invalidateListCache();
    // 删掉的文件可能正是文件夹图标上那四张小图：所在目录必须失效，
    // 否则父目录的格子会一直显示已经不存在的图（用户报的就是这个）
    FolderRevision.bumpForUris(uris);
  }

  /// 强制解锁被占用的文件（Cloudreve 锁冲突 40073 场景，token 取自冲突响应）
  static Future<void> unlockFiles(List<String> tokens) async {
    if (tokens.isEmpty) return;
    await DioUtil().request('/api/v4/file/lock',
        method: DioMethod.delete, data: {'tokens': tokens});
  }

  /// 从锁冲突响应 data（[BusinessException.data]）中提取各文件的解锁 token
  static List<String> _conflictTokens(dynamic data) {
    if (data is List) {
      return data
          .map<String?>((c) => c is Map ? c['token']?.toString() : null)
          .whereType<String>()
          .toList();
    }
    return const [];
  }

  /// 移动 / 复制文件到目标文件夹
  /// [copy] 为 true 时复制，false 时移动
  static Future<void> moveOrCopyFiles(List<String> uris, String dst,
      {bool copy = false}) async {
    await DioUtil().request('/api/v4/file/move',
        method: DioMethod.post,
        data: {'uris': uris, 'dst': dst, 'copy': copy});
    invalidateListCache();
    // 源目录少了几项、目标目录多了几项，两边都要重取
    FolderRevision.bumpForUris(uris);
    FolderRevision.bump(dst);
  }

  /// 缩略图直链接口的并发上限。
  ///
  /// 之前这里是 4 并发 + 110ms 匀速放行（≈9 个/秒）。那套参数是服务端
  /// 还在「768MB 内存 + 15 个 worker + txt 交给 LibreOffice」时定的：
  /// 服务端确实会被打爆，限流是为了不 503。服务端修好之后（4 个 worker、
  /// 无 nginx 限流、txt 不再走 LibreOffice），这个节奏就成了唯一的瓶颈：
  /// 一屏 40 张图，光「取直链」就是 40 × 110ms ≈ 4.4 秒，用户看到的就是
  /// 缩略图一张一张往外蹦、而且后面几张总也不出来。
  ///
  /// 现在与网页端对齐：同时放 10 个，不做匀速间隔。直链接口本身很轻
  /// （命中缓存时 20ms 级），真正的重活在后面拉图那一步。
  /// 比上层（ThumbLoader 可见格子 6 + 预览 2）略大，避免「外层拿到名额、
  /// 内层又排队」的双重阻塞 —— 两层都排到时，一次卡顿会同时冻住两条通道。
  static final AsyncGate _thumbGate = AsyncGate(10, queueTimeout: null);

  /// 缩略图接口自身的超时：服务端现场转码偶发卡住，默认 60 秒会把闸门名额
  /// 占死一分钟，后面的图全部排队失败。这里收紧到 15 秒，卡住就放弃重试。
  /// 缩略图接口是**服务端现场转码**（尤其大图 / 非常见格式），第一次访问
  /// 某个目录时服务端要一张张生成，15 秒根本不够 —— 客户端先放弃，用户再进
  /// 一次却「瞬间」出来，因为那时服务端已经转好并缓存了。这里放宽到 60 秒：
  /// 界面上有进度线在走，等得住；提前放弃只会白白制造一次失败。
  /// 服务端现场转码要时间，但也不能给到 5 分钟：真卡住时会把名额占太久，
  /// 界面看起来就是「一张都不加载」。120 秒足够慢速机械硬盘转一张缩略图，
  /// 超时后交给无限重试（服务端转完缓存后，重试必然命中）。
  static const Duration _thumbTimeout = Duration(seconds: 120);

  /// 缩略图直链的复用期。
  ///
  /// 直链带 1 小时签名，但**没必要按 1 小时丢弃**：过期后服务端会返回 403，
  /// 客户端收到 403 会立刻换新直链（见 CachedImage.onLinkExpired）。
  /// 把复用期拉长，等于每个文件一辈子只请求一次缩略图接口，
  /// 大幅减少「进目录时几十个请求一起打服务端」的压力。
  static const Duration _thumbUrlKeep = Duration(days: 30);

  /// 取直链请求的在途去重表。
  ///
  /// 同一个文件可能同时被「页面预热」和「格子自己加载」请求到（还有列表和
  /// 网格切换时的重复构建），没有这张表就会把同一张图请求两三次：既慢，
  /// 又会让服务端多做一遍无谓的转码。
  static final Map<String, Future<String?>> _thumbInflight = {};

  /// 获取图片缩略图 URL
  /// 自动处理混淆 URL 解码与相对路径补全；非图片或失败时返回 null。
  /// 缩略图直链带有效期（默认 1 小时）：持久化复用同一 URL，
  /// 保证 CachedImage 缓存 key（url）稳定，避免每次浏览列表重复下载缩略图。
  static Future<String?> getThumbnailUrl(String uri) {
    final running = _thumbInflight[uri];
    if (running != null) return running;
    final f = _getThumbnailUrl(uri);
    _thumbInflight[uri] = f;
    return f.whenComplete(() => _thumbInflight.remove(uri));
  }

  static Future<String?> _getThumbnailUrl(String uri) async {
    await _loadUrlCache();
    final key = '${await _sitePrefix()}|thumb|$uri';
    final cached = _readUrlCache(key);
    if (cached != null) return cached;

    var result = await _thumbGate.run(() => DioUtil().request(
        '/api/v4/file/thumb',
        method: DioMethod.get,
        params: {'uri': uri},
        options: Options(receiveTimeout: _thumbTimeout)));
    final data = result['data'];
    if (data == null) return null;
    var url = data['url']?.toString() ?? '';
    if (url.isEmpty) return null;
    if (data['obfuscated'] == true) {
      final decoded = TimeFlowDecoder.decode(url);
      if (decoded == null || decoded.isEmpty) return null;
      url = decoded;
    }
    if (url.startsWith('/')) {
      final base = await SpUtils.getString('CurrentBaseUrl');
      url = '$base$url';
    }

    // 不按接口给的 expires 丢弃：过期后下载会 403，届时自动换新直链。
    // 这样每个文件一辈子只需要请求一次缩略图接口（详见 _thumbUrlKeep）。
    _saveUrlCache(key, url,
        DateTime.now().add(_thumbUrlKeep).millisecondsSinceEpoch);
    return url;
  }

  /// 回收站根 URI
  static const String trashUri = 'cloudreve://trash';

  /// 从回收站恢复文件
  static Future<void> restoreFiles(List<String> uris) async {
    await DioUtil().request('/api/v4/file/restore',
        method: DioMethod.post, data: {'uris': uris});
    invalidateListCache();
    FolderRevision.bumpForUris(uris);
  }

  /// 获取下载/预览临时直链（无需认证头即可访问）
  /// [download] 为 true 时浏览器会下载而不是直接预览
  static Future<String> getDownloadUrl(String uri,
      {bool download = true}) async {
    // 直链带有效期（默认 1 小时）：有效期内复用同一 URL，保证
    // just_audio 缓存 key（sha256(url)）稳定，避免 app 重启 / 直链过期后整曲重下。
    //
    // 预览（download=false）不复用缓存：直链里的短 ID 绑的是「当时的文件实体」，
    // 同名文件被重新上传 / 覆盖后，旧直链仍然签名有效，但服务端会返回 200 + 0 字节
    // （Flutter 侧报 NetworkImage is an empty file）。预览每次现取最稳。
    final key = '${await _sitePrefix()}|$uri|$download';
    if (download) {
      await _loadUrlCache();
      final cached = _readUrlCache(key);
      if (cached != null) return cached;
    }

    var result = await DioUtil().request('/api/v4/file/url',
        method: DioMethod.post, data: {'uris': [uri], 'download': download});
    final urls = result['data']['urls'] as List;
    final url = urls.first['url'] as String;
    if (!download) return url;

    // 过期时间：优先取接口返回的 expires（RFC3339），缺失时按默认 1 小时兜底；
    // 预留安全余量（TTL 的 10%，10s~60s），避免在直链失效边缘复用旧 URL
    DateTime? expires;
    final rawExpires = (result['data'] as Map?)?['expires'];
    if (rawExpires is String && rawExpires.isNotEmpty) {
      expires = DateTime.tryParse(rawExpires);
    }
    final now = DateTime.now();
    final ttlMs = expires == null
        ? const Duration(hours: 1).inMilliseconds
        : expires.difference(now).inMilliseconds;
    final marginMs = (ttlMs * 0.1).clamp(10000, 60000).toInt();
    _saveUrlCache(key, url, now.millisecondsSinceEpoch + ttlMs - marginMs);
    return url;
  }

  /// 创建上传会话
  /// 返回 data（含 session_id / chunk_size / expires）
  /// [mimeType]/[lastModified] 为空时不传，由服务器自动推断
  static Future<Map<String, dynamic>> createUploadSession(String uri, int size,
      {String? mimeType, int? lastModified}) async {
    final result = await DioUtil().request('/api/v4/file/upload',
        method: DioMethod.put,
        data: {
          'uri': uri,
          'size': size,
          if (mimeType != null && mimeType.isNotEmpty) 'mime_type': mimeType,
          if (lastModified != null) 'last_modified': lastModified,
        });
    final data = result['data'];
    if (data == null) {
      // 服务器拒绝了上传会话创建，透出具体原因
      throw DebugReportException(
          result['msg']?.toString() ?? '创建上传会话失败');
    }
    return data;
  }

  /// 取消 / 删除上传会话，释放被占用的目标名称。
  /// 上传被取消或失败后应先调用本方法释放会话，否则该 URI 一直被占用，
  /// 重试 / 再次上传同名文件会提示「同名对象已存在」
  static Future<void> deleteUploadSession(String sessionId, String uri) async {
    await DioUtil().request('/api/v4/file/upload',
        method: DioMethod.delete,
        data: {'id': sessionId, 'uri': uri});
  }

  /// 上传分片（octet-stream，dio 自动设置 Content-Length）
  static Future<void> uploadChunk(
    String sessionId,
    int index,
    Uint8List bytes, {
    ProgressCallback? onSendProgress,
    CancelToken? cancelToken,
  }) async {
    await DioUtil().request('/api/v4/file/upload/$sessionId/$index',
        method: DioMethod.post,
        data: bytes,
        cancelToken: cancelToken,
        onSendProgress: onSendProgress,
        options: Options(
          contentType: 'application/octet-stream',
        ));
  }

  /// 写入文件内容（文件不存在时自动创建；用于新建文件 / 编辑文本）
  static Future<void> updateFileContent(String uri, String content) async {
    await DioUtil().request('/api/v4/file/content',
        method: DioMethod.put,
        params: {'uri': uri},
        data: Uint8List.fromList(utf8.encode(content)),
        options: Options(contentType: 'application/octet-stream'));
    invalidateListCache();
  }
}

/// 文件列表缓存条目
class _ListCacheEntry {
  final Map<String, dynamic> data;
  final DateTime at;
  bool get isExpired =>
      DateTime.now().difference(at) > FileApi._listTtl;

  _ListCacheEntry(this.data, this.at);
}

/// 文件信息缓存条目
class _InfoCacheEntry {
  final Map<String, dynamic> data;
  final DateTime at;
  bool get isExpired =>
      DateTime.now().difference(at) > FileApi._infoTtl;

  _InfoCacheEntry(this.data, this.at);
}
