import Foundation
import Combine

enum GuideStep: String, Codable, CaseIterable, Identifiable {
    case navigation, books, find, svip, reading, profile
    case discover, plaza, add, keyword, sources, format, tasks, channels, boards
    case comics, comicAdd, comicFind, more, cloud, comicSources, install, favorite, offline, pixiv, preview
    case account, sync, downloads, cache, start
    case menu, chapters, bookmark, typography
    case artwork, thumbnails, artOptions
    case update, ruleUpdate, columns
    var id: String { rawValue }

    static let basics: [Self] = [.navigation,.books,.find,.svip,.reading,.profile]
    static let operations: [Self] = [.discover,.plaza,.add,.keyword,.sources,.format,.tasks,.channels,.boards]
    static let manga: [Self] = [.comics,.comicAdd,.comicFind,.more,.cloud,.comicSources,.install,.favorite,.offline,.pixiv,.preview]
    static let settings: [Self] = [.account,.sync,.downloads,.cache,.start]
    static let full = basics + operations + manga + settings
    static let reader: [Self] = [.menu,.chapters,.bookmark,.typography]
    static let pictures: [Self] = [.artwork,.thumbnails,.artOptions]

    var area: AppleArea {
        switch self {
        case .discover,.keyword,.sources,.format,.tasks,.pixiv,.preview: .find
        case .plaza,.channels,.boards: .plaza
        case .account,.sync,.downloads,.cache,.ruleUpdate,.columns,.comicSources,.install: .profile
        default: .shelf
        }
    }
    var comicShelf: Bool { Self.manga.contains(self) && area == .shelf }
    var editorial: Bool { Self.basics.contains(self) || [.update,.start,.format].contains(self) }
    var section: String {
        if Self.basics.contains(self) { return "初识 Zeroria" }
        if Self.manga.contains(self) { return "书架与漫画" }
        if Self.reader.contains(self) { return "阅读操作" }
        if Self.pictures.contains(self) { return "漫画阅读" }
        return "操作指引"
    }

