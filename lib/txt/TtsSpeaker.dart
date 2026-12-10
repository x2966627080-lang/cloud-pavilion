import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import 'package:cloudpavilion/txt/EdgeTts.dart';
import 'package:cloudpavilion/txt/TxtBook.dart';
import 'package:cloudpavilion/util/AudioPlayerService.dart';

/// 小说朗读：**整块合成 + 无缝播放列表**
///
/// 以前是「一句一合成、一句一 setFilePath」：每句都要一次 WebSocket 往返，
/// 而且每次换文件播放器都要重新 prepare —— 听起来就是一句一停、换段更明显。
///
/// 现在：
/// - 把正文按标点切成约 400 字一块（[TxtBook.speakChunks]），一次请求合成整块，
///   块内句子之间由服务端自然停顿；
/// - 播放器用 [ConcatenatingAudioSource] 播「播放列表」，块与块之间是
///   gapless 的，跨块几乎听不出切换；
/// - 边播边把后面 2 块合成好塞进列表（预取），所以基本不会等；
/// - 语速通过合成时的 rate 实现（不是播放器拉伸），改语速会按新速度重合成。
class TtsSpeaker extends ChangeNotifier {
  TtsSpeaker({double speed = 1.0}) : _speed = speed {
    _idxSub = _player.currentIndexStream.listen(_onIndex);
    _stateSub = _player.processingStateStream.listen(_onState);
  }

  final AudioPlayer _player = AudioPlayer();

  ConcatenatingAudioSource? _playlist;

  List<TxtSentence> _segs = const <TxtSentence>[];

  /// `_segs[0]` 在播放列表里的位置偏移（从中间开始听时不为 0）
  int _base = 0;

  /// 已塞进播放列表的块数
  int _added = 0;

  /// 播放列表里的当前条目
  int _cur = 0;

  bool _playing = false;
  bool _busy = false;
  bool _ensuring = false;
  String? _error;
  double _speed;

  /// 代际：重新开始 / 停止后，旧的异步结果直接丢弃
  int _gen = 0;

  /// 队列播完时的回调：阅读器在这里续下一批（长章节分批切，避免一次遍历全文）
  VoidCallback? onQueueEnd;

  StreamSubscription<int?>? _idxSub;
  StreamSubscription<ProcessingState>? _stateSub;

  // ---------------------------------------------------------------------------
  // 状态
  // ---------------------------------------------------------------------------

  List<TxtSentence> get queue => _segs;

  int get index {
    if (_segs.isEmpty) return 0;
    return (_base + _cur).clamp(0, _segs.length - 1);
  }

  bool get playing => _playing;
  bool get busy => _busy;
  String? get error => _error;
  double get speed => _speed;

  /// 已预取到第几块
  int get buffered => _added;

  TxtSentence? get current {
    final i = _base + _cur;
    return i >= 0 && i < _segs.length ? _segs[i] : null;
  }

  // ---------------------------------------------------------------------------
  // 播放控制
  // ---------------------------------------------------------------------------

  /// 从第 [from] 块开始读
  Future<void> start(List<TxtSentence> segs, int from) async {
    if (segs.isEmpty) return;
    _segs = segs;
    _base = from.clamp(0, segs.length - 1);
    _added = 0;
    _cur = 0;
    _error = null;
    _busy = true;
    _playing = false;
    notifyListeners();
    // 有音乐在放就先停掉，避免两个声音叠在一起
    if (AudioPlayerService.instance.playing) {
      AudioPlayerService.instance.togglePlay();
    }
    await _rebuild();
  }

  /// 合成第一块 → 建播放列表 → 开始播 → 后台预取
  Future<void> _rebuild() async {
    final gen = ++_gen;
    try {
      try {
        await _player.stop();
      } catch (_) {}
      final first = await EdgeTts.fileFor(_segs[_base].text, speed: _speed);
      if (gen != _gen) return;
      final list = ConcatenatingAudioSource(
        children: <AudioSource>[AudioSource.file(first.path)],
      );
      _playlist = list;
      _added = 1;
      _cur = 0;
      await _player.setAudioSource(list, initialIndex: 0);
      if (gen != _gen) return;
      await _player.setSpeed(1.0);
      await _player.play();
      _busy = false;
      _playing = true;
      notifyListeners();
      unawaited(_ensureAhead());
    } catch (e) {
      if (gen != _gen) return;
      _busy = false;
      _playing = false;
      _error = _friendly(e);
      notifyListeners();
    }
  }

