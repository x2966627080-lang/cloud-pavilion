<div align="center">

# ☁️ 云阁 CloudPavilion

**Cloudreve 的 Android 客户端 · 在原版基础上大规模重构的「改良版」**

[![license](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![platform](https://img.shields.io/badge/platform-Android-green.svg)]()
[![flutter](https://img.shields.io/badge/Flutter-3.44.9-02569B.svg)]()

</div>

> **关于这个项目**
>
> 本项目是基于 [Miriy-been/cloud-pavilion](https://github.com/Miriy-been/cloud-pavilion)（MIT 协议）的**二次开发版**。
> 原作者的出发点是对的——自建 Cloudreve 网盘配一个原生手机客户端，这个需求真实存在；
> 但原版的交互基本没照着「人在手机上怎么用」来设计：多选要长按再钻进菜单、返回键乱跳、
> 相册和网盘各自为政、几乎没有个性化、图片预览时不时给个空文件……真机上手很别扭。
> 所以这个分支保留了原有功能，**把交互骨架重做了一遍**，目标是「手机上顺手的网盘客户端」，
> 而不是「把网页版塞进手机屏幕」。
>
> 原作者版权与 MIT 许可完整保留，见 [LICENSE](LICENSE)。

---

## 它是什么

云阁是 **Cloudreve V4 自建网盘**（架在自己 NAS / 小主机上那套）的第三方 Android 客户端，Flutter 构建。

- 兼容标准认证头与自定义认证头的 Cloudreve 站点
- 多站点 / 多账号自由切换
- 文件浏览、在线预览、播放、上传下载、分享、回收站，全部走 Cloudreve 官方 API
- 与服务端解耦：你连自己的站点，数据只在你的服务器和手机之间

## 截图

<p align="center">
  <img src="images/01-storage.jpg" width="24%" alt="存储页" />
  <img src="images/02-files.jpg" width="24%" alt="目录浏览" />
  <img src="images/03-album.jpg" width="24%" alt="本机相册" />
  <img src="images/04-personalization.jpg" width="24%" alt="个性化" />
</p>
<p align="center">
  <img src="images/05-account.jpg" width="24%" alt="我的" />
</p>

## 相对原版改了哪些东西

> 下面每一条都是在真机上用出来的问题，不是「为了不一样而不一样」。

### 一、交互骨架：先把「能正常用」补上

| 原版 | 这个版本 |
|---|---|
| 底部导航能左右滑，滑到一半和列表手势打架 | **五个 Tab 只能点，禁止横滑**（存储 / 分类 / 传输 / 相册 / 用户） |
| 返回混乱，子目录一退直接掉回根目录 | **逐级返回**：子文件夹 → 上一级 → … → 根目录，根目录连按两次才退出 App |
| 多选要点进「更多」再翻功能 | 底部常驻操作条：**下载 / 移动 / 分享 / 删除 / 更多** |
| 从设置页返回被甩到存储根目录 | 从哪进回哪，不再乱跳 |
| 多选时侧滑返回直接退出模块 | 多选状态下先**退出多选**，再退模块 |

### 二、相册：真正连上手机本地

原版只有云端，手机照片要「先传上去才能看」。现在：

- **本机相册页**（photo_manager）：近 30 天按天分组、更早按月分组，缩略图 **2~6 列可调**
- 缩略图 ↔ 大图 **Hero 动画**，点哪张放哪张
- **多选走手势竞技场**：按住直接划过去就选中，反向划回来就取消；点右上角小圆圈精确勾选，点主体是放大
- 多选操作条：**分享 / 打开方式 / 删除 / 上传**
- **删除是安全的**：先把文件传到云端 `/相册备份` → 走 Cloudreve 回收站软删 → 确认备份成功才删本地，全程静默无二次确认

### 三、本机看图层

- 双指缩放（放大时锁住左右翻页）、左右滑切换、双击 1x / 2.5x
- 视频本地播放，全屏横屏 + 沉浸式，退出固定竖屏
- 先出 1000px 缩略图、再由 `frameBuilder` 换原图（2200px 限幅）：**不黑屏，也不会「放大完闪一下变小」**

### 四、传输页：能管得动

- **排序**（升序 / 降序，记住设置）
- **一键停止全部**（暂停并保留断点，之后可续传）
- **长按进入多选**，批量 **分享 / 停止 / 删除**
- 整行点击弹操作：打开方式 / 分享到其它 App / 删除本地文件 / 仅移除记录
- 上传并发可调（**1~100**），配合 Cloudreve 服务端「最大并行传输数」

### 五、个性化：不是换个主题色就完事

- **主背景 / 顶栏 / 底栏 / 主题色 各自独立配置**：颜色（预设 + RGB 自定义，渐变轨 + 明度/灰度条）、底色不透明度、背景图、图片浓度、模糊、遮罩
- 背景图经 `SkinImage` **预渲染**（模糊烘进位图）+ `RawImage` 同步绘制：滑动不卡、切页不闪
- 修掉「开图背景闪一下」「进设置页画面错位」这类转场瑕疵：全局转场改纯位移，推入页自带背景层

### 六、分类：可以「藏起来」

- 分类页（图片 / 视频 / 音乐 / 文档）支持**把指定文件或整个文件夹从分类里隐藏**——存储页长按 → 更多 → 不在分类里显示
- 隐藏文件夹时其下全部内容一起隐藏；清单存在本地，可随时「清空隐藏清单」恢复
- 存储页不受影响，东西还在，只是不再塞满分类列表

### 七、稳定性与性能（都是踩出来的）

- **修「预览报 NetworkImage is an empty file」**：Cloudreve 直链签名绑定取链时的文件实体，同名文件重传后旧链接会返回 200 + 0 字节。改为预览页不缓存直链 + 失败自动换链重试
- **修「上传 0 字节」**：上传前校验源文件存在且非空；分享/中转文件挪到 `files/share_inbox`，不再被提前清理
- **图片缓存自己管**：5GB 上限，顶到 5GB 按写入时间删到 4GB，滚动淘汰而不是「一次清光」
- **统一 release 签名**：以前换机器出包签名不一致只能卸载重装，现在 keystore 固定
- 音频纯流式播放 + 封面缓存；深色 / 浅色主题；多账号 token 自动续期；指纹登录

## 构建

环境（已验证组合）：**Flutter 3.44.9 / Dart 3.12.2、JDK 17、AGP 8.9.1、Gradle 8.11.1、compileSdk 36、NDK 28.2**

```bash
flutter pub get
flutter build apk --release --target-platform android-arm,android-arm64
```

产物在 `build/app/outputs/flutter-apk/app-release.apk`（约 38MB，已裁掉 x86 架构）。

> 想让构建产物用你自己的签名，把 `key.properties` 与 `keys/*.jks` 放进 `android/`（这两个不进仓库）。

## 项目结构

```
lib/
  api/           Cloudreve V4 API 封装（文件/分享/用户/认证/安全）
  config/        设计令牌、背景与皮肤、路由与转场
  model/         文件、任务、用户模型
  page/          各页面：存储 / 分类 / 传输 / 相册 / 用户 / 预览
  util/          下载上传管理、缓存、权限、工具
android/         原生通道：文件分享/打开、MediaStore、前台服务、FileProvider
```

## 已知限制

- 不支持两步验证（2FA）登录
- 在线预览的文档类型有限（PDF / 文本 / 图片 / 音视频为主）
- 分类页的「隐藏」只作用于本地客户端，不影响服务端数据

## 免责声明

- 本项目是 Cloudreve 的第三方客户端，与 Cloudreve 官方无任何关联。
- 本项目基于 Miriy-been/cloud-pavilion 二次开发，原作者版权归其所有；仅供学习与个人自用。
- 使用本项目连接任何站点产生的数据与后果由使用者自行承担，请遵守所连接站点的服务条款与当地法律法规。

## 开源协议

[MIT](LICENSE) —— 原版权行 `Copyright (c) 2026 Miriy-been` 保留，本项目修改部分版权归本仓库作者。

## 致谢

- [Cloudreve](https://github.com/cloudreve/Cloudreve) —— 服务端与 API
- [Miriy-been/cloud-pavilion](https://github.com/Miriy-been/cloud-pavilion) —— 原始 Android 客户端（MIT）
- [Flutter](https://flutter.dev) 及所有依赖包作者
