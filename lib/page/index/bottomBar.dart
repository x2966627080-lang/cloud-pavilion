import 'dart:async';

import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';
import 'package:flutter/services.dart';
import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/config/BarSkin.dart';
import 'package:cloudpavilion/config/L10n.dart';
import 'package:cloudpavilion/page/index/account.dart';
import 'package:cloudpavilion/page/index/category.dart';
import 'package:cloudpavilion/page/index/download.dart';
import 'package:cloudpavilion/page/index/index.dart';
import 'package:cloudpavilion/page/index/localMedia.dart';
import 'package:cloudpavilion/page/tools/FolderPicker.dart';
import 'package:cloudpavilion/util/AppBack.dart';
import 'package:cloudpavilion/util/ShareIntake.dart';
import 'package:cloudpavilion/util/SpUtils.dart';
import 'package:cloudpavilion/util/UpdateChecker.dart';
import 'package:cloudpavilion/util/UploadManager.dart';

/// 底部通栏导航：纯白底色，选中态柔和浅蓝圆角按钮
class Bottom extends StatefulWidget {
  Bottom({super.key});

  @override
  State<Bottom> createState() => _BottomState();
}

class _BottomState extends State<Bottom> {
  // 页面控制器
  PageController _pageController = PageController();
  var _selectedIndex = 0;
  // 多选模式下隐藏底部导航，避免双层底栏
  bool _hideNav = false;
  // 进入「用户」页次数（用于重播容量卡入场动画）
  int _accountTick = 0;

  /// 根目录下「再按一次退出」的待确认状态
  bool _exitArmed = false;
  Timer? _exitTimer;

