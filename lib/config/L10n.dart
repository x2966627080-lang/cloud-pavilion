import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:cloudpavilion/util/SpUtils.dart';

/// 界面语言。
enum AppLang { zh, en }

/// 极简本地化：以「中文原文」作为 key，英文缺失时原样回退中文。
///
/// 这么做的原因：整个 App 的中文文案是硬编码在各页面里的（700 多处），
/// 逐条抽 key → 翻译文件成本极高且容易漏。这里保留中文当 key，
/// 新增文案即使没写英文也能正常显示（回退中文），不会出现空白或 key 泄漏。
///
/// 渲染层配合 [AppText]（一个包住 Flutter Text 的组件）在 build 时查字典，
/// 因此 `const Text('中文')` 这类调用点一处都不用改。
class L10n {
  L10n._();

  static const String _prefKey = 'appLang';

  /// 当前语言（换语言后整个 App 重建，见 main.dart）
  static final ValueNotifier<AppLang> lang = ValueNotifier(AppLang.zh);

  static bool get isEn => lang.value == AppLang.en;

  static String get code => isEn ? 'en' : 'zh';

  /// 翻译一条文案。英文模式下查不到就回退中文。
  static String t(String zh) {
    if (zh.isEmpty || !isEn) return zh;
    return _en[zh] ?? zh;
  }

  /// 带占位符的翻译：模板里用 {0} {1} 占位。
  static String tp(String zh, List<Object> args) {
    var s = t(zh);
    for (var i = 0; i < args.length; i++) {
      s = s.replaceAll('{$i}', '${args[i]}');
    }
    return s;
  }

  /// 用户是否手动选过语言。没选过就跟随系统，选过就别再自作主张。
  static bool _manual = false;

  /// 当前是不是「跟随系统」
  static bool get followSystem => !_manual;

  /// 系统语言 → App 语言。只做中 / 英两档：中文（含 zh-TW / zh-HK 等）
  /// 给中文，其它一律英文。
  static AppLang systemLang() {
    // 走 WidgetsBinding 而不是 dart:ui 的原生实例：
    // ① 这是 Flutter 官方推荐的读法（每应用语言 / 多窗口都取得到）；
    // ② 测试里可以用 platformDispatcher.localeTestValue 改它。
    ui.Locale? locale;
    try {
      locale = WidgetsBinding.instance.platformDispatcher.locale;
    } catch (_) {
      try {
        locale = ui.PlatformDispatcher.instance.locale;
      } catch (_) {
        locale = null;
      }
    }
    final code = (locale?.languageCode ?? 'zh').toLowerCase();
    return code.startsWith('zh') ? AppLang.zh : AppLang.en;
  }

  static Future<void> load() async {
    // 空串 = 从没手动选过 → 跟随系统
    final v = (await SpUtils.getString(_prefKey, '')).trim().toLowerCase();
    if (v == 'zh' || v == 'en') {
      _manual = true;
      lang.value = v == 'en' ? AppLang.en : AppLang.zh;
      return;
    }
    _manual = false;
    lang.value = systemLang();
  }

  static Future<void> set(AppLang v) async {
    _manual = true;
    lang.value = v;
    await SpUtils.setString(_prefKey, v == AppLang.en ? 'en' : 'zh');
  }

  /// 切回「跟随系统」（下次启动也继续跟随）
  static Future<void> setFollowSystem() async {
    _manual = false;
    lang.value = systemLang();
    await SpUtils.setString(_prefKey, '');
  }

  /// 运行中系统语言变了（Android 每应用语言 / 系统切语言），
  /// 只在「跟随系统」模式下跟着换
  static void onSystemLocaleChanged() {
    if (_manual) return;
    final v = systemLang();
    if (v != lang.value) lang.value = v;
  }

