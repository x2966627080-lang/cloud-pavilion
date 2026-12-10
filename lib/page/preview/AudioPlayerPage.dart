import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';
import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/api/ShareApi.dart';
import 'package:cloudpavilion/audio/Lyric.dart';
import 'package:cloudpavilion/audio/LyricService.dart';
import 'package:cloudpavilion/config/AppText.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/config/ThemeController.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/util/AudioPlayerService.dart';
import 'package:cloudpavilion/util/DownloadManager.dart';
import 'package:cloudpavilion/util/SpUtils.dart';

/// 音乐播放页（沉浸式）
///
/// 设计参考网易云音乐：封面模糊做全屏背景、中间一张旋转黑胶、点一下切到歌词、
/// 底部是进度条与播放控制，播放列表收进底部弹层。
///
/// 数据全部来自 [AudioPlayerService]（状态不归本页所有），本页只负责展示与交互，
/// 所以进出页面、切后台都不会打断播放。
///
/// 配色**跟随应用主题**：深色模式是黑胶 + 黑底，浅色模式是同一个黑胶浮在
/// 浅色雾面背景上（文字转深色）。顶栏右侧有一个太阳/月亮按钮可以随时切换。
class AudioPlayerPage extends StatefulWidget {
  const AudioPlayerPage({super.key});

  @override
  State<AudioPlayerPage> createState() => _AudioPlayerPageState();
}

/// 整屏背景用的模糊滤镜（复用同一个实例，避免反复创建导致重绘）
final ui.ImageFilter _blurFilter = ui.ImageFilter.blur(sigmaX: 46, sigmaY: 46);

/// 强调色（两种模式下都用同一个红）
const Color _kAccent = Color(0xFFEC4141);

/// 浅色模式的墨色
const Color _kInkLight = Color(0xFF17151E);

