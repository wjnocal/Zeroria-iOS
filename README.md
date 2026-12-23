<p align="center">
  <img src="NovelReader/Assets.xcassets/AppIcon.appiconset/Ria.png" alt="Zeroria 应用图标" width="88">
</p>
<h1 align="center">Zeroria · iOS</h1>
<p align="center">在 iPhone 上读 TXT 和 EPUB，换一台设备也能接着读。</p>
<p align="center">
  <a href="#快速开始">快速开始</a> · <a href="#编译与安装">编译与安装</a> · <a href="#跨端同步与备份">同步与备份</a> · <a href="README.en.md">English</a>
</p>

Zeroria 是用 Swift 和 SwiftUI 编写的原生 iPhone 阅读器。导入本地书籍就能离线阅读，不必注册账号。想找下一本书时，可以浏览起点和番茄的公开榜单，再带着书名去「发现」选书源。

<p align="center">
  <img src="Docs/Preview/shelf.png" width="30%" alt="书架与内置试读作品">
  <img src="Docs/Preview/reading.png" width="30%" alt="用浅色纸张阅读赤壁赋">
  <img src="Docs/Preview/typesetting.png" width="30%" alt="在正文中调整翻页方式与字号">
</p>

## 快速开始

- **读第一本书**　点「书架」右上角的 ＋，从「文件」批量导入 TXT、EPUB、CBZ 或 ZIP 图片书。也可以直接打开内置的《赤壁赋》，试试翻页和批注。
- **读漫画**　图片为主的 EPUB 和 CBZ / ZIP 图片书可左右滑动翻页、双指缩放，也可以通过目录或滑块跳页。书籍详情支持导出漫画原文件。
- **调整 TXT 目录**　长按本地 TXT 的封面，进入书籍详情，选择「分章关键词」。确认新章数后按原文位置调整进度、书签和笔记。
- **调到舒服的位置**　轻点正文中央，进入「排版」。可选平滑翻页、仿真卷页或连续滚动。滚动时能直接跨章，换字号、行距和页边距后会重新排版。
- **留住喜欢的句子**　长按选中文字添加划线、笔记或评论。长按书封进入「书籍详情与导出」，可导出 TXT、EPUB，或把笔记与评论保存为 Markdown。
- **回顾阅读**　「足迹」按日、周、月展示阅读时间。「我的」里可以调整每日目标、裁剪头像和更换书架背景。

## 广场与在线搜书

| 入口 | 可以做什么 |
| --- | --- |
| 起点中文网 | 切换男频、女频，浏览人气新书和月票总榜。「全部榜单」提供更多榜单及可用的分类、周期筛选。 |
| 番茄小说 | 浏览男女频精选，按分类切换阅读榜和新书榜。显示公开首屏，更多排名请打开原榜。 |
| 发现 | 输入书名、作者或支持的作品链接。同名结果合并展示，点进去再选书源。 |

**番茄下载**　在广场打开作品，点「番茄下载」预览可下载、锁定或试读、跳过的页面数量。也可选择「在线搜这本书」比较其他书源。在「发现」可选「只搜番茄」，也支持打开番茄作品链接或书籍 ID。

默认读取公开章节。在「我的」或作品详情进入番茄官网，完成登录后点「完成」，即可用当前账号的网页权限读取目录和章节。登录凭据保存在本机网页存储中。切回公开章节会停用下载授权，退出账号请在官网操作。

下载可暂停、续传，首章就绪后即可开始阅读。iOS 会决定后台任务的运行时间；如果任务中断，请重新打开应用查看下载进度。第三方页面可能变化或暂时不可用，请仅访问、下载和导出你有权使用的内容。

## 跨端同步与备份

1. 首次同步前，在每台设备上分别导出备份。iOS 入口为「我的 → 导出 JSON 备份」。
2. 在「我的 → WebDAV 同步」填写 HTTPS 服务地址、用户名和应用专用密码。各端使用同一账号和目录。
3. 测试连接并保存，再点「立即双向同步」。确认书架与进度后，可按需开启前台自动同步。

为兼容 [Android 版](https://github.com/wjnocal/Zeroria-Android) 和鸿蒙版，云端仍使用 `NovelReaderSync/manifest.json`。工程和部分内部目录也保留了旧名 `NovelReader`。无需手动改名或移动文件。

> [!IMPORTANT]
> 双向同步会传播删除操作。手动恢复 JSON 会替换本机书架，不是合并。JSON 不含 WebDAV 账号和密码，但包含书籍、阅读记录等个人数据，请勿公开上传。

## 编译与安装

面向 iPhone，最低支持 **iOS 17**。建议使用 Xcode 26 或更新版本，工程使用系统框架，不需要单独安装第三方依赖。

1. 打开 [NovelReader.xcodeproj](NovelReader.xcodeproj)，选择 `NovelReader` Scheme。
2. **模拟器**：选择已安装的 iPhone 模拟器，按 ⌘R 运行，无需填写开发团队。
3. **真机**：在 Target → Signing & Capabilities 中启用自动签名，选择自己的 Team，并使用你有权签名的 Bundle Identifier。更换标识会创建一个独立安装，不会自动继承旧书架。若改了标识，请同步调整 [Info.plist](NovelReader/Info.plist) 和 [OnlineDownloadManager.swift](NovelReader/Store/OnlineDownloadManager.swift) 中的后台任务标识，保持两处一致。

「我的」提供手动检查更新和默认开启的每日检查。检查会访问本仓库的 GitHub Releases，新版本提示可打开发布页或忽略该版本。

仓库提供源码，不包含个人签名证书或描述文件。未签名的 IPA 不能直接安装到普通 iPhone 上；建议优先从 Xcode 编译并签名运行。

## 测试

在 Xcode 中按 ⌘U，或在仓库根目录运行以下命令。请将设备名替换为本机已安装的模拟器名称。

```sh
xcodebuild -project NovelReader.xcodeproj -scheme NovelReader \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest' \
  -parallel-testing-enabled NO -only-testing:ReaderTests test
```

[单元与集成测试](ReaderTests)覆盖导入、分页、跨章、断点续传、备份和同步。WebDAV 测试使用模拟响应。[界面测试](ReaderUITests)覆盖阅读与广场交互。联网用例默认跳过；要验证公开网站，请在测试环境变量中设置 `READER_LIVE_TEST=1`。

## 数据与素材

WebDAV 密码保存在本机钥匙串。使用搜书、榜单、在线封面匹配或下载时，应用会向相应第三方站点发送请求；部分书源使用 HTTP。同步会把书籍和阅读数据传到你指定的 WebDAV 服务器。

Zeroria 是个人练习项目，并非起点或番茄的官方客户端。提交问题时，请先遮盖账号、服务器地址和个人阅读记录。

应用图标、山水背景和默认书封插画使用 OpenAI 图像生成工具制作。详见[素材清单](Docs/Artwork.md)。
