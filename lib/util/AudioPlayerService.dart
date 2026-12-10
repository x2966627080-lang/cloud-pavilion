import 'dart:async';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/audio/AudioArtwork.dart';
import 'package:cloudpavilion/audio/PlayQueue.dart';
import 'package:cloudpavilion/enums/FileType.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/util/AppCache.dart';
import 'package:cloudpavilion/util/ReveAudioHandler.dart';
import 'package:just_audio/just_audio.dart';

/// 全局音频播放服务（单例）
///
/// 基于 just_audio + audio_service：支持后台播放（锁屏/退出应用持续播放），
/// 系统媒体通知栏由 [ReveAudioHandler] 提供（上一曲/播放暂停/下一曲 + 可拖动进度条）。
///
/// **播放策略（这次重写的关键）**：一次只加载**当前这一首**。
///
/// 之前是把整个播放列表（全站音频库，可能 200 首）一次性取完直链、
/// 塞进 ConcatenatingAudioSource。那样只要其中**任意一首**的直链失败
/// （文件被删、无权限、服务端抖一下），整批 `setAudioSource` 就抛异常，
/// 用户点了歌却什么都没播；而且启动要等几十上百个请求。
///
/// 现在每首歌独立加载、独立容错：
/// - 点了哪首就播哪首，某首打不开只影响它自己；
/// - 首播只发 1 个请求，点下去几乎立刻出声（直链本身有缓存）；
/// - 列表循环 / 单曲循环由 [loop] + 播放完成事件自己实现，不依赖播放器队列。
class AudioPlayerService extends ChangeNotifier {
  AudioPlayerService._() {
    _player = ReveAudioHandler.instance!.player;
    // 通知栏的上一曲 / 下一曲交给本服务（单曲源时播放器自己是切不动的）
    ReveAudioHandler.onSkipNext = () => switchTrack(1);
    ReveAudioHandler.onSkipPrevious = () => switchTrack(-1);

    _player.positionStream.listen((p) {
      if (p != position) {
        position = p;
        positionNotifier.value = p;
      }
    });
    _player.durationStream.listen((d) {
      final v = d ?? Duration.zero;
      if (v == duration) return;
      duration = v;
      // 时长就绪后写进通知栏队列，系统媒体面板才会出现可拖动进度条
      if (v > Duration.zero) {
        ReveAudioHandler.instance?.updateDuration(currentIndex, v);
      }
      notifyListeners();
    });
    _player.playerStateStream.listen((s) {
      if (s.playing != playing) {
        playing = s.playing;
        notifyListeners();
      }
      final buf = s.processingState == ProcessingState.loading ||
          s.processingState == ProcessingState.buffering;
      if (buf != buffering) {
        buffering = buf;
        notifyListeners();
      }
    });
    // 播完一首：由本服务决定下一首（单曲源不会自己往下走）
    _player.processingStateStream
        .distinct()
        .listen((s) => s == ProcessingState.completed ? _onCompleted() : null);
    Connectivity().onConnectivityChanged.listen((results) {
      final wifi = results.any((r) => r == ConnectivityResult.wifi);
      if (wifi != _isWifi) {
        _isWifi = wifi;
        notifyListeners();
      }
    });
  }

  static final AudioPlayerService instance = AudioPlayerService._();

  late final AudioPlayer _player;
  List<FileItemModel> playlist = [];
  int currentIndex = -1;

  /// 首次加载（没有任何播放内容时显示全屏加载）
  bool loading = false;

  /// 切歌 / 缓冲中（界面保持，播放键位置显示小菊花）
  bool buffering = false;
  bool playing = false;
  double volume = 1.0;

  /// 循环模式：0=列表循环 1=单曲循环 2=顺序播放（播完最后一首停）
  int loop = 0;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  String? error;

  /// 播放进度单独用 notifier 广播。
  ///
  /// 进度每秒要刷好几次，如果走 [notifyListeners]，播放页（含整屏模糊背景、
  /// 旋转封面、歌词）会被整棵树重建，低端机上直接掉帧。界面只订阅这个
  /// notifier 就能只重画进度条与歌词行。
  final ValueNotifier<Duration> positionNotifier =
      ValueNotifier<Duration>(Duration.zero);

  /// 当前曲目媒体信息（播放页 / 通知栏展示）
  String? currentTitle;
  String? currentArtist;
  String? currentAlbum;

  /// 服务端缩略图直链（没有内嵌封面时用）
  String? currentCover;

  /// 内嵌封面字节（优先显示，不依赖网络）
  Uint8List? coverBytes;

  /// 封面是否还在取（界面显示一个小进度圈）
  bool coverLoading = false;

