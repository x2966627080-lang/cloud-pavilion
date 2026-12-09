import 'package:flutter/material.dart' hide Text;
import 'package:pdfx/pdfx.dart';

import 'package:cloudpavilion/config/AppText.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/config/L10n.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/util/PdfService.dart';

/// PDF 阅读视图（基于 pdfx）。
///
/// 体验对齐常见的阅读器：竖向连续翻页、双指缩放、拖动查看细节，
/// 右上角常驻页码，点一下可以跳到指定页。
/// 云端文件先下载到本地缓存，再交给 pdfx 打开。
class PdfDocumentView extends StatefulWidget {
  final FileItemModel item;

  const PdfDocumentView({super.key, required this.item});

  @override
  State<PdfDocumentView> createState() => _PdfDocumentViewState();
}

class _PdfDocumentViewState extends State<PdfDocumentView> {
  String? _error;
  /// 下载进度（0~1），下载期间显示，避免大文档看起来没反应
  double _progress = 0;
  PdfControllerPinch? _controller;
  PdfDocument? _doc;
  int _page = 1;
  int _pages = 0;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  /// 释放上一次打开的文档（重试时也走这里）
  void _release() {
    try {
      _controller?.dispose();
    } catch (_) {}
    try {
      _doc?.close();
    } catch (_) {}
    _controller = null;
    _doc = null;
  }

  Future<void> _prepare() async {
    _release();
    setState(() {
      _error = null;
      _progress = 0;
      _pages = 0;
      _page = 1;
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
      final doc = await PdfDocument.openFile(path);
      if (!mounted) {
        doc.close();
        return;
      }
      if (doc.pagesCount <= 0) {
        doc.close();
        throw Exception('这个 PDF 没有可显示的页面');
      }
      _doc = doc;
      _controller = PdfControllerPinch(
        document: Future<PdfDocument>.value(doc),
        initialPage: 1,
      );
      setState(() {
        _pages = doc.pagesCount;
        _progress = 1;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = _readable(e));
    }
  }

  String _readable(Object e) {
    final s = e.toString();
    return s.replaceFirst('Exception: ', '').replaceFirst('PdfxException: ', '');
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) return _buildError();
    final controller = _controller;
    if (controller == null) return _buildLoading();

    return Stack(
      children: [
        Positioned.fill(
          child: PdfViewPinch(
            controller: controller,
            padding: 10,
            minScale: 1,
            maxScale: 6,
            backgroundDecoration: BoxDecoration(
              color: Colors.white,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.18),
                  blurRadius: 8,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            onPageChanged: (p) {
              if (!mounted || p == _page) return;
              setState(() => _page = p);
            },
            builders: PdfViewPinchBuilders<DefaultBuilderOptions>(
              options: const DefaultBuilderOptions(),
              documentLoaderBuilder: (_) => _buildLoading(compact: true),
              pageLoaderBuilder: (_) => const Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
              errorBuilder: (_, error) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    '${L10n.t('PDF 打不开')}\n${_readable(error)}',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12.5, color: AppColors.ink3),
                  ),
                ),
              ),
            ),
          ),
        ),
        _buildPageChip(),
      ],
    );
  }

  /// 右上角页码：点一下跳转到指定页
  Widget _buildPageChip() {
    if (_pages <= 1) return const SizedBox.shrink();
    return Positioned(
      top: 0,
      right: 0,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.only(top: kToolbarHeight + 6, right: 12),
          child: Material(
            color: Colors.black.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(20),
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: _jumpToPage,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                child: Text(
                  '$_page / $_pages',
                  style: const TextStyle(fontSize: 12.5, color: Colors.white),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _jumpToPage() async {
    final input = await showAppInput(
      context: context,
      title: '跳到指定页',
      hint: '1 - $_pages',
      initial: '$_page',
      confirmText: '跳转',
    );
    if (input == null || !mounted) return;
    final n = int.tryParse(input.trim());
    if (n == null) return;
    _controller?.jumpToPage(n.clamp(1, _pages));
  }

  Widget _buildLoading({bool compact = false}) {
    final p = _progress;
    final downloading = p > 0 && p < 1;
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
              value: downloading ? p : null,
            ),
          ),
          if (!compact) ...[
            const SizedBox(height: 12),
            Text(
              downloading
                  ? L10n.t('正在下载 PDF… {0}%')
                      .replaceFirst('{0}', (p * 100).toStringAsFixed(0))
                  : '正在打开 PDF…',
              style: TextStyle(fontSize: 13, color: AppColors.ink3),
            ),
          ],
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
}