    var copy: (String,String,String) {
        switch self {
        case .navigation: ("books.vertical","认识导航","在「书架」继续阅读，到「发现」搜索，到「广场」看榜单。「足迹」记录阅读时间，账号和偏好都在「我的」。")
        case .books: ("folder","把书带进来","导入 TXT、EPUB、CBZ、图片 ZIP 或图片文件夹。长按书封或点按右键，可以移动分类、换封面和导出。")
        case .find: ("safari","发现与广场","用书名、作者、链接或番茄作品 ID 搜索小说。想找新书时，可以去广场看看榜单。")
        case .svip: ("person.crop.circle","番茄 SVIP","公开章节可以直接试读。需要账号时，从「我的」打开番茄官方登录页，只读取你有权访问的内容。")
        case .reading: ("text.book.closed","阅读与下载","先预览目录，选择 TXT 或 EPUB。首章保存后即可边下边读，中断的任务可以续传。")
        case .profile: ("icloud","我的与同步","可以使用自己的 WebDAV 服务器。按设备选择跟进哪些书，也可以只取一份副本。")
        case .discover: ("safari","发现 · 在线搜书","这里可以切换小说、漫画和网页浏览。小说书源和漫画源分别管理。")
        case .plaza: ("square.grid.2x2","广场 · 逛榜单","选择频道和平台，点开感兴趣的书查看详情，再从可用书源搜索。")
        case .add: ("plus","本机导入","点「＋」选择一个或多个文件。也可以从「文件」或访达用 Zeroria 打开书籍。")
        case .keyword: ("magnifyingglass","输入想找的书","输入书名、作者、作品链接或番茄作品 ID。点搜索结果进入目录预览，最近的在线阅读会保存在本机。")
        case .sources: ("slider.horizontal.3","选择书源","这里可以多选书源，也可以只搜番茄。遇到连接问题时，到「我的」检查书源更新和可用性。")
        case .format: ("doc.richtext","预览目录再下载","点开小说详情后选择下载格式。TXT 适合纯文字，EPUB 可以带目录、封面和插图。也可以只点章节试读。")
        case .tasks: ("arrow.down.circle","查看下载任务","查看进度、暂停或继续。首章下载完成后，就可以回到书架阅读。")
        case .channels: ("rectangle.split.2x1","切换榜单来源","切换起点中文网和番茄小说，查看相应频道的榜单。")
        case .boards: ("list.number","浏览全部榜单","打开起点的「全部榜单」，按偏好的题材和榜单找书。")
        case .comics: ("rectangle.stack","你的漫画书架","小说和漫画分别展示。切换书架时会保留各自的分类、排序和布局。")
        case .comicAdd: ("plus","添加喜欢的漫画","点「＋」搜索在线作品，或导入 EPUB 漫画、CBZ、ZIP 和本地图片文件夹。")
        case .comicFind: ("magnifyingglass","发现更多漫画","放大镜直接打开漫画搜索。可以选来源、筛选中文章节，也可以连接自己的书库。")
        case .more: ("ellipsis","书架右上角的更多菜单","两个书架的「⋯」都有云端书架。漫画书架还能进入漫画源、追更中心和离线管理。")
        case .cloud: ("icloud","按设备同步书籍","点「⋯」里的「云端书架」。先预览，再启用按书同步。新设备从空书单开始，旧版备份保留。")
        case .comicSources: ("rectangle.stack.badge.gearshape","选择漫画来源","管理各个漫画源、试连个人书库、选择聚合搜索范围。私库账号和登录信息保存在本机。")
        case .install: ("arrow.down.doc","更新与导入漫画源","在「漫画源管理」中点「漫画源更新与导入」。官方更新会校验签名，手动导入前请确认来源可信。")
        case .favorite: ("heart","收藏与追更","从放大镜进入作品详情后可收藏到书架。在「⋯」的追更中心查看新章节和更新记录。")
        case .offline: ("arrow.down.circle","离线阅读","在支持离线的作品中选择章节，到「⋯」的离线管理查看进度、重试缺页和管理本机文件。")
        case .pixiv: ("photo.stack","探索 Pixiv","在漫画搜索中选择 Pixiv，可以查找漫画和插画。需要登录时使用站点自己的登录入口。")
        case .preview: ("eye","试读和收藏","从搜索结果进入详情，选择可用章节阅读。试读不会自动加入书架，点收藏后可从书架续读。")
        case .account: ("person.crop.circle","管理番茄账号","需要授权时在这里登录。想停用已保存的网页授权，可以切回公开章节。")
        case .sync: ("externaldrive.connected.to.line.below","WebDAV 同步","使用 HTTPS 地址和应用密码连接服务器。可以管理各设备的书单和同步内容，或使用旧版全量同步。")
        case .downloads: ("arrow.down.circle","我的 · 下载管理","从这里也能查看小说下载任务、继续中断的下载或清理已完成的记录。")
        case .cache: ("internaldrive","管理临时缓存","可以清理临时缓存。已保存的书、阅读进度、离线漫画和下载断点会保留。")
        case .start: ("book","打开第一本书","从书架选择一本书，或先读一篇「随手读」。第一次打开小说或漫画时，会继续介绍相应的阅读操作。")
        case .menu: ("hand.tap","轻点正文中间","轻点正文中央可显示或收起菜单。分页模式点两侧或左右滑动翻页，长按文字可选中并做批注。")
        case .chapters: ("list.bullet","目录","点这里跳转章节，也可以查看书签和批注。")
        case .bookmark: ("bookmark","收藏这一页","点一次添加书签，再点一次取消。书签会保留原文位置。")
        case .typography: ("textformat.size","设置阅读方式","调整字号、行距、主题和翻页方式。宽屏分页支持双栏，缩窄窗口时会暂时改为单栏。")
        case .artwork: ("hand.tap","漫画翻页","轻点画面中央开关工具栏。左右翻页或按阅读方向滑动，双指可以放大查看细节。")
        case .thumbnails: ("square.grid.2x2","定位到某一页","打开缩略图跳页，或使用底部进度条。长条模式下可以上下滚动阅读。")
        case .artOptions: ("slider.horizontal.3","调整漫画阅读","切换单页、双页、长条和阅读方向。缩窄窗口后保留宽屏偏好。")
        case .update: ("sparkles","看看新增功能","这次只介绍你还没用过的新入口。可随时跳过，以后从「我的 → 阅读指南」重新查看。")
        case .ruleUpdate: ("books.vertical","书源更新与检测","在应用里检查签名更新，检测各来源状态，必要时回退到上一个可用版本。")
        case .columns: ("rectangle.split.2x1","宽屏阅读","分页可选双栏，漫画可选双页。缩小窗口会自动回到单栏或单页，放宽后恢复设置。")
        }
    }
}

struct GuideProgress: Codable, Equatable {
    var track: [GuideStep] = []
    var cursor = 0
    var completed = 0
    var changes = false
    var reader: Int? = nil
    var comic: Int? = nil
    private(set) var skipped = false
    static let version = 1