  /// 把后面几块合成好塞进播放列表（块之间 gapless）
  Future<void> _ensureAhead() async {
    if (_ensuring) return;
    _ensuring = true;
    final gen = _gen;
    try {
      while (_playlist != null &&
          _added < _segs.length - _base &&
          _added < _cur + 3) {
        final i = _base + _added;
        final f = await EdgeTts.fileFor(_segs[i].text, speed: _speed);
        if (gen != _gen || _playlist == null) return;
        await _playlist!.add(AudioSource.file(f.path));
        if (gen != _gen) return;
        _added++;
      }
    } catch (e) {
      // 预取失败不打断当前播放：播到那一块时还会再试一次；
      // 但如果当前这块之后一点储备都没有，就把原因显示出来，
      // 免得界面写着「正在朗读」却一片安静
      if (gen == _gen && _added <= _cur) {
        _error = _friendly(e);
        notifyListeners();
      }
      return;
    } finally {
      _ensuring = false;
    }
    // 预取过程中播放又往前走了：补一次
    if (gen == _gen &&
        _playlist != null &&
        _added < _segs.length - _base &&
        _added < _cur + 3) {
      unawaited(_ensureAhead());
    }
  }

  void _onIndex(int? i) {
    if (i == null || i == _cur) return;
    _cur = i;
    notifyListeners();
    unawaited(_ensureAhead());
  }

  void _onState(ProcessingState st) {
    if (st != ProcessingState.completed || !_playing) return;

    // 后面的块还没合成完（网速慢）：把队列补上再接着播，别就这么停了
    if (_added < _segs.length - _base) {
      final at = _cur;
      unawaited(_ensureAhead().then((_) async {
        if (!_playing || _cur != at) return;
        if (_added <= at + 1) {
          // 实在补不上：别假装还在读
          _playing = false;
          _error ??= '后面的段落没能合成出来，检查一下网络';
          notifyListeners();
          return;
        }
        try {
          await _player.seek(Duration.zero, index: at + 1);
          await _player.play();
        } catch (_) {}
      }));
      return;
    }

    _playing = false;
    notifyListeners();
    final cb = onQueueEnd;
    if (cb != null) scheduleMicrotask(cb);
  }

  Future<void> pause() async {
    try {
      await _player.pause();
    } catch (_) {}
    _playing = false;
    notifyListeners();
  }

  Future<void> resume() async {
    if (_segs.isEmpty) return;
    if (_player.processingState == ProcessingState.completed) {
      if (_cur + 1 < _added) {
        await _player.seek(Duration.zero, index: _cur + 1);
        await _player.play();
        _playing = true;
        notifyListeners();
        return;
      }
      final cb = onQueueEnd;
      if (cb != null) cb();
      return;
    }
    await _player.play();
    _playing = true;
    notifyListeners();
  }

  Future<void> stop() async {
    _gen++;
    _playing = false;
    _busy = false;
    _playlist = null;
    try {
      await _player.stop();
    } catch (_) {}
    notifyListeners();
  }

  /// 从第 [segIndex] 块重新开始（目录跳转 / 点某一段）
  Future<void> jump(int segIndex) async {
    if (_segs.isEmpty) return;
    _base = segIndex.clamp(0, _segs.length - 1);
    _added = 0;
    _cur = 0;
    _busy = true;
    _playing = false;
    _error = null;
    notifyListeners();
    await _rebuild();
  }

  /// 改语速：rate 变了要重新合成（缓存 key 里带速度，不会串）
  Future<void> setSpeed(double s) async {
    if ((s - _speed).abs() < 0.01) return;
    final at = index;
    _speed = s;
    if (_segs.isEmpty) {
      notifyListeners();
      return;
    }
    _base = at;
    _added = 0;
    _cur = 0;
    await _rebuild();
  }

  String _friendly(Object e) => e is EdgeTtsException ? e.message : '朗读失败：$e';

  @override
  void dispose() {
    _gen++;
    _idxSub?.cancel();
    _stateSub?.cancel();
    _player.dispose();
    super.dispose();
  }
}
