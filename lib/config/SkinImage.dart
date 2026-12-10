import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';

/// 皮肤图（主背景 / 顶栏 / 底栏）的解码 + 预渲染缓存。
///
/// 为什么不直接用 `Image.file`：
/// 1. `ImageProvider` 是异步的，每次路由切换、Activity 重建、缓存被系统回收，
///    都会先有几个「没图」的帧 → 用户看到的「背景消失一下再闪出来」；
/// 2. 全分辨率解码一张手机照片（4000×3000 ≈ 48MB 纹理）再每帧做高斯模糊，
///    滚动和转场直接掉帧。
///
/// 这里把「解码 + 缩小 + 模糊」一次性烘进一张小尺寸 [ui.Image]，之后所有帧
/// 只是把这张位图画上去（`RawImage`，同步、零解析、零滤镜），既不会闪，
/// 也不吃 GPU。
class SkinImage {
  /// 预渲染目标宽度：铺满 1080p 屏已经够用，模糊后更是看不出差别
  static const int _targetW = 720;

  /// 缓存条数上限（每张 720×1280 约 3.7MB，4 张≈15MB）
  static const int _maxEntries = 4;

  /// key = 路径 + 模糊档位（模糊按 1px 取整，避免滑块每 0.3 都重新烘一张）
  static final Map<String, ui.Image> _cache = {};
  static final Map<String, Future<ui.Image?>> _inflight = {};
  static final List<String> _order = [];

  /// 解码后（已缩小到 [_targetW]）的原图缓存。
  ///
  /// 拖模糊滑块时只换模糊半径，图本身没变：留着解码结果就只重跑一次模糊，
  /// 不用再读文件 + 再解一遍 JPEG（那张照片几十毫秒，滑块会一顿一顿的）。
  static final Map<String, ui.Image> _sources = {};
  static const int _maxSources = 3;

  static String _key(String path, double blur) => '$path|${blur.round()}';

  /// 同步取已烘好的图（有就立刻能画，没有返回 null）
  static ui.Image? cached(String? path, double blur) {
    if (path == null || path.isEmpty) return null;
    return _cache[_key(path, blur)];
  }

  /// 取同一张图「最接近的模糊档位」。
  ///
  /// 拖滑块时目标档位还没烘好，先用上一档顶着：调用方就不会一瞬间退成
  /// 纯色底（那看起来像背景闪了一下）。
  static ui.Image? nearest(String? path, double blur) {
    if (path == null || path.isEmpty) return null;
    final prefix = '$path|';
    ui.Image? best;
    var bestDiff = double.infinity;
    for (final e in _cache.entries) {
      if (!e.key.startsWith(prefix)) continue;
      final b = double.tryParse(e.key.substring(prefix.length));
      if (b == null) continue;
      final d = (b - blur).abs();
      if (d < bestDiff) {
        bestDiff = d;
        best = e.value;
      }
    }
    return best;
  }

  /// 取图：命中缓存直接返回，否则解码 + 模糊烘一张
  static Future<ui.Image?> get(String path, double blur) {
    final key = _key(path, blur);
    final hit = _cache[key];
    if (hit != null) return Future<ui.Image?>.value(hit);
    return _inflight.putIfAbsent(key, () async {
      try {
        final img = await _render(path, blur.roundToDouble());
        _inflight.remove(key);
        if (img == null) return null;
        _cache[key] = img;
        _order.remove(key);
        _order.add(key);
        // 淘汰最旧的一张。不主动 dispose：可能正被某个界面画着，
        // 交给 GC 的 finalizer 释放，避免「用完的图」崩在绘制阶段。
        while (_order.length > _maxEntries) {
          _cache.remove(_order.removeAt(0));
        }
        return img;
      } catch (_) {
        _inflight.remove(key);
        return null;
      }
    });
  }

  /// 提前烘一张（启动时给主背景预热，首帧就有图）
  static void warmUp(String? path, double blur) {
    if (path == null || path.isEmpty) return;
    if (_cache.containsKey(_key(path, blur))) return;
    get(path, blur);
  }

  /// 解码并缩到 [_targetW]（按路径缓存，拖滑块时复用）
  static Future<ui.Image?> _source(String path) async {
    final hit = _sources[path];
    if (hit != null) return hit;
    final bytes = await File(path).readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: _targetW);
    final frame = await codec.getNextFrame();
    codec.dispose();
    final img = frame.image;
    if (img.width <= 0 || img.height <= 0) {
      img.dispose();
      return null;
    }
    _sources[path] = img;
    // 只留最近几张：换背景图 / 顶栏图 / 底栏图时不会无限涨内存
    while (_sources.length > _maxSources) {
      _sources.remove(_sources.keys.first);
    }
    return img;
  }

  static Future<ui.Image?> _render(String path, double blur) async {
    final src = await _source(path);
    if (src == null) return null;
    final w = src.width;
    final h = src.height;
    if (w <= 0 || h <= 0) return null;
    final recorder = ui.PictureRecorder();
    final dest = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    final canvas = Canvas(recorder, dest);
    // 缩小后的像素密度和屏幕不同，sigma 要按比例换算，否则 30px 会糊成一片
    final sigma = blur * _targetW / 1080.0;
    if (sigma > 0.2) {
      // clamp：把边缘像素向外延伸，避免模糊把四周糊成半透明黑边
      canvas.saveLayer(
        dest,
        Paint()
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: sigma,
            sigmaY: sigma,
            tileMode: TileMode.clamp,
          ),
      );
    }
    canvas.drawImageRect(
      src,
      dest,
      dest,
      Paint()..filterQuality = FilterQuality.low,
    );
    if (sigma > 0.2) canvas.restore();
    final pic = recorder.endRecording();
    final img = await pic.toImage(w, h);
    pic.dispose();
    return img;
  }

  /// 测试 / 诊断用：清空所有缓存
  static void reset() {
    _cache.clear();
    _inflight.clear();
    _order.clear();
    _sources.clear();
  }
}