  /// 封面来源 / 失败原因（长按封面可看到，方便排查某首歌为什么没图）
  String? coverDiag;

  /// 全站音频库缓存
  List<FileItemModel>? _libraryCache;
  DateTime? _libraryCacheAt;
  static const _cacheTtl = Duration(seconds: 60);
  int? _metaLoadingFor;

  /// 加载代际：快速连点只让最后一次生效，避免两首歌互相覆盖
  int _loadSeq = 0;

  bool _isWifi = true;
  DateTime _lastEvictAt = DateTime.fromMillisecondsSinceEpoch(0);

  bool get isActive => playlist.isNotEmpty && currentIndex >= 0;

  String get currentName =>
      currentIndex >= 0 && currentIndex < playlist.length
          ? playlist[currentIndex].name
          : '';

  String get currentUri =>
      currentIndex >= 0 && currentIndex < playlist.length
          ? playlist[currentIndex].path
          : '';

  FileItemModel? get currentTrack =>
      currentIndex >= 0 && currentIndex < playlist.length
          ? playlist[currentIndex]
          : null;

  /// 用新播放列表开始播放
  Future<void> start(List<FileItemModel> list, int index) async {
    if (list.isEmpty) return;
    playlist = List.of(list);
    currentIndex = index.clamp(0, list.length - 1);
    error = null;
    _resetTrackVisuals();
    position = Duration.zero;
    positionNotifier.value = Duration.zero;
    _syncQueue();
    await _loadCurrent(autoPlay: true);
  }

  /// 从任意入口播放：播放列表统一为「全站音频库」。
  ///
  /// 关键点：**目标歌曲找不到时也必须播它自己** ——
  /// 之前这里退化成「播音频库第一首」，用户点了 A 却在放 B。
  Future<void> playFromLibrary(FileItemModel target) async {
    try {
      final audioList = await _library();
      final resolved = resolvePlayQueue(audioList, target);
      // 队列没变（同一份全站库）：直接跳，不重建播放源
      if (_sameLibrary(playlist, resolved.items)) {
        await jumpTo(resolved.index);
      } else {
        await start(resolved.items, resolved.index);
      }
    } catch (_) {
      // 库列表拉不到也要播这首歌，绝不静默什么都不做
      await start(<FileItemModel>[target], 0);
    }
  }

  Future<List<FileItemModel>> _library() async {
    final cached = _libraryCache;
    final at = _libraryCacheAt;
    if (cached != null && at != null && DateTime.now().difference(at) <= _cacheTtl) {
      return cached;
    }
    final data = await FileApi.listFiles(
        '${FileApi.myRootUri}?category=audio',
        pageSize: 200);
    final files = data['files'];
    final list = <FileItemModel>[];
    if (files is List) {
      for (final e in files) {
        final item = FileItemModel.fromJson(e as Map<String, dynamic>);
        if (FileType.isAudio(item.type, item.name)) list.add(item);
      }
    }
    _libraryCache = list;
    _libraryCacheAt = DateTime.now();
    return list;
  }

