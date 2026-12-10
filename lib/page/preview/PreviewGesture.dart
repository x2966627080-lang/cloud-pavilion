import 'dart:math' as math;
import 'dart:ui' as ui show Size;

/// 预览页的两处纯逻辑：横向翻页判定 + 缩放 / 解码尺寸。
///
/// 单独拎出来是因为它们全是数学，和 Widget 无关 —— 放在页面里只能靠手点
/// 验证，拎出来就能直接跑单元测试（之前「翻页太灵敏」「超高清放不大」
/// 这类问题都是参数调错导致的，必须有测试盯着）。
class PreviewSwipe {
  PreviewSwipe._();

  /// 翻页至少要走屏幕宽度的这个比例……
  static const double minFraction = 0.22;

  /// ……且不少于这么多逻辑像素（窄屏 / 分屏时兜底）
  static const double minPx = 90;

  /// 横向位移要是纵向的这么多倍，才算「想翻页」而不是「想上下挪」
  static const double horizontalBias = 1.6;

  /// 触发翻页所需的最小横向距离
  static double needDistance(double width) =>
      math.max(width * minFraction, minPx);

  /// 抬手时判定往哪翻：返回 +1 下一张 / -1 上一张 / null 不翻。
  ///
  /// [multiTouch] 表示这次手势里出现过两根以上手指（缩放），[zoomed]
  /// 表示图片当前处于放大状态 —— 两者都不该触发翻页。
  static int? turnDirection({
    required double dx,
    required double dy,
    required double width,
    bool multiTouch = false,
    bool zoomed = false,
  }) {
    if (multiTouch || zoomed) return null;
    if (width <= 0) return null;
    if (dx.abs() < needDistance(width)) return null;
    if (dx.abs() < dy.abs() * horizontalBias) return null;
    return dx < 0 ? 1 : -1;
  }
}

class PreviewZoom {
  PreviewZoom._();

  /// 解码宽度上限：再大就很吃内存（4096 宽约 45MB），画质提升已经不明显
  static const int maxDecodeW = 4096;

  /// 猜不到真实尺寸时的兜底上限
  static const int fallbackDecodeW = 2400;

  /// 解码宽度
  ///
  /// 知道真实像素尺寸就按它来（封顶 [maxDecodeW]）：以前固定压到 2400，
  /// 8000px 的照片一放大就糊。不知道才退回「屏幕物理像素宽」。
  static int decodeWidth(ui.Size? native, int screenPx) {
    if (native == null || native.width <= 0) {
      return screenPx.clamp(640, fallbackDecodeW);
    }
    return native.width.round().clamp(640, maxDecodeW);
  }

  /// 最多能放大到几倍
  ///
  /// 目标：放到最大时差不多「一个原生像素对应一个屏幕像素」。
  /// - 8000px 的超高清图 → 7 倍以上（以前固定 5 倍，根本到不了原分辨率）
  /// - 1000px 的小图 → 3 倍（再放大只是把马赛克放大）
  static double maxScale(
    ui.Size? native,
    double viewWidth,
    double viewHeight, {
    double fallback = 5,
    double min = 3,
    double max = 10,
  }) {
    if (native == null || native.width <= 0 || native.height <= 0) {
      return fallback;
    }
    if (viewWidth <= 0 || viewHeight <= 0) return fallback;
    final aspect = native.width / native.height;
    final fittedW = math.min(viewWidth, viewHeight * aspect);
    if (fittedW <= 1) return fallback;
    return (native.width / fittedW).clamp(min, max);
  }
}