class _AudioPlayerPageState extends State<AudioPlayerPage>
    with SingleTickerProviderStateMixin {
  final AudioPlayerService _svc = AudioPlayerService.instance;

  /// 跟随应用主题（用 Theme.of 取，主题一变本页自动重建）
  bool get _dark => Theme.of(context).brightness == Brightness.dark;
  Color get _fg => _dark ? Colors.white : _kInkLight;
  Color get _sub =>
      _dark ? const Color(0xB3FFFFFF) : _kInkLight.withValues(alpha: 0.62);
  Color get _faint =>
      _dark ? const Color(0x66FFFFFF) : _kInkLight.withValues(alpha: 0.38);
  Color get _glass => _dark
      ? Colors.white.withValues(alpha: 0.10)
      : Colors.black.withValues(alpha: 0.055);
  Color get _pageBg =>
      _dark ? const Color(0xFF14131A) : const Color(0xFFF6F5FA);

  /// 黑胶旋转
  late final AnimationController _spin;

  /// 是否在歌词页（点封面/歌词互切）
  bool _showLyrics = false;

  Lyric? _lyric;
  String _lyricFor = '';
  bool _lyricLoading = false;
  int _line = -1;

  final ScrollController _lyricScroll = ScrollController();

  /// 拖动进度条时的本地值（松手才 seek）
  double? _dragValue;

  @override
  void initState() {
    super.initState();
    _spin = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 26),
    );
    _svc.addListener(_onServiceChanged);
    // 进度单独订阅：只让进度条与歌词行刷新，整屏背景不跟着重建
    _svc.positionNotifier.addListener(_followLyric);
    _syncDisc();
    _loadLyric(_svc.currentUri);
  }

  @override
  void dispose() {
    // 只停动画，不停播放：退出页面后音乐继续在后台播放
    _svc.removeListener(_onServiceChanged);
    _svc.positionNotifier.removeListener(_followLyric);
    _spin.dispose();
    _lyricScroll.dispose();
    super.dispose();
  }

  void _onServiceChanged() {
    _syncDisc();
    if (_svc.currentUri != _lyricFor) _loadLyric(_svc.currentUri);
  }

  void _syncDisc() {
    if (_svc.playing && !_spin.isAnimating) _spin.repeat();
    if (!_svc.playing && _spin.isAnimating) _spin.stop();
  }

  /// 深浅色一键切换
  void _toggleTheme() {
    ThemeController.set(_dark ? ThemeMode.light : ThemeMode.dark);
  }

  Future<void> _loadLyric(String uri) async {
    _lyricFor = uri;
    _line = -1;
    final cached = LyricService.instance.peek(uri);
    _lyric = cached;
    _lyricLoading = cached == null && uri.isNotEmpty;
    if (mounted) setState(() {});
    if (cached != null || uri.isEmpty) return;
    final l = await LyricService.instance.load(uri);
    if (!mounted || _lyricFor != uri) return;
    setState(() {
      _lyric = l;
      _lyricLoading = false;
    });
  }

  /// 歌词跟随：只在行号变化时重建 + 滚动，避免每 200ms 都刷界面
  void _followLyric() {
    final l = _lyric;
    if (!_showLyrics || l == null || !l.hasTimestamps || l.lines.isEmpty) return;
    final idx = l.indexAt(_svc.position);
    if (idx == _line) return;
    setState(() => _line = idx);
    _scrollToLine(idx);
  }

  void _scrollToLine(int index) {
    if (index < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_lyricScroll.hasClients) return;
      final vp = _lyricScroll.position.viewportDimension;
      final target = (index * _kLineExtent - vp * 0.42).clamp(
        0.0,
        _lyricScroll.position.maxScrollExtent,
      );
      _lyricScroll.animateTo(
        target,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
      );
    });
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _pageBg,
      body: ListenableBuilder(
        listenable: _svc,
        builder: (context, _) {
          if (_svc.playlist.isEmpty) {
            return Stack(
              children: [
                _backdrop(),
                SafeArea(
                  child: Column(
                    children: [
                      _header(),
                      Expanded(
                        child: Center(
                          child: Text('暂无播放内容',
                              style: TextStyle(color: _sub, fontSize: 14)),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          }
          return Stack(
            fit: StackFit.expand,
            children: [
              _backdrop(),
              SafeArea(
                child: Column(
                  children: [
                    _header(),
                    Expanded(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          setState(() => _showLyrics = !_showLyrics);
                          // 暂停时没有进度回调：切进来的这一下自己定位一次
                          if (_showLyrics) _followLyric();
                        },
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 260),
                          switchInCurve: Curves.easeOut,
                          switchOutCurve: Curves.easeIn,
                          child: _showLyrics
                              ? _lyricsView()
                              : _coverView(),
                        ),
                      ),
                    ),
                    _info(),
                    ValueListenableBuilder<Duration>(
                      valueListenable: _svc.positionNotifier,
                      builder: (context, pos, _) =>
                          _progress(pos, _svc.duration),
                    ),
                    _controls(),
                    SizedBox(height: 10 + MediaQuery.of(context).padding.bottom),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  // ---------- 背景 ----------

  Widget _backdrop() {
    final bytes = _svc.coverBytes;
    final url = _svc.currentCover;
    Widget img;
    if (bytes != null && bytes.isNotEmpty) {
      img = Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true);
    } else if (url != null && url.isNotEmpty) {
      img = CachedImage(
        url: url,
        fit: BoxFit.cover,
        placeholder: ColoredBox(color: _dark ? const Color(0xFF1D1B24) : _pageBg),
        errorBuilder: (_, __) =>
            ColoredBox(color: _dark ? const Color(0xFF1D1B24) : _pageBg),
      );
    } else {
      img = DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: _dark
                ? const [Color(0xFF3B2E4A), Color(0xFF14131A)]
                : const [Color(0xFFE4DEF3), Color(0xFFF6F5FA)],
          ),
        ),
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        // 大半径模糊，才能出网易云那种「封面化成一片颜色」的效果。
        // 滤镜实例复用 + RepaintBoundary：整屏高斯模糊很贵，不能每次重建都重画。
        RepaintBoundary(
          child: ImageFiltered(
            imageFilter: _blurFilter,
            child: Transform.scale(scale: 1.3, child: img),
          ),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: _dark
                  ? [
                      Colors.black.withValues(alpha: 0.28),
                      Colors.black.withValues(alpha: 0.66),
                      Colors.black.withValues(alpha: 0.82),
                    ]
                  : [
                      Colors.white.withValues(alpha: 0.58),
                      Colors.white.withValues(alpha: 0.82),
                      Colors.white.withValues(alpha: 0.93),
                    ],
              stops: const [0, 0.55, 1],
            ),
          ),
        ),
      ],
    );
  }

  // ---------- 顶栏 ----------

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
      child: Row(
        children: [
          _glassIcon(Icons.keyboard_arrow_down_rounded,
              () => Navigator.pop(context), size: 26),
          Expanded(
            child: Text(
              '正在播放',
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: _fg,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.5),
            ),
          ),
          // 深浅色切换
          _glassIcon(
            _dark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
            _toggleTheme,
            size: 20,
          ),
          const SizedBox(width: 6),
          _glassIcon(Icons.queue_music_rounded, _openQueue, size: 22),
        ],
      ),
    );
  }

  Widget _glassIcon(IconData icon, VoidCallback onTap, {double size = 22}) {
    return Material(
      color: _glass,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(icon, size: size, color: _fg),
        ),
      ),
    );
  }

  // ---------- 封面 ----------

  Widget _coverView() {
    return LayoutBuilder(
      builder: (context, c) {
        final side = [
          c.maxWidth * 0.72,
          c.maxHeight * 0.74,
          340.0,
        ].reduce((a, b) => a < b ? a : b).toDouble();
        return Column(
          key: const ValueKey('cover'),
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // 长按封面：查看封面来源 / 重新获取（排查「这首歌为什么没图」）
            GestureDetector(
              onLongPress: _openCoverInfo,
              child: RotationTransition(turns: _spin, child: _disc(side)),
            ),
            const SizedBox(height: 14),
            Text('轻点封面查看歌词',
                style: TextStyle(fontSize: 11, color: _faint)),
          ],
        );
      },
    );
  }

  Widget _disc(double size) {
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 黑胶本体
          Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const RadialGradient(
                colors: [Color(0xFF33323A), Color(0xFF0C0B10)],
                stops: [0.55, 1],
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: _dark ? 0.5 : 0.22),
                  blurRadius: 42,
                  offset: const Offset(0, 18),
                ),
              ],
            ),
          ),
          // 封面
          ClipOval(
            child: SizedBox(
              width: size * 0.74,
              height: size * 0.74,
              child: _coverImage(),
            ),
          ),
          // 中心孔
          Container(
            width: size * 0.075,
            height: size * 0.075,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: const Color(0xFF0C0B10),
              border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _coverImage() {
    final bytes = _svc.coverBytes;
    if (bytes != null && bytes.isNotEmpty) {
      return Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true);
    }
    final url = _svc.currentCover;
    if (url != null && url.isNotEmpty) {
      return CachedImage(
        url: url,
        fit: BoxFit.cover,
        placeholder: _coverFallback(),
        errorBuilder: (_, __) => _coverFallback(),
      );
    }
    return _coverFallback();
  }

  Widget _coverFallback() {
    // 还在取封面：转个小圈，让用户知道不是「没封面」而是「正在找」
    if (_svc.coverLoading) {
      return ColoredBox(
        color: const Color(0xFF241F30),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: Colors.white.withValues(alpha: 0.6),
            ),
          ),
        ),
      );
    }
    return const DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF4A3F63), Color(0xFF241F30)],
        ),
      ),
      child: Center(
        child: Icon(Icons.music_note_rounded,
            size: 52, color: Color(0x66FFFFFF)),
      ),
    );
  }

  // ---------- 封面信息弹层 ----------

  void _openCoverInfo() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _CoverSheet(
        diag: _svc.coverDiag ?? '还没开始取封面',
        hasCover: _svc.coverBytes != null || _svc.currentCover != null,
        onReload: () {
          Navigator.pop(ctx);
          _svc.reloadCover();
        },
      ),
    );
  }

  // ---------- 歌词 ----------

  Widget _lyricsView() {
    final l = _lyric;
    if (_lyricLoading) {
      return Center(
        key: const ValueKey('lyric-loading'),
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2, color: _sub),
        ),
      );
    }
    if (l == null || l.lines.isEmpty) {
      return Center(
        key: const ValueKey('lyric-empty'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 40),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lyrics_outlined, size: 34, color: _faint),
              const SizedBox(height: 12),
              Text('暂无歌词', style: TextStyle(color: _sub, fontSize: 14)),
              const SizedBox(height: 6),
              Text(
                '把同名 .lrc 歌词文件放到歌曲所在文件夹，\n下次播放会自动显示',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11.5, color: _faint, height: 1.6),
              ),
            ],
          ),
        ),
      );
    }
    if (!l.hasTimestamps) {
      // 纯文本歌词：居中整段展示
      return SingleChildScrollView(
        key: const ValueKey('lyric-plain'),
        controller: _lyricScroll,
        padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final line in l.lines)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(line.text,
                    style: TextStyle(
                        color: _sub, fontSize: 14, height: 1.7)),
              ),
          ],
        ),
      );
    }
    return ListView.builder(
      key: const ValueKey('lyric-synced'),
      controller: _lyricScroll,
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 28),
      itemExtent: _kLineExtent,
      itemCount: l.lines.length,
      itemBuilder: (context, i) {
        final active = i == _line;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _svc.seekTo(l.lines[i].time),
          child: Align(
            alignment: Alignment.centerLeft,
            child: AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 220),
              style: TextStyle(
                color: active ? _fg : _faint,
                fontSize: active ? 17 : 15,
                height: 1.32,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              ),
              child: Text(
                l.lines[i].text.isEmpty ? '·' : l.lines[i].text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        );
      },
    );
  }

  // ---------- 曲目信息 ----------

  Widget _info() {
    final title = _svc.currentTitle ?? _svc.currentName;
    final artist = _svc.currentArtist;
    final album = _svc.currentAlbum;
    final sub = [
      if (artist != null && artist.isNotEmpty) artist,
      if (album != null && album.isNotEmpty) album,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(28, 12, 28, 0),
      child: Column(
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
                color: _fg, fontSize: 19, fontWeight: FontWeight.w700),
          ),
          if (sub.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              sub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(color: _sub, fontSize: 12.5),
            ),
          ],
          if (_svc.error != null) ...[
            const SizedBox(height: 6),
            GestureDetector(
              onTap: () => _svc.jumpTo(_svc.currentIndex),
              child: Text(
                '${_svc.error} · 点此重试',
                style: const TextStyle(color: _kAccent, fontSize: 12),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ---------- 进度 ----------

  Widget _progress(Duration position, Duration duration) {
    final dur = duration.inSeconds > 0 ? duration.inSeconds.toDouble() : 1.0;
    final pos = position.inSeconds.toDouble().clamp(0.0, dur);
    final shown = _dragValue ?? pos;
    return Column(
      children: [
        SliderTheme(
          data: SliderThemeData(
            trackHeight: 3,
            activeTrackColor: _fg,
            inactiveTrackColor: _fg.withValues(alpha: 0.22),
            thumbColor: _fg,
            overlayColor: _fg.withValues(alpha: 0.12),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            trackShape: const RoundedRectSliderTrackShape(),
          ),
          child: Slider(
            value: shown,
            max: dur,
            onChangeStart: (v) => setState(() => _dragValue = v),
            onChanged: (v) => setState(() => _dragValue = v),
            onChangeEnd: (v) {
              _svc.seekTo(Duration(seconds: v.round()));
              setState(() => _dragValue = null);
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(_fmt(Duration(seconds: shown.round())),
                  style: TextStyle(color: _sub, fontSize: 11.5)),
              Text(_fmt(duration),
                  style: TextStyle(color: _sub, fontSize: 11.5)),
            ],
          ),
        ),
      ],
    );
  }

  // ---------- 控制 ----------

  Widget _controls() {
    final canSwitch = _svc.playlist.length > 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 2, 22, 0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _sideButton(
            icon: _svc.loop == 1
                ? Icons.repeat_one_rounded
                : _svc.loop == 0
                    ? Icons.repeat_rounded
                    : Icons.arrow_forward_rounded,
            active: _svc.loop != 2,
            onTap: _svc.toggleLoop,
          ),
          _sideButton(
            icon: Icons.skip_previous_rounded,
            size: 32,
            onTap: canSwitch ? () => _svc.switchTrack(-1) : null,
          ),
          _playButton(),
          _sideButton(
            icon: Icons.skip_next_rounded,
            size: 32,
            onTap: canSwitch ? () => _svc.switchTrack(1) : null,
          ),
          _sideButton(
            icon: Icons.playlist_play_rounded,
            onTap: _openQueue,
          ),
        ],
      ),
    );
  }

  Widget _sideButton({
    required IconData icon,
    double size = 24,
    bool active = true,
    VoidCallback? onTap,
  }) {
    return IconButton(
      iconSize: size,
      color: onTap == null ? _faint : (active ? _fg : _faint),
      icon: Icon(icon),
      onPressed: onTap,
    );
  }

  Widget _playButton() {
    final busy = _svc.buffering || _svc.loading;
    final bg = _dark ? Colors.white : _kInkLight;
    final fg = _dark ? const Color(0xFF1A1A1A) : Colors.white;
    return GestureDetector(
      onTap: busy ? null : () => _svc.togglePlay(),
      child: Container(
        width: 68,
        height: 68,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: bg,
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: _dark ? 0.35 : 0.18),
              blurRadius: 24,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: busy
            ? Padding(
                padding: const EdgeInsets.all(22),
                child: CircularProgressIndicator(
                    strokeWidth: 2.4, color: fg),
              )
            : Icon(
                _svc.playing
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                size: 36,
                color: fg,
              ),
      ),
    );
  }

  // ---------- 播放列表 ----------

  void _openQueue() {
    if (_svc.playlist.isEmpty) return;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => const _QueueSheet(),
    );
  }
}

