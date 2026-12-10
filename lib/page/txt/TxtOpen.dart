import 'package:flutter/material.dart' hide Text;

import 'package:cloudpavilion/config/AppPageSurface.dart';
import 'package:cloudpavilion/config/AppText.dart';
import 'package:cloudpavilion/util/AppRoute.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/page/txt/TxtEditorPage.dart';
import 'package:cloudpavilion/page/txt/TxtReaderPage.dart';
import 'package:cloudpavilion/txt/BookLoader.dart';
import 'package:cloudpavilion/txt/TxtStore.dart';

/// TXT 文件的统一入口：先问“怎么打开”，再进对应页面。
///
/// 以前 TXT 走的是通用预览页（一次性 SelectableText + 手动点“编辑”），
/// 现在换成了两个独立页面：
/// - 编辑：像笔记一样随手改，改一个字存一个字（本地草稿 + 云端同步）
/// - 阅读：小说阅读器（分章 / 分页 / 字号 / 逐句朗读）
class TxtOpen {
  TxtOpen._();

  /// 能进这套「编辑 / 阅读」流程的文件（TXT + EPUB）
  static bool isTxt(FileItemModel f) => BookLoader.isReadable(f);

  static bool isEpub(FileItemModel f) => BookLoader.isEpub(f);

  /// 用和 App 其它二级页一样的转场，并且让页面自己铺一层不透明背景。
  ///
  /// 这两个编辑器 / 阅读器的 `Scaffold` 底色是 `AppColors.bg`，而设了自定义
  /// 背景图之后它是**透明**的：用默认的 MaterialPageRoute（缩放 + 淡出）退出时，
  /// 下面的文件列表会从编辑器里透出来，看着像「两个界面叠在一起」。
  /// 换成纯位移转场 + 自铺背景就没有这个问题了。
  static Route<T> _route<T>(WidgetBuilder builder) => AppRoute<T>(
        builder: (_) => AppPageSurface(child: builder(_)),
      );

  /// 返回 true 表示文件可能被改过，调用方应刷新列表
  static Future<bool> open(BuildContext context, FileItemModel item) async {
    // EPUB 是打包好的电子书，没有「编辑原文」这回事，直接进阅读器
    if (isEpub(item)) {
      await TxtStore.setLastMode(item.path, 'read');
      if (!context.mounted) return false;
      await Navigator.push<void>(
        context,
        _route((_) => TxtReaderPage(item: item)),
      );
      return false;
    }
    final mode = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const _TxtOpenSheet(),
    );
    if (mode == null || !context.mounted) return false;

    await TxtStore.setLastMode(item.path, mode);
    if (mode == 'edit') {
      final saved = await Navigator.push<bool>(
        context,
        _route<bool>((_) => TxtEditorPage(item: item)),
      );
      return saved == true;
    }
    await Navigator.push<void>(
      context,
      _route((_) => TxtReaderPage(item: item)),
    );
    return false;
  }
}

class _TxtOpenSheet extends StatelessWidget {
  const _TxtOpenSheet();

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1B1A21) : const Color(0xFFFCFBFE),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.ink3.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text('打开方式',
                  style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink)),
              const SizedBox(height: 12),
              _Option(
                icon: Icons.edit_note_rounded,
                color: AppColors.primary,
                title: '编辑文本',
                desc: '像笔记一样直接改，改一个字就立刻保存（本地草稿 + 云端同步）',
                onTap: () => Navigator.pop(context, 'edit'),
              ),
              const SizedBox(height: 10),
              _Option(
                icon: Icons.auto_stories_rounded,
                color: const Color(0xFF0EA5E9),
                title: '小说阅读',
                desc: '分章分页、可调字号 / 背景、支持微软晓晓逐句朗读',
                onTap: () => Navigator.pop(context, 'read'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Option extends StatelessWidget {
  const _Option({
    required this.icon,
    required this.color,
    required this.title,
    required this.desc,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String desc;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: color, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.ink)),
                  const SizedBox(height: 3),
                  Text(desc,
                      style: TextStyle(
                          fontSize: 11.5,
                          height: 1.45,
                          color: AppColors.ink3)),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                size: 18, color: AppColors.ink3),
          ],
        ),
      ),
    );
  }
}
