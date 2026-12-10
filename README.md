<div align="center">

# ☁️ Cloudreve for Android APP

**Cloudreve 的 Android 客户端 · 改良版**

[![license](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![platform](https://img.shields.io/badge/platform-Android-green.svg)]()

</div>

这是一个 **Cloudreve 自建网盘**的 Android 手机客户端，用 Flutter 写。连上你自己的站点，就能在手机上浏览、预览、上传下载和分享文件。

本项目基于 [Miriy-been/cloud-pavilion](https://github.com/Miriy-been/cloud-pavilion)（MIT）二次开发。原作者做的功能框架是完整的，但各种操作细节非常的不方便且反人类，很多功能没有而且充满BUG。此版本进行深入改造，致力于把这个APP做成一个和手机媒体进行深度互动的APP。（你的手机里什么都不用留下了，全部上传云端吧）

## 下载

APK 放在 [Releases](https://github.com/x2966627080-lang/cloudreve-For-Android-APP/releases)：

- 最新版：[v1.5.40](https://github.com/x2966627080-lang/cloudreve-For-Android-APP/releases/tag/v1.5.40)（约 38MB，支持 armeabi-v7a / arm64-v8a，Android 7.0 以上）
- 从 v1.5.21 及更早版本升级，需要**先卸载再装**（签名换过）；v1.5.22 之后可以直接覆盖升级

## 主要特点

- **相册直连手机本地**：按日期分组的本机相册，2~6 列可调，点开有放大动画，按住一划就能多选，一批照片能直接上传到指定目录。
- **上传目标随手建**：选云端目录时可以直接「新建」文件夹，建完自动进去，上传 / 移动 / 复制 / 解压都用得上。
- **删照片有退路**：照片和小视频删除时先把文件传到云端的 `/相册备份`，再进回收站，确认备份好了才删手机里的原文件——不会一点就没了。
- **大视频不占云盘**：超过 10 MB 的视频不上传云端，走「三次确认 + 本地永久删除」，省流量也免得云盘里堆一份再也不看的大文件。
- **图片直接发给别人**：预览图片时底部有「发送」，把原图经系统分享面板交给微信 / QQ / 网盘等 App，收到的是原图不是截图。
- **看图看视频更顺**：双指缩放、左右滑动切换、双击放大；视频全屏播放，退出自动恢复竖屏。
- **传输任务好管**：可切换升序降序，能一键全部暂停，长按可多选批量分享、停止或删除。
- **界面能按喜好调**：主背景、顶栏、底栏、主题色各自独立设置，支持自定义颜色、背景图、模糊和遮罩。
- **分类不再塞满杂图**：不想出现在「图片 / 视频」里的文件或文件夹，长按设成隐藏就行，存储页照旧能看到。
- **操作更连贯**：五个模块只能点击切换（避免误滑）；返回是逐级回退，到根目录再按两次才退出 App。
- **中英双语**：用户页可切到 English，主要界面文案与配色名称都跟着换。
- **细节上的修修补补**：修好了预览偶发空白、上传出现 0 字节、切页面背景闪一下这类小毛病，图片缓存上限 5GB，满了自动清旧的。

## 截图

<p align="center">
  <img src="images/01-storage.jpg" width="23%" />
  <img src="images/02-files.jpg" width="23%" />
  <img src="images/03-album.jpg" width="23%" />
  <img src="images/06-transfer.jpg" width="23%" />
</p>
<p align="center">
  <img src="images/07-preview.jpg" width="23%" />
  <img src="images/08-player.jpg" width="23%" />
  <img src="images/04-personalization.jpg" width="23%" />
  <img src="images/05-account.jpg" width="23%" />
</p>

## 自己编译

需要 Flutter 3.44.9、JDK 17、Android SDK 36。

```bash
flutter pub get
flutter build apk --release --target-platform android-arm,android-arm64
```

产物在 `build/app/outputs/flutter-apk/`，约 38MB。

## 已知限制

- 登录暂不支持两步验证（2FA）。
- 分类里的「隐藏」只对手机端生效，不动服务器上的文件。

## 说明

- 本项目与 Cloudreve 官方无关，是第三方客户端。
- 原项目版权归 Miriy-been 所有，本项目在此基础上修改，遵循 [MIT](LICENSE)。

感谢 [Cloudreve](https://github.com/cloudreve/Cloudreve) 和 [原项目](https://github.com/Miriy-been/cloud-pavilion)。
