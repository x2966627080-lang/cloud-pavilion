import 'dart:convert';

import 'package:flutter/material.dart' hide Text;
import 'package:cloudpavilion/config/AppText.dart';
import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/api/UserApi.dart';
import 'package:cloudpavilion/config/AppPageSurface.dart';
import 'package:cloudpavilion/config/AppPrefs.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/config/L10n.dart';
import 'package:cloudpavilion/config/ThemeController.dart';
import 'package:cloudpavilion/config/SlideUpPageRoute.dart';
import 'package:cloudpavilion/enums/FileType.dart';
import 'package:cloudpavilion/page/index/SecurityPage.dart';
import 'package:cloudpavilion/page/index/PersonalizationPage.dart';
import 'package:cloudpavilion/page/index/shares.dart';
import 'package:cloudpavilion/page/login/users.dart';
import 'package:cloudpavilion/util/AppRoute.dart';
import 'package:cloudpavilion/util/AudioPlayerService.dart';
import 'package:cloudpavilion/util/AuthState.dart';
import 'package:cloudpavilion/util/DownloadManager.dart';
import 'package:cloudpavilion/util/TokenAutoRefresh.dart';
import 'package:cloudpavilion/util/TokenManager.dart';
import 'package:cloudpavilion/util/UploadManager.dart';
import 'package:intl/intl.dart';
import '../../util/SpUtils.dart';

/// 用户信息页
class Account extends StatefulWidget {
  /// 每次进入「用户」页时递增，用于重播容量卡入场动画
  final int replayTick;

  Account({super.key, this.replayTick = 0});

  @override
  State<Account> createState() => _AccountState();
}

class _AccountState extends State<Account> with AutomaticKeepAliveClientMixin {
  late Map<String, dynamic> _userInfo = {
    "data": {
      "avatar": "",
      "nickname": "",
      "group": {"name": ""}
    },
    "userName": ""
  };
  late String _freshTime = "";
  late int _used = 0;
  late int _total = 1;

  /// 容量卡入场动画重播计数（下拉刷新 / 重新进入页面时 +1）
  int _replayTick = 0;

  // 控件被创建的时候，会执行 initState
  @override
  void initState() {
    super.initState();
    getUserInfo();
  }

