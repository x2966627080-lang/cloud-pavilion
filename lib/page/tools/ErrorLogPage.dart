import 'package:flutter/material.dart' hide Text;
import 'package:flutter/services.dart';
import 'package:cloudpavilion/config/AppText.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/util/ErrorLog.dart';

/// 错误日志：最近的未捕获异常 + 栈，可一键复制发给开发者
class ErrorLogPage extends StatelessWidget {
  const ErrorLogPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('错误日志'),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          IconButton(
            tooltip: '复制全部',
            icon: const Icon(Icons.copy_all_rounded, size: 20),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: ErrorLog.dump()));
              if (!context.mounted) return;
              ScaffoldMessenger.of(context)
                  .showSnackBar(appSnack('已复制，直接粘贴发给我'));
            },
          ),
          IconButton(
            tooltip: '清空',
            icon: const Icon(Icons.delete_outline, size: 20),
            onPressed: () => ErrorLog.clear(),
          ),
        ],
      ),
      body: ValueListenableBuilder<int>(
        valueListenable: ErrorLog.revision,
        builder: (context, _, __) {
          final list = ErrorLog.records;
          if (list.isEmpty) {
            return Center(
              child: Text('暂无错误记录',
                  style: TextStyle(color: AppColors.ink3, fontSize: 13)),
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
            itemCount: list.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (context, i) {
              final r = list[i];
              return Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            r.location.isEmpty ? '位置未知' : r.location,
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppColors.ink),
                          ),
                        ),
                        Text(
                          '${r.at.hour.toString().padLeft(2, '0')}:${r.at.minute.toString().padLeft(2, '0')}:${r.at.second.toString().padLeft(2, '0')}',
                          style:
                              TextStyle(fontSize: 11, color: AppColors.ink3),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    SelectableText(
                      r.message,
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.danger, height: 1.5),
                    ),
                    if (r.stack.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      SelectableText(
                        // 只显示前 6 行，够定位问题
                        r.stack.trim().split('\n').take(6).join('\n'),
                        style: TextStyle(
                            fontSize: 10.5,
                            color: AppColors.ink3,
                            height: 1.45,
                            fontFamily: 'monospace'),
                      ),
                    ],
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }
}
