# 泡泡漫画

## 产品亮点

- **打开就能读**：可配置多个在线内容源，也支持导入本地 ZIP / CBZ 漫画。
- **阅读连贯**：纵向连续阅读、章节切换、续读进度和图片缓存配合使用。
- **找书方便**：发现、分类、搜索与来源榜单提供不同的找书入口；收藏和阅读记录集中在书架。
- **界面可调**：黑绿与白绿主题，以及阅读方向、页间距、背景和亮度等偏好。
- **数据留在本机**：收藏、进度、偏好和来源配置存入 SQLite，无需注册账号。

泡泡漫画是用 Flutter 开发的 Android 与 iOS 漫画阅读器。当前代码版本为 **1.08**。应用支持在线内容源配置、搜索、分类、来源榜单、书架、连续阅读和本地 ZIP / CBZ 导入；收藏、阅读进度、偏好和内容源设置保存在设备的 SQLite 数据库中，不需要账号。
本仓库公开应用源码、自制界面素材与合成测试夹具。**源码树不包含漫画作品、封面或页图、第三方站点响应快照、用户数据库、APK 或签名密钥。** 历史安装包见 GitHub Releases，均为 Debug 证书签名的预览包。代码能构建，不代表每个第三方来源在所有地区、网络和时间都能访问，也不代表作品获得了再分发许可。

## 界面预览

以下为 Android 1.08 的界面截图。第三方作品封面和漫画画面已做马赛克处理；截图展示的是应用布局与功能入口。

| 发现 | 分类 | 排行 |
| --- | --- | --- |
| <img src="docs/screenshots/discovery.jpg" alt="发现首页" width="220"> | <img src="docs/screenshots/category.jpg" alt="分类与题材筛选" width="220"> | <img src="docs/screenshots/ranking.jpg" alt="来源排行榜" width="220"> |
| 书架 | 收藏 | 我的 |
| <img src="docs/screenshots/shelf.jpg" alt="书架继续阅读" width="220"> | <img src="docs/screenshots/favorites.jpg" alt="书架收藏" width="220"> | <img src="docs/screenshots/mine.jpg" alt="我的" width="220"> |
| 搜索 | 漫画详情 | 阅读器 |
| <img src="docs/screenshots/search.jpg" alt="搜索" width="220"> | <img src="docs/screenshots/detail.jpg" alt="漫画详情与章节目录" width="220"> | <img src="docs/screenshots/reader.jpg" alt="阅读器" width="220"> |
| 章节选择 | 内容源管理 | 阅读设置 |
| <img src="docs/screenshots/chapters.jpg" alt="阅读器章节选择" width="220"> | <img src="docs/screenshots/sources.jpg" alt="内容源管理" width="220"> | <img src="docs/screenshots/settings.jpg" alt="阅读与显示设置" width="220"> |

## 构建与运行

1. 安装 Flutter SDK、Android SDK、JDK 17，并用 `flutter doctor` 检查环境。
2. 在 `mobile` 目录运行：

   ```sh
   flutter pub get
   flutter analyze
   flutter test
   flutter run
   ```

3. 本地生成 Android 包：`flutter build apk --release`。当前 Android 工程的 release 构建沿用 **Debug 签名**，仅用于本机预览；正式分发前需配置自己的签名、检查应用 ID 和发布条件。

iOS 工程及签名安装步骤见 [IOS.md](IOS.md)。未签名 IPA 不能直接在普通 iPhone 上安装。

Flutter 工程入口为 `mobile/lib/main.dart`。首次运行后可在“我的 → 内容源管理”查看或配置来源；不同来源的接口、访问条件及可用性各不相同。本地漫画可通过 ZIP / CBZ 导入。阅读缓存与 SQLite 数据保存在设备本机。

## 项目结构

| 路径 | 用途 |
| --- | --- |
| `mobile/lib/` | 界面、阅读器、数据层与来源适配器 |
| `mobile/assets/` | 本项目自制 Logo 与吉祥物 |
| `mobile/test/` | Flutter 单元和组件测试 |
| `test/fixtures/` | 合成升级测试夹具及生成脚本 |
| `design/` | 自制吉祥物测试素材 |

## 内容与贡献

第三方服务可能返回受著作权保护的内容。请先阅读 [免责声明](DISCLAIMER.md) 和 [素材与来源说明](NOTICE.md)。提交代码时不要附带漫画图片、抓取结果、登录凭据、用户缓存或站点密钥。问题报告请提供脱敏日志、应用版本和复现步骤。

代码采用 [MIT 许可证](LICENSE)；品牌素材及第三方内容不在代码许可范围内。变更记录见 [CHANGELOG.md](CHANGELOG.md)。

**如果APP内的资源侵犯了你的权力，可以联系我进行删除或修改！**
**意见处理群聊：1054641170**
**联系QQ：1836548713**
