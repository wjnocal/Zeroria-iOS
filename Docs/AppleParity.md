# Apple 端功能与验收说明

本测试分支以 [Android 4.250](https://github.com/wjnocal/Zeroria-Android/tree/v4.250) 为参照。iPhone、iPad 和 Mac Catalyst 共用一份工程。默认版本号保留 3.406。本文记录源码测试的范围，安装包与发布另行处理。

尚未解决的性能回退、设备补测和发布条件见[后续修复与验证清单](AppleFollowUp.md)。

## 逐轮检查

| 轮次 | 读者可以做什么 | 关键检查与复现入口 |
| --- | --- | --- |
| 1 · 升级 | 在同一设备接着读，保留旧版书库、书签、笔记和暂停任务 | 从 iOS `ce0c8dc` 和 Mac `0f72be7` 分别生成旧库。用独立标识覆盖安装，核对原件、封面、章节、批注及任务摘要。见 [UpgradeTests](../ReaderTests/UpgradeTests.swift) 和 [AppleParityTests](../ReaderTests/AppleParityTests.swift)。 |
| 2 · 书架与阅读 | 分开管理小说、漫画，分组、多选、置顶、改封面、重分章、替换原件、导出与恢复 | [BookParityTests](../ReaderTests/BookParityTests.swift) 核对编码、双栏选字、连续空行、重复标题、增订前言、插图、原件及磁盘写入失败。[ReaderTests](../ReaderTests/ReaderTests.swift) 核对头像、足迹、跨章滚动和书签定位。 |
| 3 · 搜书与下载 | 在广场选书、聚合搜索、预览目录、试读、保存最近 12 条、按权限下载或续传 | [OnlineParityTests](../ReaderTests/OnlineParityTests.swift) 用乱序响应检查取消旧查询、分组顺序、缓存隔离、正文处理和坏断点。[IntegrationTests](../ReaderTests/IntegrationTests.swift) 检查目录变化、番茄旧书和封面回填。 |
| 4 · 小说书源 | 查看 32 个内置来源，分别检测、更新和回退。番茄走专用适配器 | [RuleTests](../ReaderTests/RuleTests.swift) 重放历史签名批次，核对单源 API、超时、节流、错签、回退和写入故障。[HealthProbe](../ReaderTests/HealthProbe.swift) 只访问首页并检查启用偏好。探测完成不代表所有站点都可访问。 |
| 5 · 漫画 | 在线试读和收藏，按来源权限离线、修复缺页、追更。可导入和订阅多作品来源 | [ComicRuleTests](../ReaderTests/ComicRuleTests.swift) 核对 JSON、HTML、签名包及权限扩张。[MangaIntegrationTests](../ReaderTests/MangaIntegrationTests.swift) 核对离线恢复、私库、目录变更和排除过期结果。5000 页、单图 40 MiB 和合计 2 GiB 包含限额计算测试。 |
| 6 · 云端书架 | 在设备间分配书籍，单次取副本或分项持续同步。可预览旧书、处理冲突、暂停或恢复 | [CloudSessionTests](../ReaderTests/CloudSessionTests.swift) 重放 100 本书、4 台逻辑设备、重复及乱序事件，验证不同设备的正文、进度、笔记、删除与恢复。[CloudHubTests](../ReaderTests/CloudHubTests.swift) 检查切换账号时的未完成任务。 |
| 7 · 布局与教程 | 按窗口宽度切换栏数。缩窗、旋转后保留输入和来源选择。按新旧用户显示教程 | [ReaderUITests](../ReaderUITests/ReaderUITests.swift) 覆盖快速切架、引导、回复、取消翻页、双栏摘录和旋转。[窗口测试](../ReaderTests/ResizableWindowTests.swift) 使用真实窗口和独立内容区验证最小尺寸、输入焦点及列表可见项。 |
| 8 · 交付 | 更新提示按设备平台选择有可用附件的正式版本 | [IntegrationTests](../ReaderTests/IntegrationTests.swift) 同时提供草稿、预发布、错误平台、传输未完成、源码与有效附件。分开记录离线、联网、构建和性能结果。 |

## 多窗口与外部文件

同一台设备上的窗口共用本机书库。每个窗口单独保存栏目、搜索输入、小说或漫画选择以及分类。新窗口从最近一次选择开始。通过系统打开文稿时，只有接收文稿的窗口切到对应书架。取消、重复导入或导入失败都不会把其他窗口切走。删除应用内副本不会修改原件。

[窗口路由测试](../ReaderTests/WindowRoutingTests.swift) 会在独立的 Mac 预览进程中打开第二个窗口，关闭后再开一次。全局同步和查更随应用整体的前后台状态调度。一次更新提示只被一个窗口接收。SwiftUI 的多窗口配置见 [Apple WindowGroup 说明](https://developer.apple.com/documentation/swiftui/windowgroup)。

## 电子书互读

从 [BookParityTests](../ReaderTests/BookParityTests.swift) 导出三个 EPUB 附件，分别检查缺少可选元数据、GIF 封面及含同名章节的图文书。运行 [W3C EPUBCheck](https://www.w3.org/publishing/epubcheck/) 5.4.0 时，三个样本均通过，错误和警告均为零。

另用 [epub.js](https://github.com/futurepress/epub.js) 0.3.93 与 JSZip 3.10.2 在独立的非持久 WebKit 视图中离线打开图文书，依次选择两个同名目录项。核对标题、顺序、封面、插图像素和图前图后文字。测试禁用远端资源，未访问系统图书库。验证工具只用于本地复核，应用无此依赖。

## 私有漫画库互读

使用独立的 [Komga 1.30.3](https://github.com/gotson/komga/releases/tag/1.30.3) 和 [Kavita 0.9.2](https://github.com/Kareadita/Kavita/releases/tag/v0.9.2) 进程，逐个绑定到本机回环地址。两个空库使用各自的临时账号，导入两部合成作品，每部两卷，每卷三页。没有借用个人服务器。

- Komga 的全文搜索返回一部匹配作品。按卷号顺序取出四卷，分别请求下载权限、读取三页图片、主动写入第二页并重新查询。四次读回均为第二页，应用中的索引是 1。服务端对单字节范围请求返回 200 和完整文件，客户端只检查响应头就停止接收。未获授权时不可离线。
- Kavita 的 [OPDS 目录](https://wiki.kavitareader.com/guides/features/opds/) 依次返回 7 个入口、一个书库、两部作品、四个可读分卷。每卷用第 0 至 2 页地址获取三张内容不同的 PNG。实际响应在链接上单独声明了 `p5:count`。解析器原先漏掉这些卷，现按 [XML 命名空间作用域](https://www.w3.org/TR/xml-names/#scoping) 识别页数，同时保留无前缀格式。回归用例另测同名前缀被临时改绑的情况。
- 服务端实测使用本机临时 HTTP 服务。应用层只接受 HTTPS 私库地址，在三个测试目标中通过传输层注入 39 份已脱敏响应，复核目录、24 页图片、卷序、反序列化后的分页、进度和请求头隔离。没有修改应用的 TLS 规则。该项不覆盖用户反向代理、证书或账号策略。

[私库集成测试](../ReaderTests/MangaIntegrationTests.swift) 使用合成样本复现命名空间、跨站跳转、主动发送进度、离线中断与修复。临时实例、响应和测试凭据不随工程分发。

## 同步和隐私边界

- 从两个书架的「⋯」进入云端书架。打开预览不启用同步。首次启用 v2 从空选择开始，停止向旧版写入。仅使用旧版的客户端仍读取原清单。
- 书单控制设备实际下载和应用的范围。同一 WebDAV 账号仍能读取目录与记录。需要隔离不同用户时请使用各自的账号。
- 小说及本地漫画正文、进度、书签和批注可分项选择。公开漫画仅同步支持的收藏、目录及进度。图片、离线缓存、Komga 与 Kavita 私库、站点登录和服务令牌保留在本机。
- v2 对象先行，事件后发。条件创建遇到冲突时核对已有字节。正文受损、格式不支持或修改发生在同步途中，都必须保留本机可用副本。回收站超过 30 天不再提供恢复入口，不代表服务端已物理清除。
- 原件、封面、章节和小型元数据分开保存。JSON 备份覆盖本地阅读库，不包括独立的在线漫画收藏库、离线图、下载任务、账号凭据和来源配置。恢复时原有 WebDAV 连接仍在。重要原件需单独保存。

## 使用隔离环境复测

测试项目和正式项目共用源码。在 Xcode 选择安装过的模拟器或 Mac Catalyst 目标，使用独立的 `PARITY_SUFFIX` 和构建目录。测试数据只用合成样书和临时服务。Mac 的钥匙串需要合适的本机签名，证书和团队信息不随仓库分发。

```sh
DEST='platform=iOS Simulator,name=iPhone 17,OS=latest'
DD="$PWD/build/verification"
xcodebuild -project NovelReader.xcodeproj -scheme NovelReader -configuration Debug \
  -destination "$DEST" -derivedDataPath "$DD" -parallel-testing-enabled NO \
  PARITY_SUFFIX=.appleparity build-for-testing
```

将 `DEST` 改成已安装的 iPad，或改为 `platform=macOS,variant=Mac Catalyst`。每个平台用单独的 `DD`。运行 `ReaderTests` 检查模型、窗口与集成，iPhone、iPad 另跑 `ReaderUITests`。默认跳过需要外部服务或生成样本的用例。联网专测只在测试方案环境中设置 `READER_LIVE_TEST=1`。请勿把个人登录信息加入测试环境或日志。

### Android 与 Apple 往返

使用 [Zeroria-Sources](https://github.com/wjnocal/Zeroria-Sources/tree/4992c04) 完整历史、Android 4.250 源码、Android SDK 的 sources 目录及 JDK 21。以下变量分别指向对应的本地只读目录。`TEMPLATE` 是上一步生成的 `NovelReader_*.xctestrun` 文件。每次选择新的输出目录，避免沿用旧样本。

```sh
python3 -B Tools/CloudInterop.py --android "$ANDROID_PROJECT" --sdk "$SDK_SOURCES" \
  --output "$DD/Android.json"
python3 -B Tools/ParityVectors.py "$SOURCES" "$TEMPLATE" --cloud "$DD/Android.json"
xcodebuild test-without-building -xctestrun "$(dirname "$TEMPLATE")/vectors.xctestrun" \
  -destination "$DEST" -parallel-testing-enabled NO -resultBundlePath "$DD/roundtrip.xcresult" \
  -only-testing:ReaderTests/CloudSessionTests/testHundredBooksFourDevicesAndReverse \
  -only-testing:ReaderTests/CloudLedgerTests/testOneHundredAndPerDevicePrivacy \
  -only-testing:ReaderTests/RuleTests/testOfficialHistoryAndProfileVectors \
  -only-testing:ReaderTests/RuleTests/testAtomicPartialInstallRestartRollbackAndOutOfSpace \
  -only-testing:ReaderTests/ComicRuleTests
xcrun xcresulttool export attachments --path "$DD/roundtrip.xcresult" --output-path "$DD/results"
```

在导出的 `manifest.json` 中找到名为 `Cloud-Apple-to-Android` 的附件，将对应的 JSON 文件路径作为 `APPLE_EVENTS`。再运行 Android 的实际合并器核对返回结果。

```sh
python3 -B Tools/CloudInterop.py --android "$ANDROID_PROJECT" --sdk "$SDK_SOURCES" \
  --verify "$APPLE_EVENTS" --offset 43
```

预期 Android 导出 104 个事件、100 本书并选中 3 本。协议基础向量用 448 字节 ZIP 验证第 0 章显示偏移 29、正文偏移 24。续读后 Android 回读 100 本，目标显示偏移为 43。一次性取副本的设备保持原进度。其他 97 本不取正文。

签名样本只存在于本地测试记录。真实站点的响应重放需要额外的本地采集，独立记录，不将第三方响应、漫画源文件、设备日志和录像提交到仓库。
## 对照版本和平台能力

| 检查点 | 本分支提交 | 验收依据 |
| --- | --- | --- |
| 旧库与工程 | `de468fc` | 从两份 3.406 源码分别写出测试书库，三个目标覆盖安装后读取，第二次打开再次比对队列和文件摘要。原库损坏时拒绝回写空索引。 |
| 导入、排版和备份 | `28a4d09`、`f667a84`、`eed0001` | 双栏文字的选择位置使用 UTF-16 偏移。换版后先尝试原句及上下文。重建 EPUB 另做独立校验。 |
| 搜书、试读和下载 | `f35e1c7` | 公开榜单及首章单独联网测试。乱序、断点、切换来源和授权过期用可复现响应验证。 |
| 小说规则 | `a8534c4` | 32 个来源中 31 个为普通规则，番茄使用独立适配器。旧批次、签名错误和断写保留已生效规则。 |
| 漫画 | `7801606`、`607cc2f`、`7967c3f` | 实际生成 5000 页和 5001 页 ZIP，单页 40 MiB、总计 2 GiB 的上下界用同一累加器检查。私库分页同时核对真实响应。 |
| 云端书架 | `f7f76f7`、`67631f5`、`ab70df3` | 对照 Android 的协议样本和实际事件合并器。预览、按设备分配、副本、冲突处理和恢复分别验证。 |
| 界面与引导 | `57aa1bf`、`f667a84` | 主要引导 31 步，小说和漫画阅读操作延后到第一次打开。缩窗时保留引导位置、搜索焦点和可见条目。 |
| 窗口与回归 | `eed0001`、`9c36b52` | 已修正缩窗后侧边栏没有恢复、切页残留上页标题以及书架查找抢占在线搜索快捷键。测试了菜单派发、窗口重开和全屏往返。 |

### 能力范围

- **番茄**　保留原生公开章节和用户在站点获得的访问权限。测试时的 Tomato 2.5.2 工程缺少所引用的 `Tomato-Novel-Official-API` 0.2.8。现有 Mac 产物是独立的 macOS 命令行程序，未提供可链接进 iOS 或 Mac Catalyst 的库。命令行当前也不开放新建下载。两端均未接入，未向用户显示不可用的引擎入口。个人账号、付费章节权限和真实登录过期仍需有权限的环境验收。
- **公开漫画**　MangaDex 供在线阅读。Pixiv 只处理公开全年龄作品。可选的 Bangumi 只补资料，机译会单独标记。离线、导出和发送进度分别依据来源能力。私有服务端的读写以测试实例为准。
- **规则网络**　动漫啦、飞翔漫画各选两部公开作品，分别读取搜索、详情、目录、首图和第二页。两组目录分别有 17、19 话和 27、3 话。应用使用签名规则重放本次采集，验证 7、21、7、28 个 HTTPS 页地址及来源范围。站点图片的联网检查与应用内解析分开进行。本机系统解析两个站点和图片域名时均返回 VPN 虚拟地址，无法判断可信路由，应用仍会阻止访问。未把重放标记为该网络下的应用直连通过。
- **后台运行**　真机锁屏、实际切网和后台时间耗尽后的行为受系统调度影响。自动化覆盖了模拟中断、持久化和恢复。最低系统、真机及整机休眠未实测的项目另行标记。

## 端到端同步复核

另用本机回环地址上的独立 HTTPS WebDAV 实例跑完 8 步。服务使用临时身份，测试包仅在指定地址和端口信任本次生成的测试证书链，继续校验证书、地址和有效期。未修改系统信任或交付项目的网络设置。样本由 Android 生成，实际同步由测试容器中的 Apple 客户端执行。

1. Mac 预览读到 104 个事件和 100 本书，仅发出读取请求。手动启用时书单为空。只取一本独立副本，正文偏移为 24。
2. iPad 只选择同一本的正文和进度。iPhone 收到 3 本，将第一本读到正文偏移 33 并修改分类。Android 读回显示偏移 38。iPad 再次启动后收到进度，保留了自己的分类。
3. Mac 重开后副本仍停在 24。主动选择同步才收到 33，随后读到 38，再取消同步。本机副本没有被删除。iPad 和 iPhone 分别重开并读回 38，Android 合并器复核显示偏移 43。
4. 最终服务器共有 112 个事件。新建 8 个事件文件，最初 104 个事件、3 个旧清单和 1 个共用正文对象的 SHA-256 均未变化。其余 97 本未进入任何 Apple 端的本地书架。实际使用的个人 WebDAV 未参与测试。

以应用代码 `9ab6f46` 为基准，iPhone 和 iPad 分别跑过 115 项常规检查和 12 项独立样本或联网检查。Mac 分批运行并去重后，132 项均有通过记录。此处不重复计入单独运行的界面操作和上述临时服务器互通测试。该结果不代表每个第三方站点都可连接。

## 性能与 Release 补测

后续在 `13d3e75` 上复核了三端首次启动、引导分流、性能和归档内容。[完整检查记录](AppleReleaseChecks.md) 列出新旧版的计时、内存、布局对照、归档校验方法及未覆盖的签名和设备条件。
