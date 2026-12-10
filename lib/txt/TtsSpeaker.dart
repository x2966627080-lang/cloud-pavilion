import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

import 'package:cloudpavilion/txt/EdgeTts.dart';
import 'package:cloudpavilion/txt/TxtBook.dart';
import 'package:cloudpavilion/util/AudioPlayerService.dart';

/// 小说朗读：逐句合成 + 边播边预取，听起来是连贯的
///
/// 「连贯」的关键不是一次请求整章（那样要等很久才出声），而是：
/// 当前句播放的同时把后面 2 句合成好落盘，一句播完立刻接下一句，
/// 中间几乎没有空白。合成结果按文字哈希缓存，重读不重复请求。
class TtsSpeaker extends ChangeNotifier {
  TtsSpeaker({double speed = 1.0}) : _speed = speed {
    // 一句播完自动接下一句
    _stateSub = _player.processingStateStream.listen((st) {
      if (st == ProcessingState.completed && _playing) {
        unawaited(_advance());
      }
    });
  }

  final AudioPlayer _player = AudioPlayer();

  List<TxtSentence> _queue = const <TxtSentence>[];
  int _index = -1;
  bool _playing = false;
  bool _busy = false;
  String? _error;
  double _speed;

  /// 队列播完时的回调：阅读器在这里续下一批句子（长章节 / 整本一章不分批
  /// 切句，会一次遍历几十万字符，点朗读就卡住）
  VoidCallback? onQueueEnd;

  /// 代际：切句 / 停止时旧任务的结果直接丢弃
  int _gen = 0;

  final Map<int, Future<File>> _prep = <int, Future<File>>{};

  StreamSubscription<ProcessingState>? _stateSub;

  List<TxtSentence> get queue => _queue;
  int get index => _index;
  bool get playing => _playing;
  bool get busy => _busy;
  String? get error => _error;
  double get speed => _speed;
  TxtSentence? get current =>
      _index >= 0 && _index < _queue.length ? _queue[_index] : null;

  /// 从第 [from] 句开始读
  Future<void> start(List<TxtSentence> queue, int from) async {
    if (queue.isEmpty) return;
    _queue = queue;
    _prep.clear();
    _error = null;
    // 有音乐在放就先停掉，避免两个声音叠在一起
    if (AudioPlayerService.instance.playing) {
      AudioPlayerService.instance.togglePlay();
    }
    await _playAt(from.clamp(0, queue.length - 1));
  }

  Future<void> _playAt(int i) async {
    if (i < 0 || i >= _queue.length) return;
    final gen = ++_gen;
    _index = i;
    _busy = true;
    _error = null;
    notifyListeners();

    try {
      final file = await _fileFor(i);
      if (gen != _gen) return;
      await _player.setFilePath(file.path);
      if (gen != _gen) return;
      await _player.setSpeed(1.0);
      await _player.play();
      _busy = false;
      _playing = true;
      notifyListeners();
      _prefetch(i + 1);
      _prefetch(i + 2);
    } catch (e) {
      if (gen != _gen) return;
      _busy = false;
      _playing = false;
      _error = e is EdgeTtsException ? e.message : '朗读失败：$e';
      notifyListeners();
    }
  }

  Future<File> _fileFor(int i) {
    final hit = _prep[i];
    if (hit != null) return hit;
    final f = EdgeTts.fileFor(_queue[i].text, speed: _speed);
    _prep[i] = f;
    return f;
  }

  void _prefetch(int i) {
    if (i < 0 || i >= _queue.length) return;
    if (_prep.containsKey(i)) return;
    // 预取失败不影响当前播放：失败就从缓存表里移掉，播到它时再试一次
    _prep[i] = EdgeTts.fileFor(_queue[i].text, speed: _speed).catchError((Object e) {
      _prep.remove(i);
      throw e;
    });
  }

  Future<void> _advance() async {
    if (_index + 1 >= _queue.length) {
      _playing = false;
      notifyListeners();
      final cb = onQueueEnd;
      if (cb != null) {
        // 放到下一个微任务：回调里可能会马上 append + 播放
        scheduleMicrotask(cb);
      }
      return;
    }
    await _playAt(_index + 1);
  }

  /// 在队尾接上一批句子，从原队尾继续读（不打断当前播放）
  Future<void> append(List<TxtSentence> more) async {
    if (more.isEmpty) return;
    final at = _queue.length;
    _queue = <TxtSentence>[..._queue, ...more];
    await _playAt(at);
  }

  Future<void> pause() async {
    await _player.pause();
    _playing = false;
    notifyListeners();
  }

  Future<void> resume() async {
    if (_index < 0) return;
    if (_player.processingState == ProcessingState.completed) {
      await _advance();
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
    try {
      await _player.stop();
    } catch (_) {}
    notifyListeners();
  }

  Future<void> jump(int i) async {
    await _playAt(i);
  }

  Future<void> setSpeed(double s) async {
    _speed = s;
    _prep.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _gen++;
    _stateSub?.cancel();
    _player.dispose();
    super.dispose();
  }
}
