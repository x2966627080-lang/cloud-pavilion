import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';

import 'package:cloudpavilion/config/AppText.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/util/PdfService.dart';

/// PDF 阅读视图：竖排连续滚动，页面按需渲染（只画可见的几页）。
///
/// 数据流：云端文件 → 本地缓存 → 系统 PdfRenderer 转 JPEG → 这里显示。
/// 单页宽度按屏幕宽 × 设备像素比取（限制在 1200~1800 之间，兼顾清晰度与内存）。
class PdfDocumentView extends StatefulWidget {
  final FileItemModel item;

  const PdfDocumentView({super.key, required this.item});

  @override
  State<PdfDocumentView> createState() => _PdfDocumentViewState();
}

class _PdfDocumentViewState extends State<PdfDocumentView> {
  String? _path;
  String? _error;
  int _pages = 0;
  /// 下载进度（0~1），下载期间显示，避免大文档看起来没反应
  double _progress = 0;
  /// 首屏兜底纵横比（A4 比例），拿到真实页面后以图片实际比例为准
  static const double _fallbackAspect = 1.414;

  /// 每页渲染任务的缓存：滚动回去不重复渲染
  final Map<int, Future<Uint8List?>> _jobs = {};

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void dispose() {
    final path = _path;
    if (path != null) PdfService.close(path);
    super.dispose();
  }

  Future<void> _prepare() async {
    setState(() {
      _error = null;
      _pages = 0;
      _progress = 0;
      _jobs.clear();
    });
    try {
      final path = await PdfService.ensureLocal(
        widget.item.path,
        widget.item.name,
        onProgress: (p) {
          if (!mounted) return;
          setState(() => _progress = p);
        },
      );
      if (!mounted) return;
      final pages = await PdfService.pageCount(path);
      if (!mounted) return;
      if (pages <= 0) throw Exception('这个 PDF 没有可显示的页面');
      setState(() {
        _path = path;
        _pages = pages;
        _progress = 1;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = _readable(e));
    }
  }

  String _readable(Object e) {
    if (e is PlatformException) {
      final msg = e.message;
      if (msg != null && msg.isNotEmpty) return msg;
    }
    final s = e.toString();
    return s.replaceFirst('Exception: ', '');
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) return _buildError();
    if (_path == null || _pages == 0) return _buildLoading();

    final media = MediaQuery.of(context);
    // 渲染宽度：屏幕宽 × 像素比，夹在 1200~1800 之间
    final px = (media.size.width * media.devicePixelRatio)
        .clamp(1200.0, 1800.0)
        .toInt();

    return ListView.builder(
      padding: EdgeInsets.zero,
      physics: const AlwaysScrollableScrollPhysics(),
      // 上下各留一屏的缓存，快速滑动时不至于白页
      cacheExtent: 1400,
      itemCount: _pages,
      itemBuilder: (context, i) => _buildPage(i, px),
    );
  }

  Widget _buildLoading() {
    final p = _progress;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 26,
            height: 26,
            child: CircularProgressIndicator(
              strokeWidth: 2.4,
              color: AppColors.primary,
              value: p > 0 && p < 1 ? p : null,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            p > 0 && p < 1
                ? '正在下载 PDF… ${(p * 100).toStringAsFixed(0)}%'
                : '正在打开 PDF…',
            style: TextStyle(fontSize: 13, color: AppColors.ink3),
          ),
        ],
      ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.picture_as_pdf_outlined, size: 40, color: AppColors.ink3),
            const SizedBox(height: 12),
            Text(
              'PDF 打不开',
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink),
            ),
            const SizedBox(height: 6),
            Text(
              _error ?? '',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: AppColors.ink3),
            ),
            const SizedBox(height: 14),
            TextButton.icon(
              onPressed: _prepare,
              icon: Icon(Icons.refresh_rounded,
                  size: 17, color: AppColors.primary),
              label: Text('重试',
                  style: TextStyle(fontSize: 13.5, color: AppColors.primary)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPage(int index, int px) {
    final job = _jobs.putIfAbsent(
        index, () => PdfService.render(_path!, index, px));
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: FutureBuilder<Uint8List?>(
        future: job,
        builder: (context, snap) {
          final bytes = snap.data;
          if (bytes == null || bytes.isEmpty) {
            if (snap.connectionState == ConnectionState.done) {
              return AspectRatio(
                aspectRatio: 1 / _fallbackAspect,
                child: Center(
                  child: Text('第 ${index + 1} 页渲染失败',
                      style:
                          TextStyle(fontSize: 12.5, color: AppColors.ink3)),
                ),
              );
            }
            return AspectRatio(
              aspectRatio: 1 / _fallbackAspect,
              child: const Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            );
          }
          return Image.memory(
            bytes,
            fit: BoxFit.fitWidth,
            width: double.infinity,
            gaplessPlayback: true,
            filterQuality: FilterQuality.medium,
          );
        },
      ),
    );
  }
}