  @override
  void didUpdateWidget(covariant Account oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 重新进入「用户」页时重播容量卡入场动画
    if (widget.replayTick != oldWidget.replayTick) {
      setState(() => _replayTick++);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // 订阅主题：深浅色切换时重建页面
    Theme.of(context);
    final data = _userInfo['data'] ?? {};
    final nickname = data['nickname']?.toString() ?? '';
    final avatar = data['avatar']?.toString() ?? '';
    final siteName = _userInfo['siteName']?.toString() ?? '';

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: HeaderBand(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: pagePad),
                  child: PageHeader(
                    title: '我的',
                    actions: [
                      IconTile(
                        icon: Icons.switch_account_outlined,
                        onTap: () => Navigator.push(
                            context, SlideUpPageRoute(Users())),
                      ),
                      IconTile(
                        icon: Icons.logout,
                        onTap: _confirmLogout,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: pagePad),
                child: _buildProfile(nickname, avatar, siteName),
              ),
            ),
            if (_total > 1)
              SliverToBoxAdapter(
                child: Padding(
                  padding:
                      const EdgeInsets.fromLTRB(pagePad, 16, pagePad, 0),
                  child: CapacityCard(
                    key: ValueKey('capacity-$_replayTick'),
                    usedBytes: _used,
                    totalBytes: _total,
                    updatedAt: _freshTime,
                  ),
                ),
              ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                    pagePad, 20, pagePad, 0),
                child: _buildSettings(),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        ),
      ),
    );
  }

  /// 个人信息区
  Widget _buildProfile(String nickname, String avatar, String siteName) {
    return Row(
      children: [
        _Avatar(nickname: nickname, avatar: avatar, size: 64),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                nickname.isEmpty ? '未设置昵称' : nickname,
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                  color: AppColors.ink,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (siteName.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                  decoration: BoxDecoration(
                    color: AppColors.primarySoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.cloud_outlined,
                          size: 14, color: AppColors.primary),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          siteName,
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: AppColors.primary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// 设置分组：高频项平铺展示，低频项收纳进「更多设置」折叠面板
  Widget _buildSettings() {
    return Column(
      children: [
        // 高频：隐私安全 / 外观偏好 / 我的分享
        GroupCard(
          children: [
            SettingRow(
              icon: Icons.shield_outlined,
              iconColor: AppColors.primary,
              iconBg: AppColors.primarySoft,
              label: '隐私和安全',
              onTap: () => _openSettings(const SecurityPage()),
            ),
            SettingRow(
              icon: Icons.palette_outlined,
              iconColor: FileType.IMAGE.fg,
              iconBg: FileType.IMAGE.bg,
              label: '个性化',
              onTap: () => _openSettings(const PersonalizationPage()),
            ),
            SettingRow(
              icon: Icons.tune,
              iconColor: FileType.DOC.fg,
              iconBg: FileType.DOC.bg,
              label: '外观偏好',
              onTap: _showAppearanceSheet,
            ),
            SettingRow(
              icon: Icons.link,
              iconColor: AppColors.primary,
              iconBg: AppColors.primarySoft,
              label: '我的分享',
              onTap: () => _openSettings(const SharesPage()),
            ),
            SettingRow(
              icon: Icons.translate,
              iconColor: AppColors.primary,
              iconBg: AppColors.primarySoft,
              label: '语言',
              value: L10n.followSystem
                  ? '跟随系统（${L10n.isEn ? 'English' : '简体中文'}）'
                  : (L10n.isEn ? 'English' : '简体中文'),
              onTap: _showLanguageSheet,
            ),
            SettingRow(
              icon: Icons.visibility_outlined,
              iconColor: FileType.VIDEO.fg,
              iconBg: FileType.VIDEO.bg,
              label: '列表显示',
              value: AppPrefs.showEmptyFiles ? '显示全部' : '隐藏上传中',
              onTap: _showEmptyFilesSheet,
            ),
          ],
        ),
      ],
    );
  }

  /// 打开二级设置页。
  ///
  /// 页面底色在有自定义背景图时是透明的，转场期间会透出上一层造成「错位感」，
  /// 所以用 AppPageSurface 让设置页自己铺一份背景、AppRoute 做纯位移转场。
  /// 返回时**回到「用户」页**（上一级），不再强行跳去存储根目录——
  /// 那样会让人以为「退错了地方」。
  Future<void> _openSettings(Widget page) async {
    await Navigator.push(
      context,
      AppRoute(builder: (_) => AppPageSurface(child: page)),
    );
  }

  /// 语言切换：中文 / English。
  ///
  /// 切换会重建整个 App（main.dart 用语言当 key），所以会回到首页，
  /// 这是为了让 `const Text('中文')` 也重新 build 一次、应用新字典。
  void _showLanguageSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            const SheetHandle(),
            const SizedBox(height: 14),
            Text(
              '语言',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 8),
            _langTile(ctx, '跟随系统（推荐）', null),
            _langTile(ctx, '简体中文', AppLang.zh),
            _langTile(ctx, 'English', AppLang.en),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  Widget _langTile(BuildContext ctx, String title, AppLang? target) {
    // target == null 表示「跟随系统」
    final selected = target == null
        ? L10n.followSystem
        : (!L10n.followSystem && L10n.lang.value == target);
    return ListTile(
      title: Text(title, style: const TextStyle(fontSize: 14)),
      trailing: selected
          ? Icon(Icons.check, size: 18, color: AppColors.primary)
          : null,
      subtitle: target == null
          ? Text(
              L10n.isEn ? 'Follow the phone language' : '用手机当前的系统语言',
              style: TextStyle(fontSize: 11.5, color: AppColors.ink3))
          : null,
      onTap: () async {
        Navigator.pop(ctx);
        if (selected) return;
        if (target == null) {
          await L10n.setFollowSystem();
        } else {
          await L10n.set(target);
        }
      },
    );
  }

/// 列表显示：是否显示 0 字节（正在上传）的文件
  ///
  /// 别人正在上传、还没写完的文件在目录里就是一条 size=0 的记录，
  /// 显示出来是个没有大小的空文件，点下载只能拿到 0B。
  /// 默认隐藏，等上传写完（大小不为 0）再出现。
  void _showEmptyFilesSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 12),
            const SheetHandle(),
            const SizedBox(height: 14),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text('列表显示',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 2),
              child: Text(
                  '别人正在上传、还没写完的文件在服务器上就是 0 字节，'
                  '显示出来会是个没有大小的空文件，下载得到 0B。',
                  style: TextStyle(fontSize: 11.5, color: AppColors.ink3)),
            ),
            _emptyTile(ctx, '隐藏上传中的文件（推荐）', false),
            _emptyTile(ctx, '显示全部文件', true),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  Widget _emptyTile(BuildContext ctx, String title, bool show) {
    final selected = AppPrefs.showEmptyFiles == show;
    return ListTile(
      title: Text(title, style: const TextStyle(fontSize: 14)),
      trailing: selected
          ? Icon(Icons.check, size: 18, color: AppColors.primary)
          : null,
      onTap: () async {
        Navigator.pop(ctx);
        if (selected) return;
        await AppPrefs.setShowEmptyFiles(show);
        if (!mounted) return;
        setState(() {});
        ScaffoldMessenger.of(context)
            .showSnackBar(appSnack('已切换，重新进入文件夹后生效'));
      },
    );
  }

  /// 外观偏好：主题模式切换
  void _showAppearanceSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(pagePad),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 6),
              const SheetHandle(),
              const SizedBox(height: 16),
              Text(
                '外观偏好',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '选择界面的显示模式',
                style: TextStyle(fontSize: 12.5, color: AppColors.ink3),
              ),
              const SizedBox(height: 14),
              _ThemeOption(
                icon: Icons.light_mode_outlined,
                label: '浅色',
                selected: ThemeController.mode.value == ThemeMode.light,
                onTap: () {
                  ThemeController.set(ThemeMode.light);
                  Navigator.pop(ctx);
                },
              ),
              _ThemeOption(
                icon: Icons.dark_mode_outlined,
                label: '深色',
                selected: ThemeController.mode.value == ThemeMode.dark,
                onTap: () {
                  ThemeController.set(ThemeMode.dark);
                  Navigator.pop(ctx);
                },
              ),
              _ThemeOption(
                icon: Icons.brightness_auto_outlined,
                label: '跟随系统',
                selected: ThemeController.mode.value == ThemeMode.system,
                onTap: () {
                  ThemeController.set(ThemeMode.system);
                  Navigator.pop(ctx);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 退出登录确认
  Future<void> _confirmLogout() async {
    final confirmed = await showAppConfirm(
      context: context,
      title: '退出登录',
      content: '你确认要退出登录吗？\n所有正在运行中的任务，比如上传 / 下载均会停止',
      confirmText: '退出登录',
      danger: true,
    );
    if (!confirmed) return;
    // 停止后台播放的音乐
    AudioPlayerService.instance.stop();
    // 停止 token 定时自动刷新
    TokenAutoRefresh.instance.stop();
    // 停止所有进行中的上传/下载任务（与提示语「任务会停止」一致）
    for (final t in List.of(DownloadManager.instance.tasks)) {
      DownloadManager.instance.cancel(t);
    }
    for (final t in List.of(UploadManager.instance.tasks)) {
      UploadManager.instance.cancel(t);
    }
    // 清空文件列表/直链/元数据缓存，避免登出后残留旧账号数据
    FileApi.clearAllCache();
    // 切换登录状态
    TokenManager.clear();
    SpUtils.setBool("isLogin", false);
    AuthState.isLoggedIn.value = false;
    // 跳转路由（登出流程含多个 await，页面可能已销毁）
    if (!mounted) return;
    Navigator.pushNamedAndRemoveUntil(
        context, "/home", (route) => false);
  }

  /// 保持页面状态
  @override
  bool get wantKeepAlive => true;

  Future<void> getUserInfo() async {
    var result = await SpUtils.getString('userInfo');
    Map<String, dynamic> jsondata = jsonDecode(result);
    setState(() {
      _userInfo = jsondata;
    });
    await getStorage();
  }

  /// 空间使用情况
  Future<void> getStorage() async {
    try {
      final data = await UserApi.getCapacity();
      final timeFormat = DateFormat('yyyy/MM/dd');
      setState(() {
        _total = data['total'];
        _used = data['used'];
        _freshTime = timeFormat.format(DateTime.now());
      });
      SpUtils.setString('freshTime', _freshTime);
    } catch (e) {
      // 拿缓存时间
      var time = await SpUtils.getString('freshTime');
      setState(() {
        _freshTime = time;
      });
    }
  }

  Future<void> _refresh() async {
    await Future.delayed(const Duration(seconds: 1));
    await getUserInfo();
    // 下拉刷新完成后重播容量卡入场动画
    if (mounted) setState(() => _replayTick++);
  }
}

/// 头像（网络图失败时回退为首字渐变）
class _Avatar extends StatelessWidget {
  final String nickname;
  final String avatar;
  final double size;

  const _Avatar({
    required this.nickname,
    required this.avatar,
    required this.size,
  });

  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          colors: AppColors.brandGradient,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Center(
        child: Text(
          nickname.isEmpty ? '云' : nickname.characters.first,
          style: TextStyle(
            color: Colors.white,
            fontSize: size * 0.36,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
    if (avatar.isEmpty) return fallback;
    return ClipOval(
      child: Image.network(
        avatar,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => fallback,
      ),
    );
  }
}

/// 主题选项行
class _ThemeOption extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _ThemeOption({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: selected
                    ? AppColors.primarySoft
                    : AppColors.bg,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                icon,
                size: 21,
                color: selected ? AppColors.primary : AppColors.ink2,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                  color: selected ? AppColors.primary : AppColors.ink,
                ),
              ),
            ),
            if (selected)
              Icon(Icons.check_circle,
                  size: 20, color: AppColors.primary),
          ],
        ),
      ),
    );
  }
}