    mutating func start(existing: Bool, hasManga: Bool, hasCloud: Bool, hasSources: Bool, wide: Bool,
                        openedNovel: Bool, openedComic: Bool) {
        guard completed < Self.version, track.isEmpty else { return }
        changes = existing
        if existing {
            var steps = [GuideStep]()
            if !hasManga { steps += GuideStep.manga.filter { $0 != .cloud && $0 != .more } }
            if !hasCloud { steps += [.more,.cloud] }
            if !hasSources { steps.append(.ruleUpdate) }
            if wide { steps.append(.columns) }
            track = steps.isEmpty ? [] : [.update] + steps
        } else { track = GuideStep.full }
        if !existing && !openedNovel { reader = 0 }
        if !openedComic && !hasManga { comic = 0 }
        if track.isEmpty { completed = Self.version }
    }

    mutating func finish(skipping: Bool) {
        if skipping { reader = nil; comic = nil }
        skipped = skipping
        track = []
        cursor = 0
        completed = Self.version
    }
}

enum TourKind { case app, text, comic }

@MainActor final class ReadingGuide: ObservableObject {
    static let storageKey = "reader.guide.apple.v1"
    @Published private(set) var queue = [GuideStep]()
    @Published private(set) var index = 0
    @Published private(set) var replaying = false
    private var prepared = false
    private(set) var kind = TourKind.app
    private let defaults: UserDefaults
    private static let previewStorage = UserDefaults(suiteName:"tour.\(UUID().uuidString)")!
    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? (ProcessInfo.processInfo.readerIsTesting ? Self.previewStorage : .standard)
    }
    var progress: GuideProgress {
        get {
            guard let data = defaults.data(forKey:Self.storageKey),
                  let saved = try? JSONDecoder().decode(GuideProgress.self,from:data) else { return GuideProgress() }
            return saved
        }
        set { if let data = try? JSONEncoder().encode(newValue) { defaults.set(data,forKey:Self.storageKey) } }
    }

    var current: GuideStep? { queue.indices.contains(index) ? queue[index] : nil }
    var end: Bool { index + 1 >= queue.count }

    func launch(_ store: LibraryStore) {
        guard !prepared else { return }
        prepared = true
        var previous = store.existingInstallation || defaults.object(forKey:"guide.seen") != nil ||
                       defaults.object(forKey:"reader.hintSeen") != nil || defaults.object(forKey:"guide.done") != nil
        #if DEBUG
        if ProcessInfo.processInfo.readerIsTesting {
            let flags = ProcessInfo.processInfo.arguments
            guard flags.contains("-GuideFresh") || flags.contains("-GuideChanges") else { return }
            previous = flags.contains("-GuideChanges")
        }
        #endif
        var saved = progress
        saved.start(existing:previous,
                    hasManga:!store.cloud.comics.state.books.isEmpty,
                    hasCloud:store.cloud.enabled,hasSources:defaults.bool(forKey:"reader.novelRulesVisited"),
                    wide:ReaderWidth.largeDevice,openedNovel:defaults.bool(forKey:"reader.hintSeen"),
                    openedComic:!store.cloud.comics.state.history.isEmpty)
        progress = saved
        begin(saved.track,at:saved.cursor)
    }

    func openReader(comic:Bool) {
        guard !prepared else { return }
        prepared = true
        kind = comic ? .comic : .text
        let saved = progress
        let cursor = comic ? saved.comic : saved.reader
        #if DEBUG
        let force = ProcessInfo.processInfo.readerIsTesting &&
            ProcessInfo.processInfo.arguments.contains(comic ? "-GuidePictures" : "-GuideReader")
        #else
        let force = false
        #endif
        guard force || cursor != nil && saved.track.isEmpty else { return }
        begin(comic ? GuideStep.pictures : GuideStep.reader,at:cursor ?? 0)
    }

    func replay(_ slides:[GuideStep] = GuideStep.full + GuideStep.reader + GuideStep.pictures) {
        prepared = true
        replaying = true
        begin(slides,at:0)
    }

    private func begin(_ steps:[GuideStep],at cursor:Int) {
        queue = steps
        index = max(0,min(cursor,max(0,queue.count - 1)))
    }
    func back() { if index > 0 { index -= 1; persist() } }
    func next() {
        if end { finish(skipping:false) }
        else { index += 1; persist() }
    }
    private func persist() {
        guard !replaying else { return }
        var value = progress
        switch kind {
        case .app: value.cursor = index
        case .text: value.reader = index
        case .comic: value.comic = index
        }
        progress = value
    }
    func finish(skipping:Bool) {
        if !replaying {
            var value = progress
            switch kind {
            case .app:
                value.finish(skipping:skipping)
                defaults.set(true,forKey:"guide.seen")
            case .text: value.reader = nil
            case .comic: value.comic = nil
            }
            progress = value
        }
        queue = []
        index = 0
        replaying = false
    }
}