  @override
  void initState() {
    super.initState();
    // 启动后静默检查更新（24h 冷却，失败不打扰）
    UpdateChecker.check(context: context);
    // 二级页面（设置等）关闭后要求直接回到存储根目录
    AppBack.backToStorage.addListener(_onBackToStorage);
    // 「从相册 / 文件管理器发送到云阁」进来的文件。
    // 监听放在这一层而不是存储页：底部容器只要登录后就一直存在，
    // 用户当时停在哪一页都能接住分享。
    ShareIntake.instance.pending.addListener(_onSharePending);
    ShareIntake.instance.failedCount.addListener(_onSharePending);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onSharePending());
  }

  @override
  void dispose() {
    AppBack.backToStorage.removeListener(_onBackToStorage);
    ShareIntake.instance.pending.removeListener(_onSharePending);
    ShareIntake.instance.failedCount.removeListener(_onSharePending);
    _exitTimer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  /// 系统分享进来的文件：让用户挑一个云端目录，再批量上传。
  bool _shareBusy = false;

  Future<void> _onSharePending() async {
    if (_shareBusy || !mounted) return;
    final files = ShareIntake.instance.pending.value;
    final failed = ShareIntake.instance.failedCount.value;
    if (files.isEmpty && failed == 0) return;
    _shareBusy = true;
    try {
      if (files.isEmpty) {
        ShareIntake.instance.failedCount.value = 0;
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(appSnack(
            '有 $failed 个文件读不到内容，可能是云相册里还没下载到本机'));
        return;
      }
      // 回到存储页再弹选择器：分享进来时用户可能停在相册 / 传输页，
      // 弹窗背后得是文件列表才看得懂在选什么
      if (_selectedIndex != 0) _switch(0);
      // 上次分享用过的目录优先，其次是当前浏览的目录
      final last = await SpUtils.getString('shareUploadMenu');
      final current = await SpUtils.getString('currentMenu');
      if (!mounted) return;
      final start = last.isNotEmpty
          ? last
          : (current.isNotEmpty ? current : FileApi.myRootUri);
      final picked = await FolderPicker.pick(
        context,
        startUri: start,
        allowCopy: false,
        title: files.length > 1
            ? L10n.tp('上传 {0} 个文件到', [files.length])
            : L10n.t('上传到'),
        confirmLabel: L10n.t('上传到此文件夹'),
      );
      // 处理完就把这批移出队列；万一选择期间又分享进来新文件，
      // 只删这批，不把新来的也一起清掉
      _dropHandled(files);
      ShareIntake.instance.failedCount.value = 0;
      if (picked == null || !mounted) return;
      SpUtils.setString('shareUploadMenu', picked.uri);
      final base = picked.uri.replaceAll(RegExp(r'/+$'), '');
      for (final f in files) {
        UploadManager.instance.startUpload(
          name: f.name,
          uri: '$base/${Uri.encodeComponent(f.name)}',
          sourcePath: f.path,
          size: f.size,
        );
      }
      ScaffoldMessenger.of(context).showSnackBar(
          appSnack('已添加 ${files.length} 个上传任务，可在「传输」页查看进度'));
    } finally {
      _shareBusy = false;
      // 选择期间又进来新的分享：接着弹一次
      if (ShareIntake.instance.pending.value.isNotEmpty) {
        Future.microtask(_onSharePending);
      }
      // 注意：不能清分享中转文件 —— 上传是异步的，删早了会传成 0 字节。
      // 原生侧只在 App 启动时清 24 小时前的文件。
    }
  }

  /// 只把已经处理过的这批移出队列
  void _dropHandled(List<SharedFile> handled) {
    final rest = ShareIntake.instance.pending.value
        .where((f) => !handled.contains(f))
        .toList();
    ShareIntake.instance.pending.value = rest;
  }

  void _onBackToStorage() {
    if (!mounted) return;
    _switch(0);
    AppBack.goStorageRoot.value++;
  }

  /// 系统返回键 / 左右侧滑返回
  ///
  /// 顺序：页面内部先消化（退出多选、回到目录根）→ 非存储 Tab 切回存储根目录
  /// → 已在存储根目录时两次返回才退出，避免「一划就没了」。
  void _handleBack() {
    if (AppBack.handleTab(_selectedIndex)) return;
    if (_selectedIndex != 0) {
      _switch(0);
      AppBack.goStorageRoot.value++;
      return;
    }
    if (_exitArmed) {
      _exitArmed = false;
      _exitTimer?.cancel();
      SystemNavigator.pop();
      return;
    }
    _exitArmed = true;
    _exitTimer?.cancel();
    _exitTimer = Timer(const Duration(seconds: 2), () => _exitArmed = false);
    ScaffoldMessenger.of(context)
        .showSnackBar(appSnack('再按一次返回键退出云阁'));
  }

  @override
  Widget build(BuildContext context) {
    // 订阅主题：深浅色 / 个性化配色切换时重建底部导航与五个 Tab
    Theme.of(context);
    return PopScope(
      // 根路由永远不直接退出：由 _handleBack 决定回到存储根目录还是退出
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleBack();
      },
      child: Scaffold(
        body: PageView(
          controller: _pageController,
          // 底部 5 个模块只能点导航切换，不允许左右滑动翻页：
          // 相册页 / 存储页里的左右滑动要留给列表自身的横向手势，
          // 否则一划就跳到别的 Tab（比如本地相册左滑直接跑到传输页）。
          physics: const NeverScrollableScrollPhysics(),
          onPageChanged: _onPageChanged,
          children: [
            Index(onSelectionChanged: _onSelectionChanged),
            const CategoryPage(),
            Download(),
            LocalMediaPage(
              embedded: true,
              onSelectionChanged: _onSelectionChanged,
            ),
            Account(replayTick: _accountTick),
          ],
        ),
        bottomNavigationBar: _hideNav ? null : _buildNavBar(),
      ),
    );
  }

  /// 底栏：悬浮胶囊；皮肤（底色 / 底图 / 模糊 / 透明度）由 BarSkin 负责
  Widget _buildNavBar() {
    final glass = AppColors.hasBgImage || AppColors.hasNavImage;
    final radius = BorderRadius.circular(22);

    final pill = Container(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: const [
          BoxShadow(
            color: AppColors.shadow,
            blurRadius: 22,
            offset: Offset(0, 6),
          ),
        ],
      ),
      // 描边画在最上层，否则会被底图/底色盖住
      foregroundDecoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(
          color: glass ? Colors.white24 : AppColors.line,
          width: 1,
        ),
      ),
      child: BarSkin(
        header: false,
        radius: radius,
        child: SizedBox(
          height: 58,
          child: Row(
            children: [
              _NavItem(
                icon: Icons.cloud_outlined,
                label: '存储',
                active: _selectedIndex == 0,
                onTap: () => _switch(0),
              ),
              _NavItem(
                icon: Icons.category_outlined,
                label: '分类',
                active: _selectedIndex == 1,
                onTap: () => _switch(1),
              ),
              _NavItem(
                icon: Icons.import_export,
                label: '传输',
                active: _selectedIndex == 2,
                onTap: () => _switch(2),
              ),
              _NavItem(
                icon: Icons.photo_library_outlined,
                label: '相册',
                active: _selectedIndex == 3,
                onTap: () => _switch(3),
              ),
              _NavItem(
                icon: Icons.account_circle_outlined,
                label: '用户',
                active: _selectedIndex == 4,
                onTap: () => _switch(4),
              ),
            ],
          ),
        ),
      ),
    );

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
        child: pill,
      ),
    );
  }

  /// 存储页多选状态变化时隐藏/显示底部导航
  void _onSelectionChanged(bool selected) {
    if (mounted) setState(() => _hideNav = selected);
  }

  /// 页面切换回调：同步选中态，并在进入「用户」页时递增重播计数
  void _onPageChanged(int index) {
    setState(() {
      _selectedIndex = index;
      if (index == 4) _accountTick++;
    });
  }

  void _switch(int index) {
    setState(() => _selectedIndex = index);
    // 直接跳转到目标页，跳过中间页面遍历，避免逐页滑动卡顿
    if (_pageController.hasClients) {
      _pageController.jumpToPage(index);
    }
  }
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          margin: const EdgeInsets.symmetric(horizontal: 3, vertical: 8),
          decoration: BoxDecoration(
            color: active ? AppColors.primarySoft : Colors.transparent,
            borderRadius: BorderRadius.circular(15),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // 图标随选中轻微「弹」一下，比硬切更跟手
              AnimatedScale(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutBack,
                scale: active ? 1.12 : 1,
                child: Icon(
                  active ? _activeIcon : icon,
                  size: 21,
                  color: active ? AppColors.primary : AppColors.ink3,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                label,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: active ? AppColors.primary : AppColors.ink3,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  IconData get _activeIcon {
    switch (icon) {
      case Icons.cloud_outlined:
        return Icons.cloud;
      case Icons.category_outlined:
        return Icons.category;
      case Icons.import_export:
        return Icons.import_export;
      case Icons.photo_library_outlined:
        return Icons.photo_library;
      default:
        return Icons.account_circle;
    }
  }
}