/// 歌词行高（用于估算滚动位置）：两行 15sp 也能放得下
const double _kLineExtent = 54;

/// 封面信息（长按封面弹出）：显示封面从哪来、为什么没取到，可手动重取
class _CoverSheet extends StatelessWidget {
  const _CoverSheet({
    required this.diag,
    required this.hasCover,
    required this.onReload,
  });

  final String diag;
  final bool hasCover;
  final VoidCallback onReload;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final surface = dark ? const Color(0xFF1B1A21) : const Color(0xFFFCFBFE);
    final fg = dark ? Colors.white : _kInkLight;
    final sub = dark
        ? const Color(0x99FFFFFF)
        : _kInkLight.withValues(alpha: 0.6);
    return Container(
      decoration: BoxDecoration(
        color: surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: fg.withValues(alpha: 0.24),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text('封面',
                  style: TextStyle(
                      color: fg, fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              Text(
                hasCover ? diag : '没有取到封面\n$diag',
                style: TextStyle(color: sub, fontSize: 12.5, height: 1.6),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(context),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: fg,
                        side: BorderSide(color: fg.withValues(alpha: 0.18)),
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      child: const Text('关闭'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: onReload,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _kAccent,
                        foregroundColor: Colors.white,
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      child: const Text('重新获取封面'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 播放列表弹层（网易云那种从底部推上来的队列）
class _QueueSheet extends StatefulWidget {
  const _QueueSheet();

  @override
  State<_QueueSheet> createState() => _QueueSheetState();
}

class _QueueSheetState extends State<_QueueSheet> {
  final AudioPlayerService _svc = AudioPlayerService.instance;

  bool _managing = false;
  final Set<FileItemModel> _selected = <FileItemModel>{};

  bool get _dark => Theme.of(context).brightness == Brightness.dark;
  Color get _fg => _dark ? Colors.white : _kInkLight;
  Color get _sub =>
      _dark ? const Color(0x99FFFFFF) : _kInkLight.withValues(alpha: 0.6);
  Color get _faint =>
      _dark ? const Color(0x66FFFFFF) : _kInkLight.withValues(alpha: 0.38);

  void _toggle(FileItemModel f) {
    setState(() {
      if (!_selected.add(f)) _selected.remove(f);
    });
  }

  void _selectAll() {
    setState(() {
      if (_selected.length == _svc.playlist.length) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(_svc.playlist);
      }
    });
  }

  Future<void> _download() async {
    final items = _selected.toList();
    var n = 0;
    for (final f in items) {
      try {
        final url = await FileApi.getDownloadUrl(f.path);
        DownloadManager.instance.startDownload(f.name, url, sourceUri: f.path);
        n++;
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _managing = false;
      _selected.clear();
    });
    ScaffoldMessenger.of(context)
        .showSnackBar(appSnack('已添加 $n 个下载任务'));
  }

  Future<void> _share() async {
    final siteUrl = await SpUtils.getString('CurrentBaseUrl');
    final links = <String>[];
    for (final f in _selected) {
      try {
        final path = await ShareApi.createShare(f.path);
        links.add('$siteUrl$path');
      } catch (_) {}
    }
    if (links.isNotEmpty) {
      await Clipboard.setData(ClipboardData(text: links.first));
    }
    if (!mounted) return;
    setState(() {
      _managing = false;
      _selected.clear();
    });
    if (links.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          appSnack('已创建 ${links.length} 个分享，第一个链接已复制'));
    }
  }

  Future<void> _delete() async {
    final items = _selected.toList();
    final ok = await showAppConfirm(
      context: context,
      title: '删除',
      content: '确定将选中的 ${items.length} 首歌曲移入回收站吗？',
      danger: true,
    );
    if (ok != true) return;
    try {
      await FileApi.deleteFiles(items.map((e) => e.path).toList());
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('删除失败：$e'));
      return;
    }
    _svc.removeFromPlaylist(items);
    if (!mounted) return;
    setState(() {
      _managing = false;
      _selected.clear();
    });
    ScaffoldMessenger.of(context)
        .showSnackBar(appSnack('已删除 ${items.length} 项'));
  }

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.sizeOf(context).height;
    final surface = _dark ? const Color(0xFF1B1A21) : const Color(0xFFFCFBFE);
    return Container(
      height: h * 0.72,
      decoration: BoxDecoration(
        color: surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            const SizedBox(height: 8),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: _fg.withValues(alpha: 0.24),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 8, 4),
              child: Row(
                children: [
                  Text(
                    _managing ? '已选 ${_selected.length} 项' : '播放列表',
                    style: TextStyle(
                        color: _fg,
                        fontSize: 15,
                        fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 8),
                  Text('${_svc.playlist.length}',
                      style: TextStyle(color: _faint, fontSize: 12)),
                  const Spacer(),
                  if (_managing)
                    TextButton(
                      onPressed: _selectAll,
                      child: const Text('全选',
                          style: TextStyle(color: _kAccent, fontSize: 13)),
                    ),
                  IconButton(
                    icon: Icon(
                      _managing ? Icons.close : Icons.checklist_rounded,
                      size: 20,
                      color: _sub,
                    ),
                    onPressed: () => setState(() {
                      _managing = !_managing;
                      _selected.clear();
                    }),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListenableBuilder(
                listenable: _svc,
                builder: (context, _) {
                  final list = _svc.playlist;
                  return ListView.builder(
                    padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
                    itemCount: list.length,
                    itemBuilder: (context, i) {
                      final f = list[i];
                      final cur = i == _svc.currentIndex;
                      final sel = _selected.contains(f);
                      return InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () {
                          if (_managing) {
                            _toggle(f);
                          } else {
                            _svc.jumpTo(i);
                          }
                        },
                        onLongPress: () => setState(() {
                          _managing = true;
                          _selected
                            ..clear()
                            ..add(f);
                        }),
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 2),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 10),
                          decoration: BoxDecoration(
                            color: sel
                                ? _fg.withValues(alpha: 0.08)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              if (_managing) ...[
                                Icon(
                                  sel
                                      ? Icons.check_circle_rounded
                                      : Icons.radio_button_unchecked,
                                  size: 19,
                                  color: sel ? _kAccent : _faint,
                                ),
                                const SizedBox(width: 10),
                              ] else ...[
                                SizedBox(
                                  width: 22,
                                  child: cur
                                      ? const Icon(Icons.graphic_eq,
                                          size: 16, color: _kAccent)
                                      : Text('${i + 1}',
                                          style: TextStyle(
                                              color: _faint, fontSize: 12)),
                                ),
                                const SizedBox(width: 8),
                              ],
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      f.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: cur
                                            ? FontWeight.w600
                                            : FontWeight.w400,
                                        color: cur ? _kAccent : _fg,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      formatBytes(f.size),
                                      style: TextStyle(
                                          color: _faint, fontSize: 11),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
            if (_managing)
              Container(
                decoration: BoxDecoration(
                  border: Border(
                      top: BorderSide(color: _fg.withValues(alpha: 0.06))),
                ),
                child: Row(
                  children: [
                    _barItem(Icons.download_rounded, '下载',
                        _selected.isEmpty ? null : _download),
                    _barItem(Icons.share_rounded, '分享',
                        _selected.isEmpty ? null : _share),
                    _barItem(Icons.delete_outline_rounded, '删除',
                        _selected.isEmpty ? null : _delete,
                        danger: true),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _barItem(IconData icon, String label, VoidCallback? onTap,
      {bool danger = false}) {
    final color = onTap == null
        ? _faint
        : danger
            ? const Color(0xFFFF6B6B)
            : _fg;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 11),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: color),
              const SizedBox(height: 4),
              Text(label, style: TextStyle(fontSize: 11, color: color)),
            ],
          ),
        ),
      ),
    );
  }
}