  bool _sameLibrary(List<FileItemModel> a, List<FileItemModel> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].path != b[i].path) return false;
    }
    return true;
  }

  /// 切换上一首 / 下一首（列表循环）
  Future<void> switchTrack(int delta) async {
    if (playlist.isEmpty) return;
    final next = (currentIndex + delta + playlist.length) % playlist.length;
    await jumpTo(next);
  }

  /// 跳转到指定曲目
  ///
  /// 同一首歌重复点击时：暂停状态就继续播放（以前这里直接 return，
  /// 所以「点了歌却不出声」）。
  Future<void> jumpTo(int index) async {
    if (index < 0 || index >= playlist.length) return;
    if (index == currentIndex) {
      if (!_player.playing) {
        // 播完了再点：从头来
        if (duration > Duration.zero && position >= duration) {
          await _player.seek(Duration.zero);
        }
        await _safePlay();
      }
      return;
    }
    currentIndex = index;
    error = null;
    _resetTrackVisuals();
    // 进度归零：加载失败时进度条也不会停在上一首的位置
    position = Duration.zero;
    positionNotifier.value = Duration.zero;
    _syncQueue();
    notifyListeners();
    await _loadCurrent(autoPlay: true);
  }

  /// 加载并播放当前曲目（只请求这一首的直链）
  Future<void> _loadCurrent({required bool autoPlay}) async {
    if (playlist.isEmpty || currentIndex < 0) return;
    final seq = ++_loadSeq;
    error = null;
    buffering = true;
    notifyListeners();

    final f = playlist[currentIndex];
    // 元数据 + 封面跟播放源互不依赖：先起这两个请求，别等播放器。
    // 这样即使这首歌最后放不出来，界面上的歌名和封面也已经在了。
    unawaited(_refreshMediaInfo(currentIndex));
    try {
      final url = await FileApi.getDownloadUrl(f.path, download: false)
          .timeout(const Duration(seconds: 45));
      if (seq != _loadSeq) return; // 用户又点了别的歌，这次结果作废
      if (url.isEmpty) throw StateError('空直链');
      await _player.setAudioSource(
        ProgressiveAudioSource(Uri.parse(url)),
        preload: true,
      );
      if (seq != _loadSeq) return;
      await _player.setVolume(volume);
      await _player.setLoopMode(_loopModeFor(loop));
      ReveAudioHandler.instance?.setCurrentIndex(currentIndex);
      if (autoPlay) await _safePlay();
      _prefetchNextCover();
      _evictCacheIfNeeded();
    } catch (e) {
      if (seq != _loadSeq) return;
      error = '这首歌暂时无法播放，稍后再试';
      playing = false;
    } finally {
      if (seq == _loadSeq) {
        loading = false;
        buffering = false;
        notifyListeners();
      }
    }
  }

  /// 播完一首：列表循环 → 下一首；顺序播放 → 停。
  /// 单曲循环交给播放器的 LoopMode.one，自己不介入。
  Future<void> _onCompleted() async {
    if (playlist.isEmpty) return;
    if (loop == 1) return;
    if (loop == 2) {
      playing = false;
      notifyListeners();
      return;
    }
    await switchTrack(1);
  }

  /// 单曲源下的循环映射：
  /// 列表循环（0）必须用 off + 完成事件手动切歌，
  /// 否则 LoopMode.all 会让同一首歌无限重播。
  LoopMode _loopModeFor(int m) {
    switch (m) {
      case 1:
        return LoopMode.one;
      default:
        return LoopMode.off;
    }
  }

  void _resetTrackVisuals() {
    currentTitle = null;
    currentArtist = null;
    currentAlbum = null;
    currentCover = null;
    coverBytes = null;
    coverDiag = null;
    coverLoading = false;
  }

  Future<void> _safePlay() async {
    try {
      await _player.play();
    } catch (_) {
      error = '播放失败，请检查网络后重试';
      notifyListeners();
    }
  }

  Future<void> togglePlay() async {
    if (_player.playing) {
      await _player.pause();
    } else {
      await _safePlay();
    }
  }

  void seekTo(Duration d) => _player.seek(d);

  void setVolume(double v) {
    volume = v;
    _player.setVolume(v);
    notifyListeners();
  }

  /// 循环模式切换：列表循环 → 单曲循环 → 顺序播放
  void toggleLoop() {
    loop = (loop + 1) % 3;
    _player.setLoopMode(_loopModeFor(loop));
    notifyListeners();
  }

  /// 从播放列表移除若干曲目（多选删除后调用）
  void removeFromPlaylist(Iterable<FileItemModel> items) {
    final paths = items.map((e) => e.path).toSet();
    if (paths.isEmpty) return;
    final cur = currentUri;
    final wasPlaying = _player.playing;
    final removingCurrent = cur.isNotEmpty && paths.contains(cur);
    playlist.removeWhere((e) => paths.contains(e.path));
    if (playlist.isEmpty) {
      stop();
      return;
    }
    if (removingCurrent) {
      currentIndex = currentIndex.clamp(0, playlist.length - 1);
      _syncQueue();
      _loadCurrent(autoPlay: wasPlaying);
    } else {
      final idx = playlist.indexWhere((e) => e.path == cur);
      currentIndex = idx < 0 ? 0 : idx;
      _syncQueue();
      notifyListeners();
    }
  }

  void stop() {
    _loadSeq++; // 作废在飞的加载
    _player.stop();
    playlist = [];
    currentIndex = -1;
    playing = false;
    loading = false;
    buffering = false;
    position = Duration.zero;
    positionNotifier.value = Duration.zero;
    duration = Duration.zero;
    error = null;
    currentTitle = null;
    currentArtist = null;
    currentAlbum = null;
    currentCover = null;
    coverBytes = null;
    coverDiag = null;
    coverLoading = false;
    ReveAudioHandler.instance?.clear();
    _evictCacheIfNeeded();
    notifyListeners();
  }

  /// 同步通知栏队列（全部曲目），并把当前曲目设为播放中
  void _syncQueue() {
    final items = <MediaItem>[];
    for (final f in playlist) {
      final md = f.metadata;
      items.add(MediaItem(
        id: f.path,
        title: md?['music:title'] ?? f.name,
        artist: md?['music:artist'],
        album: md?['music:album'],
      ));
    }
    ReveAudioHandler.instance?.setQueue(items, currentIndex);
  }

  /// 补拉当前曲目的元数据（列表接口通常不带 music:* 字段）
  Future<void> _refreshMediaInfo(int index) async {
    if (index != currentIndex || _metaLoadingFor == index) return;
    _metaLoadingFor = index;
    try {
      final f = playlist[index];
      var md = f.metadata;
      if (md == null || !md.containsKey('music:title')) {
        try {
          final info = await FileApi.getFileInfo(f.path);
          final raw = info['metadata'];
          if (raw is Map) {
            md = raw.map((k, v) => MapEntry(k.toString(), v.toString()));
            playlist[index] = FileItemModel(
              type: f.type,
              id: f.id,
              name: f.name,
              size: f.size,
              path: f.path,
              createdAt: f.createdAt,
              updatedAt: f.updatedAt,
              metadata: md,
            );
          }
        } catch (_) {}
      }
      if (index != currentIndex) return;
      currentTitle = md?['music:title'] ?? f.name;
      currentArtist = md?['music:artist'];
      currentAlbum = md?['music:album'];
      ReveAudioHandler.instance?.updateTrackInfo(
        index,
        title: currentTitle,
        artist: currentArtist,
        album: currentAlbum,
      );
      notifyListeners();
      await _loadCover(index);
    } finally {
      if (_metaLoadingFor == index) _metaLoadingFor = null;
    }
  }

  /// 封面：**先解析内嵌专辑图**，再退回服务端缩略图。
  ///
  /// 顺序很重要：之前先问服务端，服务端只要有响应（哪怕是通用占位图、
  /// 或者一个很快就 403 的直链）就直接用它，内嵌的真专辑图根本没机会出场，
  /// 看上去就是「永远没有封面」。现在内嵌优先，拿不到才用服务端。
  Future<void> _loadCover(int index) async {
    if (index != currentIndex) return;
    final f = playlist[index];
    coverLoading = true;
    coverDiag = null;
    notifyListeners();

    ArtworkResult art;
    try {
      art = await AudioArtwork.probe(f.path);
    } catch (e) {
      art = ArtworkResult(null, '解析异常：$e');
    }
    if (index != currentIndex) return;

    final img = art.image;
    if (img != null) {
      coverBytes = img.bytes;
      currentCover = null;
      coverLoading = false;
      coverDiag = '内嵌封面 · ${art.note}';
      notifyListeners();
      ReveAudioHandler.instance?.updateArtwork(index, Uri.file(img.path));
      return;
    }

    String? thumb;
    try {
      thumb = await FileApi.getThumbnailUrl(f.path);
    } catch (e) {
      thumb = null;
    }
    if (index != currentIndex) return;
    if (thumb != null && thumb.isNotEmpty) {
      currentCover = thumb;
      coverBytes = null;
      coverLoading = false;
      coverDiag = '${art.note} · 用服务端缩略图';
      notifyListeners();
      ReveAudioHandler.instance?.updateArtwork(index, Uri.parse(thumb));
      return;
    }

    coverLoading = false;
    coverDiag = '${art.note} · 服务端也没有缩略图';
    notifyListeners();
  }

  /// 手动重取封面（长按封面 → 重新获取）
  Future<void> reloadCover() async {
    final uri = currentUri;
    if (uri.isEmpty) return;
    await AudioArtwork.invalidate(uri);
    await _loadCover(currentIndex);
  }

  // ---------- 下一曲封面预热（WiFi 下） ----------

  void _prefetchNextCover() {
    if (playlist.length < 2 || currentIndex < 0) return;
    final next = (currentIndex + 1) % playlist.length;
    unawaited(_prefetchCover(next, playlist[next]));
  }

  Future<void> _prefetchCover(int index, FileItemModel f) async {
    if (!_isWifi) return; // 移动数据下不预下载
    try {
      // 下一首的封面：内嵌优先（解析结果会落盘，切歌时直接命中）
      final art = await AudioArtwork.probe(f.path);
      if (art.image != null) {
        ReveAudioHandler.instance?.updateArtwork(index, Uri.file(art.image!.path));
        return;
      }
      final thumb = await FileApi.getThumbnailUrl(f.path);
      if (thumb == null || thumb.isEmpty) return;
      ReveAudioHandler.instance?.updateArtwork(index, Uri.parse(thumb));
      await AudioService.cacheManager.getSingleFile(thumb);
    } catch (_) {}
  }

  void _evictCacheIfNeeded() {
    if (DateTime.now().difference(_lastEvictAt).inSeconds < 30) return;
    _lastEvictAt = DateTime.now();
    AppCache.evictIfOverflow();
  }
}
