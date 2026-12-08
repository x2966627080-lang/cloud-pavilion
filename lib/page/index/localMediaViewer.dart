import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:video_player/video_player.dart';

import 'package:cloudpavilion/util/LocalThumbCache.dart';

/// 本机媒体看图层：左右滑动切换、双指缩放、双击放大 / 复位，
/// 视频直接播放（点击画面播放 / 暂停）。
class LocalMediaViewer extends StatefulWidget {
  final List<AssetEntity> assets;
  final int initialIndex;

  const LocalMediaViewer({
    super.key,
    required this.assets,
    this.initialIndex = 0,
  });

  @override
  State<LocalMediaViewer> createState() => _LocalMediaViewerState();
}

class _LocalMediaViewerState extends State<LocalMediaViewer> {
  late final PageController _page;
  late int _index;
  bool _zoomed = false;
  bool _showChrome = true;

  VideoPlayerController? _vc;
  bool _videoLoading = false;

  AssetEntity get _current => widget.assets[_index];

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex.clamp(0, widget.assets.length - 1);
    _page = PageController(initialPage: _index);
    _setupMedia();
  }

  @override
  void dispose() {
    _vc?.dispose();
    _page.dispose();
    super.dispose();
  }

  Future<void> _setupMedia() async {
    final asset = _current;
    final old = _vc;
    _vc = null;
    await old?.dispose();
    if (asset.type != AssetType.video) {
      if (mounted) setState(() => _videoLoading = false);
      return;
    }
    setState(() => _videoLoading = true);
    try {
      final f = await asset.file;
      if (f == null) {
        if (mounted) setState(() => _videoLoading = false);
        return;
      }
      final c = VideoPlayerController.file(File(f.path));
      await c.initialize();
      if (!mounted || _current.id != asset.id) {
        await c.dispose();
        return;
      }
      setState(() {
        _vc = c;
        _videoLoading = false;
      });
      c.play();
    } catch (_) {
      if (mounted) setState(() => _videoLoading = false);
    }
  }

  void _onPageChanged(int i) {
    setState(() {
      _index = i;
      _zoomed = false;
      _showChrome = true;
    });
    _setupMedia();
    _prefetchNeighbors();
  }

  /// 预取前后两张的缩略图，左右滑动时不用等解码
  Future<void> _prefetchNeighbors() async {
    for (final d in const [-1, 1]) {
      final i = _index + d;
      if (i < 0 || i >= widget.assets.length) continue;
      final a = widget.assets[i];
      if (a.type != AssetType.image) continue;
      try {
        await a.thumbnailDataWithSize(
          const ThumbnailSize(1000, 1000),
          quality: 80,
        );
      } catch (_) {}
    }
  }

  void _toggleChrome() => setState(() => _showChrome = !_showChrome);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: PageView.builder(
              controller: _page,
              // 放大时把横向手势让给图片自身，否则双指缩放会被翻页抢走
              physics: _zoomed
                  ? const NeverScrollableScrollPhysics()
                  : const PageScrollPhysics(),
              onPageChanged: _onPageChanged,
              itemCount: widget.assets.length,
              itemBuilder: (context, i) => _buildPage(widget.assets[i], i),
            ),
          ),
          // 顶栏：关闭 + 序号
          if (_showChrome)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.black54, Colors.transparent],
                  ),
                ),
                child: SafeArea(
                  bottom: false,
                  child: SizedBox(
                    height: 52,
                    child: Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.close, color: Colors.white),
                          onPressed: () => Navigator.pop(context),
                        ),
                        Expanded(
                          child: Text(
                            '${_index + 1} / ${widget.assets.length}',
                            style: const TextStyle(
                                color: Colors.white, fontSize: 14),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          // 视频控制条
          if (_current.type == AssetType.video && _showChrome)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _buildVideoBar(),
            ),
        ],
      ),
    );
  }

  Widget _buildPage(AssetEntity asset, int i) {
    if (asset.type == AssetType.video) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggleChrome,
        child: Center(
          child: _videoLoading && i == _index
              ? const CircularProgressIndicator(color: Colors.white)
              : (_vc != null && i == _index && _vc!.value.isInitialized)
                  ? AspectRatio(
                      aspectRatio: _vc!.value.aspectRatio,
                      child: VideoPlayer(_vc!),
                    )
                  : const Icon(Icons.videocam_off_outlined,
                      color: Colors.white54, size: 40),
        ),
      );
    }
    return Hero(
      tag: 'local-media-${asset.id}',
      transitionOnUserGestures: true,
      child: _ZoomableLocalImage(
        key: ValueKey(asset.id),
        asset: asset,
        onTap: _toggleChrome,
        onZoomChanged: (z) {
          if (z == _zoomed) return;
          setState(() => _zoomed = z);
        },
        onDoubleTap: () {},
      ),
    );
  }

  Widget _buildVideoBar() {
    final c = _vc;
    return SafeArea(
      top: false,
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [Colors.black54, Colors.transparent],
          ),
        ),
        padding: const EdgeInsets.fromLTRB(12, 24, 12, 12),
        child: c == null || !c.value.isInitialized
            ? const SizedBox(height: 36)
            : Row(
                children: [
                  IconButton(
                    icon: Icon(
                      c.value.isPlaying ? Icons.pause : Icons.play_arrow,
                      color: Colors.white,
                    ),
                    onPressed: () => setState(() {
                      c.value.isPlaying ? c.pause() : c.play();
                    }),
                  ),
                  Expanded(
                    child: ValueListenableBuilder<VideoPlayerValue>(
                      valueListenable: c,
                      builder: (context, v, _) {
                        final max = v.duration.inMilliseconds.toDouble();
                        final cur = v.position.inMilliseconds
                            .toDouble()
                            .clamp(0.0, max <= 0 ? 1.0 : max);
                        return SliderTheme(
                          data: SliderThemeData(
                            trackHeight: 2,
                            activeTrackColor: Colors.white,
                            inactiveTrackColor:
                                Colors.white.withValues(alpha: 0.25),
                            thumbColor: Colors.white,
                            thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 5),
                            overlayShape: SliderComponentShape.noOverlay,
                          ),
                          child: Slider(
                            value: cur,
                            max: max <= 0 ? 1 : max,
                            onChanged: (x) =>
                                c.seekTo(Duration(milliseconds: x.round())),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// 本地图片：双指缩放 + 拖动平移 + 双击切换 1x/2.5x，
/// 并把「是否放大」交给父级，用来临时锁掉 PageView 的横滑。
class _ZoomableLocalImage extends StatefulWidget {
  final AssetEntity asset;
  final VoidCallback onTap;
  final void Function(bool zoomed) onZoomChanged;
  final VoidCallback onDoubleTap;

  const _ZoomableLocalImage({
    super.key,
    required this.asset,
    required this.onTap,
    required this.onZoomChanged,
    required this.onDoubleTap,
  });

  @override
  State<_ZoomableLocalImage> createState() => _ZoomableLocalImageState();
}

class _ZoomableLocalImageState extends State<_ZoomableLocalImage> {
  final TransformationController _tc = TransformationController();
  static const double _threshold = 1.01;
  int _pointers = 0;
  Offset _doubleTapPos = Offset.zero;

  @override
  void initState() {
    super.initState();
    _tc.addListener(_onTransform);
  }

  @override
  void dispose() {
    _tc.removeListener(_onTransform);
    _tc.dispose();
    super.dispose();
  }

  double get _scale => _tc.value.getMaxScaleOnAxis();

  void _onTransform() {
    // 手势未结束时不解锁翻页：双指收回到 1.0 的瞬间若放开 PageView，
    // 剩下的手指会被翻页抢走，表现为「缩不回去 / 一收就翻页」
    if (_scale <= _threshold && _pointers > 0) return;
    widget.onZoomChanged(_scale > _threshold);
  }

  void _handleDoubleTap() {
    if (_scale > _threshold) {
      _tc.value = Matrix4.identity();
      return;
    }
    const s = 2.5;
    _tc.value = Matrix4.identity()
      ..setEntry(0, 0, s)
      ..setEntry(1, 1, s)
      ..setEntry(0, 3, _doubleTapPos.dx * (1 - s))
      ..setEntry(1, 3, _doubleTapPos.dy * (1 - s));
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _pointers++,
      onPointerUp: (_) {
        if (_pointers > 0) _pointers--;
        if (_pointers == 0) widget.onZoomChanged(_scale > _threshold);
      },
      onPointerCancel: (_) {
        if (_pointers > 0) _pointers--;
        if (_pointers == 0) widget.onZoomChanged(_scale > _threshold);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onDoubleTapDown: (d) => _doubleTapPos = d.localPosition,
        onDoubleTap: _handleDoubleTap,
        child: InteractiveViewer(
          transformationController: _tc,
          minScale: 1,
          maxScale: 5,
          clipBehavior: Clip.hardEdge,
          child: Center(child: _AssetImage(asset: widget.asset)),
        ),
      ),
    );
  }
}

/// 本地图片显示：**先出缩略图、再无感换成原图**。
/// 直接等原图会先黑屏几百毫秒（相机照片动辄十几 MB），这里分两步：
/// 1. 立刻画 1000px 缩略图；2. 原图解码完成后由 frameBuilder 顶替，不闪白。
class _AssetImage extends StatefulWidget {
  final AssetEntity asset;

  const _AssetImage({required this.asset});

  @override
  State<_AssetImage> createState() => _AssetImageState();
}

class _AssetImageState extends State<_AssetImage> {
  File? _file;
  Uint8List? _thumb;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    // 网格里已经解过这张缩略图：先拿来当首帧，
    // Hero 飞行途中、看图层的第一眼都不会是黑屏或转圈
    _thumb = LocalThumbCache.get(widget.asset.id);
    _load();
  }

  Future<void> _load() async {
    // 第一步：缩略图（快，通常几十毫秒）
    try {
      final t = await widget.asset.thumbnailDataWithSize(
        const ThumbnailSize(1000, 1000),
        quality: 85,
      );
      if (mounted && t != null) setState(() => _thumb = t);
    } catch (_) {}
    // 第二步：原图文件路径（用于放大时看清细节）
    try {
      final f = await widget.asset.file;
      if (!mounted) return;
      setState(() {
        if (f != null) _file = File(f.path);
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  /// 照片的显示比例。
  ///
  /// 关键：占位缩略图是**按正方形裁切**的（网格里用 cover 铺满格子看不出来），
  /// 如果直接 `BoxFit.contain` 铺满屏幕，会先出现一张「小一圈的方图」，
  /// 等原图解码完再变成正常比例 —— 就是放大动画结束后「闪一下缩小再恢复」。
  /// 所以占位和原图都放进同一个 AspectRatio 盒子里，尺寸从头到尾一致。
  double get _aspect {
    final w = widget.asset.width;
    final h = widget.asset.height;
    if (w > 0 && h > 0) return w / h;
    return 1;
  }

  Widget _boxed(Widget child) =>
      AspectRatio(aspectRatio: _aspect, child: child);

  Widget get _placeholder {
    if (_thumb != null) {
      // 缩略图：用 cover 填满同比例盒子（裁切但尺寸不跳）
      return _boxed(Image.memory(
        _thumb!,
        fit: BoxFit.cover,
        gaplessPlayback: true,
      ));
    }
    if (!_loaded) {
      return const SizedBox(
        width: 32,
        height: 32,
        child: CircularProgressIndicator(color: Colors.white70, strokeWidth: 2),
      );
    }
    return const Icon(Icons.broken_image_outlined,
        color: Colors.white54, size: 40);
  }

  @override
  Widget build(BuildContext context) {
    if (_file == null) return _placeholder;
    return _boxed(Image.file(
      _file!,
      fit: BoxFit.contain,
      gaplessPlayback: true,
      // 限制解码尺寸：相机原图 4000px 解码很贵，2200px 足够放大看清
      cacheWidth: 2200,
      // 原图解码完成前先显示缩略图，避免「黑一下再出现」
      frameBuilder: (context, child, frame, wasSyncLoaded) {
        if (wasSyncLoaded || frame != null) return child;
        return _placeholder;
      },
      errorBuilder: (_, __, ___) => _placeholder,
    ));
  }
}