  /// 中文 → 英文
  static const Map<String, String> _en = {
    // ===== 应用 =====
    '云阁': 'Cloudreve',
    '再按一次返回键退出云阁': 'Press back again to exit',
    '音乐播放': 'Now playing',

    // ===== 导航 / 页面标题 =====
    '存储': 'Files',
    '分类': 'Library',
    '传输': 'Transfers',
    '我的': 'Profile',
    '全部文件': 'All files',
    '我的存储': 'My storage',
    '等待任务完成': 'Waiting for task',
    '存储空间': 'Storage',
    '已用空间': 'Used',
    '总容量': 'Total',
    '剩余空间': 'Available',
    '已使用': 'used',
    '未设置昵称': 'No nickname',
    '账户管理': 'Accounts',
    '退出登录': 'Sign out',
    '删除账号': 'Delete account',
    '登录': 'Sign in',
    '请输入账号': 'Username',
    '请输入密码': 'Password',
    '用户邮箱': 'Email',
    '登录密码': 'Password',
    '搜索文件名': 'Search filename',
    '输入内容…': 'Type something…',
    '服务器地址': 'Server URL',
    '站点地址': 'Site URL',
    '登录失败': 'Sign-in failed',

    // ===== 通用操作 =====
    '取消': 'Cancel',
    '确定': 'OK',
    '保存': 'Save',
    '删除': 'Delete',
    '删除失败': 'Delete failed',
    '重命名': 'Rename',
    '新名称': 'New name',
    '分享': 'Share',
    '分享失败': 'Share failed',
    '发送': 'Send',
    '发送失败': 'Failed to send',
    '打开失败': 'Open failed',
    '打开方式': 'Open with',
    '下载': 'Download',
    '上传': 'Upload',
    '清空': 'Clear',
    '全选': 'Select all',
    '全部': 'All',
    '已完成': 'Completed',
    '失败': 'Failed',
    '成功': 'Done',
    '已取消': 'Cancelled',
    '进行中': 'In progress',
    '准备中': 'Preparing',
    '排队中': 'Queued',
    '下载中': 'Downloading',
    '上传中': 'Uploading',
    '传输中': 'Transferring',
    '做种中': 'Seeding',
    '处理中': 'Processing',
    '未知状态': 'Unknown',
    '未知错误': 'Unknown error',
    '网络错误': 'Network error',
    '请求失败': 'Request failed',
    '系统错误': 'System error',
    '文件被占用': 'File is in use',
    '已保存到本地': 'Saved locally',
    '默认': 'Default',
    '默认排序': 'Default order',
    '更多': 'More',
    '更多操作': 'More actions',
    '详情': 'Details',
    '暂停': 'Pause',
    '继续': 'Resume',
    '移动': 'Move',
    '复制': 'Copy',
    '移动成功': 'Moved',
    '复制成功': 'Copied',
    '重新开始这个任务': 'Restart this task',
    '删除本地文件': 'Delete local file',
    '取消下载': 'Cancel download',
    '创建': 'Create',
    '创建成功': 'Created',
    '创建失败': 'Failed to create',
    '同名': 'Same name',
    '选择': 'Select',
    '确定要删除吗': 'Delete it?',
    '此操作不可撤销': 'This cannot be undone',

    // ===== 文件类型 / 属性 =====
    '图片': 'Images',
    '视频': 'Videos',
    '音频': 'Audio',
    '音乐': 'Music',
    '文档': 'Documents',
    '文件': 'Files',
    '其它': 'Other',
    '文件夹': 'Folder',
    '类型': 'Type',
    '大小': 'Size',
    '创建时间': 'Created',
    '修改时间': 'Modified',
    '路径': 'Path',
    '共享状态': 'Sharing',
    '已分享': 'Shared',
    '未分享': 'Private',
    '上传者': 'Uploader',
    '存储策略': 'Storage policy',
    '排序方式': 'Sort by',
    '按名称': 'Name',
    '按大小': 'Size',
    '按修改时间': 'Modified',
    '按删除时间': 'Deleted',
    '按上传时间': 'Uploaded',
    '按分享时间': 'Shared',
    '切换为升序': 'Ascending',
    '切换为降序': 'Descending',

    // ===== 文件操作 =====
    '上传文件': 'Upload files',
    '上传文件夹': 'Upload folder',
    '新建文件夹': 'New folder',
    '新建文件': 'New file',
    '新建': 'New',
    '新建文件夹名称': 'Folder name',
    '新建文件夹失败：{0}': 'Failed to create folder: {0}',
    '文件夹已创建，请点选进入': 'Folder created — tap it to enter',
    '该文件夹下没有子文件夹': 'No subfolders here',
    '上一级': 'Up',
    '离线下载': 'Offline download',
    '压缩为 ZIP': 'Compress to ZIP',
    '解压': 'Extract',
    '重新扫描': 'Rescan',
    '清空回收站': 'Empty trash',
    '回收站': 'Trash',
    '回收站为空': 'Trash is empty',
    '还原': 'Restore',
    '恢复': 'Restore',
    '打开': 'Open',
    '预览': 'Preview',
    '详情仅支持选择单个文件': 'Details supports one file only',
    '没有可分享的文件': 'Nothing to share',
    '上传未完成': 'Upload incomplete',
    '不在分类里显示': 'Hide from Library',
    '在分类中显示回来': 'Show in Library again',
    '相册备份': 'Album backup',
    '准备云端备份目录': 'Preparing backup folder',
    '备份并删除': 'Back up & delete',
    '选此目录': 'Use this folder',
    '上传到': 'Upload to',
    '上传到此文件夹': 'Upload to this folder',
    '上传 {0} 个文件到': 'Upload {0} files to',
    '未选择上传目录': 'No folder selected',
    '缩略图大小': 'Thumbnail size',
    '搜索': 'Search',
    '搜索文件': 'Search files',
    '没有找到相关文件': 'No results',
    '暂无文件': 'No files yet',

    // ===== 分享 =====
    '我的分享': 'My shares',
    '删除分享': 'Delete share',
    '编辑分享': 'Edit share',
    '有效期': 'Expires',
    '永久': 'Never',
    '永久有效': 'No expiry',
    '1 天': '1 day',
    '7 天': '7 days',
    '30 天': '30 days',
    '下载次数': 'Downloads',
    '下载后自动过期': 'Expire after downloads',
    '达到次数后失效': 'Expire when limit reached',
    '分享链接': 'Share link',
    '复制链接': 'Copy link',
    '已复制': 'Copied',
    '提取码': 'Password',

    // ===== 设置 / 个性化 =====
    '隐私和安全': 'Privacy & security',
    '个性化': 'Personalization',
    '外观偏好': 'Appearance',
    '语言': 'Language',
    '跟随系统': 'Follow system',
    '浅色': 'Light',
    '深色': 'Dark',
    '选择界面的显示模式': 'Choose app appearance',
    '主题色': 'Accent color',
    '模糊': 'Blur',
    '不透明': 'Opacity',
    '图浓度': 'Image strength',
    '跟随背景': 'Follow background',
    '字号': 'Font size',
    '行距': 'Line height',
    '背景图': 'Background image',
    '自定义图片': 'Custom image',
    '顶栏': 'Top bar',
    '底栏': 'Bottom bar',
    '主背景': 'Background',
    '读取失败': 'Failed to load',

    // ===== 配色预设名 =====
    '纯白': 'Pure white',
    '纯黑': 'Pure black',
    '雾白': 'Mist',
    '奶白': 'Cream',
    '石墨': 'Graphite',
    '石墨蓝': 'Slate',
    '深海': 'Deep sea',
    '松林': 'Pine',
    '咖啡': 'Coffee',
    '深夜': 'Midnight',
    '暗紫': 'Dark purple',
    '浅蓝': 'Light blue',
    '浅绿': 'Light green',
    '浅粉': 'Light pink',
    '浅紫': 'Light purple',
    '浅灰': 'Light gray',
    '深灰': 'Dark gray',
    '深蓝': 'Dark blue',
    '深绿': 'Dark green',
    '海青': 'Teal',
    '翠绿': 'Emerald',
    '紫罗兰': 'Violet',
    '樱花粉': 'Cherry',
    '琥珀': 'Amber',
    '珊瑚红': 'Coral',

    // ===== 相册 =====
    '最近': 'Recent',
    '全部照片': 'All photos',
    '今天': 'Today',
    '昨天': 'Yesterday',
    '本月': 'This month',
    '更早': 'Earlier',
    '选择照片': 'Select photos',
    '已选择': 'selected',

    // ===== PDF =====
    'PDF 打不开': "Can't open this PDF",
    '正在打开 PDF…': 'Opening PDF…',
    '正在下载 PDF… {0}%': 'Downloading PDF… {0}%',
    '这个 PDF 没有可显示的页面': 'This PDF has no displayable pages',
    '跳到指定页': 'Go to page',
    '跳转': 'Go',
    '重试': 'Retry',

    // ===== 提示句 =====
    '这张图读不出来，换一张试试': "Can't load this image, try another",
    '网络好像不太顺畅': 'Network seems unstable',
    '没有更多了': 'No more items',
    '加载中': 'Loading',
    '加载失败': 'Failed to load',
    '刷新成功': 'Refreshed',
    '操作成功': 'Done',
    '操作失败': 'Failed',
    '请稍后再试': 'Please try again later',
    '需要权限': 'Permission needed',
    '去授权': 'Grant',
    '去设置': 'Open settings',
  };
}
